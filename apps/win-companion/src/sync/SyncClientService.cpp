#include "sync/SyncClientService.hpp"
#include "sync/ConnectionRoutes.hpp"

#include <algorithm>
#include <chrono>
#include <windows.h>
#include <utility>

#include <boost/asio/connect.hpp>
#include <boost/asio/post.hpp>
#include <boost/beast/core.hpp>
#include <boost/beast/http.hpp>
#include <boost/beast/ssl.hpp>
#include <boost/beast/websocket.hpp>
#include <boost/beast/websocket/ssl.hpp>

#include "logging/AsyncLogger.hpp"
#include "setup/EndpointSelector.hpp"
#include "setup/LanDiscovery.hpp"
#include "sync/FileDownloadReceiver.hpp"
#include "sync/ReconnectBackoff.hpp"
#include "sync/Sha256.hpp"
#include "sync/SyncHttpClient.hpp"
#include "sync/ProtocolProbe.hpp"

namespace sundeck::sync {
namespace {

namespace asio = boost::asio;
namespace beast = boost::beast;
namespace http = beast::http;
namespace websocket = beast::websocket;
using tcp = asio::ip::tcp;
using sslStream = asio::ssl::stream<tcp::socket>;
using steadyClock = std::chrono::steady_clock;

std::int64_t Now() {
    return std::chrono::duration_cast<std::chrono::seconds>(
        std::chrono::system_clock::now().time_since_epoch()).count();
}

std::string WideToUtf8(std::wstring_view value) {
    if (value.empty()) return {};
    const auto length = ::WideCharToMultiByte(CP_UTF8, 0, value.data(), static_cast<int>(value.size()),
                                              nullptr, 0, nullptr, nullptr);
    std::string result(static_cast<std::size_t>(length > 0 ? length : 0), '\0');
    if (length > 0) {
        ::WideCharToMultiByte(CP_UTF8, 0, value.data(), static_cast<int>(value.size()),
                              result.data(), length, nullptr, nullptr);
    }
    return result;
}

std::string MachineName() {
    wchar_t name[MAX_COMPUTERNAME_LENGTH + 1]{};
    DWORD length = MAX_COMPUTERNAME_LENGTH + 1;
    if (!::GetComputerNameW(name, &length)) return "Windows-PC";
    return WideToUtf8(std::wstring_view(name, length));
}

std::string FilenameUtf8(const std::filesystem::path& path) {
    const auto value = path.filename().u8string();
    return std::string(value.begin(), value.end());
}

std::string LicenseStatusString(sundeck::license::LicenseValidationStatus status) {
    using sundeck::license::LicenseValidationStatus;
    switch (status) {
        case LicenseValidationStatus::Unlicensed: return "unlicensed";
        case LicenseValidationStatus::Valid: return "valid";
        case LicenseValidationStatus::Expired: return "expired";
        case LicenseValidationStatus::InvalidSignature: return "invalid_signature";
        case LicenseValidationStatus::Malformed: return "malformed";
    }
    return "unlicensed";
}

}  // namespace

class SyncClientService::WebSocketSession : public std::enable_shared_from_this<WebSocketSession> {
public:
    struct Callbacks {
        Event onEvent;
        RemoteText onRemoteText;
        RemoteImage onRemoteImage;
    };

    struct SessionCallbacks {
        std::function<void(const std::string& state, const std::string& code)> state;
        std::function<void(const nlohmann::json& message)> message;
        std::function<void(int rttMs)> rtt;
        std::function<void()> revoked;
        std::function<void(const std::string& host, const std::string& route)> routeSelected;
    };

    WebSocketSession(asio::io_context& io, SyncCredentials credentials, SessionCallbacks callbacks)
        : io_(io), resolver_(io), connectTimer_(io), retryTimer_(io), heartbeatTimer_(io), lanTimer_(io),
          credentials_(std::move(credentials)), callbacks_(std::move(callbacks)) {}

    void Start() {
        auto self = shared_from_this();
        asio::post(io_, [self] { self->Connect(); });
    }

    void UpdateNetworkProfile(const NetworkProfile& profile) {
        auto self = shared_from_this();
        asio::post(io_, [self, profile] {
            self->credentials_.network_profile = profile;
        });
    }

    void Stop() {
        stopped_.store(true);
        auto self = shared_from_this();
        asio::post(io_, [self] {
            self->stopped_.store(true);
            self->connectTimer_.cancel();
            self->retryTimer_.cancel();
            self->heartbeatTimer_.cancel();
            self->resolver_.cancel();
            self->CloseTransport();
        });
    }

    void Send(nlohmann::json message) {
        auto self = shared_from_this();
        asio::post(io_, [self, text = std::make_shared<const std::string>(message.dump())]() mutable {
            if (self->stopped_ || self->writes_.size() >= 128) return;
            self->writes_.push_back(std::move(text));
            self->WriteNext();
        });
    }

private:
    struct Transport {
        Transport(asio::io_context& io, const SyncCredentials& credentials)
            : tls(CertPinning::Pinned(credentials.cert_sha256)), ws(io, tls.nativeContext()) {
            tls.Configure(ws.next_layer(), credentials.host);
        }

        bool negotiated = false;
        TlsContext tls;
        websocket::stream<sslStream> ws;
        http::response<http::string_body> handshakeResponse;
        beast::flat_buffer readBuffer;
    };

    void State(const std::string& state, const std::string& code = "") {
        if (callbacks_.state) callbacks_.state(state, code);
    }

    void Connect() {
        if (stopped_ || authFailed_) return;
        State("connecting");
        candidates_ = sundeck::setup::OrderEndpointCandidates(credentials_);
        if (candidates_.empty()) {
            candidates_.push_back({credentials_.host, "remote"});
        }
        candidateIndex_ = 0;
        ConnectCurrentCandidate();
    }

    void ConnectCurrentCandidate() {
        if (stopped_ || authFailed_) return;
        if (candidateIndex_ >= candidates_.size()) {
            Retry();
            return;
        }
        CloseTransport();
        const auto& current = candidates_[candidateIndex_];
        credentials_.host = current.host;

        const auto attemptId = attemptSerial_;
        const auto timeoutMs = (current.route == "lan" && candidates_.size() > 1) ? 800 : 5000;
        connectTimer_.expires_after(std::chrono::milliseconds(timeoutMs));
        connectTimer_.async_wait([self = shared_from_this(), attemptId](const boost::system::error_code& ec) {
            if (ec || self->stopped_ || self->connected_ || self->attemptSerial_ != attemptId) return;
            self->resolver_.cancel();
            self->AdvanceOrRetry();
        });

        resolver_.async_resolve(
            current.host, credentials_.Target().PortString(),
            [self = shared_from_this(), attemptId](const boost::system::error_code& error,
                                                   const tcp::resolver::results_type& endpoints) {
                if (self->attemptSerial_ != attemptId) return;
                self->OnResolved(error, endpoints, attemptId);
            });
    }

    void AdvanceOrRetry() {
        connectTimer_.cancel();
        if (candidateIndex_ + 1 < candidates_.size()) {
            ++candidateIndex_;
            ConnectCurrentCandidate();
        } else {
            Retry();
        }
    }

    void OnResolved(const boost::system::error_code& error,
                    const tcp::resolver::results_type& endpoints,
                    std::uint64_t attemptId) {
        if (stopped_ || attemptSerial_ != attemptId) return;
        if (error) {
            AdvanceOrRetry();
            return;
        }
        try {
            routes_ = ConnectionRoutes(endpoints);
            routeIndex_ = 0;
            ConnectCurrentRoute();
        } catch (const std::exception& routeError) {
            sundeck::log::Log()->warn("WebSocket route discovery failed: {}", routeError.what());
            AdvanceOrRetry();
        } catch (...) {
            sundeck::log::Log()->warn("WebSocket route discovery failed with unknown exception");
            AdvanceOrRetry();
        }
    }

    void ConnectCurrentRoute(bool negotiated = false) {
        CloseTransport();
        try {
            boost::system::error_code error;
            while (routeIndex_ < routes_.size()) {
                transport_ = std::make_shared<Transport>(io_, credentials_);
                transport_->negotiated = negotiated;
                const auto& route = routes_[routeIndex_];
                auto& socket = transport_->ws.next_layer().next_layer();
                OpenRouteSocket(socket, route, error);
                if (!error) {
                    const auto attemptId = attemptSerial_;
                    const auto timeout = (candidates_[candidateIndex_].route == "lan" && candidates_.size() > 1)
                        ? std::chrono::milliseconds(800) : std::chrono::milliseconds(3000);
                    connectTimer_.expires_after(timeout);
                    connectTimer_.async_wait([self = shared_from_this(), attemptId](const boost::system::error_code& ec) {
                        if (!ec && !self->stopped_ && !self->connected_ && self->attemptSerial_ == attemptId) {
                            self->State("error", "NETWORK_UNAVAILABLE");
                            self->AdvanceRoute();
                        }
                    });
                    socket.async_connect(route.endpoint,
                        [self = shared_from_this(), transport = transport_, attemptId](
                            const boost::system::error_code& connectError) {
                            if (self->attemptSerial_ != attemptId) return;
                            self->OnConnected(connectError, attemptId);
                        });
                    return;
                }
                negotiated = false;
                ++routeIndex_;
            }
        } catch (const std::exception& routeError) {
            sundeck::log::Log()->warn("WebSocket connect attempt failed: {}", routeError.what());
        } catch (...) {
            sundeck::log::Log()->warn("WebSocket connect attempt failed with unknown exception");
        }
        AdvanceOrRetry();
    }

    void AdvanceRoute() {
        ++routeIndex_;
        try {
            ConnectCurrentRoute();
        } catch (const std::exception& routeError) {
            sundeck::log::Log()->warn("WebSocket advance route failed: {}", routeError.what());
            AdvanceOrRetry();
        } catch (...) {
            sundeck::log::Log()->warn("WebSocket advance route failed with unknown exception");
            AdvanceOrRetry();
        }
    }

    void OnConnected(const boost::system::error_code& error, std::uint64_t attemptId) {
        if (stopped_ || attemptSerial_ != attemptId || !transport_) return;
        if (error) {
            AdvanceRoute();
            return;
        }
        transport_->ws.next_layer().async_handshake(asio::ssl::stream_base::client,
            [self = shared_from_this(), transport = transport_, attemptId](
                const boost::system::error_code& tlsError) {
                if (self->attemptSerial_ != attemptId) return;
                self->OnTlsHandshake(tlsError, attemptId);
            });
    }

    void OnTlsHandshake(const boost::system::error_code& error, std::uint64_t attemptId) {
        if (stopped_ || attemptSerial_ != attemptId || !transport_) return;
        if (error) {
            if (transport_->tls.fingerprintMismatch()) {
                State("error", std::string(kFingerprintMismatchError));
                AdvanceOrRetry();
            } else {
                AdvanceRoute();
            }
            return;
        }
        if (!transport_->negotiated) {
            AsyncProbe(transport_->ws.next_layer(), credentials_.Target().HostHeader(),
                [self = shared_from_this(), transport = transport_, attemptId](ProbeResult result) {
                    if (self->stopped_ || self->attemptSerial_ != attemptId) return;
                    self->connectTimer_.cancel();
                    if (result == ProbeResult::Supported) {
                        // Only this exact route and stored fingerprint may proceed to Upgrade.
                        self->ConnectCurrentRoute(true);
                    } else if (result == ProbeResult::Incompatible) {
                        self->State("error", "PROTO_UNSUPPORTED_VERSION");
                        self->Retry();
                    } else {
                        self->State("error", "NETWORK_UNAVAILABLE");
                        self->AdvanceRoute();
                    }
                });
            return;
        }
        auto& ws = transport_->ws;
        ws.read_message_max(2 * 1024 * 1024);
        ws.auto_fragment(true);
        ws.control_callback([weak = weak_from_this(), attemptId](websocket::frame_type kind, beast::string_view) {
            const auto self = weak.lock();
            if (!self || self->attemptSerial_ != attemptId || self->stopped_) return;
            const auto now = steadyClock::now();
            self->lastActivity_ = now;
            if (kind == websocket::frame_type::pong && self->pingPending_) {
                self->pingPending_ = false;
                const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                    now - self->pingSentAt_).count();
                if (self->callbacks_.rtt) {
                    self->callbacks_.rtt(static_cast<int>(std::max<long long>(1, ms)));
                }
            }
        });
        ws.set_option(websocket::stream_base::decorator(
            [credentials = credentials_](websocket::request_type& request) {
                request.set(http::field::authorization, "Bearer " + credentials.token);
                request.set("X-Client-Id", credentials.client_id);
                request.set("X-SunDeck-Generation", "2");
                request.set(http::field::user_agent, "SunDeck-Windows/0.1.0");
            }));
        ws.async_handshake(transport_->handshakeResponse, credentials_.Target().HostHeader(), "/api/v1/ws",
            [self = shared_from_this(), transport = transport_, attemptId](
                const boost::system::error_code& wsError) {
                if (self->attemptSerial_ != attemptId) return;
                self->OnWsHandshake(wsError);
            });
    }

    void OnWsHandshake(const boost::system::error_code& error) {
        connectTimer_.cancel();
        if (stopped_ || !transport_) return;
        if (error) {
            if (transport_->handshakeResponse.result_int() == 400) {
                State("error", "PROTO_UNSUPPORTED_VERSION");
                Retry();
                return;
            }
            if (transport_->handshakeResponse.result_int() == 401) {
                authFailed_ = true;
                if (callbacks_.revoked) callbacks_.revoked();
                return;
            }
            AdvanceOrRetry();
            return;
        }
        connected_ = true;
        backoff_.Reset();
        lastActivity_ = steadyClock::now();
        if (callbacks_.routeSelected && candidateIndex_ < candidates_.size()) {
            callbacks_.routeSelected(candidates_[candidateIndex_].host,
                                     candidates_[candidateIndex_].route);
        }
        State("connected");
        SendPingNow();
        Read();
        Heartbeat();
        WriteNext();
        if (candidateIndex_ < candidates_.size() && candidates_[candidateIndex_].route != "lan") {
            WatchForLan();
        }
    }

    void Read() {
        if (!connected_ || stopped_ || !transport_) return;
        transport_->ws.async_read(transport_->readBuffer,
            [self = shared_from_this(), transport = transport_, attemptId = attemptSerial_](
                const boost::system::error_code& error, std::size_t bytes) {
                if (self->attemptSerial_ != attemptId) return;
                self->OnRead(error, bytes);
            });
    }

    void OnRead(const boost::system::error_code& error, std::size_t /*bytes*/) {
        if (stopped_ || !transport_) return;
        if (error) {
            if (error == websocket::error::closed &&
                transport_->ws.reason().code == websocket::close_code::policy_error) {
                authFailed_ = true;
                if (callbacks_.revoked) callbacks_.revoked();
                return;
            }
            Retry();
            return;
        }
        lastActivity_ = steadyClock::now();
        auto& buffer = transport_->readBuffer;
        const auto text = beast::buffers_to_string(buffer.data());
        buffer.consume(buffer.size());
        try {
            if (callbacks_.message) callbacks_.message(nlohmann::json::parse(text));
        } catch (const std::exception& parseError) {
            sundeck::log::Log()->warn("WebSocket frame rejected: {}", parseError.what());
        } catch (...) {
            sundeck::log::Log()->warn("WebSocket frame rejected with unknown exception");
        }
        Read();
    }

    void WriteNext() {
        if (!connected_ || writing_ || writes_.empty() || stopped_ || !transport_) return;
        writing_ = true;
        transport_->ws.text(true);
        const auto message = writes_.front();
        transport_->ws.async_write(asio::buffer(*message),
            [self = shared_from_this(), transport = transport_, message, attemptId = attemptSerial_](
                const boost::system::error_code& error, std::size_t) {
                if (self->attemptSerial_ != attemptId) return;
                self->writing_ = false;
                if (error) {
                    self->Retry();
                    return;
                }
                self->lastActivity_ = steadyClock::now();
                self->writes_.pop_front();
                self->WriteNext();
            });
    }

    void Heartbeat() {
        if (!connected_ || stopped_) return;
        heartbeatTimer_.expires_after(std::chrono::seconds(25));
        heartbeatTimer_.async_wait([self = shared_from_this(), attemptId = attemptSerial_](
                                      const boost::system::error_code& error) {
            if (error || self->attemptSerial_ != attemptId || !self->connected_ || self->stopped_) return;
            const auto idle = steadyClock::now() - self->lastActivity_;
            if (idle > std::chrono::seconds(60)) {
                self->Retry();
                return;
            }
            self->SendPingNow();
            self->Heartbeat();
        });
    }

    void WatchForLan() {
        lanTimer_.expires_after(std::chrono::seconds(5));
        lanTimer_.async_wait([self = shared_from_this(), attemptId = attemptSerial_](
                                  const boost::system::error_code& error) {
            if (error || self->attemptSerial_ != attemptId || !self->connected_ || self->stopped_) return;

            const auto now = steadyClock::now();
            if (now >= self->nextLanRetry_) {
                for (const auto& candidate : sundeck::setup::OrderEndpointCandidates(self->credentials_)) {
                    if (candidate.route == "lan" &&
                        sundeck::setup::LanDiscovery::HasDirectIPv4Route(candidate.host) &&
                        sundeck::setup::LanDiscovery::ProbeHostPort(candidate.host, self->credentials_.port, 150)) {
                        // Reconnect using the existing LAN-first, certificate-pinned handshake.
                        self->nextLanRetry_ = now + std::chrono::seconds(30);
                        self->Retry();
                        return;
                    }
                }
            }
            self->WatchForLan();
        });
    }

    void SendPingNow() {
        if (!connected_ || stopped_ || !transport_) return;
        pingSentAt_ = steadyClock::now();
        pingPending_ = true;
        transport_->ws.async_ping(websocket::ping_data{},
            [self = shared_from_this(), transport = transport_, attemptId = attemptSerial_](
                const boost::system::error_code& pingError) {
                if (self->attemptSerial_ != attemptId) return;
                if (pingError && !self->stopped_) self->Retry();
            });
    }

    void Retry() {
        if (stopped_ || authFailed_) return;
        connected_ = false;
        writing_ = false;
        connectTimer_.cancel();
        heartbeatTimer_.cancel();
        CloseTransport();
        State("reconnecting");
        retryTimer_.expires_after(backoff_.NextDelay());
        retryTimer_.async_wait([self = shared_from_this()](const boost::system::error_code& error) {
            if (!error) self->Connect();
        });
    }

    void CloseTransport() {
        connected_ = false;
        pingPending_ = false;
        lanTimer_.cancel();
        ++attemptSerial_;
        // In-flight handlers keep this transport alive until socket cancellation completes.
        if (auto previous = std::exchange(transport_, nullptr)) {
            boost::system::error_code ignored;
            previous->ws.next_layer().next_layer().cancel(ignored);
            previous->ws.next_layer().next_layer().close(ignored);
        }
    }

    asio::io_context& io_;
    tcp::resolver resolver_;
    asio::steady_timer connectTimer_;
    asio::steady_timer retryTimer_;
    asio::steady_timer heartbeatTimer_;
    asio::steady_timer lanTimer_;
    SyncCredentials credentials_;
    SessionCallbacks callbacks_;
    std::vector<sundeck::setup::EndpointCandidate> candidates_;
    std::size_t candidateIndex_ = 0;
    std::vector<ConnectionRoute> routes_;
    std::size_t routeIndex_ = 0;
    std::uint64_t attemptSerial_ = 0;
    std::shared_ptr<Transport> transport_;
    std::deque<std::shared_ptr<const std::string>> writes_;
    ReconnectBackoff backoff_;
    steadyClock::time_point lastActivity_ = steadyClock::now();
    steadyClock::time_point pingSentAt_ = steadyClock::now();
    steadyClock::time_point nextLanRetry_{};
    bool pingPending_ = false;
    bool connected_ = false;
    bool writing_ = false;
    std::atomic<bool> stopped_ = false;
    bool authFailed_ = false;
};

SyncClientService::SyncClientService(
    CredentialStore store,
    Callbacks callbacks,
    license::LicenseStore licenseStore)
    : store_(std::move(store)),
      licenseStore_(std::move(licenseStore)),
      callbacks_(std::move(callbacks)),
      workGuard_(boost::asio::make_work_guard(io_)) {}

SyncClientService::~SyncClientService() {
    stopped_ = true;
    std::shared_ptr<WebSocketSession> activeSession;
    {
        std::lock_guard lock(sessionMutex_);
        activeSession = std::move(session_);
    }
    if (activeSession) {
        activeSession->Stop();
    }
    workGuard_.reset();
    io_.stop();
    {
        std::lock_guard lock(jobsMutex_);
        jobsStopped_ = true;
        jobs_.clear();
    }
    jobsReady_.notify_all();
    {
        std::lock_guard lock(downloadJobsMutex_);
        downloadJobsStopped_ = true;
        downloadJobs_.clear();
    }
    downloadJobsReady_.notify_all();
    {
        std::lock_guard lock(activeDownloadsMutex_);
        for (const auto& [_, flag] : activeDownloads_) {
            if (flag) flag->store(true);
        }
    }
    if (ioThread_.joinable()) ioThread_.join();
    if (uploadThread_.joinable()) uploadThread_.join();
    if (downloadThread_.joinable()) downloadThread_.join();
}

void SyncClientService::Start() {
    try {
        savedDevices_ = store_.Load();
    } catch (const std::exception& error) {
        storeReadable_ = false;
        ReportException(error);
    } catch (...) {
        storeReadable_ = false;
        EmitError("FILE_IO_ERROR", "读取已配对设备时发生未知异常。");
    }
    try {
        const auto legacyLicense = licenseStore_.Load();
        if (savedDevices_.legacy) {
            if (legacyLicense) {
                auto deviceLicense = licenseStore_.ForDevice(savedDevices_.activeId);
                if (!deviceLicense.Load()) deviceLicense.Save(*legacyLicense);
            }
            auto migrated = savedDevices_;
            if (legacyLicense) migrated.legacyLicenseTarget = migrated.activeId;
            CommitDevices(std::move(migrated));
            if (legacyLicense) licenseStore_.Clear();
        } else if (savedDevices_.legacyLicenseTarget.empty()) {
            legacyLicenseAvailable_ = legacyLicense && legacyLicense->source == "manual";
        } else if (legacyLicense) {
            auto deviceLicense = licenseStore_.ForDevice(savedDevices_.legacyLicenseTarget);
            if (savedDevices_.devices.contains(savedDevices_.legacyLicenseTarget) && !deviceLicense.Load()) {
                deviceLicense.Save(*legacyLicense);
            }
            licenseStore_.Clear();
        }
    } catch (const std::exception& error) {
        sundeck::log::Log()->warn("device migration failed: {}", error.what());
    } catch (...) {
        sundeck::log::Log()->warn("device migration failed with unknown exception");
    }
    LoadActiveDevice();
    if (!storeReadable_) EmitError("FILE_IO_ERROR", "无法读取已配对设备。原有凭据已保留。");
    uploadThread_ = std::thread([this] { UploadLoop(); });
    downloadThread_ = std::thread([this] { DownloadLoop(); });
    ioThread_ = std::thread([this] {
        try {
            if (Credentials()) CreateSession();
        } catch (const std::exception& error) {
            sundeck::log::Log()->error("SyncClientService initial CreateSession failed: {}", error.what());
        } catch (...) {
            sundeck::log::Log()->error("SyncClientService initial CreateSession failed with unknown exception");
        }
        while (!stopped_.load()) {
            try {
                io_.run();
                break;
            } catch (const std::exception& error) {
                sundeck::log::Log()->error("SyncClientService io_context unhandled exception: {}", error.what());
            } catch (...) {
                sundeck::log::Log()->error("SyncClientService io_context unhandled unknown exception");
            }
            if (stopped_.load()) break;
            io_.restart();
        }
    });
}

namespace {
thread_local std::optional<std::uint64_t> workerDeviceGeneration;
}

std::uint64_t SyncClientService::EventGeneration() const noexcept {
    return workerDeviceGeneration.value_or(deviceGeneration_.load());
}

void SyncClientService::Emit(std::string type, nlohmann::json payload) {
    if (stopped_.load() || !callbacks_.onEvent) return;
    try {
        nlohmann::json event = std::move(payload);
        event["type"] = std::move(type);
        event["device_generation"] = EventGeneration();
        callbacks_.onEvent(event);
    } catch (const std::exception& error) {
        sundeck::log::Log()->error("SyncClientService Emit callback failed: {}", error.what());
    } catch (...) {
        sundeck::log::Log()->error("SyncClientService Emit callback failed with unknown exception");
    }
}

void SyncClientService::EmitError(const std::string& code, const std::string& message) {
    Emit("error", {{"code", code}, {"message", message}});
}

void SyncClientService::ReportException(const std::exception& error) {
    if (const auto* sync = dynamic_cast<const SyncError*>(&error)) {
        EmitError(sync->code, sync->what());
    } else {
        EmitError("PROTO_BAD_REQUEST", error.what());
    }
}

void SyncClientService::PairWithUri(std::string uri) {
    if (stopped_.load()) return;
    asio::post(io_, [this, uri = std::move(uri)] {
        if (stopped_.load()) return;
        try {
            const auto pairing = ParsePairingUri(uri);
            if (setup::LanDiscovery::IsLocalAddress(pairing.host)) {
                EmitError("PROTO_BAD_REQUEST", "口令指向本机地址。请选择发现的 Mac，或使用 Mac 地址和六位配对码。");
                Emit("pairing_result", {{"status", "failed"}});
                return;
            }
            DoPair(pairing, pairing.pin, pairing.cert_sha256);
        } catch (const std::exception& error) {
            ReportException(error);
            Emit("pairing_result", {{"status", "failed"}});
        } catch (...) {
            EmitError("PROTO_INTERNAL_ERROR", "解析配对二维码时发生未知异常。");
            Emit("pairing_result", {{"status", "failed"}});
        }
    });
}

void SyncClientService::PairManual(std::string host, std::uint16_t port, std::string pin) {
    if (stopped_.load()) return;
    asio::post(io_, [this, host = std::move(host), port, pin = std::move(pin)] {
        if (stopped_.load()) return;
        try {
            auto target = ParsePairingTarget(host);
            if (port != 0) target.port = port;
            DoPair(target, pin, std::nullopt);
        } catch (const std::exception& error) {
            ReportException(error);
            Emit("pairing_result", {{"status", "failed"}});
        } catch (...) {
            EmitError("PROTO_INTERNAL_ERROR", "手动配对时发生未知异常。");
            Emit("pairing_result", {{"status", "failed"}});
        }
    });
}

void SyncClientService::DoPair(PairingTarget target, std::string pin,
                               std::optional<std::string> expectedFingerprint) {
    if (!storeReadable_) {
        EmitError("FILE_IO_ERROR", "无法读取设备列表，配对未更改。");
        Emit("pairing_result", {{"status", "failed"}});
        return;
    }
    if (!CanChangeDevice()) {
        Emit("pairing_result", {{"status", "failed"}});
        return;
    }
    const auto previous = Credentials();
    Emit("pairing_result", {{"status", "pairing"}});
    if (!previous) Emit("sync_state", {{"state", "pairing"}});
    try {
        const auto known = std::find_if(savedDevices_.devices.begin(), savedDevices_.devices.end(),
            [&target, &expectedFingerprint](const auto& entry) {
                const auto& device = entry.second;
                return (expectedFingerprint && *expectedFingerprint == device.cert_sha256) ||
                       (device.host == target.host && device.port == target.port);
            });
        if (!expectedFingerprint && known != savedDevices_.devices.end()) {
            expectedFingerprint = known->second.cert_sha256;
        }
        // Mac devices use the same Windows installation ID for re-pairing.
        const auto clientId = known != savedDevices_.devices.end() ? known->second.client_id
            : !savedDevices_.devices.empty() ? savedDevices_.devices.begin()->second.client_id
            : CredentialStore::NewUuid();
        const PairRequest request{pin, clientId, MachineName(), "windows", "0.1.0"};
        (void)ToJson(request);
        TlsContext tls(expectedFingerprint ? CertPinning::Expected(*expectedFingerprint)
                                           : CertPinning::TrustOnFirstUse());
        SyncHttpClient client;
        const auto response = client.Pair(target, pin, request, tls);
        SyncCredentials credentials{response.token, response.server_id, response.server_name,
                                    target.host, target.port, response.cert_sha256, request.client_id,
                                    response.network_profile};
        auto next = savedDevices_;
        const bool first = next.devices.empty();
        const auto id = credentials.server_id;
        const bool refreshActive = id == next.activeId;
        if (first) next.activeId = id;
        next.devices.insert_or_assign(id, std::move(credentials));
        CommitDevices(std::move(next));

        if (response.license_key && !response.license_key->empty() &&
            licenseVerifier_.Verify(*response.license_key).status == license::LicenseValidationStatus::Valid) {
            try {
                licenseStore_.ForDevice(id).Save({*response.license_key, "mac_sync"});
            } catch (const std::exception& error) {
                sundeck::log::Log()->warn("device license could not be cached: {}", error.what());
            }
        }
        if (first || refreshActive) {
            LoadActiveDevice();
            CreateSession();
        } else {
            EmitDeviceList();
        }
        Emit("pairing_result", {{"status", "saved"}});
    } catch (const std::exception& error) {
        ReportException(error);
        Emit("pairing_result", {{"status", "failed"}});
        if (!previous) Emit("sync_state", {{"state", "disconnected"}});
    } catch (...) {
        EmitError("PROTO_INTERNAL_ERROR", "配对过程中发生未知异常。");
        Emit("pairing_result", {{"status", "failed"}});
        if (!previous) Emit("sync_state", {{"state", "disconnected"}});
    }
}

bool SyncClientService::CanChangeDevice() {
    if (activeWork_ == 0) return true;
    EmitError("DEVICE_BUSY", "正在同步数据。请等待传输完成或取消可取消的传输后重试。");
    return false;
}

void SyncClientService::CommitDevices(SavedDevices devices) {
    if (savedDevices_.legacy && devices.legacyLicenseTarget.empty()) {
        if (const auto record = licenseStore_.Load()) {
            auto destination = licenseStore_.ForDevice(savedDevices_.activeId);
            if (!destination.Load()) destination.Save(*record);
            devices.legacyLicenseTarget = savedDevices_.activeId;
        }
    }
    devices.legacy = false;
    store_.Save(devices);
    savedDevices_ = std::move(devices);
}

void SyncClientService::SelectDevice(std::string serverId) {
    if (stopped_.load()) return;
    asio::post(io_, [this, serverId = std::move(serverId)] {
        if (stopped_.load()) return;
        if (savedDevices_.activeId == serverId || !savedDevices_.devices.contains(serverId) || !CanChangeDevice()) {
            Emit("device_action_done");
            return;
        }
        try {
            auto next = savedDevices_;
            next.activeId = serverId;
            CommitDevices(std::move(next));
            LoadActiveDevice();
            CreateSession();
        } catch (const std::exception& error) {
            ReportException(error);
        } catch (...) {
            EmitError("PROTO_INTERNAL_ERROR", "切换设备时发生未知异常。");
        }
        Emit("device_action_done");
    });
}

void SyncClientService::RemoveDevice(std::string serverId) {
    if (stopped_.load()) return;
    asio::post(io_, [this, serverId = std::move(serverId)] {
        if (stopped_.load()) return;
        std::optional<SyncCredentials> removed;
        try {
            const auto it = savedDevices_.devices.find(serverId);
            const bool active = serverId == savedDevices_.activeId;
            if (it == savedDevices_.devices.end() || (active && !CanChangeDevice())) {
                Emit("device_action_done");
                return;
            }
            removed = it->second;
            auto next = savedDevices_;
            next.devices.erase(serverId);
            if (active) next.activeId.clear();
            CommitDevices(std::move(next));
            try {
                licenseStore_.ForDevice(serverId).Clear();
            } catch (const std::exception& error) {
                sundeck::log::Log()->warn("removed device license cleanup failed: {}", error.what());
            } catch (...) {
                sundeck::log::Log()->warn("removed device license cleanup failed with unknown exception");
            }
            if (active) LoadActiveDevice();
            else EmitDeviceList();
        } catch (const std::exception& error) {
            ReportException(error);
            Emit("device_action_done");
            return;
        } catch (...) {
            EmitError("PROTO_INTERNAL_ERROR", "移除设备时发生未知异常。");
            Emit("device_action_done");
            return;
        }
        Emit("device_action_done");
        if (!removed) return;
        EnqueueJob([this, credentials = *removed] {
            if (stopped_.load()) return;
            try {
                SyncHttpClient client;
                client.Unpair(credentials);
            } catch (const std::exception& error) {
                sundeck::log::Log()->warn("offline/remote unpair failed for server_id={}: {}",
                                          credentials.server_id, error.what());
                if (!stopped_.load()) {
                    EmitError("NETWORK_UNAVAILABLE", "已从 Windows 移除设备。Mac 无法访问，可在 Mac 上撤销此 Windows 的配对。");
                }
            } catch (...) {
                sundeck::log::Log()->warn("offline/remote unpair failed with unknown exception");
                if (!stopped_.load()) {
                    EmitError("NETWORK_UNAVAILABLE", "已从 Windows 移除设备。Mac 无法访问，可在 Mac 上撤销此 Windows 的配对。");
                }
            }
        }, /*countsAsActiveWork=*/false, /*enforceGeneration=*/false);
    });
}

void SyncClientService::BindLegacyLicense() {
    if (stopped_.load()) return;
    asio::post(io_, [this] {
        if (stopped_.load() || !legacyLicenseAvailable_ || savedDevices_.activeId.empty()) return;
        try {
            const auto record = licenseStore_.Load();
            if (!record || record->source != "manual") return;
            auto deviceStore = ActiveLicenseStore();
            if (deviceStore.Load()) {
                Emit("license_feedback", {{"ok", false}, {"message", "当前 Mac 已有授权，请先清除当前设备授权。"}});
                return;
            }
            auto next = savedDevices_;
            next.legacyLicenseTarget = next.activeId;
            CommitDevices(std::move(next));
            legacyLicenseAvailable_ = false;
            deviceStore.Save(*record);
            licenseStore_.Clear();
            LoadActiveLicense();
            EmitDeviceList();
        } catch (const std::exception& error) {
            ReportException(error);
        } catch (...) {
            EmitError("PROTO_INTERNAL_ERROR", "绑定旧版授权时发生未知异常。");
        }
    });
}

void SyncClientService::SetClipboardPaused(bool paused) noexcept {
    clipboardPaused_ = paused;
}

void SyncClientService::SetStrictLicenseEnforcement(bool enabled) {
    if (strictLicenseEnforced_.exchange(enabled) != enabled) {
        asio::post(io_, [this] { EmitLicenseState(); });
    }
}

std::optional<SyncCredentials> SyncClientService::Credentials() {
    std::lock_guard lock(credentialsMutex_);
    return credentials_;
}

std::optional<SyncCredentials> SyncClientService::CurrentCredentialsCopy() {
    return Credentials();
}

bool SyncClientService::SubmitSunshinePin(const std::string& pin, std::string& errorOut) {
    auto creds = Credentials();
    if (!creds) {
        errorOut = "尚未配对 Mac。";
        return false;
    }
    try {
        SyncHttpClient client;
        const auto res = client.SubmitSunshinePin(*creds, pin, MachineName());
        return res.ok;
    } catch (const std::exception& err) {
        errorOut = err.what();
        return false;
    }
}

void SyncClientService::EmitDeviceList() {
    auto devices = nlohmann::json::array();
    for (const auto& [id, device] : savedDevices_.devices) {
        devices.push_back({{"id", id}, {"name", device.server_name}});
    }
    Emit("devices", {{"devices", std::move(devices)}, {"active_id", savedDevices_.activeId},
                     {"legacy_license_available", legacyLicenseAvailable_}});
}

license::LicenseStore SyncClientService::ActiveLicenseStore() const {
    if (savedDevices_.activeId.empty()) return licenseStore_;
    return licenseStore_.ForDevice(savedDevices_.activeId);
}

void SyncClientService::LoadActiveLicense() {
    {
        std::lock_guard lock(licenseMutex_);
        licenseResult_ = {};
        licenseSource_ = "none";
    }
    try {
        auto record = savedDevices_.activeId.empty() && !legacyLicenseAvailable_
            ? std::nullopt : ActiveLicenseStore().Load();
        if (!record && !savedDevices_.activeId.empty() &&
            (savedDevices_.legacy || savedDevices_.legacyLicenseTarget == savedDevices_.activeId)) {
            record = licenseStore_.Load();
        }
        if (record) {
            ApplyLicenseKey(record->license_key, record->source, false, false);
            return;
        }
    } catch (const std::exception& error) {
        sundeck::log::Log()->warn("cached license load failed: {}", error.what());
    }
    EmitLicenseState();
}

void SyncClientService::LoadActiveDevice() {
    ++deviceGeneration_;
    hostTrialExpired_.store(false);
    {
        std::lock_guard lock(activeDownloadsMutex_);
        for (const auto& [id, flag] : activeDownloads_) {
            (void)id;
            flag->store(true);
        }
    }
    ResetSession();
    auto payload = nlohmann::json{{"paired", false}, {"server_id", savedDevices_.activeId}};
    {
        std::lock_guard lock(credentialsMutex_);
        if (const auto it = savedDevices_.devices.find(savedDevices_.activeId); it != savedDevices_.devices.end()) {
            credentials_ = it->second;
            const auto& device = *credentials_;
            payload.update({{"paired", true}, {"server_name", device.server_name}, {"host", device.host},
                            {"port", device.port}, {"cert_sha256", device.cert_sha256}, {"client_id", device.client_id}});
            if (device.network_profile) payload["network_profile"] = ToJson(*device.network_profile);
        } else {
            credentials_.reset();
        }
    }
    LoadActiveLicense();
    Emit("credentials", std::move(payload));
    EmitDeviceList();
    Emit("sync_state", {{"state", savedDevices_.activeId.empty() ? "disconnected" : "paired"}});
}

void SyncClientService::UpdateNetworkProfile(NetworkProfile profile) {
    std::optional<SyncCredentials> updated;
    {
        std::lock_guard lock(credentialsMutex_);
        if (!credentials_) return;
        credentials_->network_profile = profile;
        updated = credentials_;
    }
    if (updated) {
        try {
            auto next = savedDevices_;
            next.devices.insert_or_assign(updated->server_id, *updated);
            CommitDevices(std::move(next));
        } catch (const std::exception& error) {
            sundeck::log::Log()->warn("failed to persist network_profile: {}", error.what());
        }
        std::shared_ptr<WebSocketSession> activeSession;
        {
            std::lock_guard lock(sessionMutex_);
            activeSession = session_;
        }
        if (activeSession) {
            activeSession->UpdateNetworkProfile(profile);
        }
        Emit("network_profile", {{"network_profile", ToJson(profile)}});
    }
}

void SyncClientService::UpdateActiveRoute(const std::string& host, const std::string& route) {
    {
        std::lock_guard lock(credentialsMutex_);
        if (credentials_) {
            credentials_->host = host;
        }
    }
    Emit("connection_route", {{"host", host}, {"route", route}});
}

void SyncClientService::RevokeLocally() {
    auto next = savedDevices_;
    next.devices.erase(next.activeId);
    next.activeId.clear();
    try {
        CommitDevices(next);
    } catch (const std::exception& error) {
        ReportException(error);
        savedDevices_ = std::move(next);
    }
    LoadActiveDevice();
}

void SyncClientService::CreateSession() {
    auto credentials = Credentials();
    if (!credentials || stopped_) return;
    const auto generation = deviceGeneration_.load();
    WebSocketSession::SessionCallbacks callbacks;
    callbacks.state = [this, generation](const std::string& state, const std::string& code) {
        if (stopped_ || generation != deviceGeneration_) return;
        Emit("sync_state", {{"state", state}, {"code", code}});
        if (state == "connected") {
            RefreshServerStatus();
        }
    };
    callbacks.message = [this, generation](const nlohmann::json& message) {
        if (!stopped_ && generation == deviceGeneration_) HandleWsMessage(message);
    };
    callbacks.rtt = [this, generation](int rttMs) {
        if (stopped_ || generation != deviceGeneration_) return;
        Emit("sync_rtt", {{"rtt_ms", rttMs}});
    };
    callbacks.revoked = [this, generation] {
        if (stopped_ || generation != deviceGeneration_) return;
        RevokeLocally();
        EmitError("AUTH_TOKEN_REVOKED", "Mac revoked this device. Pair again to reconnect.");
    };
    callbacks.routeSelected = [this, generation](const std::string& host, const std::string& route) {
        if (stopped_ || generation != deviceGeneration_) return;
        UpdateActiveRoute(host, route);
    };
    std::shared_ptr<WebSocketSession> created;
    {
        std::lock_guard lock(sessionMutex_);
        if (stopped_ || session_) return;
        session_ = std::make_shared<WebSocketSession>(io_, *credentials, std::move(callbacks));
        created = session_;
    }
    if (created) created->Start();
}

void SyncClientService::ResetSession() {
    std::shared_ptr<WebSocketSession> previous;
    {
        std::lock_guard lock(sessionMutex_);
        previous = std::move(session_);
    }
    if (previous) previous->Stop();
}

void SyncClientService::SendJson(nlohmann::json message) {
    if (stopped_.load()) return;
    asio::post(io_, [this, generation = EventGeneration(), message = std::move(message)]() mutable {
        if (stopped_.load() || generation != deviceGeneration_) return;
        std::shared_ptr<WebSocketSession> activeSession;
        {
            std::lock_guard lock(sessionMutex_);
            activeSession = session_;
        }
        if (activeSession) activeSession->Send(std::move(message));
    });
}

void SyncClientService::SendLocalText(std::string text, std::string sha256) {
    asio::post(io_, [this, generation = EventGeneration(), text = std::move(text), sha256 = std::move(sha256)]() mutable {
        if (generation != deviceGeneration_) return;
        auto credentials = Credentials();
        if (!credentials || clipboardPaused_) return;
        auto message = ClipboardSync::Text(CredentialStore::NewUuid(), std::move(sha256),
                                           std::move(text), Now(), credentials->client_id);
        const auto size = message.payload_utf8->size();
        SendJson(ToJson(message));
        Emit("clipboard", {{"direction", "sent"}, {"mime", "text/plain"},
                           {"size_bytes", size}, {"timestamp", Now()}});
    });
}

void SyncClientService::SendLocalImage(std::vector<std::byte> png, std::string sha256) {
    asio::post(io_, [this, generation = EventGeneration(), png = std::move(png), sha256 = std::move(sha256)]() mutable {
        if (generation != deviceGeneration_) return;
        auto credentials = Credentials();
        if (!credentials || clipboardPaused_) return;
        if (!CurrentEntitlements().clipboard_image) {
            EmitError("LICENSE_PRO_REQUIRED",
                      "Mac 端试用已到期，剪贴板图片同步需要激活 SunDeck 永久授权。");
            return;
        }
        EnqueueJob([this, credentials = *credentials, png = std::move(png),
                    sha256 = std::move(sha256)]() mutable {
            try {
                SyncHttpClient client;
                const auto blob = client.UploadBlob(credentials, png, "image/png", sha256);
                auto message = ClipboardSync::Image(CredentialStore::NewUuid(), blob.mime, blob.sha256,
                                                    blob.file_url, blob.size_bytes, Now(), credentials.client_id);
                SendJson(ToJson(message));
                Emit("clipboard", {{"direction", "sent"}, {"mime", blob.mime},
                                   {"size_bytes", blob.size_bytes}, {"timestamp", Now()}});
            } catch (const std::exception& error) {
                ReportException(error);
            } catch (...) {
                EmitError("PROTO_INTERNAL_ERROR", "上传剪贴板图片时发生未知异常。");
            }
        });
    });
}

void SyncClientService::SendAck(const std::string& id, const std::string& status,
                                std::optional<ErrorDetail> error) {
    SendJson(ToJson(ClipboardAck{id, status, std::move(error)}));
}

void SyncClientService::SendFileTransferAck(const std::string& transferId,
                                            const std::string& status,
                                            std::optional<std::uint64_t> transferredBytes,
                                            std::optional<std::uint64_t> totalBytes,
                                            std::optional<std::string> savedName,
                                            std::optional<ErrorDetail> error) {
    FileTransferAck ack;
    ack.transfer_id = transferId;
    ack.status = status;
    ack.transferred_bytes = transferredBytes;
    ack.total_bytes = totalBytes;
    ack.saved_name = std::move(savedName);
    ack.timestamp = Now();
    ack.error = std::move(error);
    SendJson(ToJson(ack));
}

void SyncClientService::RequestRemoteState() {
    if (!Credentials()) return;
    RemoteControlRequest req;
    req.request_id = CredentialStore::NewUuid();
    req.action = "get_state";
    req.timestamp = Now();
    SendJson(ToJson(req));
}

void SyncClientService::SendRemoteControlUpdate(RemoteControlChanges changes) {
    if (!Credentials()) {
        EmitError("AUTH_TOKEN_MISSING", "请先配对 Mac 后再调整远程控制设置。");
        return;
    }
    if (changes.Empty()) return;
    RemoteControlRequest req;
    req.request_id = CredentialStore::NewUuid();
    req.action = "update";
    req.changes = std::move(changes);
    req.timestamp = Now();
    SendJson(ToJson(req));
}

void SyncClientService::CancelFileDownload(const std::string& transferId) {
    {
        std::lock_guard lock(activeDownloadsMutex_);
        if (const auto it = activeDownloads_.find(transferId); it != activeDownloads_.end() && it->second) {
            it->second->store(true);
        }
    }
    SendFileTransferAck(transferId, "cancelled");
    Emit("download_cancelled", {{"id", transferId}});
}

void SyncClientService::HandleWsMessage(const nlohmann::json& message) {
    const auto type = message.at("type").get<std::string>();
    if (type == "ping") {
        const auto ping = PingPongFromJson(message);
        SendJson(ToJson(PingPong{"pong", ping.timestamp}));
        return;
    }
    if (type == "pong" || type == "clipboard_ack") return;
    if (type == "error") {
        const auto error = ErrorDetailFromJson(message.at("error"));
        EmitError(error.code, error.message);
        return;
    }
    if (type == "remote_state_sync") {
        const auto sync = RemoteStateSyncFromJson(message);
        const bool expiredOnHost = !sync.state.capabilities.file_upload &&
                                   sync.state.strict_gate_enforced &&
                                   sync.state.license_tier != "pro";
        if (hostTrialExpired_.exchange(expiredOnHost) != expiredOnHost) {
            EmitLicenseState();
        }
        nlohmann::json payload = {
            {"status", sync.status},
            {"reason", sync.reason},
            {"request_id", sync.request_id ? nlohmann::json(*sync.request_id) : nlohmann::json(nullptr)},
            {"state", message.at("state")},
            {"rejected_fields", sync.rejected_fields},
            {"error", sync.error ? ToJson(*sync.error) : nlohmann::json(nullptr)}
        };
        Emit("remote_state_sync", std::move(payload));
        return;
    }
    if (type == "file_offer") {
        const auto offer = FileOfferFromJson(message);
        HandleFileOffer(offer);
        return;
    }
    if (type == "file_transfer_ack") {
        const auto ack = FileTransferAckFromJson(message);
        if (ack.status == "cancelled") {
            std::lock_guard lock(activeDownloadsMutex_);
            if (const auto it = activeDownloads_.find(ack.transfer_id);
                it != activeDownloads_.end() && it->second) {
                it->second->store(true);
            }
            Emit("download_cancelled", {{"id", ack.transfer_id}});
        }
        return;
    }
    if (type != "clipboard_sync") throw std::invalid_argument("unsupported WebSocket message type");
    const auto sync = ClipboardSyncFromJson(message);
    if (clipboardPaused_) {
        SendAck(sync.id, "ignored_duplicate");
        return;
    }
    if (sync.isText()) {
        try {
            if (callbacks_.onRemoteText) callbacks_.onRemoteText(*sync.payload_utf8, sync.sha256, EventGeneration());
            SendAck(sync.id, "applied");
            Emit("clipboard", {{"direction", "received"}, {"mime", sync.mime},
                               {"size_bytes", sync.payload_utf8->size()}, {"timestamp", Now()}});
        } catch (const std::exception&) {
            SendAck(sync.id, "rejected", ErrorDetail{"CLIPBOARD_WRITE_FAILED",
                    "Unable to write Windows clipboard.", true, std::nullopt});
        }
        return;
    }
    auto credentials = Credentials();
    if (!credentials) return;
    EnqueueJob([this, credentials = *credentials, sync]() mutable {
        try {
            SyncHttpClient client;
            auto bytes = client.DownloadBlob(credentials, *sync.file_url, sync.sha256, sync.mime);
            if (bytes.size() != *sync.size_bytes) {
                throw SyncError("CLIPBOARD_HASH_MISMATCH", "Blob size does not match its reference.");
            }
            if (callbacks_.onRemoteImage) callbacks_.onRemoteImage(bytes, sync.mime, sync.sha256, EventGeneration());
            SendAck(sync.id, "applied");
            Emit("clipboard", {{"direction", "received"}, {"mime", sync.mime},
                               {"size_bytes", bytes.size()}, {"timestamp", Now()}});
        } catch (const std::exception& error) {
            ReportException(error);
            SendAck(sync.id, "rejected", ErrorDetail{"CLIPBOARD_WRITE_FAILED",
                    "Unable to download or write clipboard image.", true, std::nullopt});
        } catch (...) {
            EmitError("CLIPBOARD_WRITE_FAILED", "下载剪贴板图片时发生未知异常。");
            SendAck(sync.id, "rejected", ErrorDetail{"CLIPBOARD_WRITE_FAILED",
                    "Unable to download or write clipboard image.", true, std::nullopt});
        }
    });
}

void SyncClientService::HandleFileOffer(const FileOffer& offer) {
    auto credentials = Credentials();
    if (!credentials) {
        SendFileTransferAck(offer.transfer_id, "rejected", std::nullopt, std::nullopt, std::nullopt,
                            ErrorDetail{"AUTH_TOKEN_MISSING", "Windows client is not paired.", false, std::nullopt});
        return;
    }
    if (!CurrentEntitlements().file_download) {
        const ErrorDetail err{"LICENSE_PRO_REQUIRED",
                              "Mac 端试用已到期，接收来自 Mac 的文件需要激活 SunDeck 永久授权。", false, std::nullopt};
        SendFileTransferAck(offer.transfer_id, "rejected", std::nullopt, std::nullopt, std::nullopt, err);
        Emit("download_error", {{"id", offer.transfer_id}, {"name", offer.file_name},
                                {"code", err.code}, {"message", err.message}});
        return;
    }

    const auto inboxDir = DefaultInboxDirectory();
    try {
        (void)SanitizeWindowsFilename(offer.file_name);
        if (offer.size_bytes > kMaxFileTransferBytes) {
            throw SyncError("FILE_TOO_LARGE", "Offered file exceeds 4 GiB limit.", 413, false);
        }
        EnsureSufficientDiskSpace(inboxDir, offer.size_bytes);
    } catch (const SyncError& err) {
        SendFileTransferAck(offer.transfer_id, "rejected", std::nullopt, std::nullopt, std::nullopt,
                            ErrorDetail{err.code, err.what(), err.retryable, std::nullopt});
        Emit("download_error", {{"id", offer.transfer_id}, {"name", offer.file_name},
                                {"code", err.code}, {"message", err.what()}});
        return;
    }

    auto cancelFlag = std::make_shared<std::atomic<bool>>(false);
    {
        std::lock_guard lock(activeDownloadsMutex_);
        activeDownloads_[offer.transfer_id] = cancelFlag;
    }

    SendFileTransferAck(offer.transfer_id, "accepted");
    Emit("download_started", {
        {"id", offer.transfer_id},
        {"name", offer.file_name},
        {"total_bytes", offer.size_bytes},
        {"sha256", offer.sha256},
        {"timestamp", Now()}
    });

    EnqueueDownloadJob([this, credentials = *credentials, offer, inboxDir, cancelFlag] {
        struct CleanupGuard {
            std::mutex& mtx;
            std::map<std::string, std::shared_ptr<std::atomic<bool>>>& map;
            std::string id;
            ~CleanupGuard() {
                std::lock_guard lock(mtx);
                map.erase(id);
            }
        } guard{activeDownloadsMutex_, activeDownloads_, offer.transfer_id};

        constexpr int kMaxAttempts = 3;
        for (int attempt = 1; attempt <= kMaxAttempts; ++attempt) {
            if (cancelFlag->load()) {
                Emit("download_cancelled", {{"id", offer.transfer_id}});
                return;
            }
            try {
                SyncHttpClient client;
                auto lastAckAt = steadyClock::now();
                std::uint64_t lastAckBytes = 0;

                const auto committed = client.DownloadFile(
                    credentials, offer, inboxDir,
                    [this, &offer, &lastAckAt, &lastAckBytes](std::uint64_t received, std::uint64_t total) {
                        const auto now = steadyClock::now();
                        const bool fivePercent = (total > 0 && received > lastAckBytes &&
                                                  (received - lastAckBytes) * 20 >= total);
                        const bool halfSecond = (now - lastAckAt >= std::chrono::milliseconds(500));
                        if (received == total || fivePercent || halfSecond) {
                            lastAckAt = now;
                            lastAckBytes = received;
                            SendFileTransferAck(offer.transfer_id, "downloading", received, total);
                            Emit("download_progress", {
                                {"id", offer.transfer_id},
                                {"received_bytes", received},
                                {"total_bytes", total}
                            });
                        }
                    },
                    cancelFlag.get());

                // Only report saved_name over WebSocket (never leak Windows local directory path).
                SendFileTransferAck(offer.transfer_id, "completed",
                                    committed.size_bytes, committed.size_bytes,
                                    committed.saved_name);
                Emit("download_complete", {
                    {"id", offer.transfer_id},
                    {"name", offer.file_name},
                    {"saved_name", committed.saved_name},
                    {"saved_path", Utf8FromPath(committed.saved_path)},
                    {"size_bytes", committed.size_bytes},
                    {"sha256", committed.sha256},
                    {"timestamp", Now()}
                });
                return;
            } catch (const SyncError& err) {
                if (err.code == "FILE_OFFER_CANCELLED" || cancelFlag->load()) {
                    Emit("download_cancelled", {{"id", offer.transfer_id}});
                    return;
                }
                const bool canRetry = err.retryable && attempt < kMaxAttempts && Now() < offer.expires_at;
                if (canRetry) {
                    sundeck::log::Log()->warn("download retry attempt={} code={}", attempt, err.code);
                    continue;
                }
                SendFileTransferAck(offer.transfer_id, "failed", std::nullopt, std::nullopt, std::nullopt,
                                    ErrorDetail{err.code, err.what(), false, std::nullopt});
                Emit("download_error", {
                    {"id", offer.transfer_id},
                    {"name", offer.file_name},
                    {"code", err.code},
                    {"message", err.what()}
                });
                return;
            } catch (const std::exception& err) {
                SendFileTransferAck(offer.transfer_id, "failed", std::nullopt, std::nullopt, std::nullopt,
                                    ErrorDetail{"FILE_IO_ERROR", err.what(), false, std::nullopt});
                Emit("download_error", {
                    {"id", offer.transfer_id},
                    {"name", offer.file_name},
                    {"code", "FILE_IO_ERROR"},
                    {"message", err.what()}
                });
                return;
            } catch (...) {
                SendFileTransferAck(offer.transfer_id, "failed", std::nullopt, std::nullopt, std::nullopt,
                                    ErrorDetail{"FILE_IO_ERROR", "下载文件时发生未知异常。", false, std::nullopt});
                Emit("download_error", {
                    {"id", offer.transfer_id},
                    {"name", offer.file_name},
                    {"code", "FILE_IO_ERROR"},
                    {"message", "下载文件时发生未知异常。"}
                });
                return;
            }
        }
    });
}

bool SyncClientService::CanUploadFiles() {
    return CurrentEntitlements().file_upload;
}

void SyncClientService::EnqueueFiles(std::vector<std::filesystem::path> files) {
    asio::post(io_, [this, generation = EventGeneration(), files = std::move(files)]() mutable {
        if (generation != deviceGeneration_) return;
        auto credentials = Credentials();
        if (!credentials) {
            EmitError("AUTH_TOKEN_MISSING", "Pair with a Mac before sending files.");
            return;
        }
        const bool uploadAllowed = CurrentEntitlements().file_upload;
        if (!uploadAllowed) {
            EmitError("LICENSE_PRO_REQUIRED",
                      "Mac 端试用已到期，发送文件到 Mac 需要激活 SunDeck 永久授权。");
        }
        for (const auto& file : files) {
            const auto id = CredentialStore::NewUuid();
            const auto name = FilenameUtf8(file);
            if (!uploadAllowed) {
                Emit("upload_error", {{"id", id}, {"name", name},
                                      {"code", "LICENSE_PRO_REQUIRED"},
                                      {"message", "Mac 端试用已到期，发送文件到 Mac 需要激活 SunDeck 永久授权。"}});
                continue;
            }
            std::error_code ec;
            if (std::filesystem::is_directory(file, ec)) {
                Emit("upload_error", {{"id", id}, {"name", name},
                                      {"code", "FILE_INVALID_FILENAME"},
                                      {"message", "暂不支持直接发送文件夹，请先压缩为 ZIP 后发送。"}});
                continue;
            }
            const auto size = std::filesystem::file_size(file, ec);
            if (ec) {
                Emit("upload_error", {{"id", id}, {"name", name}, {"message", "File is unavailable."}});
                continue;
            }
            Emit("upload_queued", {{"id", id}, {"name", name}, {"size_bytes", size}});
            EnqueueJob([this, credentials = *credentials, file, id, name, size] {
                try {
                    SyncHttpClient client;
                    std::uint64_t lastReported = 0;
                    auto response = client.UploadFile(credentials, file,
                        [this, &id, &lastReported](std::uint64_t sent, std::uint64_t total) {
                            if (sent == total || sent == 0 || sent - lastReported >= 1048576) {
                                lastReported = sent;
                                Emit("upload_progress", {{"id", id}, {"sent_bytes", sent}, {"total_bytes", total}});
                            }
                        });
                    Emit("upload_complete", {{"id", id}, {"name", name}, {"saved_name", response.saved_name},
                                             {"size_bytes", response.size_bytes}, {"sha256", response.sha256}});
                } catch (const SyncError& error) {
                    Emit("upload_error", {{"id", id}, {"name", name}, {"code", error.code}, {"message", error.what()}});
                } catch (const std::exception& error) {
                    Emit("upload_error", {{"id", id}, {"name", name}, {"message", error.what()}});
                } catch (...) {
                    Emit("upload_error", {{"id", id}, {"name", name}, {"message", "上传文件时发生未知异常。"}});
                }
            });
        }
    });
}

void SyncClientService::EnqueueJob(std::function<void()> job, bool countsAsActiveWork, bool enforceGeneration) {
    {
        std::lock_guard lock(jobsMutex_);
        if (jobsStopped_) return;
        const auto generation = deviceGeneration_.load();
        jobs_.push_back(QueuedJob{
            [this, generation, enforceGeneration, job = std::move(job)] {
                if (enforceGeneration) {
                    workerDeviceGeneration = generation;
                    if (generation == deviceGeneration_ && job) job();
                } else if (job) {
                    job();
                }
            },
            countsAsActiveWork
        });
        if (countsAsActiveWork) ++activeWork_;
    }
    jobsReady_.notify_one();
}

void SyncClientService::EnqueueDownloadJob(std::function<void()> job) {
    {
        std::lock_guard lock(downloadJobsMutex_);
        if (downloadJobsStopped_) return;
        downloadJobs_.push_back([this, generation = deviceGeneration_.load(), job = std::move(job)] {
            workerDeviceGeneration = generation;
            if (generation == deviceGeneration_ && job) job();
        });
        ++activeWork_;
    }
    downloadJobsReady_.notify_one();
}

void SyncClientService::DownloadLoop() {
    try {
        while (true) {
            std::function<void()> job;
            {
                std::unique_lock lock(downloadJobsMutex_);
                downloadJobsReady_.wait(lock, [this] { return downloadJobsStopped_ || !downloadJobs_.empty(); });
                if (downloadJobsStopped_) return;
                job = std::move(downloadJobs_.front());
                downloadJobs_.pop_front();
            }
            struct LoopGuard {
                std::atomic<unsigned>& work;
                ~LoopGuard() {
                    workerDeviceGeneration.reset();
                    --work;
                }
            } guard{activeWork_};

            try {
                if (job) job();
            } catch (const std::exception& error) {
                sundeck::log::Log()->error("DownloadLoop job exception: {}", error.what());
                try { ReportException(error); } catch (...) {}
            } catch (...) {
                sundeck::log::Log()->error("DownloadLoop job unknown exception");
                try { EmitError("PROTO_INTERNAL_ERROR", "后台下载任务发生未知异常。"); } catch (...) {}
            }
        }
    } catch (const std::exception& fatal) {
        sundeck::log::Log()->error("DownloadLoop top-level exception: {}", fatal.what());
    } catch (...) {
        sundeck::log::Log()->error("DownloadLoop top-level unknown exception");
    }
}

license::LicenseEntitlements SyncClientService::CurrentEntitlements() {
    license::LicenseVerificationResult current;
    {
        std::lock_guard lock(licenseMutex_);
        current = licenseResult_;
    }
    const bool gateEnforced = strictLicenseEnforced_.load() || hostTrialExpired_.load();
    return license::LicenseEntitlements::Compute(current, gateEnforced);
}

void SyncClientService::UploadLoop() {
    try {
        while (true) {
            QueuedJob job;
            {
                std::unique_lock lock(jobsMutex_);
                jobsReady_.wait(lock, [this] { return jobsStopped_ || !jobs_.empty(); });
                if (jobsStopped_) return;
                job = std::move(jobs_.front());
                jobs_.pop_front();
            }
            struct LoopGuard {
                std::atomic<unsigned>& work;
                bool counted;
                ~LoopGuard() {
                    workerDeviceGeneration.reset();
                    if (counted) --work;
                }
            } guard{activeWork_, job.counted};

            try {
                if (job.fn) job.fn();
            } catch (const std::exception& error) {
                sundeck::log::Log()->error("UploadLoop job exception: {}", error.what());
                try { ReportException(error); } catch (...) {}
            } catch (...) {
                sundeck::log::Log()->error("UploadLoop job unknown exception");
                try { EmitError("PROTO_INTERNAL_ERROR", "后台任务发生未知异常。"); } catch (...) {}
            }
        }
    } catch (const std::exception& fatal) {
        sundeck::log::Log()->error("UploadLoop top-level exception: {}", fatal.what());
    } catch (...) {
        sundeck::log::Log()->error("UploadLoop top-level unknown exception");
    }
}

void SyncClientService::ImportManualLicense(std::string rawKey) {
    asio::post(io_, [this, rawKey = std::move(rawKey)] {
        if (savedDevices_.activeId.empty()) {
            Emit("license_feedback", {{"ok", false}, {"message", "请先选择一台已配对的 Mac，再导入授权。"}});
            return;
        }
        const auto trimmed = license::LicenseVerifier::TrimWhitespace(rawKey);
        ApplyLicenseKey(trimmed, "manual", true, true);
    });
}

void SyncClientService::ClearLocalLicense() {
    if (stopped_.load()) return;
    asio::post(io_, [this] {
        if (stopped_.load()) return;
        try {
            ActiveLicenseStore().Clear();
            if (savedDevices_.activeId.empty()) {
                legacyLicenseAvailable_ = false;
                EmitDeviceList();
            }
        } catch (const std::exception&) {
            Emit("license_feedback", {{"ok", false}, {"message", "无法清除本地离线授权。"}});
            return;
        } catch (...) {
            Emit("license_feedback", {{"ok", false}, {"message", "无法清除本地离线授权。"}});
            return;
        }
        {
            std::lock_guard lock(licenseMutex_);
            licenseResult_ = {};
            licenseSource_ = "none";
        }
        EmitLicenseState();
        Emit("license_feedback", {{"ok", true}, {"message", "已清除本地离线授权缓存，恢复未激活状态。"}});
    });
}

void SyncClientService::RefreshServerStatus() {
    if (stopped_.load()) return;
    asio::post(io_, [this, generation = EventGeneration()]() mutable {
        if (stopped_.load() || generation != deviceGeneration_) return;
        auto credentials = Credentials();
        if (!credentials) return;
        EnqueueJob([this, credentials = *credentials, generation] {
            if (stopped_.load() || generation != deviceGeneration_) return;
            try {
                SyncHttpClient client;
                const auto status = client.Status(credentials);
                if (stopped_.load()) return;
                asio::post(io_, [this, generation, status] {
                    if (stopped_.load() || generation != deviceGeneration_) return;
                    if (status.license_key && !status.license_key->empty()) {
                        ApplyLicenseKey(*status.license_key, "mac_sync", true, false);
                    } else {
                        const bool expiredOnHost = !status.capabilities.file_upload &&
                                                   status.license_tier != "pro";
                        if (hostTrialExpired_.exchange(expiredOnHost) != expiredOnHost) {
                            EmitLicenseState();
                        }
                    }
                    if (status.network_profile) UpdateNetworkProfile(*status.network_profile);
                });
            } catch (const std::exception& error) {
                sundeck::log::Log()->warn("status license sync failed: {}", error.what());
            } catch (...) {
                sundeck::log::Log()->warn("status license sync failed with unknown exception");
            }
        });
    });
}

void SyncClientService::ApplyLicenseKey(
    const std::string& rawKey,
    const std::string& source,
    bool persist,
    bool emitFeedback) {
    const auto result = licenseVerifier_.Verify(rawKey);
    if (result.status == license::LicenseValidationStatus::Valid) {
        if (persist) {
            try {
                ActiveLicenseStore().Save({rawKey, source});
            } catch (const std::exception& error) {
                sundeck::log::Log()->error("license DPAPI save failed: {}", error.what());
                if (emitFeedback) {
                    Emit("license_feedback", {{"ok", false}, {"message", std::string("DPAPI 保存授权失败：") + error.what()}});
                }
                return;
            }
        }
        {
            std::lock_guard lock(licenseMutex_);
            licenseResult_ = result;
            licenseSource_ = source;
        }
        if (result.IsValidPro()) {
            hostTrialExpired_.store(false);
        }
        sundeck::log::Log()->info("offline license verified tier={} source={}",
                                  result.EffectiveTier(), source);
        EmitLicenseState();
        if (emitFeedback) {
            Emit("license_feedback", {
                {"ok", true},
                {"message", result.IsValidPro()
                    ? "Ed25519 验签通过，永久离线授权已 DPAPI 加密保存（无网重启仍生效）。"
                    : "Ed25519 验签通过。"}
            });
        }
        return;
    }

    sundeck::log::Log()->warn("offline license rejected status={} reason={}",
                              LicenseStatusString(result.status), result.message);

    // If loading from disk on startup (persist == false), reflect the downgraded state in UI.
    // If importing a new bad key over an existing valid key (persist == true), preserve the valid one.
    if (!persist) {
        {
            std::lock_guard lock(licenseMutex_);
            licenseResult_ = result;
            licenseSource_ = source;
        }
        EmitLicenseState();
    } else if (emitFeedback) {
        Emit("license_feedback", {{"ok", false}, {"message", result.message}});
    }
}

void SyncClientService::EmitLicenseState() {
    license::LicenseVerificationResult current;
    std::string source;
    {
        std::lock_guard lock(licenseMutex_);
        current = licenseResult_;
        source = licenseSource_;
    }

    const bool gateEnforced = strictLicenseEnforced_.load() || hostTrialExpired_.load();
    const auto entitlements = license::LicenseEntitlements::Compute(current, gateEnforced);

    nlohmann::json payload = {
        {"status", LicenseStatusString(current.status)},
        {"tier", entitlements.effective_tier},
        {"perpetual", current.payload.has_value() ? current.payload->IsPerpetual() : false},
        {"expires_at", (current.payload.has_value() && current.payload->expires_at.has_value())
                           ? nlohmann::json(*current.payload->expires_at)
                           : nlohmann::json(nullptr)},
        {"license_id", current.payload.has_value()
                           ? nlohmann::json(current.payload->license_id)
                           : nlohmann::json(nullptr)},
        {"source", source},
        {"strict_gate_enforced", entitlements.strict_gate_enforced},
        {"message", current.message},
        {"capabilities", {
            {"dynamic_hidpi", entitlements.dynamic_hidpi},
            {"uu_office_keymap", entitlements.uu_office_keymap},
            {"clipboard_image", entitlements.clipboard_image},
            {"file_upload", entitlements.file_upload},
            {"file_download", entitlements.file_download}
        }}
    };
    Emit("license", std::move(payload));
}

}  // namespace sundeck::sync
