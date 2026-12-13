#include "sync/FileTransferQueue.hpp"

#include <algorithm>
#include <unordered_set>
#include <utility>

#include "sync/SyncError.hpp"

namespace sundeck::sync {
namespace {

constexpr auto kCancelled = "FILE_OFFER_CANCELLED";
constexpr auto kExpired = "LICENSE_PRO_REQUIRED";
constexpr auto kRevoked = "FS_PATH_FORBIDDEN";

bool IsWaiting(TransferState state) {
    return state == TransferState::Queued || state == TransferState::Conflict;
}

std::string_view Parent(std::string_view path) {
    const auto slash = path.rfind('/');
    return slash == std::string_view::npos ? std::string_view{} : path.substr(0, slash);
}

bool SameTransferScope(const TransferJob& first, const TransferJob& job) {
    return job.direction == first.direction && job.serverId == first.serverId &&
        job.deviceGeneration == first.deviceGeneration && job.remoteRoot == first.remoteRoot &&
        job.localRoot == first.localRoot && Parent(job.remotePath) == Parent(first.remotePath) &&
        (job.direction == TransferDirection::Upload ? Parent(job.localPath) == Parent(first.localPath)
                                                    : job.localPath == first.localPath);
}

bool IsFileCollision(const std::optional<TransferConflictReview>& review) {
    return review && review->initialCollision && review->target && review->target->kind == FsKind::File &&
        !review->target->revision.empty() && !review->targetPath.empty() && !review->previewPath.empty();
}

bool SameFileCollision(const std::optional<TransferConflictReview>& initial,
                       const std::optional<TransferConflictReview>& fresh) {
    return IsFileCollision(initial) && IsFileCollision(fresh) &&
        initial->targetPath == fresh->targetPath && initial->previewPath == fresh->previewPath &&
        initial->target->revision == fresh->target->revision &&
        initial->target->sizeBytes == fresh->target->sizeBytes &&
        initial->target->modifiedAt == fresh->target->modifiedAt;
}

}  // namespace

FileTransferQueue::FileTransferQueue(Runner runner, Inspector inspector)
    : runner_(std::move(runner)), inspector_(std::move(inspector)), worker_([this] { Run(); }) {}

FileTransferQueue::~FileTransferQueue() {
    {
        std::lock_guard lock(mutex_);
        stopping_ = true;
    }
    wake_.notify_one();
    worker_.join();
}

FileTransferQueue::Item* FileTransferQueue::Find(std::string_view id) {
    const auto it = std::ranges::find_if(items_, [&](const Item& item) { return item.view.job.id == id; });
    return it == items_.end() ? nullptr : &*it;
}

bool FileTransferQueue::Enqueue(TransferJob job) {
    return EnqueueSelection({std::move(job)});
}

bool FileTransferQueue::EnqueueSelection(std::vector<TransferJob> jobs) {
    std::lock_guard lock(mutex_);
    if (jobs.empty() || access_ != TransferAccess::Available) return false;
    const auto& first = jobs.front();
    std::unordered_set<std::string_view> ids;
    for (const auto& job : jobs) {
        if (job.id.empty() || Find(job.id) || !ids.insert(job.id).second ||
            !SameTransferScope(first, job)) return false;
    }
    auto selection = inspector_ && jobs.size() > 1 ? std::make_shared<Selection>() : nullptr;
    std::list<Item> pending;
    for (auto& job : jobs) {
        job.reviewedConflict.reset();
        job.conflict = TransferConflict::KeepBoth;
        TransferSnapshot view;
        view.job = std::move(job);
        pending.push_back({.view = std::move(view), .selection = selection});
    }
    items_.splice(items_.end(), pending);
    wake_.notify_one();
    return true;
}

bool FileTransferQueue::Cancel(std::string_view id) {
    std::lock_guard lock(mutex_);
    auto* item = Find(id);
    if (!item || item->committed) return false;
    if (!IsWaiting(item->view.state) && item->view.state != TransferState::Preparing &&
        item->view.state != TransferState::Streaming) return false;
    if (item->selection) item->selection->decision.reset();
    if (IsWaiting(item->view.state)) {
        item->view.state = TransferState::Cancelled;
        wake_.notify_one();
        return true;
    }
    if (item->stopCode.empty()) item->stopCode = kCancelled;
    return true;
}

bool FileTransferQueue::Skip(std::string_view id, std::optional<std::uint64_t> reviewNumber, bool applyToBatch) {
    std::lock_guard lock(mutex_);
    auto* item = Find(id);
    if (!item || !IsWaiting(item->view.state) || access_ != TransferAccess::Available) return false;
    if (reviewNumber && (item->view.state != TransferState::Conflict ||
                         item->view.reviewNumber != *reviewNumber)) return false;
    if (applyToBatch) {
        if (!reviewNumber || !CanApplyToBatch(*item)) return false;
        item->confirmBatchSkip = true;
        Requeue(*item);
    } else {
        MarkSkipped(*item);
        wake_.notify_one();
    }
    return true;
}

void FileTransferQueue::MarkSkipped(Item& item) {
    item.view.state = TransferState::Skipped;
    item.view.errorCode.clear();
    item.view.conflictReview.reset();
    item.view.result = TransferResult{item.view.job.remotePath, std::nullopt};
}

void FileTransferQueue::Requeue(Item& item) {
    item.stopCode.clear();
    item.view.state = TransferState::Queued;
    item.view.transferredBytes = 0;
    item.view.errorCode.clear();
    item.view.result.reset();
    item.view.conflictReview.reset();
    wake_.notify_one();
}

bool FileTransferQueue::Retry(std::string_view id) {
    std::lock_guard lock(mutex_);
    auto* item = Find(id);
    if (!item || access_ != TransferAccess::Available ||
        (item->view.state != TransferState::Failed && item->view.state != TransferState::Cancelled)) return false;
    item->view.job.reviewedConflict.reset();
    item->view.job.conflict = TransferConflict::KeepBoth;
    item->selection.reset();
    item->confirmBatchSkip = false;
    Requeue(*item);
    return true;
}

bool FileTransferQueue::KeepBoth(std::string_view id, std::uint64_t reviewNumber, bool applyToBatch) {
    std::lock_guard lock(mutex_);
    auto* item = Find(id);
    if (!item || item->view.state != TransferState::Conflict || access_ != TransferAccess::Available) return false;
    if (item->view.reviewNumber != reviewNumber || !item->view.conflictReview ||
        item->view.conflictReview->previewPath.empty()) return false;
    if (applyToBatch) {
        if (!CanApplyToBatch(*item)) return false;
        item->selection->decision = BatchDecision::KeepBoth;
    }
    item->view.job.conflict = TransferConflict::KeepBoth;
    item->view.job.reviewedConflict = std::move(item->view.conflictReview);
    Requeue(*item);
    return true;
}

bool FileTransferQueue::Overwrite(std::string_view id, std::uint64_t reviewNumber) {
    std::lock_guard lock(mutex_);
    auto* item = Find(id);
    if (!item || item->view.state != TransferState::Conflict || access_ != TransferAccess::Available ||
        item->view.job.direction != TransferDirection::Download || item->view.reviewNumber != reviewNumber ||
        !item->view.conflictReview || item->view.conflictReview->targetPath.empty() ||
        !item->view.conflictReview->target || item->view.conflictReview->target->kind != FsKind::File ||
        item->view.conflictReview->target->revision.empty()) return false;
    if (item->selection) item->selection->decision.reset();
    item->view.job.conflict = TransferConflict::Overwrite;
    item->view.job.reviewedConflict = std::move(item->view.conflictReview);
    Requeue(*item);
    return true;
}

void FileTransferQueue::SetAccess(TransferAccess access) {
    std::lock_guard lock(mutex_);
    access_ = access;
    if (access == TransferAccess::Available) return;
    const auto code = access == TransferAccess::Expired ? kExpired : kRevoked;
    for (auto& item : items_) {
        if (item.selection) item.selection->decision.reset();
        if (IsWaiting(item.view.state)) {
            item.view.errorCode = code;
            item.view.state = TransferState::Failed;
        } else if (!item.committed && (item.view.state == TransferState::Preparing ||
                   (access == TransferAccess::Revoked && item.view.state == TransferState::Streaming))) {
            if (access == TransferAccess::Revoked || item.stopCode.empty()) item.stopCode = code;
        }
    }
}

std::vector<TransferSnapshot> FileTransferQueue::Snapshot() const {
    std::lock_guard lock(mutex_);
    std::vector<TransferSnapshot> result;
    result.reserve(items_.size());
    for (const auto& item : items_) {
        auto& view = result.emplace_back(item.view);
        view.batchEligible = CanApplyToBatch(item);
    }
    return result;
}

void FileTransferQueue::CancelAll() {
    std::lock_guard lock(mutex_);
    for (auto& item : items_) {
        if (item.selection) item.selection->decision.reset();
        if (IsWaiting(item.view.state)) {
            item.view.state = TransferState::Cancelled;
            item.view.errorCode.clear();
        } else if (!item.committed && item.stopCode.empty() &&
                   (item.view.state == TransferState::Preparing || item.view.state == TransferState::Streaming)) {
            item.stopCode = kCancelled;
        }
    }
}

void FileTransferQueue::ClearFinished() {
    std::lock_guard lock(mutex_);
    items_.remove_if([](const Item& item) {
        return item.view.state == TransferState::Completed || item.view.state == TransferState::Skipped ||
            item.view.state == TransferState::Cancelled || item.view.state == TransferState::Failed;
    });
}

FileTransferQueue::Item* FileTransferQueue::Next() {
    for (auto& item : items_) {
        if (!IsWaiting(item.view.state)) continue;
        return item.view.state == TransferState::Conflict ? nullptr : &item;
    }
    return nullptr;
}

void FileTransferQueue::Check(const Item& item) const {
    if (stopping_) throw SyncError(kCancelled, "File transfer cancelled.");
    if (!item.stopCode.empty()) throw SyncError(item.stopCode, "File transfer is no longer allowed.");
}

void FileTransferQueue::InspectSelection(Item& item, const TransferControl& control) {
    std::vector<TransferJob> jobs;
    std::shared_ptr<Selection> selection;
    {
        std::lock_guard lock(mutex_);
        selection = item.selection;
        if (!selection || selection->inspected) return;
        selection->inspected = true;
        for (const auto& candidate : items_) {
            if (candidate.selection == selection &&
                (candidate.view.state == TransferState::Queued || &candidate == &item))
                jobs.push_back(candidate.view.job);
        }
    }
    for (const auto& job : jobs) {
        control.Checkpoint();
        try {
            auto review = inspector_(job, control);
            std::lock_guard lock(mutex_);
            if (auto* candidate = Find(job.id); candidate && candidate->selection == selection)
                candidate->initialReview = std::move(review);
        } catch (...) {
            // A destination that cannot be preflighted still receives individual review.
        }
    }
}

bool FileTransferQueue::CanApplyToBatch(const Item& item) const {
    return item.view.state == TransferState::Conflict && item.selection &&
        SameFileCollision(item.initialReview, item.view.conflictReview) &&
        std::ranges::any_of(items_, [&](const Item& candidate) {
            return &candidate != &item && candidate.selection == item.selection &&
                candidate.view.state == TransferState::Queued && IsFileCollision(candidate.initialReview);
        });
}

void FileTransferQueue::HandleConflict(Item& item, std::optional<TransferConflictReview> review) {
    const bool wasReviewed = item.view.job.reviewedConflict.has_value();
    item.view.job.conflict = TransferConflict::KeepBoth;
    item.view.job.reviewedConflict.reset();
    item.view.conflictReview = std::move(review);
    item.view.reviewNumber = ++reviewNumber_;
    item.view.state = TransferState::Conflict;
    auto& selection = item.selection;
    if (selection && selection->decision) {
        if (!wasReviewed && SameFileCollision(item.initialReview, item.view.conflictReview)) {
            if (*selection->decision == BatchDecision::Skip) {
                MarkSkipped(item);
            } else {
                item.view.job.reviewedConflict = std::move(item.view.conflictReview);
                Requeue(item);
            }
            return;
        }
        selection->decision.reset();
    }
}

void FileTransferQueue::Run() {
    while (true) {
        Item* item = nullptr;
        TransferJob job;
        bool confirmBatchSkip = false;
        {
            std::unique_lock lock(mutex_);
            wake_.wait(lock, [&] { return stopping_ || (item = Next()) != nullptr; });
            if (stopping_) return;
            item->view.state = TransferState::Preparing;
            job = item->view.job;
            confirmBatchSkip = std::exchange(item->confirmBatchSkip, false);
        }
        const TransferControl control{
            .checkpoint = [this, item] {
                std::lock_guard lock(mutex_);
                Check(*item);
            },
            .beginStream = [this, item] {
                std::lock_guard lock(mutex_);
                Check(*item);
                item->view.state = TransferState::Streaming;
            },
            .progress = [this, item](std::uint64_t bytes) {
                std::lock_guard lock(mutex_);
                Check(*item);
                item->view.transferredBytes = bytes;
            },
            .commit = [this, item](const std::function<void()>& write) {
                std::lock_guard lock(mutex_);
                Check(*item);
                write();
                item->committed = true;
            }
        };
        std::optional<TransferResult> result;
        std::optional<TransferConflictReview> review;
        std::string error;
        try {
            if (confirmBatchSkip) {
                review = inspector_(job, control);
                error = "FS_CONFLICT";
            } else {
                InspectSelection(*item, control);
                result = runner_(job, control);
            }
        } catch (TransferNameConflict& failure) {
            error = failure.code;
            review = std::move(failure.review);
        } catch (const SyncError& failure) {
            error = failure.code;
        } catch (...) {
            error = "FILE_IO_ERROR";
        }
        std::lock_guard lock(mutex_);
        if (!item->committed && !item->stopCode.empty()) {
            error = item->stopCode;
            result.reset();
            review.reset();
        }
        item->view.result = std::move(result);
        item->view.errorCode = std::move(error);
        if (item->view.result) {
            item->view.state = TransferState::Completed;
        } else if (item->view.errorCode == "FS_CONFLICT" && access_ == TransferAccess::Available) {
            if (confirmBatchSkip && item->selection && SameFileCollision(item->initialReview, review)) {
                item->selection->decision = BatchDecision::Skip;
                MarkSkipped(*item);
            } else {
                HandleConflict(*item, std::move(review));
            }
        } else {
            if (item->selection) item->selection->decision.reset();
            item->view.state = item->view.errorCode == kCancelled ? TransferState::Cancelled : TransferState::Failed;
        }
    }
}

}  // namespace sundeck::sync
