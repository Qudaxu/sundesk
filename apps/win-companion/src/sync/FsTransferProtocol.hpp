#pragma once

#include <cstdint>
#include <string>
#include <string_view>

#include "sync/FileTransferQueue.hpp"

namespace sundeck::sync {

struct FsUploadRequest {
    std::string rootId;
    std::string path;
    std::string transferId;
    std::uint64_t sizeBytes = 0;
    std::uint64_t maxBytes = 4294967296ULL;
    TransferConflict conflict = TransferConflict::KeepBoth;
    std::string overwriteRevision;
    bool requireAbsent = false;
};

struct FsDownloadRequest {
    std::string rootId;
    std::string path;
    std::string revision;
    std::uint64_t sizeBytes = 0;
    std::uint64_t maxBytes = 4294967296ULL;
    TransferConflict conflict = TransferConflict::KeepBoth;
    bool requireAbsent = false;
    std::string reviewedFilename;
    // Local destination revision. The download request transmits only the remote source revision.
    std::string overwriteRevision;
};

struct FsTransferReceipt {
    std::string transferId;
    std::string path;
};

[[nodiscard]] std::string MakeFsUploadMetadata(const FsUploadRequest& request, std::string_view digest);
[[nodiscard]] std::string MakeFsDownloadRequest(const FsDownloadRequest& request);
[[nodiscard]] FsTransferReceipt ParseFsUploadReceipt(std::string_view body, const FsUploadRequest& request);

}  // namespace sundeck::sync
