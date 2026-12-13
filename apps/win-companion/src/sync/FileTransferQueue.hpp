#pragma once

#include <condition_variable>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <list>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

namespace sundeck::sync {

enum class TransferDirection { Upload, Download };
enum class TransferAccess { Available, Expired, Revoked };
enum class TransferState { Queued, Preparing, Streaming, Conflict, Completed, Skipped, Cancelled, Failed };
enum class TransferConflict { KeepBoth, Overwrite };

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
    TransferConflict conflict = TransferConflict::KeepBoth;
    std::string overwriteRevision;
    bool conflictReviewed = false;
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
    explicit FileTransferQueue(Runner runner);
    ~FileTransferQueue();
    FileTransferQueue(const FileTransferQueue&) = delete;
    FileTransferQueue& operator=(const FileTransferQueue&) = delete;

    bool Enqueue(TransferJob job);
    bool Cancel(std::string_view id);
    bool Skip(std::string_view id);
    bool Retry(std::string_view id);
    bool Resolve(std::string_view id, TransferConflict choice, std::string revision = {});
    void SetAccess(TransferAccess access);
    void CancelAll();
    void ClearFinished();
    [[nodiscard]] std::vector<TransferSnapshot> Snapshot() const;

private:
    struct Item {
        TransferSnapshot view;
        std::string stopCode;
        bool committed = false;
    };

    Item* Find(std::string_view id);
    Item* Next();
    void Check(const Item& item) const;
    void Run();
    void Requeue(Item& item);

    Runner runner_;
    mutable std::mutex mutex_;
    std::condition_variable wake_;
    std::list<Item> items_;
    TransferAccess access_ = TransferAccess::Available;
    bool stopping_ = false;
    std::jthread worker_;
};

}  // namespace sundeck::sync
