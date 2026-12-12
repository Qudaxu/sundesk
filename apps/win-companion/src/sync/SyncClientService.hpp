#pragma once

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include <boost/asio/executor_work_guard.hpp>
#include <boost/asio/io_context.hpp>
#include <nlohmann/json.hpp>

#include "license/LicenseStore.hpp"
#include "sync/CredentialStore.hpp"
#include "sync/PairingUri.hpp"
#include "sync/ProtocolMessages.hpp"

namespace sundeck::sync {

class SyncClientService {
public:
    using Event = std::function<void(const nlohmann::json& event)>;
    using RemoteText = std::function<void(const std::string& text, const std::string& sha256,
                                         std::uint64_t generation, std::uint64_t clipboardEpoch)>;
    using RemoteImage = std::function<void(const std::vector<std::byte>& bytes,
                                           const std::string& mime, const std::string& sha256,
                                           std::uint64_t generation, std::uint64_t clipboardEpoch)>;

    struct Callbacks {
        Event onEvent;
        RemoteText onRemoteText;
        RemoteImage onRemoteImage;
    };

    SyncClientService(
        CredentialStore store,
        Callbacks callbacks,
        license::LicenseStore licenseStore = license::LicenseStore::Default());
    ~SyncClientService();
    SyncClientService(const SyncClientService&) = delete;
    SyncClientService& operator=(const SyncClientService&) = delete;

    void Start();
    void PairWithUri(std::string uri);
    void PairManual(std::string host, std::uint16_t port, std::string pin);
    void SelectDevice(std::string serverId);
    void RemoveDevice(std::string serverId);
    void SetClipboardPaused(bool paused) noexcept;
    [[nodiscard]] bool CanExchangeClipboard();
    [[nodiscard]] bool CanApplyClipboard(std::uint64_t epoch);
    void MigrateLegacyLicense(std::string serverId, std::uint64_t generation,
                              std::uint64_t connection, std::string slot, std::string revision);
    void ActivateHost(std::string serverId, std::uint64_t generation,
                      std::uint64_t connection, std::string rawKey);
    void RefreshServerStatus();
    void CheckConnection();

    void SendLocalText(std::string text, std::string sha256);
    void SendLocalImage(std::vector<std::byte> png, std::string sha256);
    void EnqueueFiles(std::vector<std::filesystem::path> files);
    [[nodiscard]] bool CanUploadFiles();
    void BeginStreamIntent();
    void CancelStreamIntent();
    void RequestRemoteState();
    void SendRemoteControlUpdate(RemoteControlChanges changes);
    void CancelFileDownload(const std::string& transferId);

    bool SubmitSunshinePin(const SyncCredentials& target, std::uint64_t generation,
                          const std::string& pin, std::string& errorOut);
    [[nodiscard]] std::optional<SyncCredentials> CurrentCredentialsCopy();
    [[nodiscard]] std::uint64_t DeviceGeneration() const noexcept { return deviceGeneration_; }

private:
    class WebSocketSession;

    void Emit(std::string type, nlohmann::json payload = nlohmann::json::object());
    void EmitError(const std::string& code, const std::string& message);
    void ReportException(const std::exception& error);
    void DoPair(PairingTarget target, std::string pin,
                std::optional<std::string> expectedFingerprint);
    void CreateSession();
    void ResetSession();
    void RevokeLocally();
    [[nodiscard]] std::optional<SyncCredentials> Credentials();
    void LoadActiveDevice();
    void EmitDeviceList();
    void EmitLegacyLicenses();
    void SubmitActivation(std::string serverId, std::uint64_t generation,
                          std::uint64_t connection, std::string key, std::string slot, std::string revision);
    [[nodiscard]] bool CanChangeDevice();
    void CommitDevices(SavedDevices devices);
    [[nodiscard]] std::uint64_t EventGeneration() const noexcept;
    void UpdateNetworkProfile(NetworkProfile profile);
    void UpdateActiveRoute(const std::string& host, const std::string& route);
    void SendJson(nlohmann::json message, std::optional<std::uint64_t> clipboardEpoch = std::nullopt);
    void HandleWsMessage(const nlohmann::json& message);
    void ApplySessionState(const CompanionSessionState& state);
    void RefreshCompanionSession();
    void SendAck(const std::string& id, const std::string& status,
                 std::optional<ErrorDetail> error = std::nullopt);
    void SendFileTransferAck(const std::string& transferId,
                             const std::string& status,
                             std::optional<std::uint64_t> transferredBytes = std::nullopt,
                             std::optional<std::uint64_t> totalBytes = std::nullopt,
                             std::optional<std::string> savedName = std::nullopt,
                             std::optional<ErrorDetail> error = std::nullopt);
    void HandleFileOffer(const FileOffer& offer);
    struct QueuedJob {
        std::function<void()> fn;
        bool counted = true;
    };

    void EnqueueJob(std::function<void()> job, bool countsAsActiveWork = true, bool enforceGeneration = true);
    void EnqueueDownloadJob(std::function<void()> job);
    void UploadLoop();
    void DownloadLoop();
    [[nodiscard]] Capabilities CurrentEntitlements();
    void SetHostEntitlement(std::optional<HostEntitlement> host);
    void EmitLicenseState();

    CredentialStore store_;
    license::LicenseStore licenseStore_;
    Callbacks callbacks_;
    boost::asio::io_context io_;
    boost::asio::executor_work_guard<boost::asio::io_context::executor_type> workGuard_;
    std::thread ioThread_;
    std::mutex sessionMutex_;
    std::shared_ptr<WebSocketSession> session_;
    SavedDevices savedDevices_;
    std::atomic<std::uint64_t> deviceGeneration_ = 0;
    std::atomic<unsigned> activeWork_ = 0;
    bool storeReadable_ = true;
    std::mutex credentialsMutex_;
    std::optional<SyncCredentials> credentials_;
    std::mutex licenseMutex_;
    std::optional<HostEntitlement> hostEntitlement_;
    std::uint64_t statusRevision_ = 0;
    bool activating_ = false;
    std::optional<SessionIdentity> streamIntent_;
    std::string streamStatus_;
    std::uint64_t sessionRevision_ = 0;
    std::atomic<bool> stopped_ = false;
    std::atomic<bool> clipboardPaused_ = false;
    std::atomic<bool> ownsClipboardSession_ = false;
    std::atomic<bool> hostClipboardEnabled_ = false;
    std::atomic<std::uint64_t> clipboardEpoch_ = 0;
    bool licenseConnected_ = false;
    std::atomic<std::uint64_t> licenseConnectionGeneration_ = 0;

    std::mutex jobsMutex_;
    std::condition_variable jobsReady_;
    std::deque<QueuedJob> jobs_;
    bool jobsStopped_ = false;
    std::thread uploadThread_;

    std::mutex downloadJobsMutex_;
    std::condition_variable downloadJobsReady_;
    std::deque<std::function<void()>> downloadJobs_;
    bool downloadJobsStopped_ = false;
    std::thread downloadThread_;

    std::mutex activeDownloadsMutex_;
    std::map<std::string, std::shared_ptr<std::atomic<bool>>> activeDownloads_;
};

}  // namespace sundeck::sync
