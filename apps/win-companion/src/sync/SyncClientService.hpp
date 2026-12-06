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
#include "license/LicenseVerifier.hpp"
#include "sync/CredentialStore.hpp"
#include "sync/PairingUri.hpp"
#include "sync/ProtocolMessages.hpp"

namespace sundeck::sync {

class SyncClientService {
public:
    using Event = std::function<void(const nlohmann::json& event)>;
    using RemoteText = std::function<void(const std::string& text, const std::string& sha256,
                                         std::uint64_t generation)>;
    using RemoteImage = std::function<void(const std::vector<std::byte>& bytes,
                                           const std::string& mime, const std::string& sha256,
                                           std::uint64_t generation)>;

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
    void BindLegacyLicense();
    void SetClipboardPaused(bool paused) noexcept;
    void SetStrictLicenseEnforcement(bool enabled);
    void ImportManualLicense(std::string rawKey);
    void ClearLocalLicense();
    void RefreshServerStatus();

    void SendLocalText(std::string text, std::string sha256);
    void SendLocalImage(std::vector<std::byte> png, std::string sha256);
    void EnqueueFiles(std::vector<std::filesystem::path> files);
    [[nodiscard]] bool CanUploadFiles();
    void RequestRemoteState();
    void SendRemoteControlUpdate(RemoteControlChanges changes);
    void CancelFileDownload(const std::string& transferId);

    bool SubmitSunshinePin(const std::string& pin, std::string& errorOut);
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
    void LoadActiveLicense();
    [[nodiscard]] license::LicenseStore ActiveLicenseStore() const;
    [[nodiscard]] bool CanChangeDevice();
    void CommitDevices(SavedDevices devices);
    [[nodiscard]] std::uint64_t EventGeneration() const noexcept;
    void UpdateNetworkProfile(NetworkProfile profile);
    void UpdateActiveRoute(const std::string& host, const std::string& route);
    void SendJson(nlohmann::json message);
    void HandleWsMessage(const nlohmann::json& message);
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
    [[nodiscard]] license::LicenseEntitlements CurrentEntitlements();
    void ApplyLicenseKey(const std::string& rawKey, const std::string& source,
                         bool persist, bool emitFeedback);
    void EmitLicenseState();

    CredentialStore store_;
    license::LicenseStore licenseStore_;
    license::LicenseVerifier licenseVerifier_;
    Callbacks callbacks_;
    boost::asio::io_context io_;
    boost::asio::executor_work_guard<boost::asio::io_context::executor_type> workGuard_;
    std::thread ioThread_;
    std::mutex sessionMutex_;
    std::shared_ptr<WebSocketSession> session_;
    SavedDevices savedDevices_;
    std::atomic<std::uint64_t> deviceGeneration_ = 0;
    std::atomic<unsigned> activeWork_ = 0;
    bool legacyLicenseAvailable_ = false;
    bool storeReadable_ = true;
    std::mutex credentialsMutex_;
    std::optional<SyncCredentials> credentials_;
    std::mutex licenseMutex_;
    license::LicenseVerificationResult licenseResult_;
    std::string licenseSource_ = "none";
    std::atomic<bool> stopped_ = false;
    std::atomic<bool> clipboardPaused_ = false;
    std::atomic<bool> strictLicenseEnforced_ = license::IsStrictLicenseEnforcementEnabled();
    std::atomic<bool> hostTrialExpired_ = false;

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
