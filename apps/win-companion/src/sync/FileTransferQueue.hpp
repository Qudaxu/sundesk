#pragma once

#include <condition_variable>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <list>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

#include "sync/FileBrowseProtocol.hpp"
#include "sync/SyncError.hpp"

namespace sundeck::sync {

enum class TransferDirection { Upload, Download };
enum class TransferAccess { Available, Expired, Revoked };
enum class TransferState { Queued, Preparing, Streaming, Conflict, Completed, Skipped, Cancelled, Failed };
enum class TransferConflict { KeepBoth, Overwrite };

struct TransferConflictReview {
    std::string targetPath;
    std::optional<FsEntry> target;
    std::string previewPath;
    bool initialCollision = false;
};

class TransferNameConflict : public SyncError {
public:
    explicit TransferNameConflict(TransferConflictReview details)
        : SyncError("FS_CONFLICT", "Review the destination before continuing.", 409),
          review(std::move(details)) {}

    TransferConflictReview review;
};

struct TransferJob {
    std::string id;
    TransferDirection direction = TransferDirection::Upload;
    std::string remotePath;
    std::string remoteRoot;
    std::string remoteRevision;
    std::string localRoot;
    std::string localPath;
    std::string localRevision;
    std::string serverId;
    std::uint64_t deviceGeneration = 0;
    std::uint64_t sizeBytes = 0;
    std::uint64_t maxBytes = 0;
    std::uint64_t sourceModifiedAt = 0;
    std::string sourceRootName;
    std::string destinationRootName;
    std::optional<TransferConflictReview> reviewedConflict;
    TransferConflict conflict = TransferConflict::KeepBoth;
};

struct TransferResult {
    std::string remotePath;
    std::optional<std::filesystem::path> localPath;
};

struct TransferSnapshot {
    TransferJob job;
    TransferState state = TransferState::Queued;
    std::uint64_t transferredBytes = 0;
    std::string errorCode;
    std::optional<TransferResult> result;
    std::optional<TransferConflictReview> conflictReview;
    std::uint64_t reviewNumber = 0;
    bool batchEligible = false;
};

struct TransferControl {
    std::function<void()> checkpoint;
    std::function<void()> beginStream;
    std::function<void(std::uint64_t)> progress;
    std::function<void(const std::function<void()>&)> commit;

    void Checkpoint() const { if (checkpoint) checkpoint(); }
    void BeginStream() const { if (beginStream) beginStream(); }
    void Progress(std::uint64_t bytes) const { if (progress) progress(bytes); }
    void Commit(const std::function<void()>& write) const { if (commit) commit(write); else write(); }
};

class FileTransferQueue {
public:
    using Runner = std::function<TransferResult(const TransferJob&, const TransferControl&)>;
    using Inspector = std::function<std::optional<TransferConflictReview>(const TransferJob&, const TransferControl&)>;
    explicit FileTransferQueue(Runner runner, Inspector inspector = {});
    ~FileTransferQueue();
    FileTransferQueue(const FileTransferQueue&) = delete;
    FileTransferQueue& operator=(const FileTransferQueue&) = delete;

    bool Enqueue(TransferJob job);
    bool EnqueueSelection(std::vector<TransferJob> jobs);
    bool Cancel(std::string_view id);
    bool Skip(std::string_view id, std::optional<std::uint64_t> reviewNumber = std::nullopt,
              bool applyToBatch = false);
    bool Retry(std::string_view id);
    bool KeepBoth(std::string_view id, std::uint64_t reviewNumber, bool applyToBatch = false);
    bool Overwrite(std::string_view id, std::uint64_t reviewNumber);
    void SetAccess(TransferAccess access);
    void CancelAll();
    void ClearFinished();
    [[nodiscard]] std::vector<TransferSnapshot> Snapshot() const;

private:
    enum class BatchDecision { KeepBoth, Skip };

    struct Selection {
        bool inspected = false;
        std::optional<BatchDecision> decision;
    };

    struct Item {
        TransferSnapshot view;
        std::string stopCode;
        bool committed = false;
        std::shared_ptr<Selection> selection;
        std::optional<TransferConflictReview> initialReview;
        bool confirmBatchSkip = false;
    };

    Item* Find(std::string_view id);
    Item* Next();
    void Check(const Item& item) const;
    void Run();
    void Requeue(Item& item);
    void MarkSkipped(Item& item);
    void InspectSelection(Item& item, const TransferControl& control);
    bool CanApplyToBatch(const Item& item) const;
    void HandleConflict(Item& item, std::optional<TransferConflictReview> review);

    Runner runner_;
    Inspector inspector_;
    mutable std::mutex mutex_;
    std::condition_variable wake_;
    std::list<Item> items_;
    TransferAccess access_ = TransferAccess::Available;
    bool stopping_ = false;
    std::uint64_t reviewNumber_ = 0;
    std::jthread worker_;
};

}  // namespace sundeck::sync
