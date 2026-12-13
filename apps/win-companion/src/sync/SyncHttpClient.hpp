#pragma once

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <string>
#include <utility>
#include <vector>

#include <boost/asio/io_context.hpp>

#include "sync/CredentialStore.hpp"
#include "sync/FileBrowseProtocol.hpp"
#include "sync/FileDownloadReceiver.hpp"
#include "sync/FsTransferProtocol.hpp"
#include "sync/PairingUri.hpp"
#include "sync/ProtocolMessages.hpp"
#include "sync/SyncError.hpp"
#include "sync/TlsContext.hpp"

namespace sundeck::sync {

struct HttpResponse {
    unsigned int status = 0;
    std::string contentType;
    std::vector<std::byte> body;
};

class SyncHttpClient {
public:
    using Progress = std::function<void(std::uint64_t sent, std::uint64_t total)>;

    SyncHttpClient();
    [[nodiscard]] PairResponse Pair(const PairingTarget& target, const std::string& pin,
                                    const PairRequest& request, TlsContext& tls);
    [[nodiscard]] ServerStatusResponse Activate(const SyncCredentials& credentials, const std::string& key,
                                                 const std::function<bool()>& targetStillCurrent = {});
    [[nodiscard]] CompanionSessionState SessionStatus(const SyncCredentials& credentials, const SessionIdentity& identity);
    void Unpair(const SyncCredentials& credentials);
    [[nodiscard]] ServerStatusResponse Status(const SyncCredentials& credentials);
    [[nodiscard]] SunshinePairResponse SubmitSunshinePin(
        const SyncCredentials& credentials,
        const std::string& pin,
        const std::string& clientName);
    // The caller captures the active connection generation. Each request owns a
    // separate client instance and uses the same paired token and pin throughout.
    [[nodiscard]] std::vector<FsRoot> FsRoots(
        const SyncCredentials& credentials, const std::function<bool()>& targetStillCurrent);
    [[nodiscard]] std::vector<FsEntry> FsList(
        const SyncCredentials& credentials, std::string_view root, std::string_view path, bool showHidden,
        const std::function<bool()>& targetStillCurrent);
    [[nodiscard]] std::vector<FsEntry> FsStatBatch(
        const SyncCredentials& credentials, std::string_view root, const std::vector<std::string>& paths,
        const std::function<bool()>& targetStillCurrent);
    [[nodiscard]] FsEntry FsMkdir(
        const SyncCredentials& credentials, std::string_view root, std::string_view path,
        const std::function<bool()>& targetStillCurrent);
    [[nodiscard]] BlobUploadResponse UploadBlob(const SyncCredentials& credentials,
                                                const std::vector<std::byte>& bytes,
                                                const std::string& mime,
                                                const std::string& sha256);
    [[nodiscard]] std::vector<std::byte> DownloadBlob(const SyncCredentials& credentials,
                                                      const std::string& fileUrl,
                                                      const std::string& expectedSha256,
                                                      const std::string& expectedMime);
    [[nodiscard]] FileUploadResponse UploadFile(const SyncCredentials& credentials,
                                                const std::filesystem::path& file,
                                                const Progress& progress = {});
    [[nodiscard]] FileDownloadCommitResult DownloadFile(
        const SyncCredentials& credentials,
        const FileOffer& offer,
        const std::filesystem::path& destinationDir,
        const Progress& progress = {},
        const std::atomic<bool>* cancelFlag = nullptr,
        const DiskFreeSpaceProbe& diskProbe = {});

    [[nodiscard]] FsTransferReceipt FsUpload(
        const SyncCredentials& credentials, const FsUploadRequest& request,
        const std::filesystem::path& source, const TransferControl& control = {},
        std::string_view localRevision = {});
    [[nodiscard]] std::filesystem::path FsDownload(
        const SyncCredentials& credentials, const FsDownloadRequest& request,
        const std::filesystem::path& destinationDir, const TransferControl& control = {},
        const DiskFreeSpaceProbe& diskProbe = {});

private:
    HttpResponse Perform(const PairingTarget& target, TlsContext& tls,
                         const std::string& method, const std::string& path,
                         const std::string& token, const std::string& contentType,
                         const std::vector<std::byte>& body,
                         const std::vector<std::pair<std::string, std::string>>& headers = {},
                         const std::function<bool()>& targetStillCurrent = {},
                         std::uint64_t bodyLimit = 11 * 1024 * 1024);
    [[nodiscard]] std::string Browse(const SyncCredentials& credentials, std::string_view operation,
                                     std::string body, const std::function<bool()>& targetStillCurrent);
    [[nodiscard]] static std::vector<std::byte> Bytes(std::string_view value);
    [[nodiscard]] static std::string Text(const std::vector<std::byte>& value);
    void CheckStatus(const HttpResponse& response);

    boost::asio::io_context io_;
};

}  // namespace sundeck::sync
