// SunDeckCursorHelper.exe — Dedicated Session-1 owner of SetSystemCursor(OCR_NORMAL).
// Strictly zero hooks, zero SendInput, zero Moonlight injection.
// Exclusively backs up savedOrigArrow, applies DPI-normalized Mac cursor bitmaps while
// Moonlight is foreground and pointer is strictly inside the target stream client rect,
// and restores savedOrigArrow on boundary exit, parent hang (2s heartbeat timeout), or
// parent process death (WaitForSingleObject), ONLY when current arrow still matches our
// last applied fingerprint so user theme changes are never overwritten.

#ifndef OEMRESOURCE
#define OEMRESOURCE
#endif
#include <windows.h>
#include <shellapi.h>
#include <sddl.h>

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include <nlohmann/json.hpp>

#include "cursor/CursorBitmapMath.hpp"
#include "cursor/CursorDeflate.hpp"
#include "cursor/CursorHelperProtocol.hpp"
#include "cursor/CursorIsolationPolicy.hpp"
#include "cursor/CursorLruCache.hpp"
#include "cursor/CursorProtocol.hpp"
#include "cursor/CursorWin32.hpp"

namespace {

using SteadyClock = std::chrono::steady_clock;

std::wstring Utf8ToWide(std::string_view s) {
    if (s.empty()) return {};
    const int len = ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
    std::wstring out(static_cast<std::size_t>(len > 0 ? len : 0), L'\0');
    if (len > 0) ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), len);
    return out;
}

std::string WideToUtf8(std::wstring_view s) {
    if (s.empty()) return {};
    const int len = ::WideCharToMultiByte(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0, nullptr, nullptr);
    std::string out(static_cast<std::size_t>(len > 0 ? len : 0), '\0');
    if (len > 0) ::WideCharToMultiByte(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), len, nullptr, nullptr);
    return out;
}

bool BuildCurrentUserPipeSecurity(SECURITY_ATTRIBUTES& sa, PSECURITY_DESCRIPTOR& outSd) {
    outSd = nullptr;
    HANDLE token = nullptr;
    if (!::OpenProcessToken(::GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
    DWORD needed = 0;
    ::GetTokenInformation(token, TokenUser, nullptr, 0, &needed);
    std::vector<BYTE> buf(needed);
    const bool ok = ::GetTokenInformation(token, TokenUser, buf.data(), needed, &needed) != FALSE;
    ::CloseHandle(token);
    if (!ok) return false;

    auto* user = reinterpret_cast<TOKEN_USER*>(buf.data());
    LPWSTR sidStr = nullptr;
    if (!::ConvertSidToStringSidW(user->User.Sid, &sidStr)) return false;

    // Minimal DACL: only current user SID has generic read/write (no remote/other user access).
    std::wstring sddl = L"D:P(A;;GRGW;;;" + std::wstring(sidStr) + L")";
    ::LocalFree(sidStr);

    if (!::ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.c_str(), SDDL_REVISION_1, &outSd, nullptr)) {
        return false;
    }
    sa.nLength = sizeof(sa);
    sa.lpSecurityDescriptor = outSd;
    sa.bInheritHandle = FALSE;
    return true;
}

bool WriteAllOverlapped(HANDLE pipe, const void* data, DWORD size, HANDLE cancelEvent, DWORD timeoutMs = 500) {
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
            HANDLE waits[2] = {ov.hEvent, cancelEvent};
            const DWORD w = ::WaitForMultipleObjects(2, waits, FALSE, timeoutMs);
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
        written += chunk;
    }
    return true;
}

enum class PipeReadStatus { Ok, Timeout, Error };

PipeReadStatus ReadExactOverlapped(HANDLE pipe, void* data, DWORD size, HANDLE cancelEvent, DWORD timeoutMs = 500) {
    DWORD got = 0;
    auto* ptr = static_cast<BYTE*>(data);
    while (got < size) {
        OVERLAPPED ov{};
        ov.hEvent = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
        if (!ov.hEvent) return PipeReadStatus::Error;
        DWORD chunk = 0;
        const BOOL ok = ::ReadFile(pipe, ptr + got, size - got, &chunk, &ov);
        if (!ok) {
            const DWORD err = ::GetLastError();
            if (err != ERROR_IO_PENDING) {
                ::CloseHandle(ov.hEvent);
                return PipeReadStatus::Error;
            }
            HANDLE waits[2] = {ov.hEvent, cancelEvent};
            const DWORD w = ::WaitForMultipleObjects(2, waits, FALSE, timeoutMs);
            if (w == WAIT_TIMEOUT && got == 0) {
                ::CancelIoEx(pipe, &ov);
                DWORD ignored = 0;
                (void)::GetOverlappedResult(pipe, &ov, &ignored, TRUE);
                ::CloseHandle(ov.hEvent);
                return PipeReadStatus::Timeout;
            }
            if (w != WAIT_OBJECT_0) {
                ::CancelIoEx(pipe, &ov);
                DWORD ignored = 0;
                (void)::GetOverlappedResult(pipe, &ov, &ignored, TRUE);
                ::CloseHandle(ov.hEvent);
                return PipeReadStatus::Error;
            }
            if (!::GetOverlappedResult(pipe, &ov, &chunk, FALSE)) {
                ::CloseHandle(ov.hEvent);
                return PipeReadStatus::Error;
            }
        }
        ::CloseHandle(ov.hEvent);
        if (chunk == 0) return PipeReadStatus::Error;
        got += chunk;
    }
    return PipeReadStatus::Ok;
}

std::filesystem::path SwappedFlagPath() {
    wchar_t base[MAX_PATH] = {};
    if (::GetEnvironmentVariableW(L"LOCALAPPDATA", base, MAX_PATH) == 0) {
        return std::filesystem::path(L"C:\\SunDeck\\cursor_swapped.flag");
    }
    return std::filesystem::path(base) / L"SunDeck" / L"cursor_swapped.flag";
}

bool HasSwappedFlag() {
    std::error_code ec;
    return std::filesystem::exists(SwappedFlagPath(), ec) && !ec;
}

bool WriteSwappedFlag() {
    const auto path = SwappedFlagPath();
    std::error_code ec;
    std::filesystem::create_directories(path.parent_path(), ec);
    HANDLE h = ::CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) {
        return false;
    }
    const char marker[] = "1";
    DWORD written = 0;
    const BOOL wrote = ::WriteFile(h, marker, 1, &written, nullptr);
    const BOOL flushed = wrote && (written == 1) ? ::FlushFileBuffers(h) : FALSE;
    ::CloseHandle(h);
    return wrote != FALSE && written == 1 && flushed != FALSE;
}

void ClearSwappedFlag() {
    const auto path = SwappedFlagPath();
    ::DeleteFileW(path.c_str());
}

struct CachedCursorEntry {
    HCURSOR master = nullptr;
    std::string fingerprint;
    int width = 0;
    int height = 0;
};

class HelperState {
public:
    HelperState(DWORD parentPid)
        : parentPid_(parentPid),
          cache_(64, [](const std::string&, CachedCursorEntry& e) {
              if (e.master) {
                  ::DestroyIcon(e.master);
                  e.master = nullptr;
              }
          }) {
        // Recover from a prior hard kill before capturing savedOrigArrow_, so a leftover
        // Mac cursor in OCR_NORMAL can never poison our original Windows arrow backup.
        if (HasSwappedFlag()) {
            if (::SystemParametersInfoW(SPI_SETCURSORS, 0, nullptr, 0) != FALSE) {
                ClearSwappedFlag();
                RefreshOriginalArrow();
            }
            // If SPI_SETCURSORS failed, keep savedOrigArrow_ == nullptr so IsReady() == false
            // and we never back up a potentially leftover Mac cursor as original arrow.
            return;
        }
        RefreshOriginalArrow();
    }

    ~HelperState() {
        RestoreOrSystemResetLocked();
        cache_.Clear();
        if (savedOrigArrow_) {
            ::DestroyIcon(savedOrigArrow_);
            savedOrigArrow_ = nullptr;
        }
    }

    bool IsReady() const noexcept {
        return !animatedScheme_ && savedOrigArrow_ != nullptr && origArrowSnap_.valid;
    }

    nlohmann::json HandleCommand(const nlohmann::json& cmd) {
        lastHeartbeat_ = SteadyClock::now();
        const auto op = cmd.value("op", std::string{});

        if (op == "ping") {
            std::lock_guard lock(mutex_);
            return BuildStatusJson();
        }
        if (op == "shutdown") {
            {
                std::lock_guard lock(mutex_);
                leaseActive_ = false;
                lastAppliedCacheKey_.clear();
                RestoreOrSystemResetLocked();
            }
            shouldExit_.store(true);
            return {{"ok", true}, {"op", "shutdown"}};
        }
        if (op == "set_context") {
            std::lock_guard lock(mutex_);
            targetHwnd_ = reinterpret_cast<HWND>(static_cast<std::uintptr_t>(cmd.value("target_hwnd", std::uint64_t{0})));
            dockHwnd_ = reinterpret_cast<HWND>(static_cast<std::uintptr_t>(cmd.value("dock_hwnd", std::uint64_t{0})));
            leaseId_ = cmd.value("lease_id", std::string{});
            leaseEpoch_ = cmd.value("lease_epoch", std::int64_t{0});
            leaseActive_ = cmd.value("lease_active", false);
            if (!leaseActive_) {
                lastAppliedCacheKey_.clear();
                lastAppliedDpi_ = 0;
                lastAppliedBaseSize_ = 0;
                RestoreLockedIfSwapped();
            }
            return BuildStatusJson();
        }
        if (op == "restore_shape") {
            std::lock_guard lock(mutex_);
            lastAppliedCacheKey_.clear();
            lastAppliedDpi_ = 0;
            lastAppliedBaseSize_ = 0;
            RestoreLockedIfSwapped();
            return BuildStatusJson();
        }
        if (op == "restore") {
            std::lock_guard lock(mutex_);
            leaseActive_ = false;
            lastAppliedCacheKey_.clear();
            lastAppliedDpi_ = 0;
            lastAppliedBaseSize_ = 0;
            RestoreLockedIfSwapped();
            return BuildStatusJson();
        }
        if (op == "apply_shape") {
            return HandleApplyShape(cmd);
        }
        return {{"ok", false}, {"error", "unknown_op"}};
    }

    void TickBoundaryAndHeartbeat() {
        const auto now = SteadyClock::now();
        const auto elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(now - lastHeartbeat_.load()).count();
        std::lock_guard lock(mutex_);
        if (elapsedMs > sundeck::cursor::kHelperHeartbeatTimeoutMs) {
            leaseActive_ = false;
            lastAppliedCacheKey_.clear();
            RestoreLockedIfSwapped();
            return;
        }
        if (!isSwapped_) {
            const auto schemeElapsedMs =
                std::chrono::duration_cast<std::chrono::milliseconds>(now - lastSchemeCheck_).count();
            if (schemeElapsedMs >= 1000) {
                lastSchemeCheck_ = now;
                const int currentBaseSize = sundeck::cursor::ReadWindowsCursorBaseSize();
                const bool currentAnimated = sundeck::cursor::IsAnimatedArrowCursorScheme();
                const auto curSnap = currentAnimated
                    ? sundeck::cursor::CursorHandleSnapshot{}
                    : sundeck::cursor::DescribeCursorHandle(::LoadCursorW(nullptr, IDC_ARROW));
                if (currentBaseSize != lastCursorBaseSize_ ||
                    currentAnimated != animatedScheme_ ||
                    curSnap.fingerprint_sha256 != origArrowSnap_.fingerprint_sha256) {
                    lastAppliedCacheKey_.clear();
                    RefreshOriginalArrow();
                    cache_.Clear();
                }
            }
            // Fast re-apply when pointer leaves FloatingDock menu back onto target Moonlight client rect.
            if (leaseActive_ && !lastAppliedCacheKey_.empty() && IsReady()) {
                const UINT winDpi = targetHwnd_ ? ::GetDpiForWindow(targetHwnd_) : 96;
                const int currentDpi = static_cast<int>(winDpi ? winDpi : 96);
                const int currentBaseSize = sundeck::cursor::ReadWindowsCursorBaseSize();
                if (currentDpi != lastAppliedDpi_ || currentBaseSize != lastAppliedBaseSize_) {
                    lastAppliedCacheKey_.clear();
                    lastAppliedDpi_ = 0;
                    lastAppliedBaseSize_ = 0;
                    return;
                }
                const auto iso = BuildIsolationInputsLocked(leaseId_, leaseEpoch_);
                if (!sundeck::cursor::CanApplyLocalCursor(iso)) {
                    return;
                }
                if (sundeck::cursor::IsAnimatedArrowCursorScheme()) {
                    lastAppliedCacheKey_.clear();
                    lastAppliedDpi_ = 0;
                    lastAppliedBaseSize_ = 0;
                    RefreshOriginalArrow();
                    cache_.Clear();
                    return;
                }
                if (CachedCursorEntry* entry = cache_.Find(lastAppliedCacheKey_);
                    entry && entry->master && !entry->fingerprint.empty()) {
                    if (HCURSOR copy = ::CopyIcon(entry->master)) {
                        const bool wasSwapped = isSwapped_;
                        if (!wasSwapped && !WriteSwappedFlag()) {
                            ::DestroyIcon(copy);
                            return;
                        }
                        if (::SetSystemCursor(copy, OCR_NORMAL)) {
                            const auto applied = sundeck::cursor::DescribeCursorHandle(::LoadCursorW(nullptr, IDC_ARROW));
                            if (applied.valid && !applied.fingerprint_sha256.empty()) {
                                isSwapped_ = true;
                                lastAppliedFingerprint_ = applied.fingerprint_sha256;
                            } else {
                                RestoreDirectFallbackLocked();
                            }
                        } else {
                            ::DestroyIcon(copy);
                            if (!wasSwapped) ClearSwappedFlag();
                        }
                    }
                }
            }
            return;
        }
        if (!IsPointerStrictlyInsideTarget()) {
            RestoreLockedIfSwapped();
        }
    }

    void OnParentExited() {
        std::lock_guard lock(mutex_);
        leaseActive_ = false;
        lastAppliedCacheKey_.clear();
        RestoreOrSystemResetLocked();
        shouldExit_.store(true);
    }

    void OnSettingsChanged() {
        std::lock_guard lock(mutex_);
        if (!isSwapped_) {
            RefreshOriginalArrow();
            cache_.Clear();
        }
    }

    bool ShouldExit() const noexcept { return shouldExit_.load(); }

private:
    void RefreshOriginalArrow() {
        lastCursorBaseSize_ = sundeck::cursor::ReadWindowsCursorBaseSize();
        lastSchemeCheck_ = SteadyClock::now();
        animatedScheme_ = sundeck::cursor::IsAnimatedArrowCursorScheme();
        if (savedOrigArrow_) {
            ::DestroyIcon(savedOrigArrow_);
            savedOrigArrow_ = nullptr;
        }
        origArrowSnap_ = {};
        if (animatedScheme_) return;

        HCURSOR sysArrow = ::LoadCursorW(nullptr, IDC_ARROW);
        if (!sysArrow) return;
        savedOrigArrow_ = ::CopyIcon(sysArrow);
        origArrowSnap_ = sundeck::cursor::DescribeCursorHandle(savedOrigArrow_);
    }

    sundeck::cursor::IsolationInputs BuildIsolationInputsLocked(
        const std::string& incomingLeaseId,
        std::int64_t incomingLeaseEpoch) const {
        sundeck::cursor::IsolationInputs in;
        in.feature_enabled = true;
        in.lease_active = leaseActive_;
        in.helper_ready = IsReady();
        in.active_lease_id = leaseId_;
        in.active_lease_epoch = leaseEpoch_;
        in.incoming_lease_id = incomingLeaseId;
        in.incoming_lease_epoch = incomingLeaseEpoch;
        if (!targetHwnd_ || !::IsWindow(targetHwnd_)) return in;

        const HWND fg = ::GetForegroundWindow();
        in.target_window_foreground = (fg == targetHwnd_);
        in.dock_window_foreground = (dockHwnd_ && ::IsWindow(dockHwnd_) && fg == dockHwnd_);
        in.target_window_visible = (::IsWindowVisible(targetHwnd_) != FALSE && !::IsIconic(targetHwnd_));

        CURSORINFO ci{};
        ci.cbSize = sizeof(ci);
        if (!::GetCursorInfo(&ci) || (ci.flags & CURSOR_SHOWING) == 0 || !ci.hCursor) {
            return in;
        }
        in.cursor_showing = true;

        HWND hit = ::WindowFromPoint(ci.ptScreenPos);
        if (hit) {
            in.point_over_floating_dock = (dockHwnd_ && (hit == dockHwnd_ || ::IsChild(dockHwnd_, hit)));
            in.point_hits_target_window = (hit == targetHwnd_ || ::IsChild(targetHwnd_, hit));
        }

        RECT client{};
        if (::GetClientRect(targetHwnd_, &client)) {
            POINT tl{client.left, client.top};
            POINT br{client.right, client.bottom};
            ::ClientToScreen(targetHwnd_, &tl);
            ::ClientToScreen(targetHwnd_, &br);
            in.point_inside_target_client_rect =
                ci.ptScreenPos.x >= tl.x && ci.ptScreenPos.x < br.x &&
                ci.ptScreenPos.y >= tl.y && ci.ptScreenPos.y < br.y;
        }

        if (isSwapped_) {
            in.cursor_slot_is_arrow = true;
        } else if (origArrowSnap_.valid) {
            const auto cur = sundeck::cursor::DescribeCursorHandle(ci.hCursor);
            in.cursor_slot_is_arrow = cur.valid && cur.fingerprint_sha256 == origArrowSnap_.fingerprint_sha256;
        }
        return in;
    }

    bool IsPointerStrictlyInsideTarget() const {
        if (!leaseActive_ || !targetHwnd_ || !::IsWindow(targetHwnd_)) return false;
        const HWND fg = ::GetForegroundWindow();
        const bool dockFocused = dockHwnd_ && ::IsWindow(dockHwnd_) && fg == dockHwnd_ &&
                                 ::IsWindowVisible(targetHwnd_) && !::IsIconic(targetHwnd_);
        if (fg != targetHwnd_ && !dockFocused) return false;
        CURSORINFO ci{};
        ci.cbSize = sizeof(ci);
        if (!::GetCursorInfo(&ci) || (ci.flags & CURSOR_SHOWING) == 0) return false;

        HWND hit = ::WindowFromPoint(ci.ptScreenPos);
        if (!hit) return false;
        if (dockHwnd_ && (hit == dockHwnd_ || ::IsChild(dockHwnd_, hit))) return false;
        if (hit != targetHwnd_ && !::IsChild(targetHwnd_, hit)) return false;

        RECT client{};
        if (!::GetClientRect(targetHwnd_, &client)) return false;
        POINT tl{client.left, client.top};
        POINT br{client.right, client.bottom};
        ::ClientToScreen(targetHwnd_, &tl);
        ::ClientToScreen(targetHwnd_, &br);
        return ci.ptScreenPos.x >= tl.x && ci.ptScreenPos.x < br.x &&
               ci.ptScreenPos.y >= tl.y && ci.ptScreenPos.y < br.y;
    }

    bool IsCursorSlotArrowForInitialTakeover() const {
        if (!origArrowSnap_.valid) return false;
        CURSORINFO ci{};
        ci.cbSize = sizeof(ci);
        if (!::GetCursorInfo(&ci) || (ci.flags & CURSOR_SHOWING) == 0 || !ci.hCursor) return false;
        if (isSwapped_) return true;
        const auto cur = sundeck::cursor::DescribeCursorHandle(ci.hCursor);
        return cur.valid && cur.fingerprint_sha256 == origArrowSnap_.fingerprint_sha256;
    }

    enum class RestoreOutcome { NotSwapped, Restored, UserChangedTheme, RetryableFailure };

    void RestoreDirectFallbackLocked() {
        bool restored = false;
        if (savedOrigArrow_) {
            if (HCURSOR copy = ::CopyIcon(savedOrigArrow_)) {
                if (::SetSystemCursor(copy, OCR_NORMAL)) {
                    restored = true;
                } else {
                    ::DestroyIcon(copy);
                }
            }
        }
        if (!restored) {
            restored = (::SystemParametersInfoW(SPI_SETCURSORS, 0, nullptr, 0) != FALSE);
        }
        if (restored) {
            isSwapped_ = false;
            lastAppliedFingerprint_.clear();
            ClearSwappedFlag();
        }
    }

    void RestoreOrSystemResetLocked() {
        if (RestoreLockedIfSwapped() == RestoreOutcome::RetryableFailure) {
            if (::SystemParametersInfoW(SPI_SETCURSORS, 0, nullptr, 0) != FALSE) {
                isSwapped_ = false;
                lastAppliedFingerprint_.clear();
                ClearSwappedFlag();
            }
        }
    }

    RestoreOutcome RestoreLockedIfSwapped() {
        if (!isSwapped_) {
            ClearSwappedFlag();
            return RestoreOutcome::NotSwapped;
        }
        if (!savedOrigArrow_) {
            return RestoreOutcome::RetryableFailure;
        }
        const auto current = sundeck::cursor::DescribeCursorHandle(::LoadCursorW(nullptr, IDC_ARROW));
        if (!current.valid || lastAppliedFingerprint_.empty()) {
            return RestoreOutcome::RetryableFailure;
        }
        // Never overwrite a user theme change.
        if (current.fingerprint_sha256 != lastAppliedFingerprint_) {
            isSwapped_ = false;
            lastAppliedFingerprint_.clear();
            lastAppliedCacheKey_.clear();
            ClearSwappedFlag();
            RefreshOriginalArrow();
            cache_.Clear();
            return RestoreOutcome::UserChangedTheme;
        }
        HCURSOR copy = ::CopyIcon(savedOrigArrow_);
        if (!copy) {
            return RestoreOutcome::RetryableFailure;
        }
        if (!::SetSystemCursor(copy, OCR_NORMAL)) {
            ::DestroyIcon(copy);
            return RestoreOutcome::RetryableFailure;
        }
        isSwapped_ = false;
        lastAppliedFingerprint_.clear();
        ClearSwappedFlag();
        return RestoreOutcome::Restored;
    }

    nlohmann::json HandleApplyShape(const nlohmann::json& cmd) {
        std::lock_guard lock(mutex_);
        if (!IsReady()) return {{"ok", false}, {"error", "helper_not_ready"}};
        const std::string leaseId = cmd.value("lease_id", std::string{});
        const std::int64_t leaseEpoch = cmd.value("lease_epoch", std::int64_t{0});
        const std::string hash = cmd.value("hash_sha256", std::string{});

        if (leaseId != leaseId_ || leaseEpoch != leaseEpoch_ || !leaseActive_) {
            return {{"ok", false}, {"error", "stale_lease"}};
        }
        const auto iso = BuildIsolationInputsLocked(leaseId, leaseEpoch);
        if (!sundeck::cursor::CanApplyLocalCursor(iso)) {
            if (!iso.point_hits_target_window || !iso.point_inside_target_client_rect ||
                iso.point_over_floating_dock ||
                !(iso.target_window_foreground || (iso.dock_window_foreground && iso.target_window_visible)) ||
                !iso.cursor_showing) {
                lastAppliedCacheKey_.clear();
                lastAppliedDpi_ = 0;
                lastAppliedBaseSize_ = 0;
                (void)RestoreLockedIfSwapped();
                return {{"ok", false}, {"error", "outside_target"}};
            }
            if (!isSwapped_ && !iso.cursor_slot_is_arrow) {
                lastAppliedCacheKey_.clear();
                lastAppliedDpi_ = 0;
                lastAppliedBaseSize_ = 0;
                return {{"ok", false}, {"error", "not_arrow_slot"}};
            }
            return {{"ok", false}, {"error", "stale_lease"}};
        }
        if (isSwapped_) {
            const auto current = sundeck::cursor::DescribeCursorHandle(::LoadCursorW(nullptr, IDC_ARROW));
            if (!current.valid || lastAppliedFingerprint_.empty()) {
                // Transient read failure: never relinquish ownership or overwrite savedOrigArrow_.
                return {{"ok", false}, {"error", "fingerprint_failed"}};
            }
            if (current.fingerprint_sha256 != lastAppliedFingerprint_) {
                // Confirmed external theme change while swapped: relinquish ownership without overwriting.
                isSwapped_ = false;
                lastAppliedFingerprint_.clear();
                lastAppliedCacheKey_.clear();
                lastAppliedDpi_ = 0;
                lastAppliedBaseSize_ = 0;
                ClearSwappedFlag();
                RefreshOriginalArrow();
                cache_.Clear();
                return {{"ok", false}, {"error", "theme_changed"}};
            }
        } else {
            if (sundeck::cursor::IsAnimatedArrowCursorScheme()) {
                lastAppliedCacheKey_.clear();
                lastAppliedDpi_ = 0;
                lastAppliedBaseSize_ = 0;
                RefreshOriginalArrow();
                cache_.Clear();
                return {{"ok", false}, {"error", "helper_not_ready"}};
            }
        }

        const UINT winDpi = targetHwnd_ ? ::GetDpiForWindow(targetHwnd_) : 96;
        const int dpi = static_cast<int>(winDpi ? winDpi : 96);
        const int baseSize = sundeck::cursor::ReadWindowsCursorBaseSize();
        const int metaW = cmd.value("width", 0);
        const int metaH = cmd.value("height", 0);
        const double metaHx = cmd.value("hotspot_x", 0.0);
        const double metaHy = cmd.value("hotspot_y", 0.0);
        const double metaScale = cmd.value("mac_backing_scale", 2.0);
        const std::string cacheKey = hash + "|" + std::to_string(dpi) + "|" + std::to_string(baseSize) + "|" +
            std::to_string(metaW) + "x" + std::to_string(metaH) + "|" +
            std::to_string(static_cast<int>(metaHx * 100.0)) + "," + std::to_string(static_cast<int>(metaHy * 100.0)) + "|" +
            std::to_string(static_cast<int>(metaScale * 100.0));

        CachedCursorEntry* entry = cache_.Find(cacheKey);
        if (!entry) {
            if (!cmd.contains("bitmap_deflate_base64") || !cmd.at("bitmap_deflate_base64").is_string()) {
                return {{"ok", false}, {"error", "cache_miss"}, {"hash_sha256", hash}};
            }
            const std::string fmtStr = cmd.value("pixel_format", std::string{"rgba8_premul"});
            const auto fmt = (fmtStr == "bgra8_premul") ? sundeck::cursor::PixelFormat::Bgra8Premul
                                                        : sundeck::cursor::PixelFormat::Rgba8Premul;
            const auto b64 = cmd.at("bitmap_deflate_base64").get<std::string>();
            constexpr std::size_t kMaxCompressedBytes = (sundeck::cursor::kMaxCursorDeflateBase64Chars / 4) * 3;
            const auto compressed = sundeck::cursor::DecodeBase64Strict(b64, kMaxCompressedBytes);
            if (!compressed || metaW < 1 || metaH < 1 || metaW > 128 || metaH > 128) {
                return {{"ok", false}, {"error", "invalid_bitmap"}};
            }
            const std::size_t expectedBytes = static_cast<std::size_t>(metaW) * static_cast<std::size_t>(metaH) * 4;
            const auto raw = sundeck::cursor::InflateRawDeflate(*compressed, expectedBytes, sundeck::cursor::kMaxCursorDecompressedBytes);
            if (!raw) {
                return {{"ok", false}, {"error", "deflate_failed"}};
            }

            const auto scaled = sundeck::cursor::BuildWindowsCursorBitmap(
                *raw, metaW, metaH, metaHx, metaHy, fmt, metaScale, dpi, baseSize);
            HCURSOR master = sundeck::cursor::CreateCursorFromBitmap(scaled);
            if (!master) {
                return {{"ok", false}, {"error", "create_cursor_failed"}};
            }
            const auto snap = sundeck::cursor::DescribeCursorHandle(master);
            if (!snap.valid || snap.fingerprint_sha256.empty()) {
                ::DestroyIcon(master);
                return {{"ok", false}, {"error", "fingerprint_failed"}};
            }
            CachedCursorEntry created{master, snap.fingerprint_sha256, scaled.width, scaled.height};
            cache_.Put(cacheKey, created);
            entry = cache_.Find(cacheKey);
        }

        if (!entry || !entry->master || entry->fingerprint.empty()) {
            return {{"ok", false}, {"error", "cache_entry_invalid"}};
        }
        HCURSOR copy = ::CopyIcon(entry->master);
        if (!copy) return {{"ok", false}, {"error", "copy_icon_failed"}};
        const bool wasSwapped = isSwapped_;
        if (!wasSwapped && !WriteSwappedFlag()) {
            ::DestroyIcon(copy);
            return {{"ok", false}, {"error", "swapped_flag_failed"}};
        }
        if (!::SetSystemCursor(copy, OCR_NORMAL)) {
            ::DestroyIcon(copy);
            if (!wasSwapped) ClearSwappedFlag();
            return {{"ok", false}, {"error", "set_system_cursor_failed"}};
        }
        // Record the post-SetSystemCursor fingerprint because Windows may normalize non-standard
        // cursor dimensions/bitmaps inside OCR_NORMAL; using master's pre-apply fingerprint caused
        // RestoreLockedIfSwapped() to misclassify our own cursor as a user theme change.
        const auto applied = sundeck::cursor::DescribeCursorHandle(::LoadCursorW(nullptr, IDC_ARROW));
        if (!applied.valid || applied.fingerprint_sha256.empty()) {
            RestoreDirectFallbackLocked();
            return {{"ok", false}, {"error", "applied_fingerprint_failed"}};
        }
        isSwapped_ = true;
        lastAppliedFingerprint_ = applied.fingerprint_sha256;
        lastAppliedCacheKey_ = cacheKey;
        lastAppliedDpi_ = dpi;
        lastAppliedBaseSize_ = baseSize;
        return {{"ok", true}, {"swapped", true}, {"hash_sha256", hash}};
    }

    nlohmann::json BuildStatusJson() const {
        CURSORINFO ci{};
        ci.cbSize = sizeof(ci);
        const bool ciOk = ::GetCursorInfo(&ci) != FALSE;
        const bool showing = ciOk && ((ci.flags & CURSOR_SHOWING) != 0);
        return {
            {"ok", IsReady()},
            {"ready", IsReady()},
            {"animated_scheme", animatedScheme_},
            {"swapped", isSwapped_},
            {"cursor_showing", showing},
            {"cursor_slot_is_arrow", IsCursorSlotArrowForInitialTakeover()},
            {"inside_target", IsPointerStrictlyInsideTarget()}
        };
    }

    DWORD parentPid_ = 0;
    std::atomic<SteadyClock::time_point> lastHeartbeat_{SteadyClock::now()};
    std::atomic<bool> shouldExit_{false};
    mutable std::mutex mutex_;
    HCURSOR savedOrigArrow_ = nullptr;
    sundeck::cursor::CursorHandleSnapshot origArrowSnap_;
    bool animatedScheme_ = false;
    int lastCursorBaseSize_ = 32;
    SteadyClock::time_point lastSchemeCheck_{SteadyClock::now()};
    bool isSwapped_ = false;
    std::string lastAppliedFingerprint_;
    std::string lastAppliedCacheKey_;
    int lastAppliedDpi_ = 0;
    int lastAppliedBaseSize_ = 0;
    HWND targetHwnd_ = nullptr;
    HWND dockHwnd_ = nullptr;
    std::string leaseId_;
    std::int64_t leaseEpoch_ = 0;
    bool leaseActive_ = false;
    sundeck::cursor::CursorLruCache<std::string, CachedCursorEntry> cache_;
};

}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    int argc = 0;
    LPWSTR* argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
    if (!argv || argc < 3) {
        if (argv) ::LocalFree(argv);
        return 2;
    }
    const std::string pipeName = WideToUtf8(argv[1]);
    const DWORD parentPid = static_cast<DWORD>(_wtoi(argv[2]));
    ::LocalFree(argv);

    if (!sundeck::cursor::IsValidHelperPipeName(pipeName) || parentPid == 0) {
        return 2;
    }

    HANDLE parentHandle = ::OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, parentPid);
    if (!parentHandle) {
        return 3;
    }

    SECURITY_ATTRIBUTES sa{};
    PSECURITY_DESCRIPTOR sd = nullptr;
    if (!BuildCurrentUserPipeSecurity(sa, sd)) {
        ::CloseHandle(parentHandle);
        return 4;
    }

    const std::wstring widePipe = Utf8ToWide(pipeName);
    HANDLE pipe = ::CreateNamedPipeW(
        widePipe.c_str(),
        PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
        1,
        static_cast<DWORD>(sundeck::cursor::kMaxHelperPipeFrameBytes),
        static_cast<DWORD>(sundeck::cursor::kMaxHelperPipeFrameBytes),
        0,
        &sa);
    ::LocalFree(sd);
    if (pipe == INVALID_HANDLE_VALUE) {
        ::CloseHandle(parentHandle);
        return 5;
    }

    HANDLE cancelEvent = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
    HelperState state(parentPid);

    std::thread parentWatcher([&] {
        HANDLE waits[2] = {parentHandle, cancelEvent};
        const DWORD w = ::WaitForMultipleObjects(2, waits, FALSE, INFINITE);
        if (w == WAIT_OBJECT_0) {
            state.OnParentExited();
            ::SetEvent(cancelEvent);
        }
    });

    std::thread boundaryThread([&] {
        while (!state.ShouldExit()) {
            state.TickBoundaryAndHeartbeat();
            ::Sleep(8);
        }
    });

    // Wait for parent connection.
    OVERLAPPED connOv{};
    connOv.hEvent = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
    BOOL connected = ::ConnectNamedPipe(pipe, &connOv);
    if (!connected) {
        const DWORD err = ::GetLastError();
        if (err == ERROR_IO_PENDING) {
            HANDLE waits[2] = {connOv.hEvent, cancelEvent};
            if (::WaitForMultipleObjects(2, waits, FALSE, 5000) == WAIT_OBJECT_0) {
                DWORD dummy = 0;
                connected = ::GetOverlappedResult(pipe, &connOv, &dummy, FALSE);
            } else {
                ::CancelIoEx(pipe, &connOv);
                DWORD dummy = 0;
                (void)::GetOverlappedResult(pipe, &connOv, &dummy, TRUE);
            }
        } else if (err == ERROR_PIPE_CONNECTED) {
            connected = TRUE;
        }
    }
    ::CloseHandle(connOv.hEvent);

    ULONG clientPid = 0;
    if (connected && ::GetNamedPipeClientProcessId(pipe, &clientPid) && clientPid == parentPid) {
        while (!state.ShouldExit()) {
            std::uint32_t frameLen = 0;
            const auto headerStatus = ReadExactOverlapped(pipe, &frameLen, 4, cancelEvent, 1000);
            if (headerStatus == PipeReadStatus::Timeout) continue;
            if (headerStatus != PipeReadStatus::Ok) break;
            if (frameLen == 0 || frameLen > sundeck::cursor::kMaxHelperPipeFrameBytes) {
                break;
            }
            std::string body(frameLen, '\0');
            if (ReadExactOverlapped(pipe, body.data(), frameLen, cancelEvent, 1000) != PipeReadStatus::Ok) {
                break;
            }
            const auto parsed = nlohmann::json::parse(body, nullptr, false);
            nlohmann::json resp = parsed.is_discarded() ? nlohmann::json{{"ok", false}, {"error", "invalid_json"}}
                                                        : state.HandleCommand(parsed);
            const auto framed = sundeck::cursor::FrameHelperMessage(resp.dump());
            if (!framed.empty()) {
                WriteAllOverlapped(pipe, framed.data(), static_cast<DWORD>(framed.size()), cancelEvent, 500);
            }
        }
    }

    state.OnParentExited();
    ::SetEvent(cancelEvent);
    if (boundaryThread.joinable()) boundaryThread.join();
    if (parentWatcher.joinable()) parentWatcher.join();
    ::CloseHandle(pipe);
    ::CloseHandle(cancelEvent);
    ::CloseHandle(parentHandle);
    return 0;
}
