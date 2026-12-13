#include <windows.h>
#include <shellapi.h>

#include <algorithm>
#include <atomic>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include <nlohmann/json.hpp>

#include "clipboard/ClipboardService.hpp"
#include "hook/FocusMonitor.hpp"
#include "hook/MoonlightDetector.hpp"
#include "hook/MoonlightWindowController.hpp"
#include "logging/AsyncLogger.hpp"
#include "setup/DependencyInstaller.hpp"
#include "setup/EndpointSelector.hpp"
#include "setup/GpuCapabilityDetector.hpp"
#include "setup/LanDiscovery.hpp"
#include "setup/MoonlightConfigurator.hpp"
#include "setup/MoonlightPresetLogic.hpp"
#include "setup/TailscaleStatusParser.hpp"
#include "sync/FileDownloadReceiver.hpp"
#include "sync/FileTransferQueue.hpp"
#include "sync/LocalFileBrowser.hpp"
#include "sync/SyncHttpClient.hpp"
#include "sync/SafeJson.hpp"
#include "sync/SyncClientService.hpp"
#include "sync/SyncError.hpp"
#include "ui/AppMessages.hpp"
#include "ui/ExplorerSelection.hpp"
#include "ui/FloatingDockWindow.hpp"
#include "ui/SettingsWindow.hpp"
#include "ui/TrayController.hpp"
#include "ui/WinI18n.hpp"

namespace {

constexpr wchar_t kHiddenWindowClass[] = L"SunDeckMainWindow";
constexpr wchar_t kSingleInstanceMutex[] = L"Local\\SunDeckWinCompanion.SingleInstance";
constexpr UINT kFocusTimer = 1;
constexpr UINT kDiscoveryTimer = 2;
constexpr int kLanSunshineProbeMs = 800;
constexpr int kRemoteSunshineProbeMs = 3000;

struct HotkeySettings {
    bool enabled = false;
    bool ctrl = true;
    bool alt = true;
    bool shift = false;
    bool win = false;
    int virtualKey = 'U';
};

struct RemoteTextPayload {
    std::string text;
    std::string sha256;
    std::uint64_t clipboardEpoch;
};

struct RemoteImagePayload {
    std::vector<std::byte> bytes;
    std::string mime;
    std::string sha256;
    std::uint64_t clipboardEpoch;
};

struct AppContext {
    HINSTANCE instance = nullptr;
    HWND window = nullptr;
    UINT taskbarCreatedMsg = 0;
    sundeck::win::TrayController tray;
    std::unique_ptr<sundeck::win::SettingsWindow> settings;
    std::unique_ptr<sundeck::win::SettingsWindow> transferWindow;
    std::unique_ptr<sundeck::sync::FileTransferQueue> transferQueue;
    bool fileTransfersReady = false;
    bool transferAuthorized = false;
    std::atomic<std::uint64_t> transferEpoch = 0;
    unsigned fileTransferTaskCount = 0;
    std::string sharedFolderName;
    std::string transferNotificationJob;
    std::set<std::string> notifiedTransfers;
    nlohmann::json transferJobs = nlohmann::json::array();
    std::unique_ptr<sundeck::win::FloatingDockWindow> dock;
    std::unique_ptr<sundeck::sync::SyncClientService> sync;
    sundeck::clipboard::ClipboardService clipboard;
    std::filesystem::path settingsPath;
    std::filesystem::path moonlightPath;
    HotkeySettings hotkey;
    bool moonlightFocused = false;
    bool moonlightRunning = false;
    bool moonlightStreaming = false;
    bool moonlightMinimized = false;
    bool moonlightOptimized = false;
    bool clipboardPaused = false;
    bool dockEnabled = true;
    int dockTopOffset = sundeck::win::kDockDefaultTopOffset;
    bool dockPinnedForDialog = false;
    sundeck::win::DockMonitorMetrics dockMonitor;
    bool paired = false;
    std::string syncState = "disconnected";
    std::optional<int> rttMs;
    std::string serverName;
    std::string host;
    std::uint16_t port = 48100;
    std::string certSha256;
    std::string clientId;
    std::string activeDeviceId;
    nlohmann::json pairedDevices = nlohmann::json::array();
    std::string pairingResult;
    bool deviceChanging = false;
    std::uint64_t deviceGeneration = 0;
    nlohmann::json legacyLicenses = nlohmann::json::array();
    std::string inboxPath;
    std::string lastError;
    std::string lastErrorCode;
    unsigned openLicenseRequest = 0;
    unsigned openDashboardRequest = 0;
    std::string themePreference;
    bool onboardingCompleted = false;
    std::optional<bool> onboardingSunshineReachable;
    bool onboardingProbeInFlight = false;
    std::thread onboardingProbeWorker;
    bool macScanInFlight = false;
    std::thread macScanWorker;
    std::string qualityPreset = "office";
    std::string refreshPolicy = "auto_high";
    bool vsyncOverride = false;
    bool framePacingOverride = false;
    std::string connectionRoute = "unknown";
    std::string routeTier = "unknown";
    std::string tailscaleRelay;
    std::string activeStreamRoute;
    std::string activeStreamRouteTier;
    int activeStreamTargetHz = 0;
    bool picturePreviouslyConfirmed = false;
    bool activePictureObserved = false;

    [[nodiscard]] bool ShouldShowDock() const;
    bool lanReturnAvailable = false;
    std::uint32_t moonlightPacketSize = 0;
    std::optional<sundeck::setup::TailscaleSnapshot> lastTailscaleSnapshot;
    nlohmann::json networkProfile = nullptr;
    sundeck::setup::MonitorMetrics monitorMetrics{};
    sundeck::setup::GpuDecodeCapability gpuCapability{};
    bool moonlightBackupExists = false;
    bool moonlightPresetApplied = false;
    bool moonlightPresetDegraded420 = false;
    bool reconnectPending = false;
    std::string moonlightInstallStatus = "idle";
    std::string moonlightInstallMessage;
    std::string tailscaleInstallStatus = "idle";
    std::optional<std::string> tailscaleThreeState;
    std::string tailscaleMatchedHost;
    std::string tailscaleMatchedName;
    std::string tailscaleInstallMessage;
    bool streamLaunching = false;
    std::string streamStatusMessage;
    std::string companionSessionStatus;
    std::vector<sundeck::setup::DiscoveredMacHost> discoveredLanMacs;
    sundeck::setup::LanDiscovery lanDiscovery;
    std::atomic<bool> shuttingDown = false;
    std::mutex workersMutex;
    std::vector<std::thread> setupWorkers;
    nlohmann::json lastClipboard = nullptr;
    nlohmann::json uploads = nlohmann::json::array();
    nlohmann::json downloads = nlohmann::json::array();
    nlohmann::json remoteState = nullptr;
    nlohmann::json remoteControlFeedback = nullptr;
    nlohmann::json license = {
        {"status", "unknown"},
        {"tier", "unknown"},
        {"perpetual", false},
        {"expires_at", nullptr},
        {"connection_generation", 0},
        {"capabilities", {
            {"dynamic_hidpi", false},
            {"uu_office_keymap", false},
            {"clipboard_image", false},
            {"file_upload", false},
            {"file_download", false}
        }}
    };
    nlohmann::json licenseFeedback = nullptr;

    [[nodiscard]] nlohmann::json BuildStateJson() const;
};

AppContext* g_ctx = nullptr;

std::filesystem::path LocalAppDataSunDeck() {
    wchar_t base[MAX_PATH] = {};
    if (::GetEnvironmentVariableW(L"LOCALAPPDATA", base, MAX_PATH) == 0) {
        return std::filesystem::path(L"C:\\SunDeck");
    }
    return std::filesystem::path(base) / L"SunDeck";
}

std::wstring Utf8ToWide(std::string_view utf8) {
    const int length = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                                             nullptr, 0);
    std::wstring result(static_cast<std::size_t>(length > 0 ? length : 0), L'\0');
    if (length > 0) {
        ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                              result.data(), length);
    }
    return result;
}

std::string PathToUtf8(const std::filesystem::path& path) {
    const auto value = path.u8string();
    return std::string(value.begin(), value.end());
}

std::string KeyName(int virtualKey) {
    if ((virtualKey >= 'A' && virtualKey <= 'Z') || (virtualKey >= '0' && virtualKey <= '9')) {
        return std::string(1, static_cast<char>(virtualKey));
    }
    if (virtualKey >= VK_F1 && virtualKey <= VK_F24) return "F" + std::to_string(virtualKey - VK_F1 + 1);
    switch (virtualKey) {
        case VK_SPACE: return "Space";
        case VK_TAB: return "Tab";
        case VK_RETURN: return "Enter";
        case VK_DELETE: return "Delete";
        case VK_INSERT: return "Insert";
        case VK_HOME: return "Home";
        case VK_END: return "End";
        case VK_PRIOR: return "PageUp";
        case VK_NEXT: return "PageDown";
        default: return {};
    }
}

int VirtualKeyFromName(std::string key) {
    if (key.size() == 1) {
        const char c = key[0];
        if (c >= 'a' && c <= 'z') return c - 'a' + 'A';
        if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) return c;
    }
    if (key.size() >= 2 && key.size() <= 3 && key[0] == 'F') {
        const int number = std::atoi(key.c_str() + 1);
        if (number >= 1 && number <= 24) return VK_F1 + number - 1;
    }
    if (key == "Space") return VK_SPACE;
    if (key == "Tab") return VK_TAB;
    if (key == "Enter") return VK_RETURN;
    if (key == "Delete") return VK_DELETE;
    if (key == "Insert") return VK_INSERT;
    if (key == "Home") return VK_HOME;
    if (key == "End") return VK_END;
    if (key == "PageUp") return VK_PRIOR;
    if (key == "PageDown") return VK_NEXT;
    return 0;
}

std::string HotkeyLabel(const HotkeySettings& hotkey) {
    std::string label;
    if (hotkey.ctrl) label += "Ctrl+";
    if (hotkey.alt) label += "Alt+";
    if (hotkey.shift) label += "Shift+";
    if (hotkey.win) label += "Win+";
    label += KeyName(hotkey.virtualKey);
    return label;
}

void OpenSettingsNow(AppContext& ctx);
void PostMainTask(AppContext& ctx, std::function<void()> task);
void RefreshUi(AppContext& ctx);
void SpawnSetupWorker(AppContext& ctx, std::function<void()> work);

using sundeck::sync::FileTransferQueue;
using sundeck::sync::TransferAccess;
using sundeck::sync::TransferConflict;
using sundeck::sync::TransferDirection;
using sundeck::sync::TransferJob;
using sundeck::sync::TransferState;

std::string ParentPath(const std::string& path) {
    const auto slash = path.rfind('/');
    return slash == std::string::npos ? std::string{} : path.substr(0, slash);
}

std::string LeafName(const std::string& path) {
    const auto slash = path.rfind('/');
    return slash == std::string::npos ? path : path.substr(slash + 1);
}

std::string JoinPath(const std::string& parent, const std::string& name) {
    return parent.empty() ? name : parent + "/" + name;
}

nlohmann::json BuildTransferState(const AppContext& ctx) {
    const auto remote = ctx.paired && ctx.syncState == "connected";
    const auto* capabilities = sundeck::sync::JsonObjectOrNull(ctx.remoteState, "capabilities");
    const auto maximum = sundeck::sync::kFsMaxFileBytes;
    const auto up = capabilities ? sundeck::sync::JsonUint64(*capabilities, "max_upload_file_bytes", maximum) : maximum;
    const auto down = capabilities ? sundeck::sync::JsonUint64(*capabilities, "max_download_file_bytes", maximum) : maximum;
    return {{"type", "transfer_state"}, {"mac_name", ctx.serverName}, {"remote_ready", remote},
            {"scope", std::to_string(ctx.transferEpoch.load())}, {"jobs", ctx.transferJobs},
            {"notification_job", ctx.transferNotificationJob}, {"upload_limit", std::min(maximum, up)},
            {"download_limit", std::min(maximum, down)}};
}

TransferAccess CurrentTransferAccess(const AppContext& ctx) {
    if (!ctx.paired || ctx.syncState != "connected" || !ctx.transferAuthorized) return TransferAccess::Revoked;
    const auto tier = sundeck::sync::JsonString(ctx.license, "tier", "unknown");
    if (tier == "expired") return TransferAccess::Expired;
    return (tier == "trial" || tier == "pro") ? TransferAccess::Available : TransferAccess::Revoked;
}

void NotifyTransferScopeChanged(AppContext& ctx) {
    ++ctx.transferEpoch;
    ctx.transferAuthorized = false;
    ctx.sharedFolderName.clear();
    ctx.transferNotificationJob.clear();
    if (ctx.transferQueue) ctx.transferQueue->SetAccess(TransferAccess::Revoked);
    if (ctx.transferWindow) ctx.transferWindow->PushState(BuildTransferState(ctx));

    if (!ctx.fileTransfersReady || !ctx.sync || !ctx.paired || ctx.syncState != "connected") return;
    const auto credentials = ctx.sync->CurrentCredentialsCopy();
    if (!credentials) return;
    const auto epoch = ctx.transferEpoch.load();
    SpawnSetupWorker(ctx, [&ctx, credentials = *credentials, epoch] {
        std::string name;
        try {
            const auto roots = sundeck::sync::SyncHttpClient().FsRoots(credentials, [&] {
                return !ctx.shuttingDown && ctx.transferEpoch == epoch;
            });
            if (!roots.empty()) name = roots.front().name;
        } catch (...) {}
        PostMainTask(ctx, [&ctx, epoch, name = std::move(name)] {
            if (ctx.transferEpoch != epoch) return;
            ctx.sharedFolderName = name;
            ctx.transferAuthorized = !name.empty();
            if (ctx.transferQueue) ctx.transferQueue->SetAccess(CurrentTransferAccess(ctx));
            RefreshUi(ctx);
        });
    });
}

sundeck::sync::TransferResult RunFileTransfer(AppContext& ctx, const TransferJob& job,
                                             const sundeck::sync::TransferControl& control) {
    using namespace sundeck::sync;
    const auto credentials = ctx.sync ? ctx.sync->CurrentCredentialsCopy() : std::nullopt;
    if (!credentials || credentials->server_id != job.serverId || ctx.sync->DeviceGeneration() != job.deviceGeneration)
        throw SyncError("FS_PATH_FORBIDDEN", "The selected Mac changed.");
    const auto current = [&] {
        control.Checkpoint();
        return !ctx.shuttingDown && ctx.sync->DeviceGeneration() == job.deviceGeneration;
    };
    if (!current()) throw SyncError("FS_PATH_FORBIDDEN", "File access has changed.");
    SyncHttpClient client;
    const auto lease = LocalFsOpenDirectory(job.localRoot, job.direction == TransferDirection::Upload
        ? ParentPath(job.localPath) : job.localPath);
    if (job.direction == TransferDirection::Upload) {
        if (!job.conflictReviewed) {
            try {
                const auto found = client.FsStatBatch(*credentials, job.remoteRoot, {job.remotePath}, current);
                if (!found.empty()) throw SyncError("FS_CONFLICT", "That Mac name is already in use.");
            } catch (const SyncError& error) {
                if (error.code != "FS_PATH_FORBIDDEN") throw;
                // A missing target falls through to the server's no-clobber commit.
            }
        }
        FsUploadRequest request{};
        request.rootId = job.remoteRoot;
        request.path = job.remotePath;
        request.transferId = job.id;
        request.sizeBytes = job.sizeBytes;
        request.maxBytes = kFsMaxFileBytes;
        request.conflict = job.conflict;
        request.overwriteRevision = job.overwriteRevision;
        request.requireAbsent = !job.conflictReviewed;
        const auto receipt = client.FsUpload(*credentials, request, lease.path() / PathFromUtf8(LeafName(job.localPath)),
                                             control, job.localRevision);
        return {receipt.path, std::nullopt};
    }
    const auto cleaned = SanitizeWindowsFilename(LeafName(job.remotePath));
    if (!job.conflictReviewed && std::filesystem::exists(lease.path() / PathFromUtf8(cleaned)))
        throw SyncError("FS_CONFLICT", "That Windows name is already in use.");
    FsDownloadRequest request{};
    request.rootId = job.remoteRoot;
    request.path = job.remotePath;
    request.revision = job.remoteRevision;
    request.sizeBytes = job.sizeBytes;
    request.maxBytes = kFsMaxFileBytes;
    request.conflict = job.conflict;
    request.requireAbsent = !job.conflictReviewed;
    const auto destination = client.FsDownload(*credentials, request, lease.path(), control);
    return {job.remotePath, destination};
}

void TransferReply(AppContext& ctx, const std::string& requestId, nlohmann::json value, const std::string& code = {}) {
    if (!ctx.transferWindow) return;
    ctx.transferWindow->PushState({{"type", "transfer_reply"}, {"request_id", requestId},
                                   {"ok", code.empty()}, {"result", std::move(value)}, {"code", code}});
}

void HandleTransferCommand(AppContext& ctx, const nlohmann::json& message) {
    using namespace sundeck::sync;
    const auto type = JsonString(message, "type");
    const auto requestId = JsonString(message, "request_id");
    if (!IsFsUuid(requestId) || !ctx.fileTransfersReady || !ctx.transferQueue) return;
    try {
        if (type == "transfer_roots" || type == "transfer_list" || type == "transfer_mkdir") {
            const auto side = JsonString(message, "side");
            const auto root = JsonString(message, "root");
            const auto path = JsonString(message, "path");
            const auto name = JsonString(message, "name");
            const auto hidden = JsonBool(message, "show_hidden", false);
            const auto epoch = ctx.transferEpoch.load();
            const auto credentials = ctx.sync->CurrentCredentialsCopy();
            const bool remote = side == "mac";
            if (side != "local" && !remote) throw SyncError("PROTO_BAD_REQUEST", "Unknown browse pane.");
            if (remote && (!credentials || ctx.syncState != "connected" ||
                           JsonString(message, "scope") != std::to_string(epoch)))
                throw SyncError("FS_PATH_FORBIDDEN", "The selected Mac changed.");
            if (type == "transfer_mkdir" && (!IsFsPath(name) || name.find('/') != std::string::npos))
                throw SyncError("FS_PATH_FORBIDDEN", "Enter a single folder name.");
            SpawnSetupWorker(ctx, [&ctx, type, requestId, root, path, name, hidden, epoch, remote, credentials] {
                auto result = nlohmann::json::array();
                std::string code;
                try {
                    const auto current = [&] { return !ctx.shuttingDown && ctx.transferEpoch == epoch; };
                    SyncHttpClient http;
                    if (type == "transfer_roots") {
                        const auto roots = remote ? http.FsRoots(*credentials, current) : LocalFsRoots();
                        for (const auto& row : roots) result.push_back({{"id", row.id}, {"name", row.name}});
                    } else if (type == "transfer_list") {
                        const auto add = [&](const auto& entry) {
                            result.push_back({{"path", entry.path}, {"kind", entry.kind == FsKind::File ? "file" : "directory"},
                                              {"sizeBytes", entry.sizeBytes}, {"modifiedAt", entry.modifiedAt}, {"revision", entry.revision}});
                        };
                        if (remote) {
                            for (const auto& entry : http.FsList(*credentials, root, path, hidden, current)) add(entry);
                        } else {
                            for (const auto& entry : LocalFsList(root, path, hidden)) add(entry);
                        }
                    } else if (remote) {
                        (void)http.FsMkdir(*credentials, root, JoinPath(path, name), current);
                    } else {
                        LocalFsMkdir(root, path, name);
                    }
                } catch (const SyncError& error) {
                    code = error.code;
                } catch (...) {
                    code = "FILE_IO_ERROR";
                }
                PostMainTask(ctx, [&ctx, requestId, epoch, remote, result = std::move(result), code] {
                    if (remote && epoch != ctx.transferEpoch) {
                        TransferReply(ctx, requestId, nullptr, "FS_PATH_FORBIDDEN");
                    } else {
                        TransferReply(ctx, requestId, result, code);
                    }
                });
            });
            return;
        }

        auto& queue = *ctx.transferQueue;
        const auto id = JsonString(message, "id");
        bool applied = true;
        if (type == "transfer_enqueue") {
            if (JsonString(message, "scope") != std::to_string(ctx.transferEpoch.load()) ||
                CurrentTransferAccess(ctx) != TransferAccess::Available)
                throw SyncError("FS_PATH_FORBIDDEN", "The shared folder changed.");
            const auto& selection = message.at("selection");
            const auto direction = JsonString(selection, "direction");
            if (direction != "upload" && direction != "download")
                throw SyncError("PROTO_BAD_REQUEST", "Unknown file direction.");
            const bool upload = direction == "upload";
            const auto& source = selection.at("source");
            const auto& destination = selection.at("destination");
            const auto sourceRoot = JsonString(source.at("root"), "id");
            const auto destinationRoot = JsonString(destination.at("root"), "id");
            const auto sourcePath = JsonString(source, "path");
            const auto destinationPath = JsonString(destination, "path");
            const auto& entries = selection.at("entries");
            if (!entries.is_array() || entries.empty() || entries.size() > 128 ||
                (!sourcePath.empty() && !IsFsPath(sourcePath)) ||
                (!destinationPath.empty() && !IsFsPath(destinationPath)))
                throw SyncError("FS_PATH_FORBIDDEN", "Review file selection.");
            if (!IsFsUuid(upload ? destinationRoot : sourceRoot))
                throw SyncError("FS_PATH_FORBIDDEN", "Review the shared folder.");
            std::vector<TransferJob> jobs;
            for (const auto& entry : entries) {
                const auto path = JsonString(entry, "path");
                const auto size = JsonUint64(entry, "sizeBytes", kFsMaxFileBytes + 1);
                const auto revision = JsonString(entry, "revision");
                const auto remotePath = upload ? JoinPath(destinationPath, LeafName(path)) : path;
                if (!IsFsPath(path) || ParentPath(path) != sourcePath || !IsFsPath(remotePath) ||
                    JsonString(entry, "kind") != "file" || revision.empty() || revision.size() > 128 ||
                    size > kFsMaxFileBytes)
                    throw SyncError("FS_PATH_FORBIDDEN", "Review file selection.");
                TransferJob job{};
                job.id = CredentialStore::NewUuid();
                job.direction = upload ? TransferDirection::Upload : TransferDirection::Download;
                job.remotePath = remotePath;
                job.remoteRoot = upload ? destinationRoot : sourceRoot;
                job.remoteRevision = upload ? std::string{} : revision;
                job.localRoot = upload ? sourceRoot : destinationRoot;
                job.localPath = upload ? path : destinationPath;
                job.localRevision = upload ? revision : std::string{};
                job.serverId = ctx.activeDeviceId;
                job.deviceGeneration = ctx.sync->DeviceGeneration();
                job.sizeBytes = size;
                jobs.push_back(std::move(job));
            }
            for (auto& job : jobs) applied = queue.Enqueue(std::move(job)) && applied;
        } else if (type == "transfer_cancel_all") {
            queue.CancelAll();
        } else if (type == "transfer_clear") {
            queue.ClearFinished();
        } else if (type == "transfer_cancel") {
            applied = queue.Cancel(id);
        } else if (type == "transfer_retry") {
            applied = queue.Retry(id);
        } else if (type == "transfer_skip") {
            applied = queue.Skip(id);
        } else if (type == "transfer_keep_both") {
            applied = queue.Resolve(id, TransferConflict::KeepBoth);
        } else if (type == "transfer_reveal") {
            applied = false;
            for (const auto& item : queue.Snapshot()) {
                if (item.job.id == id && item.job.serverId == ctx.activeDeviceId &&
                    item.state == TransferState::Completed && item.result && item.result->localPath) {
                    sundeck::win::RevealFileInExplorer(*item.result->localPath);
                    applied = true;
                    break;
                }
            }
        } else if (type == "transfer_recover") {
            if (JsonString(message, "action") == "activation") ++ctx.openLicenseRequest;
            OpenSettingsNow(ctx);
            RefreshUi(ctx);
        } else {
            applied = false;
        }
        TransferReply(ctx, requestId, nullptr, applied ? "" : "FILE_IO_ERROR");
    } catch (const SyncError& error) {
        TransferReply(ctx, requestId, nullptr, error.code);
    } catch (...) {
        TransferReply(ctx, requestId, nullptr, "PROTO_BAD_REQUEST");
    }
}

std::string TransferStateName(TransferState state) {
    switch (state) {
    case TransferState::Queued: return "queued";
    case TransferState::Preparing: return "preparing";
    case TransferState::Streaming: return "streaming";
    case TransferState::Conflict: return "conflict";
    case TransferState::Completed: return "completed";
    case TransferState::Skipped: return "skipped";
    case TransferState::Cancelled: return "cancelled";
    case TransferState::Failed: return "failed";
    }
    return "failed";
}

void RefreshTransferJobs(AppContext& ctx) {
    if (!ctx.transferQueue) return;
    auto jobs = nlohmann::json::array();
    unsigned count = 0;
    for (const auto& item : ctx.transferQueue->Snapshot()) {
        if (item.job.serverId != ctx.activeDeviceId) continue;
        const auto status = TransferStateName(item.state);
        const bool active = item.state == TransferState::Queued || item.state == TransferState::Preparing ||
                            item.state == TransferState::Streaming || item.state == TransferState::Conflict;
        if (active) ++count;
        const bool upload = item.job.direction == TransferDirection::Upload;
        const auto local = sundeck::win::i18n::U8Str("Windows", "Windows 本机");
        const auto source = upload ? JoinPath(local, item.job.localPath) : JoinPath(ctx.serverName, item.job.remotePath);
        const auto destination = upload ? JoinPath(ctx.serverName, item.result ? item.result->remotePath : item.job.remotePath)
                                        : JoinPath(local, item.job.localPath);
        jobs.push_back({{"id", item.job.id}, {"state", status}, {"source", source}, {"destination", destination},
                        {"transferred", item.transferredBytes}, {"size", item.job.sizeBytes}, {"code", item.errorCode},
                        {"canReveal", item.state == TransferState::Completed && item.result && item.result->localPath.has_value()}});
        if (ctx.transferWindow && !ctx.transferWindow->IsShown() &&
            (item.state == TransferState::Completed || item.state == TransferState::Failed || item.state == TransferState::Conflict) &&
            ctx.notifiedTransfers.insert(item.job.id + "/" + status).second) {
            ctx.transferNotificationJob = item.job.id;
            ctx.tray.ShowBalloon(sundeck::win::i18n::W(L"SunDeck File Transfers", L"SunDeck 文件传输"),
                sundeck::win::i18n::W(L"Open the transfer queue to check the result.", L"打开传输队列查看结果。"));
        }
    }
    if (ctx.transferJobs != jobs || ctx.fileTransferTaskCount != count) {
        ctx.transferJobs = std::move(jobs);
        ctx.fileTransferTaskCount = count;
        RefreshUi(ctx);
    }
}

void OpenFileTransfers(AppContext& ctx, HWND returnTo) {
    if (!ctx.fileTransfersReady || !ctx.sync) return;
    if (!ctx.transferQueue) {
        ctx.transferQueue = std::make_unique<FileTransferQueue>([&ctx](const auto& job, const auto& control) {
            return RunFileTransfer(ctx, job, control);
        });
        ctx.transferQueue->SetAccess(CurrentTransferAccess(ctx));
    }
    if (!ctx.transferWindow) {
        sundeck::win::SettingsWindowCallbacks callbacks;
        callbacks.buildState = [&ctx] { return BuildTransferState(ctx); };
        callbacks.onCommand = [&ctx](const auto& message, const auto&) { HandleTransferCommand(ctx, message); };
        ctx.transferWindow = std::make_unique<sundeck::win::SettingsWindow>(std::move(callbacks),
            sundeck::win::SettingsWindow::Page::FileTransfers);
        if (!ctx.transferWindow->Create(ctx.instance, LocalAppDataSunDeck() / L"WebView2")) {
            ctx.transferWindow.reset();
            return;
        }
    }
    const auto generation = ctx.sync->DeviceGeneration();
    ctx.transferWindow->ShowTransfer(returnTo, false, [&ctx, generation] {
        // Hardware verification has not established a video-window binding.
        return ctx.sync && ctx.sync->DeviceGeneration() == generation;
    });
}

sundeck::setup::StreamPresetOptions CurrentPresetOptions(const AppContext& ctx);
sundeck::setup::RouteTier CurrentRouteTier(const AppContext& ctx);

bool AppContext::ShouldShowDock() const {
    return dock && dock->hwnd() && dockEnabled && moonlightStreaming && !moonlightMinimized &&
           (moonlightFocused || dockPinnedForDialog || ::GetForegroundWindow() == dock->hwnd()) &&
           !activeStreamRoute.empty() && picturePreviouslyConfirmed &&
           (companionSessionStatus == "confirmed" || companionSessionStatus == "unknown");
}

nlohmann::json AppContext::BuildStateJson() const {
    const auto target = sundeck::setup::ComputeMoonlightTargetSettings(
        monitorMetrics, CurrentPresetOptions(*this), gpuCapability, CurrentRouteTier(*this));
    return {{"paired", paired}, {"server_name", serverName}, {"host", host}, {"port", port},
            {"cert_sha256", certSha256}, {"client_id", clientId}, {"sync_state", syncState},
            {"rtt_ms", rttMs ? nlohmann::json(*rttMs) : nlohmann::json(nullptr)},
            {"last_error", lastError}, {"last_error_code", lastErrorCode},
            {"open_license_request", openLicenseRequest},
            {"open_dashboard_request", openDashboardRequest},
            {"device_changing", deviceChanging},
            {"file_transfers_ready", fileTransfersReady},
            {"file_transfer_task_count", fileTransferTaskCount},
            {"shared_folder_name", sharedFolderName.empty() ? nlohmann::json(nullptr) : nlohmann::json(sharedFolderName)},
            {"theme_preference", themePreference.empty() ? nlohmann::json(nullptr)
                                                          : nlohmann::json(themePreference)},
            {"device_generation", deviceGeneration},
            {"paired_devices", pairedDevices}, {"active_device_id", activeDeviceId},
            {"pairing_result", pairingResult}, {"legacy_licenses", legacyLicenses},
            {"moonlight_focused", moonlightFocused},
            {"moonlight_running", moonlightRunning},
            {"moonlight_streaming", moonlightStreaming},
            {"dock_monitor_width", ::MulDiv(dockMonitor.right - dockMonitor.left, 96, dockMonitor.dpi)},
            {"dock_monitor_height", ::MulDiv(dockMonitor.bottom - dockMonitor.top, 96, dockMonitor.dpi)},
            {"moonlight_minimized", moonlightMinimized},
            {"moonlight_installed", !moonlightPath.empty()},
            {"moonlight_path", PathToUtf8(moonlightPath)},
            {"moonlight_optimized", moonlightOptimized},
            {"clipboard_paused", clipboardPaused},
            {"last_clipboard", lastClipboard}, {"uploads", uploads}, {"downloads", downloads},
            {"inbox_path", inboxPath},
            {"dock_enabled", dockEnabled},
            {"dock_visible", ShouldShowDock()},
            {"dock_top_offset", dockTopOffset},
            {"remote_state", remoteState},
            {"remote_control_feedback", remoteControlFeedback},
            {"license", license},
            {"license_feedback", licenseFeedback},
            {"hotkey", {{"enabled", hotkey.enabled}, {"ctrl", hotkey.ctrl}, {"alt", hotkey.alt},
                         {"shift", hotkey.shift}, {"win", hotkey.win},
                         {"key", KeyName(hotkey.virtualKey)}, {"label", HotkeyLabel(hotkey)}}},
            {"onboarding_completed", onboardingCompleted},
            {"quality_preset", qualityPreset},
            {"refresh_policy", refreshPolicy},
            {"vsync_override", vsyncOverride},
            {"frame_pacing_override", framePacingOverride},
            {"connection_route", connectionRoute},
            {"route_tier", routeTier},
            {"tailscale_relay", tailscaleRelay},
            {"network_profile", networkProfile},
            {"monitor_refresh_hz", monitorMetrics.refresh_hz},
            {"gpu_capability", {{"hevc_hw_decode", gpuCapability.hevc_hw_decode},
                                 {"hevc_444_hw_decode", gpuCapability.hevc_444_hw_decode},
                                 {"adapter_name", gpuCapability.adapter_name},
                                 {"detail", gpuCapability.detail}}},
            {"setup_status", {
                {"sunshine_reachable", onboardingSunshineReachable
                    ? nlohmann::json(*onboardingSunshineReachable) : nlohmann::json(nullptr)},
                {"moonlight_backup_exists", moonlightBackupExists},
                {"moonlight_preset_applied", moonlightPresetApplied},
                {"yuv444_degraded_to_420", moonlightPresetDegraded420},
                {"reconnect_pending", reconnectPending},
                {"moonlight_install_status", moonlightInstallStatus},
                {"moonlight_install_message", moonlightInstallMessage},
                {"tailscale_install_status", tailscaleInstallStatus},
                {"tailscale_three_state", tailscaleThreeState
                    ? nlohmann::json(*tailscaleThreeState) : nlohmann::json(nullptr)},
                {"tailscale_scan_in_progress", macScanInFlight},
                {"tailscale_matched_host", tailscaleMatchedHost},
                {"tailscale_matched_name", tailscaleMatchedName},
                {"tailscale_install_message", tailscaleInstallMessage},
                {"stream_launching", streamLaunching},
                {"stream_status_message", streamStatusMessage},
                {"companion_session_status", companionSessionStatus},
                {"lan_return_available", lanReturnAvailable},
                {"active_stream_route", activeStreamRoute},
                {"active_stream_route_tier", activeStreamRouteTier},
                {"stream_target_hz", target.fps},
                {"active_stream_target_hz", activeStreamTargetHz},
                {"picture_previously_confirmed", picturePreviouslyConfirmed},
                {"packetsize", moonlightPacketSize},
                {"discovered_lan_macs", [&] {
                    nlohmann::json arr = nlohmann::json::array();
                    for (const auto& mac : discoveredLanMacs) {
                        arr.push_back({{"server_name", mac.server_name},
                                       {"host", mac.host},
                                       {"port", mac.port},
                                       {"fp_prefix", mac.fp_prefix}});
                    }
                    return arr;
                }()}
            }}};
}

bool SaveSettings(const AppContext& ctx) {
    const nlohmann::json value = {{"clipboard_paused", ctx.clipboardPaused},
                                  {"dock_enabled", ctx.dockEnabled},
                                  {"dock_top_offset", ctx.dockTopOffset},
                                  {"moonlight_path", PathToUtf8(ctx.moonlightPath)},
                                  {"moonlight_optimized", ctx.moonlightOptimized},
                                  {"onboarding_completed", ctx.onboardingCompleted},
                                  {"quality_preset", ctx.qualityPreset},
                                  {"refresh_policy", ctx.refreshPolicy},
                                  {"vsync_override", ctx.vsyncOverride},
                                  {"frame_pacing_override", ctx.framePacingOverride},
                                  {"hotkey", {{"enabled", ctx.hotkey.enabled}, {"ctrl", ctx.hotkey.ctrl},
                                               {"alt", ctx.hotkey.alt}, {"shift", ctx.hotkey.shift},
                                               {"win", ctx.hotkey.win}, {"virtual_key", ctx.hotkey.virtualKey}}}};
    auto temporary = ctx.settingsPath;
    temporary += L".tmp";
    {
        std::ofstream output(temporary, std::ios::trunc);
        output << value.dump(2);
        output.flush();
        if (!output) return false;
    }
    return ::MoveFileExW(temporary.c_str(), ctx.settingsPath.c_str(),
                         MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != FALSE;
}

void LoadSettings(AppContext& ctx) {
    std::ifstream input(ctx.settingsPath);
    if (!input) return;
    try {
        const auto value = nlohmann::json::parse(input);
        ctx.clipboardPaused = value.value("clipboard_paused", false);
        ctx.dockEnabled = value.value("dock_enabled", true);
        ctx.dockTopOffset = std::max(sundeck::win::kDockDefaultTopOffset,
                                     value.value("dock_top_offset", sundeck::win::kDockDefaultTopOffset));
        ctx.moonlightOptimized = value.value("moonlight_optimized", false);
        ctx.onboardingCompleted = value.value("onboarding_completed", false);
        ctx.qualityPreset = value.value("quality_preset", std::string("office"));
        if (ctx.qualityPreset != "office" && ctx.qualityPreset != "smooth") ctx.qualityPreset = "office";
        ctx.refreshPolicy = value.value("refresh_policy", std::string("auto_high"));
        if (ctx.refreshPolicy != "auto_high" && ctx.refreshPolicy != "lock_60") ctx.refreshPolicy = "auto_high";
        ctx.vsyncOverride = value.value("vsync_override", false);
        ctx.framePacingOverride = value.value("frame_pacing_override", false);
        if (value.contains("moonlight_path") && value.at("moonlight_path").is_string()) {
            ctx.moonlightPath = Utf8ToWide(value.at("moonlight_path").get<std::string>());
        }
        if (value.contains("hotkey")) {
            const auto& hotkey = value.at("hotkey");
            ctx.hotkey.enabled = hotkey.value("enabled", false);
            ctx.hotkey.ctrl = hotkey.value("ctrl", true);
            ctx.hotkey.alt = hotkey.value("alt", true);
            ctx.hotkey.shift = hotkey.value("shift", false);
            ctx.hotkey.win = hotkey.value("win", false);
            const int key = hotkey.value("virtual_key", static_cast<int>('U'));
            ctx.hotkey.virtualKey = KeyName(key).empty() ? 'U' : key;
        }
    } catch (const std::exception& error) {
        sundeck::log::Log()->warn("settings load failed, using defaults: {}", error.what());
        ctx.hotkey = {};
        ctx.dockEnabled = true;
        ctx.dockTopOffset = sundeck::win::kDockDefaultTopOffset;
        ctx.clipboardPaused = false;
        ctx.moonlightPath.clear();
        ctx.moonlightOptimized = false;
    }
}

nlohmann::json BuildTransferState(const AppContext& ctx);

void RefreshUi(AppContext& ctx) {
    ctx.clipboard.SetPeerEligible(ctx.sync && ctx.sync->CanExchangeClipboard());
    ctx.tray.UpdateTooltip(Utf8ToWide("SunDeck — " +
        (ctx.syncState == "connected"
             ? (sundeck::win::i18n::U8Str("Connected: ", "已连接 ") + ctx.serverName)
             : sundeck::win::i18n::U8Str("Mac Disconnected", "未连接 Mac"))));
    const auto stateJson = ctx.BuildStateJson();
    if (ctx.settings) ctx.settings->PushState(stateJson);
    if (ctx.dock) ctx.dock->PushState(stateJson);
    if (ctx.transferWindow) ctx.transferWindow->PushState(BuildTransferState(ctx));
}

void SyncDockVisibility(AppContext& ctx) {
    if (!ctx.dock) return;
    if (!ctx.ShouldShowDock()) {
        if (ctx.dock->mode() != sundeck::win::DockMode::Hidden) {
            ctx.dock->SetVisibleMode(sundeck::win::DockMode::Hidden);
        }
        return;
    }
    if (ctx.dock->mode() == sundeck::win::DockMode::Hidden) {
        ctx.dock->SetVisibleMode(sundeck::win::DockMode::Collapsed,
                                 sundeck::win::kDockCollapsedWidth,
                                 sundeck::win::kDockCollapsedHeight);
    }
}

void SetClipboardPaused(AppContext& ctx, bool paused) {
    ctx.clipboardPaused = paused;
    ctx.clipboard.SetPaused(paused);
    if (ctx.sync) ctx.sync->SetClipboardPaused(paused);
    SaveSettings(ctx);
    RefreshUi(ctx);
}

void SetDockEnabled(AppContext& ctx, bool enabled) {
    ctx.dockEnabled = enabled;
    SaveSettings(ctx);
    SyncDockVisibility(ctx);
    RefreshUi(ctx);
}

void SetMoonlightOptimized(AppContext& ctx, bool confirmed) {
    ctx.moonlightOptimized = confirmed;
    SaveSettings(ctx);
    RefreshUi(ctx);
}

void ChooseMoonlightPath(AppContext& ctx) {
    auto selected = sundeck::win::ChooseMoonlightExecutableWithDialog(ctx.window);
    if (selected.empty()) return;
    ctx.moonlightPath = std::filesystem::path(std::move(selected));
    ctx.lastError.clear();
    ctx.lastErrorCode.clear();
    SaveSettings(ctx);
    RefreshUi(ctx);
}

void OpenDashboard(AppContext& ctx) {
    ++ctx.openDashboardRequest;
    OpenSettingsNow(ctx);
}

void ShowMoonlightCheck(AppContext& ctx) {
    if (ctx.paired) ctx.sync->CheckConnection();
    ctx.lastErrorCode.clear();
    ctx.lastError = sundeck::win::i18n::U8Str(
        "Use Alt+Tab to find your picture in Moonlight. If it is still active, you can continue working there.",
        "请按 Alt+Tab 在 Moonlight 中核对画面。如果画面仍在，可以继续工作。");
    RefreshUi(ctx);
}

bool CheckFileSend(AppContext& ctx, bool showDialog) {
    if (ctx.deviceChanging) {
        ctx.lastErrorCode = "DEVICE_BUSY";
        ctx.lastError = sundeck::win::i18n::U8Str("Updating paired device. Please wait before sending files.", "正在更新配对设备。请稍后再发送文件。");
    } else if (!ctx.paired || !ctx.sync) {
        ctx.lastErrorCode = "AUTH_TOKEN_MISSING";
        ctx.lastError = sundeck::win::i18n::U8Str("Pair a Mac first before sending files.", "请先配对一台 Mac，再发送文件。");
    } else if (ctx.syncState != "connected") {
        ctx.lastErrorCode = "NETWORK_UNAVAILABLE";
        ctx.lastError = sundeck::win::i18n::U8Str("Mac is currently offline. Wait for reconnection to send files.", "当前 Mac 离线。重新连接后再发送文件。");
    } else if (!ctx.sync->CanUploadFiles()) {
        const auto tier = sundeck::sync::JsonString(ctx.license, "tier", "unknown");
        if (tier == "expired") {
            ctx.lastErrorCode = "LICENSE_PRO_REQUIRED";
            ctx.lastError = sundeck::win::i18n::U8Str("Your Mac 7-day trial has ended. Activate a SunDeck lifetime license to transfer files.", "Mac 端试用已到期，文件互传需要激活 SunDeck 永久授权。");
        } else {
            ctx.lastErrorCode = "FILE_SEND_UNAVAILABLE";
            ctx.lastError = sundeck::win::i18n::U8Str("File sending is unavailable. Refresh your Mac's status.", "暂时无法发送文件，请刷新 Mac 状态。");
            ctx.sync->RefreshServerStatus();
        }
    } else {
        return true;
    }
    RefreshUi(ctx);
    if (showDialog) {
        if (ctx.lastErrorCode == "LICENSE_PRO_REQUIRED") {
            if (::MessageBoxW(ctx.window,
                              sundeck::win::i18n::W(
                                  L"Your Mac 7-day trial has ended. Activate a SunDeck lifetime license to transfer files. Open License settings?",
                                  L"Mac 端试用已到期，文件互传需要激活 SunDeck 永久授权。要打开授权页吗？"),
                              L"SunDeck", MB_YESNO | MB_ICONINFORMATION | MB_SETFOREGROUND) == IDYES) {
                ++ctx.openLicenseRequest;
                OpenSettingsNow(ctx);
                RefreshUi(ctx);
            }
        } else {
            ::MessageBoxW(ctx.window, Utf8ToWide(ctx.lastError).c_str(), L"SunDeck",
                          MB_OK | MB_ICONINFORMATION | MB_SETFOREGROUND);
        }
    }
    return false;
}

void EnqueueFiles(AppContext& ctx, const std::vector<std::wstring>& files, bool showDialog = false) {
    if (files.empty() || !CheckFileSend(ctx, showDialog)) return;
    std::vector<std::filesystem::path> paths;
    for (const auto& file : files) paths.emplace_back(file);
    if (ctx.sync && !paths.empty()) ctx.sync->EnqueueFiles(std::move(paths));
}

void SendFilesWithDialog(AppContext& ctx) {
    if (!CheckFileSend(ctx, true) || !ctx.sync) return;
    const auto generation = ctx.sync->DeviceGeneration();
    ctx.dockPinnedForDialog = true;
    const auto chosen = sundeck::win::ChooseFilesWithDialog(ctx.window);
    ctx.dockPinnedForDialog = false;
    if (generation == ctx.sync->DeviceGeneration()) EnqueueFiles(ctx, chosen, true);
    SyncDockVisibility(ctx);
}

bool CheckDeviceChange(AppContext& ctx) {
    if (ctx.transferQueue) {
        using sundeck::sync::TransferState;
        const auto jobs = ctx.transferQueue->Snapshot();
        if (std::any_of(jobs.begin(), jobs.end(), [](const auto& item) {
            return item.state == TransferState::Queued || item.state == TransferState::Preparing ||
                   item.state == TransferState::Streaming || item.state == TransferState::Conflict;
        })) {
            ctx.lastErrorCode = "DEVICE_BUSY";
            ctx.lastError = sundeck::win::i18n::U8Str("Finish or cancel file transfers before switching Macs.",
                                                    "请完成或取消文件传输后再切换 Mac。");
            RefreshUi(ctx);
            return false;
        }
    }
    if (!ctx.deviceChanging && !ctx.streamLaunching && !sundeck::win::HasMoonlightStream()) return true;
    ctx.lastErrorCode = "DEVICE_BUSY";
    ctx.lastError = ctx.deviceChanging
                        ? sundeck::win::i18n::U8Str("Updating device, please try again shortly.", "正在更新设备，请稍后再试。")
                        : sundeck::win::i18n::U8Str("End the active Moonlight stream before adding, switching, or removing devices.", "请先结束当前 Moonlight 串流，再添加、切换或移除当前设备。");
    RefreshUi(ctx);
    return false;
}

bool ApplyHotkey(AppContext& ctx, HotkeySettings candidate) {
    if (candidate.virtualKey == 0 || (!candidate.ctrl && !candidate.alt && !candidate.shift && !candidate.win)) {
        return false;
    }
    ::UnregisterHotKey(ctx.window, sundeck::win::kFileHotkeyId);
    const auto previous = ctx.hotkey;
    if (candidate.enabled) {
        UINT modifiers = MOD_NOREPEAT;
        if (candidate.ctrl) modifiers |= MOD_CONTROL;
        if (candidate.alt) modifiers |= MOD_ALT;
        if (candidate.shift) modifiers |= MOD_SHIFT;
        if (candidate.win) modifiers |= MOD_WIN;
        if (!::RegisterHotKey(ctx.window, sundeck::win::kFileHotkeyId, modifiers, candidate.virtualKey)) {
            if (previous.enabled) {
                UINT oldModifiers = MOD_NOREPEAT;
                if (previous.ctrl) oldModifiers |= MOD_CONTROL;
                if (previous.alt) oldModifiers |= MOD_ALT;
                if (previous.shift) oldModifiers |= MOD_SHIFT;
                if (previous.win) oldModifiers |= MOD_WIN;
                ::RegisterHotKey(ctx.window, sundeck::win::kFileHotkeyId, oldModifiers, previous.virtualKey);
            }
            ctx.lastErrorCode = "HOTKEY_REGISTER_FAILED";
            ctx.lastError = sundeck::win::i18n::U8Str("This shortcut is already in use by another app. Choose another combo.", "快捷键已被其他应用占用，请更换组合。");
            RefreshUi(ctx);
            return false;
        }
    }
    ctx.hotkey = candidate;
    ctx.lastError.clear();
    ctx.lastErrorCode.clear();
    SaveSettings(ctx);
    RefreshUi(ctx);
    return true;
}


void PostMainTask(AppContext& ctx, std::function<void()> task) {
    if (ctx.shuttingDown.load() || !::IsWindow(ctx.window)) return;
    auto* heapTask = new std::function<void()>(std::move(task));
    if (!::PostMessageW(ctx.window, sundeck::win::WM_SUNDECK_ASYNC_TASK, 0,
                        reinterpret_cast<LPARAM>(heapTask))) {
        delete heapTask;
    }
}

void SpawnSetupWorker(AppContext& ctx, std::function<void()> work) {
    if (ctx.shuttingDown.load()) return;
    std::lock_guard lock(ctx.workersMutex);
    ctx.setupWorkers.emplace_back([work = std::move(work)] {
        try {
            if (work) work();
        } catch (const std::exception& error) {
            sundeck::log::Log()->error("setup worker exception: {}", error.what());
        } catch (...) {
            sundeck::log::Log()->error("setup worker unknown exception");
        }
    });
}

sundeck::setup::StreamPresetOptions CurrentPresetOptions(const AppContext& ctx) {
    return sundeck::setup::StreamPresetOptions{
        sundeck::setup::QualityPresetFromString(ctx.qualityPreset),
        sundeck::setup::RefreshPolicyFromString(ctx.refreshPolicy),
        ctx.vsyncOverride,
        ctx.framePacingOverride,
        false
    };
}

void RefreshLanReturnState(AppContext& ctx) {
    ctx.lanReturnAvailable =
        ctx.paired &&
        (ctx.moonlightRunning || ctx.moonlightStreaming) &&
        ctx.activeStreamRoute == "remote" &&
        ctx.connectionRoute == "lan";
}

sundeck::setup::RouteTier CurrentRouteTier(const AppContext& ctx) {
    if (ctx.connectionRoute == "lan" ||
        (ctx.connectionRoute == "unknown" &&
         (ctx.host.empty() || sundeck::setup::IsLanIPv4Address(ctx.host)))) {
        return sundeck::setup::RouteTier::Lan;
    }
    if (ctx.routeTier == "derp_relay") {
        return sundeck::setup::RouteTier::DerpRelay;
    }
    return sundeck::setup::RouteTier::DirectP2P;
}

bool ApplyMoonlightPresetSync(AppContext& ctx, bool markPendingReconnect) {
    if (markPendingReconnect && (ctx.streamLaunching || sundeck::win::HasMoonlightStream())) {
        ctx.reconnectPending = true;
        SaveSettings(ctx);
        RefreshUi(ctx);
        return true;
    }
    try {
        auto cfg = sundeck::setup::MoonlightConfigurator::Default();
        const auto tier = CurrentRouteTier(ctx);
        const auto res = cfg.ApplyPreset(ctx.monitorMetrics, CurrentPresetOptions(ctx),
                                         ctx.gpuCapability, tier);
        ctx.moonlightBackupExists = cfg.HasBackup();
        ctx.moonlightPresetApplied = true;
        ctx.moonlightPresetDegraded420 = res.settings.yuv444_degraded_to_420;
        ctx.moonlightPacketSize = static_cast<std::uint32_t>(res.settings.packet_size);
        ctx.moonlightOptimized = true;
        SaveSettings(ctx);
        RefreshUi(ctx);
        return true;
    } catch (const std::exception& err) {
        ctx.lastErrorCode = "CONTROL_APPLY_FAILED";
        ctx.lastError = sundeck::win::i18n::U8Str("Failed to write Moonlight preset: ", "写入 Moonlight 最佳配置失败：") + err.what();
        RefreshUi(ctx);
        return false;
    }
}

void RunMoonlightInstallAndOptimize(AppContext& ctx) {
    if (ctx.moonlightInstallStatus == "installing") return;
    ctx.moonlightInstallStatus = "installing";
    ctx.moonlightInstallMessage = sundeck::win::i18n::U8Str("Checking and optimizing official Moonlight client…", "正在检测并优化官方 Moonlight 客户端…");
    RefreshUi(ctx);

    SpawnSetupWorker(ctx, [&ctx] {
        const auto outcome = sundeck::setup::DependencyInstaller::InstallMoonlight();
        const auto detected = sundeck::win::DetectMoonlightExecutable();
        const auto monitor = sundeck::setup::MoonlightConfigurator::ReadPrimaryMonitorMetrics();
        const auto gpu = sundeck::setup::DetectGpuDecodeCapability();

        PostMainTask(ctx, [&ctx, outcome, detected, monitor, gpu] {
            ctx.monitorMetrics = monitor;
            ctx.gpuCapability = gpu;
            if (detected) {
                ctx.moonlightPath = *detected;
                ctx.moonlightInstallStatus = "ready";
                ctx.moonlightInstallMessage = sundeck::win::i18n::U8Str("Moonlight ready with low-latency preset applied", "Moonlight 已就绪并完成低延迟优化");
                (void)ApplyMoonlightPresetSync(ctx, false);
            } else if (outcome.kind == sundeck::setup::InstallOutcomeKind::InstallerLaunched ||
                       outcome.kind == sundeck::setup::InstallOutcomeKind::FallbackBrowser) {
                ctx.moonlightInstallStatus = "waiting_browser";
                ctx.moonlightInstallMessage = outcome.detail;
            } else {
                ctx.moonlightInstallStatus = "error";
                ctx.moonlightInstallMessage = outcome.detail;
            }
            RefreshUi(ctx);
        });
    });
}

void ProbeOnboardingSunshine(AppContext& ctx) {
    if (ctx.onboardingCompleted || ctx.onboardingProbeInFlight || !ctx.paired ||
        ctx.syncState != "connected" || ctx.host.empty()) {
        return;
    }
    ctx.onboardingProbeInFlight = true;
    if (ctx.onboardingProbeWorker.joinable()) ctx.onboardingProbeWorker.join();
    const int timeout = ctx.connectionRoute == "lan" ? kLanSunshineProbeMs : kRemoteSunshineProbeMs;
    ctx.onboardingProbeWorker = std::thread([&ctx, host = ctx.host, clientId = ctx.clientId, timeout] {
        bool reachable = false;
        try {
            reachable = sundeck::setup::MoonlightConfigurator::ProbeSunshine(host, timeout);
        } catch (const std::exception& error) {
            sundeck::log::Log()->warn("onboarding Sunshine probe exception: {}", error.what());
        } catch (...) {
            sundeck::log::Log()->warn("onboarding Sunshine probe unknown exception");
        }
        PostMainTask(ctx, [&ctx, host, clientId, reachable] {
            ctx.onboardingProbeInFlight = false;
            if (ctx.onboardingCompleted || ctx.syncState != "connected" ||
                ctx.host != host || ctx.clientId != clientId) {
                return;
            }
            if (ctx.onboardingSunshineReachable != reachable) {
                ctx.onboardingSunshineReachable = reachable;
                RefreshUi(ctx);
            }
        });
    });
}

void ScanMacsAndTailscale(AppContext& ctx) {
    if (ctx.macScanInFlight) return;
    ctx.macScanInFlight = true;
    ctx.discoveredLanMacs = ctx.lanDiscovery.Snapshot();
    RefreshUi(ctx);
    if (ctx.macScanWorker.joinable()) ctx.macScanWorker.join();
    ctx.macScanWorker = std::thread([&ctx] {
        try {
            const auto snap = sundeck::setup::DependencyInstaller::QueryTailscaleStatus();
            std::optional<std::string> reachableIp;
            std::optional<std::string> reachableName;
            if (snap.logged_in) {
                for (const auto& peer : snap.mac_peers) {
                    for (const auto& ip : peer.tailscale_ips) {
                        if (sundeck::setup::LanDiscovery::ProbeHostPort(ip, 48100, 700)) {
                            reachableIp = ip;
                            reachableName = peer.host_name.empty() ? peer.dns_name : peer.host_name;
                            break;
                        }
                    }
                    if (reachableIp) break;
                }
            }
            const auto eval = sundeck::setup::EvaluateTailscaleThreeState(snap, reachableIp, reachableName);
            PostMainTask(ctx, [&ctx, snap, eval] {
                ctx.macScanInFlight = false;
                ctx.discoveredLanMacs = ctx.lanDiscovery.Snapshot();
                switch (eval.state) {
                    case sundeck::setup::TailscaleThreeState::NotInstalled:
                        ctx.tailscaleThreeState = "not_installed";
                        break;
                    case sundeck::setup::TailscaleThreeState::NeedsLogin:
                        ctx.tailscaleThreeState = "needs_login";
                        break;
                    case sundeck::setup::TailscaleThreeState::FoundMacSunDeckOnline:
                        ctx.tailscaleThreeState = "found_online";
                        break;
                    case sundeck::setup::TailscaleThreeState::MacFoundSunDeckOffline:
                        ctx.tailscaleThreeState = "mac_offline";
                        break;
                    case sundeck::setup::TailscaleThreeState::NoMacInTailnet:
                        ctx.tailscaleThreeState = "no_mac";
                        break;
                }
                ctx.tailscaleMatchedHost = eval.matched_host.value_or("");
                ctx.tailscaleMatchedName = eval.matched_name.value_or("");
                ctx.lastTailscaleSnapshot = snap;
                if (ctx.connectionRoute == "remote") {
                    const auto tier = sundeck::setup::ClassifyEndpointTier(ctx.host, ctx.lastTailscaleSnapshot);
                    ctx.routeTier = sundeck::setup::RouteTierToString(tier);
                    ctx.tailscaleRelay.clear();
                    if (const auto peer = sundeck::setup::FindTailscalePeerByIp(snap, ctx.host)) {
                        ctx.tailscaleRelay = peer->relay;
                    }
                }
                if (snap.logged_in) {
                    ctx.tailscaleInstallStatus = "ready";
                }
                RefreshUi(ctx);
            });
        } catch (const std::exception& error) {
            sundeck::log::Log()->error("macScanWorker exception: {}", error.what());
            PostMainTask(ctx, [&ctx] {
                ctx.macScanInFlight = false;
                RefreshUi(ctx);
            });
        } catch (...) {
            sundeck::log::Log()->error("macScanWorker unknown exception");
            PostMainTask(ctx, [&ctx] {
                ctx.macScanInFlight = false;
                RefreshUi(ctx);
            });
        }
    });
}

void RunTailscaleInstallOrLaunch(AppContext& ctx) {
    ctx.tailscaleInstallStatus = "installing";
    ctx.tailscaleInstallMessage = sundeck::win::i18n::U8Str("Preparing encrypted remote tunnel (Tailscale)…", "正在准备外出跨网加密通道（Tailscale）…");
    RefreshUi(ctx);
    SpawnSetupWorker(ctx, [&ctx] {
        const auto outcome = sundeck::setup::DependencyInstaller::InstallOrLaunchTailscale();
        PostMainTask(ctx, [&ctx, outcome] {
            ctx.tailscaleInstallStatus =
                (outcome.kind == sundeck::setup::InstallOutcomeKind::AlreadyInstalled ||
                 outcome.kind == sundeck::setup::InstallOutcomeKind::WingetInstalled)
                    ? "ready"
                    : "installing";
            ctx.tailscaleInstallMessage = outcome.detail;
            ScanMacsAndTailscale(ctx);
        });
    });
}

void LaunchOrReconnectRemoteStream(AppContext& ctx, bool isReconnect) {
    if (ctx.streamLaunching) return;
    if (ctx.deviceChanging) {
        ctx.lastErrorCode = "DEVICE_BUSY";
        ctx.lastError = sundeck::win::i18n::U8Str("Updating device — please wait before starting a stream.", "正在更新设备，请稍后再连接远程画面。");
        RefreshUi(ctx);
        return;
    }
    if (ctx.moonlightPath.empty()) {
        if (const auto detected = sundeck::win::DetectMoonlightExecutable()) {
            ctx.moonlightPath = *detected;
        }
    }
    if (ctx.moonlightPath.empty()) {
        ctx.lastErrorCode = "PROTO_BAD_REQUEST";
        ctx.lastError = sundeck::win::i18n::U8Str("Moonlight.exe not found. Finish local setup or browse to its path.", "未检测到 Moonlight.exe，请先完成本机准备或手动指定路径。");
        RefreshUi(ctx);
        return;
    }
    if (!ctx.paired || !ctx.sync) {
        ctx.lastErrorCode = "AUTH_TOKEN_MISSING";
        ctx.lastError = sundeck::win::i18n::U8Str("Pair your Mac first before starting a remote stream.", "请先配对你的 Mac 再连接远程画面。");
        RefreshUi(ctx);
        return;
    }

    if (sundeck::win::HasMoonlightStream()) {
        ctx.lastErrorCode = "SESSION_NOT_OWNER";
        ctx.lastError = sundeck::win::i18n::U8Str(
            "Check the current Moonlight window. End that stream in Moonlight before starting another.",
            "请先核对当前 Moonlight 窗口。在 Moonlight 中结束当前串流后再连接。");
        RefreshUi(ctx);
        return;
    }
    if (ctx.syncState != "connected") {
        ShowMoonlightCheck(ctx);
        return;
    }
    const auto generation = ctx.deviceGeneration;
    const auto credentials = ctx.sync->CurrentCredentialsCopy();
    if (!credentials || credentials->server_id != ctx.activeDeviceId || ctx.sync->DeviceGeneration() != generation) {
        return;
    }
    ctx.picturePreviouslyConfirmed = false;
    ctx.activePictureObserved = false;
    ctx.companionSessionStatus.clear();
    ctx.activeStreamRoute.clear();
    ctx.activeStreamRouteTier.clear();
    ctx.activeStreamTargetHz = 0;
    ctx.sync->BeginStreamIntent();
    ctx.streamLaunching = true;
    ctx.streamStatusMessage = isReconnect
                                  ? sundeck::win::i18n::U8Str("Applying new quality settings and reconnecting…", "正在应用新画质并重连远程画面…")
                                  : sundeck::win::i18n::U8Str("Launching low-latency Moonlight stream…", "正在建立低延迟远程画面连接…");
    ctx.lastError.clear();
    ctx.lastErrorCode.clear();
    RefreshUi(ctx);

    const auto exePath = ctx.moonlightPath;
    const auto opts = CurrentPresetOptions(ctx);
    const auto monitor = ctx.monitorMetrics;
    const auto gpu = ctx.gpuCapability;
    SpawnSetupWorker(ctx, [&ctx, exePath, opts, monitor, gpu, generation, credentials = *credentials] {
        using sundeck::setup::MoonlightConfigurator;
        std::optional<sundeck::setup::ApplyPresetResult> applyRes;
        std::optional<sundeck::setup::EndpointCandidate> endpoint;
        std::optional<sundeck::setup::TailscaleSnapshot> tailscaleSnap;
        std::optional<sundeck::setup::HostRoamingUpdateResult> roamingRes;
        std::string matchedUniqueId;
        std::string launchErr;
        bool launched = false;

        try {
            for (const auto& candidate : sundeck::setup::OrderEndpointCandidates(credentials)) {
                if (candidate.tier != sundeck::setup::RouteTier::Lan) continue;
                const auto probe = MoonlightConfigurator::ProbeSunshineServerInfo(
                    candidate.host, kLanSunshineProbeMs);
                if (probe.reachable) {
                    endpoint = candidate;
                    matchedUniqueId = probe.unique_id;
                    break;
                }
            }
            if (!endpoint) {
                tailscaleSnap = sundeck::setup::DependencyInstaller::QueryTailscaleStatus();
                endpoint = sundeck::setup::SelectStreamEndpoint(
                    credentials, tailscaleSnap,
                    [&matchedUniqueId](const auto& candidate) {
                        const int timeout = candidate.route == "lan"
                            ? kLanSunshineProbeMs
                            : kRemoteSunshineProbeMs;
                        const auto probe = MoonlightConfigurator::ProbeSunshineServerInfo(
                            candidate.host, timeout);
                        if (probe.reachable) {
                            matchedUniqueId = probe.unique_id;
                            return true;
                        }
                        return false;
                    });
            }
            if (endpoint && ctx.sync->DeviceGeneration() == generation &&
                !sundeck::win::HasMoonlightStream()) {
                const bool isLan = (endpoint->tier == sundeck::setup::RouteTier::Lan);
                auto cfg = MoonlightConfigurator::Default();
                applyRes = cfg.ApplyPreset(monitor, opts, gpu, endpoint->tier);
                if (!matchedUniqueId.empty()) {
                    roamingRes = cfg.UpdateHostAddressByUuid(matchedUniqueId, endpoint->host, isLan);
                    sundeck::log::Log()->info(
                        "Moonlight host roaming check route={} tier={} packetsize={} matched={} updated={}",
                        endpoint->route,
                        sundeck::setup::RouteTierToString(endpoint->tier),
                        applyRes->settings.packet_size,
                        roamingRes->matched,
                        roamingRes->updated);
                }
                const auto pairRes = MoonlightConfigurator::PairMoonlightWithSunshine(
                    exePath, endpoint->host, isLan,
                    [&ctx, &credentials, generation](const std::string& pin, std::string& errOut) {
                        return ctx.sync->SubmitSunshinePin(credentials, generation, pin, errOut);
                    });
                if (pairRes.ok && !pairRes.already_paired && !matchedUniqueId.empty() &&
                    (!roamingRes || !roamingRes->matched)) {
                    roamingRes = cfg.UpdateHostAddressByUuid(matchedUniqueId, endpoint->host, isLan);
                }
                if (!pairRes.ok) {
                    launchErr = pairRes.message;
                } else if (ctx.sync->DeviceGeneration() == generation && !sundeck::win::HasMoonlightStream()) {
                    launched = MoonlightConfigurator::LaunchMoonlightStream(
                        exePath, endpoint->host, "Desktop", applyRes->settings, &launchErr);
                }
            }
            if (!launched && launchErr.empty()) {
                launchErr = endpoint
                    ? sundeck::win::i18n::U8Str("Check the current Moonlight picture before retrying.",
                                                "请先核对当前 Moonlight 画面，再重试连接。")
                    : sundeck::win::i18n::U8Str("Cannot reach Sunshine on your Mac. Confirm Sunshine is running and try again.",
                                                "无法连到 Mac 的远程画面服务。请确认 Sunshine 正在运行后重试。");
            }
        } catch (const std::exception& error) {
            launchErr = error.what();
        } catch (...) {
            launchErr = sundeck::win::i18n::U8Str("Unexpected error while launching remote stream.", "连接远程桌面时发生未知异常。");
        }

        PostMainTask(ctx, [&ctx, launched, launchErr, applyRes, endpoint, tailscaleSnap, generation, opts] {
            ctx.streamLaunching = false;
            if (ctx.sync->DeviceGeneration() != generation) {
                RefreshUi(ctx);
                return;
            }
            if (tailscaleSnap) {
                ctx.lastTailscaleSnapshot = *tailscaleSnap;
            }
            if (applyRes) {
                ctx.moonlightBackupExists = MoonlightConfigurator::Default().HasBackup();
                ctx.moonlightPresetApplied = true;
                ctx.moonlightPresetDegraded420 = applyRes->settings.yuv444_degraded_to_420;
                ctx.moonlightPacketSize = static_cast<std::uint32_t>(applyRes->settings.packet_size);
                ctx.moonlightOptimized = true;
            }
            if (launched) {
                const auto current = CurrentPresetOptions(ctx);
                ctx.reconnectPending = current.quality != opts.quality ||
                    current.refresh_policy != opts.refresh_policy || current.vsync_override != opts.vsync_override ||
                    current.frame_pacing_override != opts.frame_pacing_override;
                if (endpoint) {
                    ctx.activeStreamRoute = endpoint->route;
                    ctx.activeStreamRouteTier = sundeck::setup::RouteTierToString(endpoint->tier);
                    ctx.activeStreamTargetHz = applyRes ? applyRes->settings.fps : 0;
                }
                RefreshLanReturnState(ctx);
                ctx.streamStatusMessage = sundeck::win::i18n::U8Str("Moonlight stream launched", "已启动 Moonlight 远程桌面");
            } else {
                ctx.sync->CancelStreamIntent();
                RefreshLanReturnState(ctx);
                ctx.streamStatusMessage = launchErr;
                ctx.lastErrorCode = "CONTROL_APPLY_FAILED";
                ctx.lastError = launchErr;
            }
            RefreshUi(ctx);
        });
    });
}

void HandleUiCommand(AppContext& ctx, const nlohmann::json& message,
                     const std::vector<std::wstring>& files) {
    try {
        const auto type = message.at("type").get<std::string>();
        if (type == "pair_uri") {
            if (!CheckDeviceChange(ctx)) return;
            const auto uri = message.at("uri").get<std::string>();
            ctx.deviceChanging = true;
            ctx.sync->PairWithUri(uri);
        } else if (type == "pair_manual") {
            if (!CheckDeviceChange(ctx)) return;
            const auto host = message.at("host").get<std::string>();
            const auto port = message.value("port", static_cast<std::uint16_t>(48100));
            const auto pin = message.at("pin").get<std::string>();
            ctx.deviceChanging = true;
            ctx.sync->PairManual(host, port, pin);
        } else if (type == "select_device") {
            const auto id = message.at("id").get<std::string>();
            if (CheckDeviceChange(ctx)) {
                ctx.deviceChanging = true;
                ctx.sync->SelectDevice(id);
            }
        } else if (type == "remove_device") {
            const auto id = message.at("id").get<std::string>();
            if (!ctx.deviceChanging && (id != ctx.activeDeviceId || CheckDeviceChange(ctx))) {
                ctx.deviceChanging = true;
                ctx.sync->RemoveDevice(id);
            }
        } else if (type == "set_clipboard_paused") {
            SetClipboardPaused(ctx, message.at("paused").get<bool>());
        } else if (type == "set_native_theme") {
            ctx.themePreference = message.at("theme").get<std::string>();
            RefreshUi(ctx);
        } else if (type == "upload_files") {
            EnqueueFiles(ctx, files);
        } else if (type == "choose_files") {
            SendFilesWithDialog(ctx);
        } else if (type == "set_dock_enabled") {
            SetDockEnabled(ctx, message.at("enabled").get<bool>());
        } else if (type == "remote_control_update") {
            sundeck::sync::RemoteControlChanges changes;
            const auto& c = message.at("changes");
            if (c.contains("keymap_mode")) changes.keymap_mode = c.at("keymap_mode").get<std::string>();
            if (c.contains("keymap_paused")) changes.keymap_paused = c.at("keymap_paused").get<bool>();
            if (c.contains("display_scale_mode")) {
                changes.display_scale_mode = c.at("display_scale_mode").get<std::string>();
            }
            ctx.remoteControlFeedback = nullptr;
            ctx.sync->SendRemoteControlUpdate(std::move(changes));
        } else if (type == "remote_control_refresh") {
            ctx.sync->RequestRemoteState();
        } else if (type == "switch_to_windows" || type == "open_settings") {
            if (ctx.dock) ctx.dock->SetVisibleMode(sundeck::win::DockMode::Hidden);
            OpenDashboard(ctx);
        } else if (type == "focus_dock") {
            if (ctx.ShouldShowDock()) ctx.dock->FocusForInput();
        } else if (type == "return_to_remote") {
            ShowMoonlightCheck(ctx);
        } else if (type == "open_moonlight") {
            if (!ctx.moonlightPath.empty()) {
                ::ShellExecuteW(ctx.window, L"open", ctx.moonlightPath.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
            }
        } else if (type == "open_file_transfers") {
            OpenFileTransfers(ctx, ::GetForegroundWindow());
        } else if (type == "cancel_download") {
            ctx.sync->CancelFileDownload(message.at("id").get<std::string>());
        } else if (type == "open_received_file") {
            if (ctx.dock) ctx.dock->SetVisibleMode(sundeck::win::DockMode::Hidden);
            sundeck::win::RevealFileInExplorer(
                sundeck::sync::PathFromUtf8(message.at("path").get<std::string>()));
        } else if (type == "open_inbox_folder") {
            if (ctx.dock) ctx.dock->SetVisibleMode(sundeck::win::DockMode::Hidden);
            sundeck::win::OpenInboxFolderInExplorer(sundeck::sync::DefaultInboxDirectory());
        } else if (type == "choose_moonlight") {
            ChooseMoonlightPath(ctx);
        } else if (type == "set_moonlight_optimized") {
            SetMoonlightOptimized(ctx, message.at("confirmed").get<bool>());
        } else if (type == "set_hotkey") {
            HotkeySettings candidate{message.value("enabled", false), message.value("ctrl", true),
                                     message.value("alt", true), message.value("shift", false),
                                     message.value("win", false), 0};
            candidate.virtualKey = VirtualKeyFromName(message.at("key").get<std::string>());
            (void)ApplyHotkey(ctx, candidate);
        } else if (type == "activate_host") {
            ctx.sync->ActivateHost(message.at("server_id").get<std::string>(),
                message.at("device_generation").get<std::uint64_t>(),
                message.at("connection_generation").get<std::uint64_t>(), message.at("key").get<std::string>());
        } else if (type == "migrate_legacy_license") {
            ctx.sync->MigrateLegacyLicense(message.at("server_id").get<std::string>(),
                message.at("device_generation").get<std::uint64_t>(),
                message.at("connection_generation").get<std::uint64_t>(),
                message.at("slot").get<std::string>(), message.at("revision").get<std::string>());
        } else if (type == "refresh_status") {
            ctx.sync->CheckConnection();
            ProbeOnboardingSunshine(ctx);
        } else if (type == "start_moonlight_install") {
            RunMoonlightInstallAndOptimize(ctx);
        } else if (type == "apply_moonlight_preset") {
            (void)ApplyMoonlightPresetSync(ctx, false);
        } else if (type == "restore_moonlight_backup") {
            auto cfg = sundeck::setup::MoonlightConfigurator::Default();
            if (cfg.RestoreBackup()) {
                ctx.moonlightPresetApplied = false;
                ctx.moonlightOptimized = false;
                ctx.reconnectPending = false;
                SaveSettings(ctx);
                RefreshUi(ctx);
            } else {
                ctx.lastErrorCode = "PROTO_BAD_REQUEST";
                ctx.lastError = sundeck::win::i18n::U8Str("Moonlight backup file not found.", "未找到 Moonlight 原配置备份文件。");
                RefreshUi(ctx);
            }
        } else if (type == "scan_macs") {
            ScanMacsAndTailscale(ctx);
        } else if (type == "start_tailscale_install") {
            RunTailscaleInstallOrLaunch(ctx);
        } else if (type == "launch_remote_stream") {
            LaunchOrReconnectRemoteStream(ctx, false);
        } else if (type == "reconnect_remote_stream") {
            LaunchOrReconnectRemoteStream(ctx, true);
        } else if (type == "set_quality_preset") {
            const auto preset = message.at("preset").get<std::string>();
            if (preset == "office" || preset == "smooth") {
                const auto previousPreset = ctx.qualityPreset;
                const auto previousPolicy = ctx.refreshPolicy;
                ctx.qualityPreset = preset;
                if (message.contains("refresh_policy") && message.at("refresh_policy").is_string()) {
                    const auto rp = message.at("refresh_policy").get<std::string>();
                    if (rp == "auto_high" || rp == "lock_60") ctx.refreshPolicy = rp;
                }
                if (ctx.qualityPreset != previousPreset || ctx.refreshPolicy != previousPolicy) {
                    (void)ApplyMoonlightPresetSync(ctx, true);
                }
            }
        } else if (type == "set_advanced_stream_options") {
            ctx.vsyncOverride = message.value("vsync_override", ctx.vsyncOverride);
            ctx.framePacingOverride = message.value("frame_pacing_override", ctx.framePacingOverride);
            if (message.contains("refresh_policy") && message.at("refresh_policy").is_string()) {
                const auto rp = message.at("refresh_policy").get<std::string>();
                if (rp == "auto_high" || rp == "lock_60") ctx.refreshPolicy = rp;
            }
            (void)ApplyMoonlightPresetSync(ctx, true);
        } else if (type == "complete_onboarding") {
            ctx.onboardingCompleted = true;
            SaveSettings(ctx);
            RefreshUi(ctx);
        } else if (type == "skip_onboarding_for_now") {
            ctx.onboardingCompleted = true;
            SaveSettings(ctx);
            RefreshUi(ctx);
        } else if (type == "reopen_onboarding") {
            ctx.onboardingCompleted = false;
            SaveSettings(ctx);
            RefreshUi(ctx);
            ProbeOnboardingSunshine(ctx);
        } else if (type == "open_external_url") {
            sundeck::setup::DependencyInstaller::OpenExternalUrl(message.at("url").get<std::string>());
        }
    } catch (const std::exception& error) {
        ctx.lastErrorCode = "PROTO_BAD_REQUEST";
        ctx.lastError = error.what();
        RefreshUi(ctx);
    } catch (...) {
        ctx.lastErrorCode = "PROTO_INTERNAL_ERROR";
        ctx.lastError = sundeck::win::i18n::U8Str("Unexpected error handling UI command.", "处理界面指令时发生未知异常。");
        sundeck::log::Log()->error("HandleUiCommand caught unknown exception");
        RefreshUi(ctx);
    }
}

void OpenSettingsNow(AppContext& ctx) {
    if (ctx.settings) {
        ctx.settings->Show();
        return;
    }
    sundeck::win::SettingsWindowCallbacks callbacks;
    callbacks.buildState = [&ctx] { return ctx.BuildStateJson(); };
    callbacks.onCommand = [&ctx](const nlohmann::json& message,
                                 const std::vector<std::wstring>& files) {
        HandleUiCommand(ctx, message, files);
    };
    ctx.settings = std::make_unique<sundeck::win::SettingsWindow>(std::move(callbacks));
    if (!ctx.settings->Create(ctx.instance, LocalAppDataSunDeck() / L"WebView2")) {
        ctx.settings.reset();
        ctx.tray.ShowBalloon(
            sundeck::win::i18n::W(L"Failed to Open Dashboard", L"设置页打开失败"),
            sundeck::win::i18n::W(L"WebView2 Runtime or UI assets are missing. Check logs for details.", L"WebView2 Runtime 或 ui 资源缺失，详见日志"));
    }
}

nlohmann::json* FindUpload(AppContext& ctx, const std::string& id) {
    for (auto& upload : ctx.uploads) {
        if (upload.value("id", "") == id) return &upload;
    }
    return nullptr;
}

nlohmann::json* FindDownload(AppContext& ctx, const std::string& id) {
    for (auto& dl : ctx.downloads) {
        if (dl.value("id", "") == id) return &dl;
    }
    return nullptr;
}

std::string ConnectionAction(const std::string& code) {
    using sundeck::win::i18n::U8Str;
    if (code == "PROTO_UNSUPPORTED_VERSION")
        return U8Str("Update SunDeck on your Mac and retry. Existing pairings are preserved.",
                     "请更新 Mac 上的 SunDeck 受控基座后重试，已有配对将保留。");
    if (code == "AUTH_TLS_FINGERPRINT_MISMATCH")
        return U8Str("Check the certificate fingerprint on your Mac before retrying.",
                     "证书指纹不匹配，请在 Mac 上核对设备身份后重试。");
    if (code == "NETWORK_UNAVAILABLE")
        return U8Str("Could not reach your Mac. Check the network and retry.",
                     "无法确认 Mac 连接，请检查网络后重试。");
    return {};
}

void HandleSyncEvent(AppContext& ctx, const nlohmann::json& event) {
    using namespace sundeck::sync;
    const auto type = JsonString(event, "type");
    if (type == "devices") {
        ctx.pairedDevices = JsonArray(event, "devices");
    } else if (type == "legacy_licenses") {
        ctx.legacyLicenses = JsonArray(event, "records");
    } else if (type == "pairing_result") {
        ctx.pairingResult = JsonString(event, "status");
        if (ctx.pairingResult != "pairing") ctx.deviceChanging = false;
    } else if (type == "device_action_done") {
        ctx.deviceChanging = false;
    } else if (type == "credentials") {
        ctx.companionSessionStatus.clear();
        ctx.picturePreviouslyConfirmed = false;
        ctx.activePictureObserved = false;
        ctx.activeStreamRouteTier.clear();
        ctx.activeStreamTargetHz = 0;
        ctx.deviceGeneration = JsonUint64(event, "device_generation", 0);
        ctx.legacyLicenses = nlohmann::json::array();
        ctx.activeDeviceId = JsonString(event, "server_id");
        ctx.syncState = "disconnected";
        NotifyTransferScopeChanged(ctx);
        ctx.rttMs.reset();
        ctx.networkProfile = nullptr;
        ctx.remoteState = nullptr;
        ctx.remoteControlFeedback = nullptr;
        ctx.licenseFeedback = nullptr;
        ctx.lastClipboard = nullptr;
        ctx.uploads = nlohmann::json::array();
        ctx.downloads = nlohmann::json::array();
        ctx.onboardingSunshineReachable.reset();
        ctx.lastError.clear();
        ctx.lastErrorCode.clear();
        ctx.paired = JsonBool(event, "paired", false);
        if (ctx.paired) {
            ctx.serverName = JsonString(event, "server_name");
            ctx.host = JsonString(event, "host");
            ctx.port = JsonUint16(event, "port", 48100);
            ctx.certSha256 = JsonString(event, "cert_sha256");
            ctx.clientId = JsonString(event, "client_id");
            if (event.is_object() && event.contains("network_profile")) {
                ctx.networkProfile = JsonValueOrNull(event, "network_profile");
            }
            ctx.connectionRoute = "unknown";
            ctx.routeTier = "unknown";
            ctx.tailscaleRelay.clear();
            ctx.activeStreamRoute.clear();
            ctx.lanReturnAvailable = false;
            ctx.lastError.clear();
            ctx.lastErrorCode.clear();
        } else {
            ctx.serverName.clear();
            ctx.host.clear();
            ctx.certSha256.clear();
            ctx.clientId.clear();
            ctx.networkProfile = nullptr;
            ctx.connectionRoute = "unknown";
            ctx.routeTier = "unknown";
            ctx.tailscaleRelay.clear();
            ctx.activeStreamRoute.clear();
            ctx.lanReturnAvailable = false;
            ctx.remoteState = nullptr;
            ctx.rttMs.reset();
        }
    } else if (type == "network_profile") {
        ctx.networkProfile = JsonValueOrNull(event, "network_profile");
    } else if (type == "connection_route") {
        const auto nextHost = JsonString(event, "host", ctx.host);
        if (nextHost != ctx.host) ctx.onboardingSunshineReachable.reset();
        ctx.host = nextHost;
        ctx.connectionRoute = JsonString(event, "route", ctx.connectionRoute);
        if (ctx.connectionRoute == "lan") {
            ctx.routeTier = "lan";
            ctx.tailscaleRelay.clear();
        } else {
            ctx.routeTier = sundeck::setup::RouteTierToString(
                sundeck::setup::ClassifyEndpointTier(ctx.host, ctx.lastTailscaleSnapshot));
            ctx.tailscaleRelay.clear();
            if (ctx.lastTailscaleSnapshot) {
                if (const auto peer = sundeck::setup::FindTailscalePeerByIp(*ctx.lastTailscaleSnapshot, ctx.host)) {
                    ctx.tailscaleRelay = peer->relay;
                }
            }
        }
        RefreshLanReturnState(ctx);
    } else if (type == "file_access_changed") {
        NotifyTransferScopeChanged(ctx);
    } else if (type == "sync_state") {
        const auto previousSyncState = ctx.syncState;
        ctx.syncState = JsonString(event, "state", "disconnected");
        if (ctx.syncState != "connected") {
            ctx.rttMs.reset();
            ctx.connectionRoute = "unknown";
            ctx.routeTier = "unknown";
            ctx.tailscaleRelay.clear();
        }
        if (ctx.syncState != "connected") ctx.onboardingSunshineReachable.reset();
        const auto code = JsonString(event, "code");
        if (!code.empty()) {
            ctx.lastErrorCode = code;
            ctx.lastError = ConnectionAction(code);
        } else if (ctx.syncState == "connected" && !ConnectionAction(ctx.lastErrorCode).empty()) {
            ctx.lastErrorCode.clear();
            ctx.lastError.clear();
        }
        if (previousSyncState != ctx.syncState) NotifyTransferScopeChanged(ctx);
    } else if (type == "sync_rtt") {
        ctx.rttMs = JsonInt(event, "rtt_ms", 0);
    } else if (type == "companion_session") {
        const auto status = JsonString(event, "status");
        if (status == "confirmed") ctx.picturePreviouslyConfirmed = true;
        if (status == "ended" || status.empty()) ctx.picturePreviouslyConfirmed = false;
        if (status == "ended" && JsonString(event, "reason") == "host_reclaim") {
            ctx.reconnectPending = false;
            ctx.companionSessionStatus = "host_reclaim";
        } else {
            ctx.companionSessionStatus = status;
        }
        SyncDockVisibility(ctx);
    } else if (type == "remote_state_sync") {
        ctx.remoteState = JsonValueOrNull(event, "state");
        const auto status = JsonString(event, "status", "sync");
        if (status == "rejected") {
            const auto* errObj = JsonObjectOrNull(event, "error");
            ctx.remoteControlFeedback = {
                {"ok", false},
                {"code", errObj ? JsonString(*errObj, "code", "CONTROL_APPLY_FAILED")
                                : std::string("CONTROL_APPLY_FAILED")},
                {"message", errObj ? JsonString(*errObj, "message", sundeck::win::i18n::U8("Remote control request rejected", "远程控制操作被拒绝"))
                                   : sundeck::win::i18n::U8Str("Remote control request rejected", "远程控制操作被拒绝")},
                {"rejected_fields", JsonArray(event, "rejected_fields")}
            };
        } else if (status == "applied" || status == "sync") {
            ctx.remoteControlFeedback = nullptr;
        }
        sundeck::sync::ClearRecoveredRemoteControlError(status, ctx.lastErrorCode, ctx.lastError);
    } else if (type == "error") {
        ctx.lastErrorCode = JsonString(event, "code", "PROTO_INTERNAL_ERROR");
        ctx.lastError = ConnectionAction(ctx.lastErrorCode);
        if (ctx.lastError.empty() || ctx.lastErrorCode == "NETWORK_UNAVAILABLE")
            ctx.lastError = JsonString(event, "message", "Unknown error");
        ctx.tray.ShowBalloon(sundeck::win::i18n::W(L"SunDeck Sync", L"SunDeck 同步提示"), Utf8ToWide(ctx.lastError));
    } else if (type == "clipboard") {
        ctx.lastClipboard = event;
    } else if (type == "license") {
        const auto previousTier = JsonString(ctx.license, "tier", "unknown");
        nlohmann::json clean = event.is_object() ? event : nlohmann::json::object();
        clean.erase("type");
        ctx.license = std::move(clean);
        const auto tier = JsonString(ctx.license, "tier", "unknown");
        const bool accessRestored = (previousTier == "expired" || previousTier == "unknown") &&
                                    (tier == "trial" || tier == "pro");
        if (accessRestored && !ctx.transferAuthorized) {
            NotifyTransferScopeChanged(ctx);
        } else if (ctx.transferQueue) {
            ctx.transferQueue->SetAccess(CurrentTransferAccess(ctx));
        }
    } else if (type == "license_feedback_clear") {
        ctx.licenseFeedback = nullptr;
    } else if (type == "license_feedback") {
        nlohmann::json clean = event.is_object() ? event : nlohmann::json::object();
        clean.erase("type");
        ctx.licenseFeedback = std::move(clean);
    } else if (type.starts_with("upload_")) {
        const auto id = JsonString(event, "id");
        auto* upload = FindUpload(ctx, id);
        if (type == "upload_queued") {
            if (upload == nullptr) {
                ctx.uploads.push_back({{"id", id}, {"name", JsonString(event, "name")},
                                       {"state", "queued"}, {"sent_bytes", 0},
                                       {"total_bytes", JsonUint64(event, "size_bytes", 0)},
                                       {"sha256", nullptr}});
                upload = &ctx.uploads.back();
            }
        }
        if (upload != nullptr) {
            if (type == "upload_progress") {
                (*upload)["state"] = "uploading";
                (*upload)["sent_bytes"] = JsonUint64(event, "sent_bytes", 0);
                (*upload)["total_bytes"] = JsonUint64(event, "total_bytes", 0);
            } else if (type == "upload_complete") {
                (*upload)["state"] = "complete";
                (*upload)["saved_name"] = JsonString(event, "saved_name");
                (*upload)["sha256"] = JsonString(event, "sha256");
                const auto sizeBytes = JsonUint64(event, "size_bytes", 0);
                (*upload)["sent_bytes"] = sizeBytes;
                (*upload)["total_bytes"] = sizeBytes;
            } else if (type == "upload_error") {
                (*upload)["state"] = "error";
                (*upload)["code"] = JsonString(event, "code");
                (*upload)["error"] = JsonString(event, "message", "Upload failed");
            }
        }
        if (ctx.uploads.size() > 20) ctx.uploads.erase(ctx.uploads.begin());
    } else if (type.starts_with("download_")) {
        const auto id = JsonString(event, "id");
        auto* dl = FindDownload(ctx, id);
        if (type == "download_started") {
            if (dl == nullptr) {
                ctx.downloads.push_back({
                    {"id", id},
                    {"name", JsonString(event, "name")},
                    {"state", "downloading"},
                    {"received_bytes", 0},
                    {"total_bytes", JsonUint64(event, "total_bytes", 0)},
                    {"started_at", JsonInt64(event, "timestamp", 0)},
                    {"sha256", JsonString(event, "sha256")}
                });
            }
        } else if (dl != nullptr) {
            if (type == "download_progress") {
                (*dl)["state"] = "downloading";
                (*dl)["received_bytes"] = JsonUint64(event, "received_bytes", 0);
                (*dl)["total_bytes"] = JsonUint64(event, "total_bytes", 0);
            } else if (type == "download_complete") {
                (*dl)["state"] = "complete";
                const auto savedName = JsonString(event, "saved_name");
                (*dl)["saved_name"] = savedName;
                (*dl)["saved_path"] = JsonString(event, "saved_path");
                const auto sizeBytes = JsonUint64(event, "size_bytes", 0);
                (*dl)["received_bytes"] = sizeBytes;
                (*dl)["total_bytes"] = sizeBytes;
                if (ctx.dock && ctx.dock->mode() != sundeck::win::DockMode::Hidden) {
                    ctx.dock->PostDockEvent({{"type", "dock_file_toast"}, {"item", *dl}});
                } else {
                    ctx.tray.ShowBalloon(
                        sundeck::win::i18n::W(L"File Received from Mac", L"已收到 Mac 文件"),
                        Utf8ToWide(savedName + sundeck::win::i18n::U8(" saved to SunDeckInbox", " 已保存至 SunDeckInbox")));
                }
            } else if (type == "download_error") {
                (*dl)["state"] = "error";
                (*dl)["code"] = JsonString(event, "code");
                (*dl)["error"] = JsonString(event, "message", "Download failed");
                if (ctx.dock && ctx.dock->mode() != sundeck::win::DockMode::Hidden) {
                    ctx.dock->PostDockEvent({{"type", "dock_file_toast"}, {"item", *dl}});
                }
            } else if (type == "download_cancelled") {
                (*dl)["state"] = "cancelled";
            }
        } else if (type == "download_error") {
            ctx.downloads.push_back({
                {"id", id},
                {"name", JsonString(event, "name")},
                {"state", "error"},
                {"received_bytes", 0},
                {"total_bytes", 0},
                {"code", JsonString(event, "code")},
                {"error", JsonString(event, "message", "Download failed")}
            });
        }
        if (ctx.downloads.size() > 20) ctx.downloads.erase(ctx.downloads.begin());
    }
    RefreshUi(ctx);
}

LRESULT CALLBACK HiddenWndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    auto* ctx = g_ctx;
    if (ctx == nullptr) return ::DefWindowProcW(hwnd, msg, wParam, lParam);
    try {
        if (msg == ctx->taskbarCreatedMsg && ctx->taskbarCreatedMsg != 0) {
            ctx->tray.HandleTaskbarRestart();
            return 0;
        }
        switch (msg) {
            case sundeck::win::WM_SUNDECK_TRAY:
                if (lParam == WM_LBUTTONDBLCLK) {
                    OpenDashboard(*ctx);
                } else if (lParam == NIN_BALLOONUSERCLICK && !ctx->transferNotificationJob.empty()) {
                    OpenFileTransfers(*ctx, nullptr);
                } else if (lParam == WM_RBUTTONUP || lParam == WM_CONTEXTMENU) {
                    const auto origin = ::GetForegroundWindow();
                    const int command = ctx->tray.ShowContextMenu(
                        {ctx->syncState == "connected", ctx->clipboardPaused,
                         ctx->dockEnabled, ctx->moonlightStreaming, ctx->fileTransfersReady});
                    if (command == sundeck::win::kTrayCmdReturnToRemote) {
                        ShowMoonlightCheck(*ctx);
                        OpenDashboard(*ctx);
                    }
                    if (command == sundeck::win::kTrayCmdSettings) OpenDashboard(*ctx);
                    if (command == sundeck::win::kTrayCmdFileTransfers) OpenFileTransfers(*ctx, origin);
                    if (command == sundeck::win::kTrayCmdToggleDock) SetDockEnabled(*ctx, !ctx->dockEnabled);
                    if (command == sundeck::win::kTrayCmdClipboardPause) SetClipboardPaused(*ctx, !ctx->clipboardPaused);
                    if (command == sundeck::win::kTrayCmdExit) ::DestroyWindow(hwnd);
                }
                return 0;
            case sundeck::win::WM_SUNDECK_SYNC_EVENT: {
                std::unique_ptr<nlohmann::json> event(reinterpret_cast<nlohmann::json*>(lParam));
                if (!event || !ctx->sync) return 0;
                try {
                    const auto gen = sundeck::sync::JsonUint64(*event, "device_generation", 0);
                    if (gen == ctx->sync->DeviceGeneration()) {
                        HandleSyncEvent(*ctx, *event);
                    }
                } catch (const std::exception& error) {
                    sundeck::log::Log()->error("WM_SUNDECK_SYNC_EVENT exception: {}", error.what());
                } catch (...) {
                    sundeck::log::Log()->error("WM_SUNDECK_SYNC_EVENT unknown exception");
                }
                return 0;
            }
            case sundeck::win::WM_SUNDECK_REMOTE_TEXT: {
                std::unique_ptr<RemoteTextPayload> payload(reinterpret_cast<RemoteTextPayload*>(lParam));
                if (!payload || !ctx->sync || wParam != ctx->sync->DeviceGeneration() ||
                    !ctx->sync->CanApplyClipboard(payload->clipboardEpoch)) return 1;
                try {
                    ctx->clipboard.ApplyRemoteText(payload->text, payload->sha256);
                    return 0;
                } catch (const std::exception&) {
                    return 1;
                } catch (...) {
                    return 1;
                }
            }
            case sundeck::win::WM_SUNDECK_REMOTE_IMAGE: {
                std::unique_ptr<RemoteImagePayload> payload(reinterpret_cast<RemoteImagePayload*>(lParam));
                if (!payload || !ctx->sync || wParam != ctx->sync->DeviceGeneration() ||
                    !ctx->sync->CanApplyClipboard(payload->clipboardEpoch)) return 1;
                try {
                    ctx->clipboard.ApplyRemoteImage(payload->bytes, payload->mime, payload->sha256);
                    return 0;
                } catch (const std::exception&) {
                    return 1;
                } catch (...) {
                    return 1;
                }
            }
            case sundeck::win::WM_SUNDECK_ASYNC_TASK: {
                std::unique_ptr<std::function<void()>> task(reinterpret_cast<std::function<void()>*>(lParam));
                try {
                    if (task && *task) (*task)();
                } catch (const std::exception& error) {
                    sundeck::log::Log()->error("WM_SUNDECK_ASYNC_TASK exception: {}", error.what());
                } catch (...) {
                    sundeck::log::Log()->error("WM_SUNDECK_ASYNC_TASK unknown exception");
                }
                return 0;
            }
            case WM_CLIPBOARDUPDATE:
                ctx->clipboard.SetPeerEligible(ctx->sync && ctx->sync->CanExchangeClipboard());
                ctx->clipboard.HandleClipboardUpdate();
                return 0;
            case WM_HOTKEY:
                if (wParam == sundeck::win::kFileHotkeyId) {
                    if (CheckFileSend(*ctx, true) && ctx->sync) {
                        const auto generation = ctx->sync->DeviceGeneration();
                        const auto files = sundeck::win::ExplorerSelectionOrDialog(hwnd);
                        if (generation == ctx->sync->DeviceGeneration()) EnqueueFiles(*ctx, files, true);
                    }
                }
                return 0;
            case WM_TIMER:
                if (wParam == kFocusTimer) {
                    RefreshTransferJobs(*ctx);
                    const auto moonlightInfo = sundeck::win::FindMoonlightWindow();
                    const bool running = moonlightInfo.has_value();
                    const bool streaming = sundeck::win::HasMoonlightStream();
                    const bool minimized = moonlightInfo.has_value() ? moonlightInfo->minimized : false;
                    const bool focused = moonlightInfo && moonlightInfo->streaming && moonlightInfo->foreground;

                    if (focused && ctx->moonlightPath.empty()) {
                        if (const auto detected = sundeck::win::DetectMoonlightExecutable()) {
                            ctx->moonlightPath = *detected;
                            SaveSettings(*ctx);
                        }
                    }
                    const bool monitorChanged = moonlightInfo && ctx->dockMonitor != moonlightInfo->monitor;
                    if (monitorChanged && ctx->dock) {
                        ctx->dockMonitor = moonlightInfo->monitor;
                        ctx->dock->SetMonitorAndTopOffset(moonlightInfo->monitor, ctx->dockTopOffset);
                    }

                    const bool prevLanReturn = ctx->lanReturnAvailable;
                    const auto previousDockMode = ctx->dock ? ctx->dock->mode() : sundeck::win::DockMode::Hidden;
                    const bool changed = monitorChanged || (running != ctx->moonlightRunning) ||
                                         (streaming != ctx->moonlightStreaming) ||
                                         (minimized != ctx->moonlightMinimized) ||
                                         (focused != ctx->moonlightFocused);
                    ctx->moonlightRunning = running;
                    ctx->moonlightMinimized = minimized;
                    ctx->moonlightFocused = focused;
                    ctx->moonlightStreaming = streaming;
                    if (streaming && ctx->picturePreviouslyConfirmed && !ctx->activeStreamRoute.empty()) {
                        ctx->activePictureObserved = true;
                    }
                    if (!streaming && ctx->activePictureObserved && !ctx->streamLaunching) {
                        // Losing the local window is not evidence that the Mac stopped streaming.
                        ctx->activePictureObserved = false;
                        ctx->picturePreviouslyConfirmed = false;
                        ctx->activeStreamRoute.clear();
                        ctx->activeStreamRouteTier.clear();
                        ctx->activeStreamTargetHz = 0;
                    }
                    RefreshLanReturnState(*ctx);
                    SyncDockVisibility(*ctx);
                    if (changed || prevLanReturn != ctx->lanReturnAvailable ||
                        (ctx->dock && previousDockMode != ctx->dock->mode())) {
                        RefreshUi(*ctx);
                    }
                } else if (wParam == kDiscoveryTimer) {
                    ProbeOnboardingSunshine(*ctx);
                    bool needRefresh = false;
                    if (ctx->moonlightPath.empty()) {
                        if (const auto detected = sundeck::win::DetectMoonlightExecutable()) {
                            ctx->moonlightPath = *detected;
                            ctx->moonlightInstallStatus = "ready";
                            ctx->moonlightInstallMessage = sundeck::win::i18n::U8Str("Official Moonlight detected", "已检测到官方 Moonlight");
                            (void)ApplyMoonlightPresetSync(*ctx, false);
                            needRefresh = true;
                        }
                    }
                    const auto snapshot = ctx->lanDiscovery.Snapshot();
                    if (snapshot.size() != ctx->discoveredLanMacs.size()) {
                        ctx->discoveredLanMacs = snapshot;
                        needRefresh = true;
                    }
                    if (needRefresh) {
                        RefreshUi(*ctx);
                    }
                }
                return 0;
            case WM_ENDSESSION:
                if (wParam != 0) ::DestroyWindow(hwnd);
                return 0;
            case WM_DESTROY:
                ::PostQuitMessage(0);
                return 0;
            default:
                return ::DefWindowProcW(hwnd, msg, wParam, lParam);
        }
    } catch (const std::exception& error) {
        sundeck::log::Log()->error("HiddenWndProc unhandled exception (msg={}): {}", msg, error.what());
        return 0;
    } catch (...) {
        sundeck::log::Log()->error("HiddenWndProc unhandled unknown exception (msg={})", msg);
        return 0;
    }
}

int RunSundeck(HINSTANCE instance, PWSTR cmdLine) {
    const HANDLE mutex = ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutex);
    if (mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
        ::CloseHandle(mutex);
        ::MessageBoxW(nullptr,
                      sundeck::win::i18n::W(L"SunDeck is already running (check the system tray).", L"SunDeck 已在运行中（请检查系统托盘图标）。"),
                      L"SunDeck",
                      MB_OK | MB_ICONINFORMATION);
        return 0;
    }
    const HRESULT comInit = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    AppContext ctx;
    ctx.instance = instance;
    g_ctx = &ctx;
    ctx.taskbarCreatedMsg = ::RegisterWindowMessageW(L"TaskbarCreated");
    ctx.settingsPath = LocalAppDataSunDeck() / L"sync_settings.json";
    ctx.inboxPath = PathToUtf8(sundeck::sync::DefaultInboxDirectory());
    std::filesystem::create_directories(ctx.settingsPath.parent_path());

    if (!sundeck::log::Initialize((LocalAppDataSunDeck() / L"logs").wstring())) {
        sundeck::log::Log()->error("failed to open rotating log file");
    }
    sundeck::log::Log()->info("SunDeck Win Companion starting (Phase 3)");
    LoadSettings(ctx);
    ctx.monitorMetrics = sundeck::setup::MoonlightConfigurator::ReadPrimaryMonitorMetrics();
    ctx.gpuCapability = sundeck::setup::DetectGpuDecodeCapability();
    ctx.moonlightBackupExists = sundeck::setup::MoonlightConfigurator::Default().HasBackup();
    std::error_code moonlightPathError;
    if (!ctx.moonlightPath.empty() &&
        (!sundeck::win::IsMoonlightExecutablePath(ctx.moonlightPath) ||
         !std::filesystem::is_regular_file(ctx.moonlightPath, moonlightPathError) || moonlightPathError)) {
        ctx.moonlightPath.clear();
    }
    if (ctx.moonlightPath.empty()) {
        if (const auto detected = sundeck::win::DetectMoonlightExecutable()) {
            ctx.moonlightPath = *detected;
        }
    }
    if (!ctx.moonlightPath.empty()) {
        ctx.moonlightInstallStatus = "ready";
        if (!ctx.moonlightOptimized) {
            (void)ApplyMoonlightPresetSync(ctx, false);
        } else {
            ctx.moonlightPresetApplied = true;
        }
    }

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = &HiddenWndProc;
    wc.hInstance = instance;
    wc.lpszClassName = kHiddenWindowClass;
    if (::RegisterClassExW(&wc) == 0) return 1;
    ctx.window = ::CreateWindowExW(WS_EX_TOOLWINDOW, kHiddenWindowClass, L"SunDeck", WS_OVERLAPPED,
                                   0, 0, 0, 0, nullptr, nullptr, instance, nullptr);
    if (ctx.window == nullptr) return 1;
    if (!ctx.tray.Create(ctx.window, instance, 1)) sundeck::log::Log()->error("tray creation failed");

    sundeck::sync::SyncClientService::Callbacks callbacks;
    callbacks.onEvent = [&ctx](const nlohmann::json& event) {
        auto* copy = new nlohmann::json(event);
        if (!::PostMessageW(ctx.window, sundeck::win::WM_SUNDECK_SYNC_EVENT, 0,
                            reinterpret_cast<LPARAM>(copy))) {
            delete copy;
        }
    };
    callbacks.onRemoteText = [&ctx](const std::string& text, const std::string& sha256, std::uint64_t generation, std::uint64_t clipboardEpoch) {
        auto* payload = new RemoteTextPayload{text, sha256, clipboardEpoch};
        if (!::IsWindow(ctx.window)) {
            delete payload;
            throw std::runtime_error("main window is unavailable");
        }
        if (::SendMessageW(ctx.window, sundeck::win::WM_SUNDECK_REMOTE_TEXT, static_cast<WPARAM>(generation),
                           reinterpret_cast<LPARAM>(payload)) != 0) {
            throw std::runtime_error("Windows rejected remote text clipboard");
        }
    };
    callbacks.onRemoteImage = [&ctx](const std::vector<std::byte>& bytes,
                                     const std::string& mime, const std::string& sha256, std::uint64_t generation, std::uint64_t clipboardEpoch) {
        auto* payload = new RemoteImagePayload{bytes, mime, sha256, clipboardEpoch};
        if (!::IsWindow(ctx.window)) {
            delete payload;
            throw std::runtime_error("main window is unavailable");
        }
        if (::SendMessageW(ctx.window, sundeck::win::WM_SUNDECK_REMOTE_IMAGE, static_cast<WPARAM>(generation),
                           reinterpret_cast<LPARAM>(payload)) != 0) {
            throw std::runtime_error("Windows rejected remote image clipboard");
        }
    };
    ctx.sync = std::make_unique<sundeck::sync::SyncClientService>(
        sundeck::sync::CredentialStore::Default(), std::move(callbacks));
    ctx.clipboard.SetPaused(ctx.clipboardPaused);
    ctx.sync->SetClipboardPaused(ctx.clipboardPaused);
    if (!ctx.clipboard.Start(ctx.window,
            [&ctx](std::string text, std::string sha256) { ctx.sync->SendLocalText(std::move(text), std::move(sha256)); },
            [&ctx](std::vector<std::byte> png, std::string sha256) { ctx.sync->SendLocalImage(std::move(png), std::move(sha256)); })) {
        sundeck::log::Log()->error("AddClipboardFormatListener failed");
    }
    sundeck::win::FloatingDockCallbacks dockCallbacks;
    dockCallbacks.buildState = [&ctx] { return ctx.BuildStateJson(); };
    dockCallbacks.onCommand = [&ctx](const nlohmann::json& message,
                                     const std::vector<std::wstring>& files) {
        if (sundeck::sync::JsonString(message, "type") == "open_file_transfers") {
            // Unverified stream windows cannot be selected as focus origins.
            OpenFileTransfers(ctx, nullptr);
            return;
        }
        HandleUiCommand(ctx, message, files);
    };
    dockCallbacks.onTopOffsetChanged = [&ctx](int newTopOffset, bool persist) {
        ctx.dockTopOffset = newTopOffset;
        if (persist) {
            SaveSettings(ctx);
            RefreshUi(ctx);
        }
    };
    ctx.dock = std::make_unique<sundeck::win::FloatingDockWindow>(std::move(dockCallbacks));
    if (!ctx.dock->Create(instance, LocalAppDataSunDeck() / L"WebView2")) {
        sundeck::log::Log()->error("floating dock creation failed");
    }
    (void)ApplyHotkey(ctx, ctx.hotkey);
    ctx.lanDiscovery.Start();
    ctx.sync->Start();
    if (const auto moonlightInfo = sundeck::win::FindMoonlightWindow()) {
        ctx.moonlightRunning = true;
        ctx.moonlightStreaming = moonlightInfo->streaming;
        ctx.moonlightMinimized = moonlightInfo->minimized;
        ctx.moonlightFocused = moonlightInfo->foreground;
        ctx.dockMonitor = moonlightInfo->monitor;
        if (ctx.dock) ctx.dock->SetMonitorAndTopOffset(ctx.dockMonitor, ctx.dockTopOffset);
    }
    SyncDockVisibility(ctx);
    ::SetTimer(ctx.window, kFocusTimer, 200, nullptr);
    ::SetTimer(ctx.window, kDiscoveryTimer, 1500, nullptr);
    if (!ctx.onboardingCompleted || (cmdLine != nullptr && ::wcsstr(cmdLine, L"--settings") != nullptr)) {
        OpenSettingsNow(ctx);
    }

    MSG msg;
    while (::GetMessageW(&msg, nullptr, 0, 0) > 0) {
        ::TranslateMessage(&msg);
        ::DispatchMessageW(&msg);
    }

    ctx.shuttingDown = true;
    ctx.lanDiscovery.Stop();
    ::KillTimer(ctx.window, kFocusTimer);
    ::KillTimer(ctx.window, kDiscoveryTimer);
    ::UnregisterHotKey(ctx.window, sundeck::win::kFileHotkeyId);
    {
        std::lock_guard lock(ctx.workersMutex);
        for (auto& worker : ctx.setupWorkers) {
            if (worker.joinable()) worker.join();
        }
        ctx.setupWorkers.clear();
    }
    if (ctx.onboardingProbeWorker.joinable()) ctx.onboardingProbeWorker.join();
    if (ctx.macScanWorker.joinable()) ctx.macScanWorker.join();
    ctx.dock.reset();
    ctx.settings.reset();
    ctx.transferQueue.reset();
    ctx.transferWindow.reset();
    ctx.sync.reset();
    ctx.clipboard.Stop();
    ctx.tray.Remove();
    g_ctx = nullptr;
    sundeck::log::Shutdown();
    if (SUCCEEDED(comInit)) ::CoUninitialize();
    if (mutex != nullptr) {
        ::ReleaseMutex(mutex);
        ::CloseHandle(mutex);
    }
    return 0;
}

}  // namespace

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR cmdLine, int) {
    try {
        return RunSundeck(instance, cmdLine);
    } catch (const std::exception& error) {
        if (auto* log = sundeck::log::Log()) {
            log->error("RunSundeck unhandled exception: {}", error.what());
        }
        sundeck::log::Shutdown();
        return 1;
    } catch (...) {
        if (auto* log = sundeck::log::Log()) {
            log->error("RunSundeck unhandled unknown exception");
        }
        sundeck::log::Shutdown();
        return 1;
    }
}
