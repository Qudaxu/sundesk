#include "sync/SyncClientService.hpp"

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
#include "sync/ReconnectBackoff.hpp"
#include "sync/Sha256.hpp"
#include "sync/SyncHttpClient.hpp"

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

}  // namespace

class SyncClientService::WebSocketSession : public std::enable_shared_from_this<WebSocketSession> {
public:
    struct Callbacks {
        std::function<void(const std::string& state, const std::string& code)> state;
        std::function<void(const nlohmann::json& message)> message;
        std::function<void()> revoked;
    };

    WebSocketSession(asio::io_context& io, SyncCredentials credentials, Callbacks callbacks)
        : io_(io), resolver_(io), retryTimer_(io), heartbeatTimer_(io),
          credentials_(std::move(credentials)), callbacks_(std::move(callbacks)) {}

    void Start() {
        auto self = shared_from_this();
        asio::post(io_, [self] { self->Connect(); });
    }

    void Stop() {
        auto self = shared_from_this();
        asio::post(io_, [self] {
            self->stopped_ = true;
            self->retryTimer_.cancel();
            self->heartbeatTimer_.cancel();
            self->resolver_.cancel();
            self->CloseTransport();
        });
    }

    void Send(nlohmann::json message) {
        auto self = shared_from_this();
        asio::post(io_, [self, text = message.dump()]() mutable {
            if (self->stopped_ || self->writes_.size() >= 128) return;
            self->writes_.push_back(std::move(text));
            self->WriteNext();
        });
    }

private:
    void State(const std::string& state, const std::string& code = "") {
        if (callbacks_.state) callbacks_.state(state, code);
    }

    void Connect() {
        if (stopped_ || authFailed_) return;
        State("connecting");
        CloseTransport();
        ws_.reset();
        tls_ = std::make_unique<TlsContext>(CertPinning::Pinned(credentials_.cert_sha256));
        resolver_.async_resolve(
            credentials_.host, credentials_.Target().PortString(),
            [self = shared_from_this()](const boost::system::error_code& error,
                                        const tcp::resolver::results_type& endpoints) {
                self->OnResolved(error, endpoints);
            });
    }

    void OnResolved(const boost::system::error_code& error,
                    const tcp::resolver::results_type& endpoints) {
        if (stopped_) return;
        if (error) {
            Retry();
            return;
        }
        try {
            ws_ = std::make_unique<websocket::stream<sslStream>>(io_, tls_->nativeContext());
            tls_->Configure(ws_->next_layer(), credentials_.host);
            asio::async_connect(ws_->next_layer().next_layer(), endpoints,
                [self = shared_from_this()](const boost::system::error_code& connectError,
                                            const tcp::endpoint&) {
                    self->OnConnected(connectError);
                });
        } catch (const std::exception&) {
            Retry();
        }
    }

    void OnConnected(const boost::system::error_code& error) {
        if (stopped_) return;
        if (error) {
            Retry();
            return;
        }
        ws_->next_layer().async_handshake(asio::ssl::stream_base::client,
            [self = shared_from_this()](const boost::system::error_code& tlsError) {
                self->OnTlsHandshake(tlsError);
            });
    }

    void OnTlsHandshake(const boost::system::error_code& error) {
        if (stopped_) return;
        if (error) {
            if (tls_->fingerprintMismatch()) State("error", std::string(kFingerprintMismatchError));
            Retry();
            return;
        }
        ws_->read_message_max(2 * 1024 * 1024);
        ws_->auto_fragment(true);
        ws_->control_callback([self = shared_from_this()](websocket::frame_type, beast::string_view) {
            self->lastActivity_ = steadyClock::now();
        });
        handshakeResponse_ = {};
        ws_->set_option(websocket::stream_base::decorator(
            [credentials = credentials_](websocket::request_type& request) {
                request.set(http::field::authorization, "Bearer " + credentials.token);
                request.set("X-Client-Id", credentials.client_id);
                request.set(http::field::user_agent, "SunDeck-Windows/0.1.0");
            }));
        ws_->async_handshake(handshakeResponse_, credentials_.Target().HostHeader(), "/api/v1/ws",
            [self = shared_from_this()](const boost::system::error_code& wsError) {
                self->OnWsHandshake(wsError);
            });
    }

    void OnWsHandshake(const boost::system::error_code& error) {
        if (stopped_) return;
        if (error) {
            if (handshakeResponse_.result_int() == 401) {
                authFailed_ = true;
                if (callbacks_.revoked) callbacks_.revoked();
                return;
            }
            Retry();
            return;
        }
        connected_ = true;
        backoff_.Reset();
        lastActivity_ = steadyClock::now();
        State("connected");
        Read();
        Heartbeat();
        WriteNext();
    }

    void Read() {
        if (!connected_ || stopped_) return;
        ws_->async_read(buffer_, [self = shared_from_this()](const boost::system::error_code& error,
                                                            std::size_t bytes) {
            self->OnRead(error, bytes);
        });
    }

    void OnRead(const boost::system::error_code& error, std::size_t /*bytes*/) {
        if (stopped_) return;
        if (error) {
            if (error == websocket::error::closed &&
                ws_->reason().code == websocket::close_code::policy_error) {
                authFailed_ = true;
                if (callbacks_.revoked) callbacks_.revoked();
                return;
            }
            Retry();
            return;
        }
        lastActivity_ = steadyClock::now();
        const auto text = beast::buffers_to_string(buffer_.data());
        buffer_.consume(buffer_.size());
        try {
            if (callbacks_.message) callbacks_.message(nlohmann::json::parse(text));
        } catch (const std::exception& parseError) {
            sundeck::log::Log()->warn("WebSocket frame rejected: {}", parseError.what());
        }
        Read();
    }

    void WriteNext() {
        if (!connected_ || writing_ || writes_.empty() || stopped_) return;
        writing_ = true;
        ws_->text(true);
        ws_->async_write(asio::buffer(writes_.front()),
            [self = shared_from_this()](const boost::system::error_code& error, std::size_t) {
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
        heartbeatTimer_.async_wait([self = shared_from_this()](const boost::system::error_code& error) {
            if (error || !self->connected_ || self->stopped_) return;
            const auto idle = steadyClock::now() - self->lastActivity_;
            if (idle > std::chrono::seconds(60)) {
                self->Retry();
                return;
            }
            self->ws_->async_ping(websocket::ping_data{},
                [self](const boost::system::error_code& pingError) {
                    if (pingError && !self->stopped_) self->Retry();
                });
            self->Heartbeat();
        });
    }

    void Retry() {
        if (stopped_ || authFailed_) return;
        connected_ = false;
        writing_ = false;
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
        if (ws_) {
            boost::system::error_code ignored;
            ws_->next_layer().next_layer().cancel(ignored);
            ws_->next_layer().next_layer().close(ignored);
        }
    }

    asio::io_context& io_;
    tcp::resolver resolver_;
    asio::steady_timer retryTimer_;
    asio::steady_timer heartbeatTimer_;
    SyncCredentials credentials_;
    Callbacks callbacks_;
    std::unique_ptr<TlsContext> tls_;
    std::unique_ptr<websocket::stream<sslStream>> ws_;
    http::response<http::string_body> handshakeResponse_;
    beast::flat_buffer buffer_;
    std::deque<std::string> writes_;
    ReconnectBackoff backoff_;
    steadyClock::time_point lastActivity_ = steadyClock::now();
    bool connected_ = false;
    bool writing_ = false;
    bool stopped_ = false;
    bool authFailed_ = false;
};

SyncClientService::SyncClientService(CredentialStore store, Callbacks callbacks)
    : store_(std::move(store)), callbacks_(std::move(callbacks)),
      workGuard_(boost::asio::make_work_guard(io_)) {}

SyncClientService::~SyncClientService() {
    stopped_ = true;
    if (session_) {
        auto session = session_;
        session_->Stop();
        session_.reset();
    }
    workGuard_.reset();
    io_.stop();
    {
        std::lock_guard lock(jobsMutex_);
        jobsStopped_ = true;
    }
    jobsReady_.notify_all();
    if (ioThread_.joinable()) ioThread_.join();
    if (uploadThread_.joinable()) uploadThread_.join();
}

void SyncClientService::Start() {
    try {
        credentials_ = store_.Load();
        if (credentials_) {
            Emit("credentials", {{"paired", true}, {"server_name", credentials_->server_name},
                                 {"host", credentials_->host}, {"port", credentials_->port},
                                 {"cert_sha256", credentials_->cert_sha256},
                                 {"client_id", credentials_->client_id}});
        }
    } catch (const std::exception& error) {
        ReportException(error);
        credentials_.reset();
    }
    uploadThread_ = std::thread([this] { UploadLoop(); });
    ioThread_ = std::thread([this] {
        if (credentials_) CreateSession();
        io_.run();
    });
}

void SyncClientService::Emit(std::string type, nlohmann::json payload) {
    if (!callbacks_.onEvent) return;
    nlohmann::json event = std::move(payload);
    event["type"] = std::move(type);
    callbacks_.onEvent(event);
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
    asio::post(io_, [this, uri = std::move(uri)] {
        try {
            const auto pairing = ParsePairingUri(uri);
            DoPair(pairing, pairing.pin, pairing.cert_sha256);
        } catch (const std::exception& error) {
            ReportException(error);
        }
    });
}

void SyncClientService::PairManual(std::string host, std::uint16_t port, std::string pin) {
    asio::post(io_, [this, host = std::move(host), port, pin = std::move(pin)] {
        try {
            auto target = ParsePairingTarget(host);
            if (port != 0) target.port = port;
            DoPair(target, pin, std::nullopt);
        } catch (const std::exception& error) {
            ReportException(error);
        }
    });
}

void SyncClientService::DoPair(PairingTarget target, std::string pin,
                               std::optional<std::string> expectedFingerprint) {
    Emit("sync_state", {{"state", "pairing"}});
    ResetSession();
    try {
        auto existing = Credentials();
        PairRequest request{pin, existing ? existing->client_id : CredentialStore::NewUuid(),
                            MachineName(), "windows", "0.1.0"};
        (void)ToJson(request);
        TlsContext tls(expectedFingerprint ? CertPinning::Expected(*expectedFingerprint)
                                           : CertPinning::TrustOnFirstUse());
        SyncHttpClient client;
        const auto response = client.Pair(target, pin, request, tls);
        SyncCredentials credentials{response.token, response.server_id, response.server_name,
                                    target.host, target.port, response.cert_sha256, request.client_id};
        store_.Save(credentials);
        SetCredentials(std::move(credentials));
        Emit("sync_state", {{"state", "paired"}});
        CreateSession();
    } catch (const std::exception& error) {
        ReportException(error);
        Emit("sync_state", {{"state", "disconnected"}});
    }
}

void SyncClientService::Unpair() {
    asio::post(io_, [this] {
        ResetSession();
        auto credentials = Credentials();
        if (credentials) {
            try {
                SyncHttpClient client;
                client.Unpair(*credentials);
            } catch (const std::exception& error) {
                ReportException(error);
            }
        }
        RevokeLocally();
    });
}

void SyncClientService::SetClipboardPaused(bool paused) noexcept {
    clipboardPaused_ = paused;
}

std::optional<SyncCredentials> SyncClientService::Credentials() {
    std::lock_guard lock(credentialsMutex_);
    return credentials_;
}

void SyncClientService::SetCredentials(SyncCredentials credentials) {
    {
        std::lock_guard lock(credentialsMutex_);
        credentials_ = std::move(credentials);
    }
    const auto current = Credentials();
    Emit("credentials", {{"paired", true}, {"server_name", current->server_name},
                         {"host", current->host}, {"port", current->port},
                         {"cert_sha256", current->cert_sha256}, {"client_id", current->client_id}});
}

void SyncClientService::RevokeLocally() {
    try {
        store_.Clear();
    } catch (const std::exception& error) {
        ReportException(error);
    }
    {
        std::lock_guard lock(credentialsMutex_);
        credentials_.reset();
    }
    Emit("credentials", {{"paired", false}});
    Emit("sync_state", {{"state", "disconnected"}});
}

void SyncClientService::CreateSession() {
    auto credentials = Credentials();
    if (!credentials || stopped_ || session_) return;
    WebSocketSession::Callbacks callbacks;
    callbacks.state = [this](const std::string& state, const std::string& code) {
        Emit("sync_state", {{"state", state}, {"code", code}});
    };
    callbacks.message = [this](const nlohmann::json& message) { HandleWsMessage(message); };
    callbacks.revoked = [this] {
        ResetSession();
        RevokeLocally();
        EmitError("AUTH_TOKEN_REVOKED", "Mac revoked this device. Pair again to reconnect.");
    };
    session_ = std::make_shared<WebSocketSession>(io_, *credentials, std::move(callbacks));
    session_->Start();
}

void SyncClientService::ResetSession() {
    if (!session_) return;
    auto previous = session_;
    session_.reset();
    previous->Stop();
}

void SyncClientService::SendJson(nlohmann::json message) {
    asio::post(io_, [this, message = std::move(message)]() mutable {
        if (session_) session_->Send(std::move(message));
    });
}

void SyncClientService::SendLocalText(std::string text, std::string sha256) {
    auto credentials = Credentials();
    if (!credentials || clipboardPaused_) return;
    auto message = ClipboardSync::Text(CredentialStore::NewUuid(), std::move(sha256),
                                       std::move(text), Now(), credentials->client_id);
    const auto size = message.payload_utf8->size();
    SendJson(ToJson(message));
    Emit("clipboard", {{"direction", "sent"}, {"mime", "text/plain"},
                       {"size_bytes", size}, {"timestamp", Now()}});
}

void SyncClientService::SendLocalImage(std::vector<std::byte> png, std::string sha256) {
    auto credentials = Credentials();
    if (!credentials || clipboardPaused_) return;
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
        }
    });
}

void SyncClientService::SendAck(const std::string& id, const std::string& status,
                                std::optional<ErrorDetail> error) {
    SendJson(ToJson(ClipboardAck{id, status, std::move(error)}));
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
    if (type != "clipboard_sync") throw std::invalid_argument("unsupported WebSocket message type");
    const auto sync = ClipboardSyncFromJson(message);
    if (clipboardPaused_) {
        SendAck(sync.id, "ignored_duplicate");
        return;
    }
    if (sync.isText()) {
        try {
            if (callbacks_.onRemoteText) callbacks_.onRemoteText(*sync.payload_utf8, sync.sha256);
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
            if (callbacks_.onRemoteImage) callbacks_.onRemoteImage(bytes, sync.mime, sync.sha256);
            SendAck(sync.id, "applied");
            Emit("clipboard", {{"direction", "received"}, {"mime", sync.mime},
                               {"size_bytes", bytes.size()}, {"timestamp", Now()}});
        } catch (const std::exception& error) {
            ReportException(error);
            SendAck(sync.id, "rejected", ErrorDetail{"CLIPBOARD_WRITE_FAILED",
                    "Unable to download or write clipboard image.", true, std::nullopt});
        }
    });
}

void SyncClientService::EnqueueFiles(std::vector<std::filesystem::path> files) {
    auto credentials = Credentials();
    if (!credentials) {
        EmitError("AUTH_TOKEN_MISSING", "Pair with a Mac before sending files.");
        return;
    }
    for (const auto& file : files) {
        const auto id = CredentialStore::NewUuid();
        const auto name = FilenameUtf8(file);
        std::error_code ec;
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
            } catch (const std::exception& error) {
                Emit("upload_error", {{"id", id}, {"name", name}, {"message", error.what()}});
            }
        });
    }
}

void SyncClientService::EnqueueJob(std::function<void()> job) {
    {
        std::lock_guard lock(jobsMutex_);
        if (jobsStopped_) return;
        jobs_.push_back(std::move(job));
    }
    jobsReady_.notify_one();
}

void SyncClientService::UploadLoop() {
    while (true) {
        std::function<void()> job;
        {
            std::unique_lock lock(jobsMutex_);
            jobsReady_.wait(lock, [this] { return jobsStopped_ || !jobs_.empty(); });
            if (jobsStopped_ && jobs_.empty()) return;
            job = std::move(jobs_.front());
            jobs_.pop_front();
        }
        try {
            job();
        } catch (const std::exception& error) {
            ReportException(error);
        }
    }
}

}  // namespace sundeck::sync
