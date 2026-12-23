#include "cursor/LocalCursorClientController.hpp"

#include <windows.h>
#include <bcrypt.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <deque>
#include <filesystem>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include <boost/asio/executor_work_guard.hpp>
#include <boost/asio/io_context.hpp>
#include <boost/asio/ip/tcp.hpp>
#include <boost/asio/post.hpp>
#include <boost/asio/ssl/stream.hpp>
#include <boost/asio/steady_timer.hpp>
#include <boost/beast/core.hpp>
#include <boost/beast/http.hpp>
#include <boost/beast/ssl.hpp>
#include <boost/beast/websocket.hpp>
#include <boost/beast/websocket/ssl.hpp>
#include <nlohmann/json.hpp>

#include "cursor/CursorHelperProtocol.hpp"
#include "cursor/CursorIsolationPolicy.hpp"
#include "cursor/CursorProtocol.hpp"
#include "cursor/CursorWin32.hpp"
#include "logging/AsyncLogger.hpp"
#include "setup/EndpointSelector.hpp"
#include "sync/CertPinning.hpp"
#include "sync/ConnectionRoutes.hpp"
#include "sync/TlsContext.hpp"

namespace sundeck::cursor {
namespace {

namespace asio = boost::asio;
namespace beast = boost::beast;
namespace http = beast::http;
namespace websocket = beast::websocket;
using tcp = asio::ip::tcp;
using sslStream = asio::ssl::stream<tcp::socket>;
using SteadyClock = std::chrono::steady_clock;

std::string WideToUtf8(std::wstring_view s) {
    if (s.empty()) return {};
    const int len = ::WideCharToMultiByte(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0, nullptr, nullptr);
    std::string out(static_cast<std::size_t>(len > 0 ? len : 0), '\0');
    if (len > 0) ::WideCharToMultiByte(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), len, nullptr, nullptr);
    return out;
}

std::wstring Utf8ToWide(std::string_view s) {
    if (s.empty()) return {};
    const int len = ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
    std::wstring out(static_cast<std::size_t>(len > 0 ? len : 0), L'\0');
    if (len > 0) ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), len);
    return out;
}

std::string GenerateHelperPipeName() {
    std::array<std::uint8_t, 16> bytes{};
    const NTSTATUS status = ::BCryptGenRandom(
        nullptr, bytes.data(), static_cast<ULONG>(bytes.size()), BCRYPT_USE_SYSTEM_PREFERRED_RNG);
    if (status < 0) {
        return {};
    }
    static constexpr char kHex[] = "0123456789abcdef";
    std::string suffix;
    suffix.reserve(bytes.size() * 2);
    for (std::uint8_t b : bytes) {
        suffix.push_back(kHex[(b >> 4) & 0x0F]);
        suffix.push_back(kHex[b & 0x0F]);
    }
    return "\\\\.\\pipe\\SunDeckCursorHelper_" + suffix;
}

std::filesystem::path FindHelperExecutablePath() {
    std::wstring buf(MAX_PATH, L'\0');
    for (;;) {
        const DWORD len = ::GetModuleFileNameW(nullptr, buf.data(), static_cast<DWORD>(buf.size()));
        if (len == 0) return {};
        if (len < buf.size()) {
            buf.resize(len);
            break;
        }
        buf.resize(buf.size() * 2);
    }
    std::filesystem::path candidate = std::filesystem::path(buf).parent_path() / L"SunDeckCursorHelper.exe";
    std::error_code ec;
    if (std::filesystem::is_regular_file(candidate, ec) && !ec) {
        return candidate;
    }
    return {};
}

bool WriteAllPipe(HANDLE pipe, const void* data, DWORD size, DWORD timeoutMs) {
    DWORD written = 0;
    const auto* ptr = static_cast<const BYTE*>(data);
    while (written < size) {
        OVERLAPPED ov{};
        ov.hEvent = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
        if (!ov.hEvent) return false;
        DWORD chunk = 0;
        const BOOL ok = ::WriteFile(pipe, ptr + written, size - written, &chunk, &ov);
        if (!ok) {
            if (::GetLastError() != ERROR_IO_PENDING) {
                ::CloseHandle(ov.hEvent);
                return false;
            }
            const DWORD w = ::WaitForSingleObject(ov.hEvent, timeoutMs);
            if (w != WAIT_OBJECT_0) {
                ::CancelIoEx(pipe, &ov);
                DWORD ignored = 0;
                (void)::GetOverlappedResult(pipe, &ov, &ignored, TRUE);
                ::CloseHandle(ov.hEvent);
                return false;
            }
            if (!::GetOverlappedResult(pipe, &ov, &chunk, FALSE)) {
                ::CloseHandle(ov.hEvent);
                return false;
            }
        }
        ::CloseHandle(ov.hEvent);
        if (chunk == 0) return false;
        written += chunk;
    }
    return true;
}

bool ReadExactPipe(HANDLE pipe, void* data, DWORD size, DWORD timeoutMs) {
    DWORD got = 0;
    auto* ptr = static_cast<BYTE*>(data);
    while (got < size) {
        OVERLAPPED ov{};
        ov.hEvent = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
        if (!ov.hEvent) return false;
        DWORD chunk = 0;
        const BOOL ok = ::ReadFile(pipe, ptr + got, size - got, &chunk, &ov);
        if (!ok) {
            if (::GetLastError() != ERROR_IO_PENDING) {
                ::CloseHandle(ov.hEvent);
                return false;
            }
            const DWORD w = ::WaitForSingleObject(ov.hEvent, timeoutMs);
            if (w != WAIT_OBJECT_0) {
                ::CancelIoEx(pipe, &ov);
                DWORD ignored = 0;
                (void)::GetOverlappedResult(pipe, &ov, &ignored, TRUE);
                ::CloseHandle(ov.hEvent);
                return false;
            }
            if (!::GetOverlappedResult(pipe, &ov, &chunk, FALSE)) {
                ::CloseHandle(ov.hEvent);
                return false;
            }
        }
        ::CloseHandle(ov.hEvent);
        if (chunk == 0) return false;
        got += chunk;
    }
    return true;
}

class HelperProcessClient {
public:
    ~HelperProcessClient() { Stop(true); }

    bool IsConnected() const noexcept { return pipe_ != INVALID_HANDLE_VALUE && IsProcessAlive(); }

    bool EnsureStarted() {
        if (IsConnected()) return true;
        Stop(false);

        const auto exePath = FindHelperExecutablePath();
        if (exePath.empty()) {
            sundeck::log::Log()->warn("cursor: SunDeckCursorHelper.exe not found beside main executable");
            return false;
        }
        const std::string pipeName = GenerateHelperPipeName();
        if (!IsValidHelperPipeName(pipeName)) {
            return false;
        }
        const DWORD selfPid = ::GetCurrentProcessId();
        std::wstring cmdLine = L"\"" + exePath.wstring() + L"\" " + Utf8ToWide(pipeName) + L" " + std::to_wstring(selfPid);

        STARTUPINFOW si{};
        si.cb = sizeof(si);
        PROCESS_INFORMATION pi{};
        if (!::CreateProcessW(
                exePath.c_str(),
                cmdLine.data(),
                nullptr,
                nullptr,
                FALSE,
                CREATE_NO_WINDOW,
                nullptr,
                exePath.parent_path().c_str(),
                &si,
                &pi)) {
            sundeck::log::Log()->warn("cursor: failed to spawn SunDeckCursorHelper.exe (err={})", ::GetLastError());
            return false;
        }
        ::CloseHandle(pi.hThread);
        processHandle_ = pi.hProcess;
        childPid_ = pi.dwProcessId;

        const std::wstring widePipe = Utf8ToWide(pipeName);
        const auto deadline = SteadyClock::now() + std::chrono::milliseconds(1500);
        HANDLE pipe = INVALID_HANDLE_VALUE;
        while (SteadyClock::now() < deadline) {
            if (!IsProcessAlive()) break;
            pipe = ::CreateFileW(
                widePipe.c_str(),
                GENERIC_READ | GENERIC_WRITE,
                0,
                nullptr,
                OPEN_EXISTING,
                FILE_FLAG_OVERLAPPED,
                nullptr);
            if (pipe != INVALID_HANDLE_VALUE) break;
            const DWORD err = ::GetLastError();
            if (err == ERROR_PIPE_BUSY) {
                ::WaitNamedPipeW(widePipe.c_str(), 100);
            } else {
                ::Sleep(25);
            }
        }
        if (pipe == INVALID_HANDLE_VALUE) {
            Stop(false);
            return false;
        }

        ULONG serverPid = 0;
        if (!::GetNamedPipeServerProcessId(pipe, &serverPid) || serverPid != childPid_) {
            sundeck::log::Log()->error("cursor: helper pipe server PID mismatch (expected={}, got={})", childPid_, serverPid);
            ::CloseHandle(pipe);
            Stop(false);
            return false;
        }

        pipe_ = pipe;
        sundeck::log::Log()->info("cursor: connected to SunDeckCursorHelper pid={}", childPid_);
        return true;
    }

    std::optional<nlohmann::json> SendCommand(const nlohmann::json& cmd, DWORD timeoutMs = 400) {
        if (pipe_ == INVALID_HANDLE_VALUE) return std::nullopt;
        const std::string framed = FrameHelperMessage(cmd.dump());
        if (framed.empty()) return std::nullopt;
        if (!WriteAllPipe(pipe_, framed.data(), static_cast<DWORD>(framed.size()), timeoutMs)) {
            sundeck::log::Log()->warn("cursor: helper pipe write failed");
            ClosePipeOnly();
            return std::nullopt;
        }
        std::uint32_t respLen = 0;
        if (!ReadExactPipe(pipe_, &respLen, 4, timeoutMs) ||
            respLen == 0 || respLen > kMaxHelperPipeFrameBytes) {
            sundeck::log::Log()->warn("cursor: helper pipe read header failed");
            ClosePipeOnly();
            return std::nullopt;
        }
        std::string body(respLen, '\0');
        if (!ReadExactPipe(pipe_, body.data(), respLen, timeoutMs)) {
            sundeck::log::Log()->warn("cursor: helper pipe read body failed");
            ClosePipeOnly();
            return std::nullopt;
        }
        auto parsed = nlohmann::json::parse(body, nullptr, false);
        if (parsed.is_discarded() || !parsed.is_object()) {
            return std::nullopt;
        }
        return parsed;
    }

    void Stop(bool sendShutdown) {
        if (sendShutdown && pipe_ != INVALID_HANDLE_VALUE) {
            (void)SendCommand({{"op", "shutdown"}}, 250);
        }
        ClosePipeOnly();
        if (processHandle_) {
            const DWORD wait = ::WaitForSingleObject(processHandle_, sendShutdown ? 500 : 100);
            if (wait == WAIT_TIMEOUT) {
                ::TerminateProcess(processHandle_, 1);
                ::WaitForSingleObject(processHandle_, 250);
            }
            ::CloseHandle(processHandle_);
            processHandle_ = nullptr;
        }
        childPid_ = 0;
    }

private:
    bool IsProcessAlive() const noexcept {
        if (!processHandle_) return false;
        return ::WaitForSingleObject(processHandle_, 0) == WAIT_TIMEOUT;
    }

    void ClosePipeOnly() {
        if (pipe_ != INVALID_HANDLE_VALUE) {
            ::CloseHandle(pipe_);
            pipe_ = INVALID_HANDLE_VALUE;
        }
    }

    HANDLE pipe_ = INVALID_HANDLE_VALUE;
    HANDLE processHandle_ = nullptr;
    DWORD childPid_ = 0;
};

}  // namespace

class LocalCursorClientController::Impl {
public:
    explicit Impl(StateCallback onStateChanged)
        : onStateChanged_(std::move(onStateChanged)),
          workGuard_(asio::make_work_guard(io_)),
          resolver_(io_),
          connectTimer_(io_),
          retryTimer_(io_),
          tickTimer_(io_) {}

    ~Impl() { Stop(); }

    void Start() {
        bool expected = false;
        if (!started_.compare_exchange_strong(expected, true)) return;
        stopped_.store(false);
        ioThread_ = std::thread([this] {
            asio::post(io_, [this] { ScheduleTick(); });
            io_.run();
        });
    }

    void Stop() {
        if (!started_.load() || stopped_.exchange(true)) return;
        asio::post(io_, [this] {
            tickTimer_.cancel();
            connectTimer_.cancel();
            retryTimer_.cancel();
            resolver_.cancel();
            ReleaseLeaseAndRestore("client_released", true);
            CloseTransport();
            helper_.Stop(true);
            workGuard_.reset();
        });
        if (ioThread_.joinable()) {
            ioThread_.join();
        }
        started_.store(false);
    }

    void SetEnabled(bool enabled) {
        {
            std::lock_guard lock(stateMutex_);
            if (uiState_.enabled == enabled) return;
            uiState_.enabled = enabled;
        }
        EmitStateIfChanged();
        if (!started_.load()) return;
        asio::post(io_, [this, enabled] {
            enabled_ = enabled;
            if (!enabled_) {
                retryTimer_.cancel();
                ReleaseLeaseAndRestore("feature_disabled", true);
                CloseTransport();
                hostSupported_ = true;
                authFailed_ = false;
                backoffMs_ = 500;
                SetPhase("inactive", "", true, false);
            } else {
                hostSupported_ = true;
                authFailed_ = false;
                cooldownUntil_ = SteadyClock::time_point::min();
                backoffMs_ = 500;
                EvaluateState();
            }
        });
    }

    void UpdateBinding(const LocalCursorSessionBinding& binding) {
        if (!started_.load()) {
            return;
        }
        asio::post(io_, [this, binding] {
            const std::string prevServer = binding_.credentials ? binding_.credentials->server_id : "";
            const std::string prevCert = binding_.credentials ? binding_.credentials->cert_sha256 : "";
            const std::string nextServer = binding.credentials ? binding.credentials->server_id : "";
            const std::string nextCert = binding.credentials ? binding.credentials->cert_sha256 : "";
            const bool deviceChanged = (prevServer != nextServer || prevCert != nextCert);
            const bool sessionChanged = (binding_.session_id != binding.session_id);

            binding_ = binding;
            if (deviceChanged) {
                ReleaseLeaseAndRestore("session_ended", true);
                CloseTransport();
                hostSupported_ = true;
                authFailed_ = false;
                backoffMs_ = 500;
                cooldownUntil_ = SteadyClock::time_point::min();
            } else if (sessionChanged && !leaseId_.empty()) {
                ReleaseLeaseAndRestore("session_ended", true);
            }

            if (helper_.IsConnected() && binding_.target_hwnd != nullptr) {
                (void)SendHelperContext(!leaseId_.empty() && (phase_ == "preparing" || phase_ == "active"));
            }
            EvaluateState();
        });
    }

    LocalCursorUiState CurrentState() const {
        std::lock_guard lock(stateMutex_);
        return uiState_;
    }

private:
    struct Transport {
        Transport(asio::io_context& io, const sundeck::sync::SyncCredentials& creds)
            : tls(sundeck::sync::CertPinning::Pinned(creds.cert_sha256)),
              ws(io, tls.nativeContext()) {
            tls.Configure(ws.next_layer(), creds.host);
        }

        sundeck::sync::TlsContext tls;
        websocket::stream<sslStream> ws;
        http::response<http::string_body> handshakeResponse;
        beast::flat_buffer readBuffer;
    };

    bool IsStreamOrDockForeground() const noexcept {
        if (!binding_.target_hwnd || !::IsWindow(binding_.target_hwnd)) return false;
        const HWND fg = ::GetForegroundWindow();
        if (fg == binding_.target_hwnd) return true;
        return binding_.dock_hwnd && ::IsWindow(binding_.dock_hwnd) && fg == binding_.dock_hwnd &&
               ::IsWindowVisible(binding_.target_hwnd) && !::IsIconic(binding_.target_hwnd);
    }

    bool HasEligibleForegroundSession() const noexcept {
        if (!enabled_ || !hostSupported_ || authFailed_) return false;
        if (!binding_.credentials || !binding_.session_confirmed || binding_.remote_data_paused) return false;
        if (binding_.session_id.empty()) return false;
        return IsStreamOrDockForeground();
    }

    void ScheduleTick() {
        if (stopped_.load()) return;
        tickTimer_.expires_after(std::chrono::milliseconds(500));
        tickTimer_.async_wait([this](const boost::system::error_code& ec) {
            if (ec || stopped_.load()) return;
            OnTick();
            ScheduleTick();
        });
    }

    void OnTick() {
        // Keep Helper heartbeat alive while running (< 2s timeout).
        bool helperReady = false;
        bool helperShowing = false;
        bool helperArrow = false;
        bool helperInside = false;
        bool helperSwapped = false;
        bool helperPingOk = false;
        if (helper_.IsConnected()) {
            if (auto status = helper_.SendCommand({{"op", "ping"}}, 300)) {
                helperPingOk = true;
                helperReady = status->value("ready", false);
                helperShowing = status->value("cursor_showing", false);
                helperArrow = status->value("cursor_slot_is_arrow", false);
                helperInside = status->value("inside_target", false);
                helperSwapped = status->value("swapped", false);
            }
        }

        const bool fgEligible = HasEligibleForegroundSession();
        if (!fgEligible || (!leaseId_.empty() && (!helperPingOk || !helperReady || !helperShowing))) {
            if (!leaseId_.empty()) {
                ReleaseLeaseAndRestore("client_released", true);
            }
            if (!enabled_ || !binding_.credentials || !binding_.session_confirmed || binding_.remote_data_paused) {
                CloseTransport();
                if (helper_.IsConnected()) {
                    (void)helper_.SendCommand({{"op", "restore"}}, 250);
                }
            }
        }

        // Update passive Ctrl+Alt+Shift+C hint when Moonlight (or FloatingDock) is foreground.
        const bool targetFg = IsStreamOrDockForeground();
        bool showingNow = helperShowing;
        if (!helper_.IsConnected() && targetFg) {
            CURSORINFO ci{};
            ci.cbSize = sizeof(ci);
            showingNow = ::GetCursorInfo(&ci) && ((ci.flags & CURSOR_SHOWING) != 0);
        }
        std::string currentReason;
        {
            std::lock_guard lock(stateMutex_);
            currentReason = uiState_.last_reason;
        }
        const bool suppressHint =
            phase_ == "error" ||
            currentReason == "feature_disabled" ||
            currentReason == "animated_cursor_scheme" ||
            currentReason == "unauthorized" ||
            currentReason == "helper_unavailable" ||
            currentReason == "host_reclaim" ||
            currentReason == "license_expired" ||
            currentReason == "revoked";
        const bool showHint = enabled_ && hostSupported_ && !suppressHint && binding_.session_confirmed &&
                              !binding_.remote_data_paused &&
                              ShouldShowLocalCursorHint(true, targetFg, showingNow,
                                                        helper_.IsConnected() ? helperArrow : true);
        UpdateShowHint(showHint);

        const auto now = SteadyClock::now();
        if (phase_ == "preparing" && prepareSentAt_ != SteadyClock::time_point::min() &&
            (now - prepareSentAt_) >= std::chrono::milliseconds(3000)) {
            sundeck::log::Log()->warn("cursor: prepare handshake timed out; resetting transport");
            ReleaseLeaseAndRestore("lease_timeout", true);
            CloseTransport();
            if (HasEligibleForegroundSession()) {
                ScheduleReconnect();
            }
            return;
        }
        if (!leaseId_.empty()) {
            if (now >= leaseExpiresAt_) {
                sundeck::log::Log()->warn("cursor: local lease expired (lease={})", leaseId_);
                ReleaseLeaseAndRestore("lease_timeout", true);
                return;
            }
            if (phase_ == "active" && now >= nextRenewAt_ && wsConnected_) {
                SendWsText(EncodeRenew(nextReqSeq_++, leaseId_, leaseEpoch_));
                nextRenewAt_ = now + std::chrono::milliseconds(kLeaseRenewIntervalMs);
            }
            // If pointer re-entered Moonlight while Helper restored orig arrow or skipped a shape update, request resync.
            if (phase_ == "active" && helperPingOk && helperReady && helperShowing &&
                helperArrow && helperInside && (!helperSwapped || pendingResyncOnReenter_) && wsConnected_) {
                pendingResyncOnReenter_ = false;
                std::vector<std::string> known(knownHashes_.begin(), knownHashes_.end());
                SendWsText(EncodeResync(leaseId_, leaseEpoch_, known));
            }
            return;
        }

        (void)helperReady;
        (void)helperInside;
        EvaluateState();
    }

    void EvaluateState() {
        if (stopped_.load()) return;
        if (!enabled_) {
            SetPhase("inactive", "", true, false);
            return;
        }
        if (!hostSupported_) {
            SetPhase("unsupported", "host_unsupported", false, false);
            return;
        }
        if (authFailed_) {
            SetPhase("error", "unauthorized", true, false);
            return;
        }
        if (!HasEligibleForegroundSession()) {
            if (phase_ == "preparing" || phase_ == "active") {
                ReleaseLeaseAndRestore("client_released", true);
            }
            SetPhase("inactive", "", true, currentShowHint());
            return;
        }
        if (SteadyClock::now() < cooldownUntil_) {
            return;
        }
        if (!helper_.EnsureStarted()) {
            SetPhase("error", "helper_unavailable", true, currentShowHint());
            cooldownUntil_ = SteadyClock::now() + std::chrono::seconds(2);
            return;
        }
        if (!wsConnected_) {
            if (!wsConnecting_ && !retryScheduled_) {
                ConnectWs();
            }
            return;
        }
        if (leaseId_.empty() && phase_ != "preparing") {
            TrySendPrepare();
        }
    }

    void TrySendPrepare() {
        if (!wsConnected_ || !HasEligibleForegroundSession()) return;
        auto status = helper_.SendCommand({{"op", "ping"}}, 300);
        if (!status || !status->value("ready", false)) {
            cooldownUntil_ = SteadyClock::now() + std::chrono::milliseconds(800);
            SetPhase("error", status && status->value("animated_scheme", false) ? "animated_cursor_scheme" : "helper_not_ready",
                     true, currentShowHint());
            return;
        }
        if (!status->value("cursor_showing", false) || !status->value("cursor_slot_is_arrow", false)) {
            // Do not hijack hidden cursor or IDC_IBEAM; retry on next tick.
            return;
        }
        const UINT dpi = binding_.target_hwnd ? ::GetDpiForWindow(binding_.target_hwnd) : 96;
        const int baseSize = ReadWindowsCursorBaseSize();
        prepareSentAt_ = SteadyClock::now();
        phase_ = "preparing";
        SetPhase("preparing", "", true, false);
        SendWsText(EncodePrepare(nextReqSeq_++, binding_.session_id, static_cast<int>(dpi ? dpi : 96), baseSize, kMaxCursorBitmapDim));
    }

    bool SendHelperContext(bool leaseActive) {
        if (!helper_.IsConnected()) return false;
        nlohmann::json cmd = {
            {"op", "set_context"},
            {"target_hwnd", static_cast<std::uint64_t>(reinterpret_cast<std::uintptr_t>(binding_.target_hwnd))},
            {"dock_hwnd", static_cast<std::uint64_t>(reinterpret_cast<std::uintptr_t>(binding_.dock_hwnd))},
            {"lease_id", leaseId_},
            {"lease_epoch", leaseEpoch_},
            {"lease_active", leaseActive}
        };
        const auto resp = helper_.SendCommand(cmd, 300);
        return resp.has_value();
    }

    void HandleWsPayload(const std::string& text) {
        std::string parseErr;
        auto msgOpt = ParseInboundMessage(text, &parseErr);
        if (!msgOpt) {
            sundeck::log::Log()->warn("cursor: rejected invalid inbound WS message: {}", parseErr);
            return;
        }
        std::visit([this](const auto& msg) { HandleMessage(msg); }, *msgOpt);
    }

    void HandleMessage(const PrepareAck& ack) {
        if (phase_ != "preparing" || !HasEligibleForegroundSession()) {
            SendWsText(EncodeRelease(ack.lease_id, ack.lease_epoch, RevokeReason::ClientReleased));
            return;
        }
        leaseId_ = ack.lease_id;
        leaseEpoch_ = ack.lease_epoch;
        leaseTtlMs_ = std::max(1000, ack.ttl_ms);
        dockEdgeWarning_ = ack.dock_edge_warning;
        lastShapeSeq_ = 0;
        pendingResyncOnReenter_ = false;
        prepareSentAt_ = SteadyClock::time_point::min();
        knownHashes_.clear();
        leaseExpiresAt_ = SteadyClock::now() + std::chrono::milliseconds(leaseTtlMs_);

        if (!SendHelperContext(true)) {
            ReleaseLeaseAndRestore("system_error", true);
            return;
        }
        auto status = helper_.SendCommand({{"op", "ping"}}, 300);
        if (!status || !status->value("ready", false) ||
            !status->value("cursor_showing", false) ||
            !status->value("cursor_slot_is_arrow", false) ||
            !status->value("inside_target", false)) {
            ReleaseLeaseAndRestore("client_released", true);
            cooldownUntil_ = SteadyClock::now() + std::chrono::milliseconds(700);
            return;
        }

        // Mandatory initial shape must be present and applied before sending cursor_ready (two-phase contract).
        if (!ack.initial_shape ||
            ack.initial_shape->mode != ShapeMode::MacBitmap ||
            !ack.initial_shape->hash_sha256 ||
            !ack.initial_shape->bitmap_deflate_base64) {
            ReleaseLeaseAndRestore("system_error", true);
            cooldownUntil_ = SteadyClock::now() + std::chrono::milliseconds(1000);
            return;
        }
        lastShapeSeq_ = ack.initial_shape->seq;
        if (!ApplyShapeToHelper(*ack.initial_shape, false)) {
            ReleaseLeaseAndRestore("client_released", true);
            cooldownUntil_ = SteadyClock::now() + std::chrono::milliseconds(700);
            return;
        }
        const std::string appliedInitialHash = *ack.initial_shape->hash_sha256;

        SendWsText(EncodeReady(nextReqSeq_++, leaseId_, leaseEpoch_, appliedInitialHash));
    }

    void HandleMessage(const Activated& act) {
        if (leaseId_.empty() || act.lease_id != leaseId_ || act.lease_epoch != leaseEpoch_) {
            return;
        }
        if (!SendHelperContext(true)) {
            ReleaseLeaseAndRestore("system_error", true);
            return;
        }
        auto status = helper_.SendCommand({{"op", "ping"}}, 300);
        if (!status || !status->value("ready", false) || !status->value("cursor_showing", false)) {
            ReleaseLeaseAndRestore("system_error", true);
            return;
        }
        prepareSentAt_ = SteadyClock::time_point::min();
        leaseTtlMs_ = std::max(1000, act.ttl_ms);
        const auto now = SteadyClock::now();
        leaseExpiresAt_ = now + std::chrono::milliseconds(leaseTtlMs_);
        nextRenewAt_ = now + std::chrono::milliseconds(kLeaseRenewIntervalMs);
        phase_ = "active";
        SetPhase("active", "", true, false);
        sundeck::log::Log()->info("cursor: local cursor lease activated (epoch={})", leaseEpoch_);
    }

    void HandleMessage(const RenewAck& ack) {
        if (leaseId_.empty() || ack.lease_id != leaseId_ || ack.lease_epoch != leaseEpoch_) {
            return;
        }
        leaseTtlMs_ = std::max(1000, ack.ttl_ms);
        leaseExpiresAt_ = SteadyClock::now() + std::chrono::milliseconds(leaseTtlMs_);
    }

    void HandleMessage(const LeaseRevoked& rev) {
        const bool matches = (!leaseId_.empty() && rev.lease_id == leaseId_ && rev.lease_epoch == leaseEpoch_);
        if (!matches && !leaseId_.empty()) {
            return;
        }
        const std::string reasonStr = RevokeReasonToString(rev.reason);
        sundeck::log::Log()->info("cursor: lease revoked by host (reason={})", reasonStr);
        ReleaseLeaseAndRestore(reasonStr, false);
        if (rev.reason == RevokeReason::PhysicalInput) {
            cooldownUntil_ = SteadyClock::now() + std::chrono::milliseconds(3200);
        } else if (rev.reason == RevokeReason::FeatureDisabled || rev.reason == RevokeReason::HostReclaim ||
                   rev.reason == RevokeReason::LicenseExpired || rev.reason == RevokeReason::Revoked) {
            cooldownUntil_ = SteadyClock::now() + std::chrono::seconds(5);
        } else {
            cooldownUntil_ = SteadyClock::now() + std::chrono::milliseconds(1000);
        }
        SetPhase("inactive", reasonStr, true, currentShowHint());
    }

    void HandleMessage(const ShapeUpdate& update) {
        if (leaseId_.empty() || update.lease_id != leaseId_ || update.lease_epoch != leaseEpoch_) {
            return;
        }
        if (update.seq <= lastShapeSeq_) {
            return;
        }
        lastShapeSeq_ = update.seq;

        if (update.mode == ShapeMode::HostReset || update.mode == ShapeMode::UnknownVisibility) {
            if (helper_.IsConnected()) {
                (void)helper_.SendCommand({{"op", "restore_shape"}}, 250);
            }
            return;
        }
        (void)ApplyShapeToHelper(update, true);
    }

    bool ApplyShapeToHelper(const ShapeUpdate& update, bool sendAck) {
        if (!update.hash_sha256 || !helper_.IsConnected()) return false;
        nlohmann::json cmd = {
            {"op", "apply_shape"},
            {"lease_id", leaseId_},
            {"lease_epoch", leaseEpoch_},
            {"hash_sha256", *update.hash_sha256}
        };
        if (update.width) cmd["width"] = *update.width;
        if (update.height) cmd["height"] = *update.height;
        if (update.hotspot_x) cmd["hotspot_x"] = *update.hotspot_x;
        if (update.hotspot_y) cmd["hotspot_y"] = *update.hotspot_y;
        if (update.mac_backing_scale) cmd["mac_backing_scale"] = *update.mac_backing_scale;
        if (update.pixel_format) {
            cmd["pixel_format"] = (*update.pixel_format == PixelFormat::Bgra8Premul) ? "bgra8_premul" : "rgba8_premul";
        }
        if (update.bitmap_deflate_base64) {
            cmd["bitmap_deflate_base64"] = *update.bitmap_deflate_base64;
        }
        const auto resp = helper_.SendCommand(cmd, 450);
        if (!resp) {
            ReleaseLeaseAndRestore("system_error", true);
            return false;
        }
        if (resp->value("ok", false)) {
            pendingResyncOnReenter_ = false;
            RememberHash(*update.hash_sha256);
            if (sendAck && wsConnected_) {
                SendWsText(EncodeShapeAck(update.seq, leaseId_, leaseEpoch_, *update.hash_sha256));
            }
            return true;
        }
        const std::string err = resp->value("error", std::string{});
        if (err == "cache_miss" && wsConnected_) {
            SendWsText(EncodeBitmapRequest(leaseId_, leaseEpoch_, *update.hash_sha256));
            return true;
        }
        if (err == "outside_target" || err == "not_arrow_slot") {
            if (phase_ == "active") {
                pendingResyncOnReenter_ = true;
            }
            return false;
        }
        if (sendAck && (err == "theme_changed" || err == "helper_not_ready" || err == "set_system_cursor_failed" ||
                        err == "deflate_failed" || err == "invalid_bitmap" || err == "fingerprint_failed" ||
                        err == "stale_lease" || err == "applied_fingerprint_failed" || err == "swapped_flag_failed")) {
            ReleaseLeaseAndRestore("system_error", true);
        }
        return false;
    }

    void RememberHash(const std::string& hash) {
        auto it = std::find(knownHashes_.begin(), knownHashes_.end(), hash);
        if (it != knownHashes_.end()) {
            knownHashes_.erase(it);
        }
        knownHashes_.push_back(hash);
        while (knownHashes_.size() > kMaxKnownHashes) {
            knownHashes_.pop_front();
        }
    }

    void ReleaseLeaseAndRestore(const std::string& reasonStr, bool sendReleaseFrame) {
        const std::string oldLease = std::exchange(leaseId_, {});
        const std::int64_t oldEpoch = std::exchange(leaseEpoch_, 0);
        lastShapeSeq_ = 0;
        pendingResyncOnReenter_ = false;
        prepareSentAt_ = SteadyClock::time_point::min();
        knownHashes_.clear();
        if (helper_.IsConnected()) {
            (void)helper_.SendCommand({{"op", "restore"}}, 250);
        }
        if (sendReleaseFrame && !oldLease.empty() && wsConnected_) {
            const auto reason = RevokeReasonFromString(reasonStr).value_or(RevokeReason::ClientReleased);
            SendWsText(EncodeRelease(oldLease, oldEpoch, reason));
        }
        if (phase_ == "preparing" || phase_ == "active") {
            phase_ = "inactive";
            SetPhase("inactive", reasonStr, hostSupported_, currentShowHint());
        }
    }

    // MARK: - Dedicated /api/v1/cursor/ws Transport

    void ConnectWs() {
        if (stopped_.load() || wsConnecting_ || wsConnected_ || !binding_.credentials) return;
        wsConnecting_ = true;
        activeCreds_ = *binding_.credentials;
        candidates_ = sundeck::setup::OrderEndpointCandidates(activeCreds_);
        if (candidates_.empty()) {
            candidates_.push_back({activeCreds_.host, "remote"});
        }
        if (!binding_.active_route.empty()) {
            std::stable_partition(candidates_.begin(), candidates_.end(), [&](const auto& c) {
                return c.route == binding_.active_route;
            });
        }
        candidateIndex_ = 0;
        SetPhase("connecting", "", true, currentShowHint());
        ConnectCurrentCandidate();
    }

    void ConnectCurrentCandidate() {
        if (stopped_.load() || !hostSupported_ || authFailed_) {
            wsConnecting_ = false;
            return;
        }
        if (candidateIndex_ >= candidates_.size()) {
            wsConnecting_ = false;
            ScheduleReconnect();
            return;
        }
        CloseTransport();
        wsConnecting_ = true;
        activeCreds_.host = candidates_[candidateIndex_].host;
        const auto attemptId = attemptSerial_;
        connectTimer_.expires_after(std::chrono::milliseconds(1500));
        connectTimer_.async_wait([this, attemptId](const boost::system::error_code& ec) {
            if (ec || stopped_.load() || wsConnected_ || attemptSerial_ != attemptId) return;
            resolver_.cancel();
            AdvanceCandidate();
        });
        resolver_.async_resolve(
            activeCreds_.host,
            activeCreds_.Target().PortString(),
            [this, attemptId](const boost::system::error_code& ec, const tcp::resolver::results_type& results) {
                if (stopped_.load() || attemptSerial_ != attemptId) return;
                if (ec) {
                    AdvanceCandidate();
                    return;
                }
                routes_ = sundeck::sync::ConnectionRoutes(results);
                routeIndex_ = 0;
                ConnectCurrentRoute(attemptId);
            });
    }

    void ConnectCurrentRoute(std::uint64_t attemptId) {
        if (stopped_.load() || attemptSerial_ != attemptId) return;
        if (routeIndex_ >= routes_.size()) {
            AdvanceCandidate();
            return;
        }
        try {
            transport_ = std::make_shared<Transport>(io_, activeCreds_);
            boost::system::error_code ec;
            sundeck::sync::OpenRouteSocket(transport_->ws.next_layer().next_layer(), routes_[routeIndex_], ec);
            if (ec) {
                ++routeIndex_;
                ConnectCurrentRoute(attemptId);
                return;
            }
            transport_->ws.next_layer().next_layer().async_connect(
                routes_[routeIndex_].endpoint,
                [this, transport = transport_, attemptId](const boost::system::error_code& connEc) {
                    if (stopped_.load() || attemptSerial_ != attemptId) return;
                    if (connEc) {
                        ++routeIndex_;
                        ConnectCurrentRoute(attemptId);
                        return;
                    }
                    transport->ws.next_layer().async_handshake(
                        asio::ssl::stream_base::client,
                        [this, transport, attemptId](const boost::system::error_code& tlsEc) {
                            if (stopped_.load() || attemptSerial_ != attemptId) return;
                            if (tlsEc) {
                                if (transport->tls.fingerprintMismatch()) {
                                    sundeck::log::Log()->warn("cursor: TLS fingerprint mismatch on /api/v1/cursor/ws");
                                    wsConnecting_ = false;
                                    CloseTransport();
                                    ScheduleReconnect();
                                    return;
                                }
                                ++routeIndex_;
                                ConnectCurrentRoute(attemptId);
                                return;
                            }
                            StartWsHandshake(transport, attemptId);
                        });
                });
        } catch (const std::exception& ex) {
            sundeck::log::Log()->warn("cursor: connect error: {}", ex.what());
            ++routeIndex_;
            ConnectCurrentRoute(attemptId);
        }
    }

    void StartWsHandshake(const std::shared_ptr<Transport>& transport, std::uint64_t attemptId) {
        auto& ws = transport->ws;
        ws.read_message_max(kMaxCursorWsFrameBytes);
        ws.auto_fragment(true);
        ws.set_option(websocket::stream_base::decorator([creds = activeCreds_](websocket::request_type& req) {
            req.set(http::field::authorization, "Bearer " + creds.token);
            req.set("X-Client-Id", creds.client_id);
            req.set("X-SunDeck-Generation", "2");
            req.set(http::field::user_agent, "SunDeck-Windows/0.1.0");
        }));
        ws.async_handshake(
            transport->handshakeResponse,
            activeCreds_.Target().HostHeader(),
            "/api/v1/cursor/ws",
            [this, transport, attemptId](const boost::system::error_code& wsEc) {
                if (stopped_.load() || attemptSerial_ != attemptId) return;
                connectTimer_.cancel();
                if (wsEc) {
                    const int status = transport->handshakeResponse.result_int();
                    if (status == 404) {
                        // Optional endpoint absent on older Mac host: degrade silently without touching pairing.
                        sundeck::log::Log()->info("cursor: host returned 404 for /api/v1/cursor/ws; disabling silently");
                        hostSupported_ = false;
                        wsConnecting_ = false;
                        CloseTransport();
                        SetPhase("unsupported", "host_unsupported", false, false);
                        return;
                    }
                    if (status == 401 || status == 403) {
                        sundeck::log::Log()->warn("cursor: cursor WS rejected with HTTP {}; not deleting pairing", status);
                        authFailed_ = true;
                        wsConnecting_ = false;
                        CloseTransport();
                        SetPhase("error", "unauthorized", true, false);
                        return;
                    }
                    AdvanceCandidate();
                    return;
                }
                wsConnecting_ = false;
                wsConnected_ = true;
                backoffMs_ = 500;
                ReadNext(transport, attemptId);
                EvaluateState();
            });
    }

    void ReadNext(const std::shared_ptr<Transport>& transport, std::uint64_t attemptId) {
        if (stopped_.load() || !wsConnected_ || attemptSerial_ != attemptId) return;
        transport->ws.async_read(
            transport->readBuffer,
            [this, transport, attemptId](const boost::system::error_code& ec, std::size_t) {
                if (stopped_.load() || attemptSerial_ != attemptId) return;
                if (ec) {
                    sundeck::log::Log()->info("cursor: cursor WS closed ({})", ec.message());
                    ReleaseLeaseAndRestore("client_disconnected", false);
                    CloseTransport();
                    if (HasEligibleForegroundSession()) {
                        ScheduleReconnect();
                    }
                    return;
                }
                const std::string text = beast::buffers_to_string(transport->readBuffer.data());
                transport->readBuffer.consume(transport->readBuffer.size());
                HandleWsPayload(text);
                ReadNext(transport, attemptId);
            });
    }

    void SendWsText(std::string payload) {
        if (!wsConnected_ || !transport_) return;
        constexpr std::size_t kMaxPendingWrites = 64;
        if (writes_.size() >= kMaxPendingWrites) {
            auto ackIt = std::find_if(writes_.begin(), writes_.end(), [](const std::string& msg) {
                return msg.find("\"cursor_shape_ack\"") != std::string::npos;
            });
            if (ackIt != writes_.end()) {
                writes_.erase(ackIt);
            } else if (payload.find("\"cursor_shape_ack\"") != std::string::npos) {
                return;
            }
        }
        writes_.push_back(std::move(payload));
        WriteNext();
    }

    void WriteNext() {
        if (!wsConnected_ || writing_ || writes_.empty() || !transport_) return;
        writing_ = true;
        auto current = std::make_shared<std::string>(std::move(writes_.front()));
        writes_.pop_front();
        auto transport = transport_;
        const auto attemptId = attemptSerial_;
        transport->ws.text(true);
        transport->ws.async_write(
            asio::buffer(*current),
            [this, transport, current, attemptId](const boost::system::error_code& ec, std::size_t) {
                if (stopped_.load() || attemptSerial_ != attemptId) return;
                writing_ = false;
                if (ec) {
                    ReleaseLeaseAndRestore("client_disconnected", false);
                    CloseTransport();
                    if (HasEligibleForegroundSession()) {
                        ScheduleReconnect();
                    }
                    return;
                }
                WriteNext();
            });
    }

    void AdvanceCandidate() {
        connectTimer_.cancel();
        ++candidateIndex_;
        ConnectCurrentCandidate();
    }

    void ScheduleReconnect() {
        if (stopped_.load() || retryScheduled_ || !hostSupported_ || authFailed_) return;
        retryScheduled_ = true;
        const int delay = backoffMs_;
        backoffMs_ = std::min(5000, backoffMs_ * 2);
        retryTimer_.expires_after(std::chrono::milliseconds(delay));
        retryTimer_.async_wait([this](const boost::system::error_code& ec) {
            retryScheduled_ = false;
            if (ec || stopped_.load()) return;
            EvaluateState();
        });
    }

    void CloseTransport() {
        wsConnected_ = false;
        wsConnecting_ = false;
        writing_ = false;
        prepareSentAt_ = SteadyClock::time_point::min();
        writes_.clear();
        connectTimer_.cancel();
        ++attemptSerial_;
        if (auto prev = std::exchange(transport_, nullptr)) {
            boost::system::error_code ignored;
            prev->ws.next_layer().next_layer().cancel(ignored);
            prev->ws.next_layer().next_layer().close(ignored);
        }
    }

    bool currentShowHint() const {
        std::lock_guard lock(stateMutex_);
        return uiState_.show_hotkey_hint;
    }

    void UpdateShowHint(bool show) {
        bool changed = false;
        {
            std::lock_guard lock(stateMutex_);
            if (uiState_.show_hotkey_hint != show) {
                uiState_.show_hotkey_hint = show;
                changed = true;
            }
        }
        if (changed) EmitStateIfChanged(true);
    }

    void SetPhase(const std::string& phase, const std::string& reason, bool hostSupported, bool showHint) {
        phase_ = phase;
        bool changed = false;
        {
            std::lock_guard lock(stateMutex_);
            if (uiState_.phase != phase ||
                uiState_.last_reason != reason ||
                uiState_.host_supported != hostSupported ||
                uiState_.show_hotkey_hint != showHint ||
                uiState_.dock_edge_warning != dockEdgeWarning_) {
                uiState_.phase = phase;
                uiState_.last_reason = reason;
                uiState_.host_supported = hostSupported;
                uiState_.show_hotkey_hint = showHint;
                uiState_.dock_edge_warning = dockEdgeWarning_;
                changed = true;
            }
        }
        if (changed) EmitStateIfChanged(true);
    }

    void EmitStateIfChanged(bool force = false) {
        if (!onStateChanged_) return;
        LocalCursorUiState snap;
        {
            std::lock_guard lock(stateMutex_);
            snap = uiState_;
        }
        (void)force;
        onStateChanged_(snap);
    }

    StateCallback onStateChanged_;
    std::atomic<bool> started_{false};
    std::atomic<bool> stopped_{false};
    asio::io_context io_;
    asio::executor_work_guard<asio::io_context::executor_type> workGuard_;
    tcp::resolver resolver_;
    asio::steady_timer connectTimer_;
    asio::steady_timer retryTimer_;
    asio::steady_timer tickTimer_;
    std::thread ioThread_;

    HelperProcessClient helper_;
    mutable std::mutex stateMutex_;
    LocalCursorUiState uiState_;

    bool enabled_ = false;
    bool hostSupported_ = true;
    bool authFailed_ = false;
    std::string phase_ = "inactive";
    bool dockEdgeWarning_ = true;
    LocalCursorSessionBinding binding_;

    sundeck::sync::SyncCredentials activeCreds_;
    std::vector<sundeck::setup::EndpointCandidate> candidates_;
    std::size_t candidateIndex_ = 0;
    std::vector<sundeck::sync::ConnectionRoute> routes_;
    std::size_t routeIndex_ = 0;
    std::shared_ptr<Transport> transport_;
    std::uint64_t attemptSerial_ = 0;
    bool wsConnecting_ = false;
    bool wsConnected_ = false;
    bool writing_ = false;
    bool retryScheduled_ = false;
    int backoffMs_ = 500;
    std::deque<std::string> writes_;

    std::string leaseId_;
    std::int64_t leaseEpoch_ = 0;
    int leaseTtlMs_ = kDefaultLeaseTtlMs;
    std::int64_t nextReqSeq_ = 1;
    std::int64_t lastShapeSeq_ = 0;
    SteadyClock::time_point leaseExpiresAt_ = SteadyClock::time_point::min();
    SteadyClock::time_point nextRenewAt_ = SteadyClock::time_point::min();
    SteadyClock::time_point cooldownUntil_ = SteadyClock::time_point::min();
    SteadyClock::time_point prepareSentAt_ = SteadyClock::time_point::min();
    bool pendingResyncOnReenter_ = false;
    std::deque<std::string> knownHashes_;
};

LocalCursorClientController::LocalCursorClientController(StateCallback onStateChanged)
    : impl_(std::make_unique<Impl>(std::move(onStateChanged))) {}

LocalCursorClientController::~LocalCursorClientController() = default;

void LocalCursorClientController::Start() { impl_->Start(); }
void LocalCursorClientController::Stop() { impl_->Stop(); }
void LocalCursorClientController::SetEnabled(bool enabled) { impl_->SetEnabled(enabled); }
void LocalCursorClientController::UpdateBinding(const LocalCursorSessionBinding& binding) {
    impl_->UpdateBinding(binding);
}
LocalCursorUiState LocalCursorClientController::CurrentState() const { return impl_->CurrentState(); }

}  // namespace sundeck::cursor
