#include <catch2/catch_test_macros.hpp>

#include <chrono>
#include <future>
#include <thread>

#include "sync/FileTransferQueue.hpp"
#include "sync/SyncError.hpp"

using namespace sundeck::sync;
using namespace std::chrono_literals;

namespace {
bool WaitFor(FileTransferQueue& queue, std::size_t index, TransferState state) {
    const auto deadline = std::chrono::steady_clock::now() + 2s;
    do {
        const auto jobs = queue.Snapshot();
        if (jobs.size() > index && jobs[index].state == state) return true;
        std::this_thread::sleep_for(1ms);
    } while (std::chrono::steady_clock::now() < deadline);
    return false;
}
}

TEST_CASE("Expiry allows only the already streaming file to finish", "[fs][queue]") {
    std::promise<void> admitted;
    std::promise<void> release;
    auto wait = release.get_future();
    FileTransferQueue queue([&](const TransferJob& job, const TransferControl& control) {
        if (job.id != "first") throw SyncError("UNEXPECTED_JOB", "second job reached the transport");
        control.BeginStream();
        admitted.set_value();
        wait.wait_for(2s);
        control.Commit([] {});
        return TransferResult{.remotePath = "first.txt"};
    });

    REQUIRE(queue.Enqueue({.id = "first"}));
    REQUIRE(queue.Enqueue({.id = "second"}));
    const auto firstAdmitted = admitted.get_future().wait_for(2s);
    queue.SetAccess(TransferAccess::Expired);
    release.set_value();
    REQUIRE(firstAdmitted == std::future_status::ready);
    REQUIRE(WaitFor(queue, 0, TransferState::Completed));
    REQUIRE(WaitFor(queue, 1, TransferState::Failed));
    CHECK(queue.Snapshot()[1].errorCode == "LICENSE_PRO_REQUIRED");
}

TEST_CASE("An unresolved conflict serializes the queue and skip has a local receipt", "[fs][queue]") {
    FileTransferQueue queue([](const TransferJob& job, const TransferControl&) {
        if (job.id == "conflict") throw SyncError("FS_CONFLICT", "conflict");
        return TransferResult{.remotePath = "next.txt"};
    });
    REQUIRE(queue.Enqueue({.id = "conflict", .remotePath = "original.txt"}));
    REQUIRE(WaitFor(queue, 0, TransferState::Conflict));
    REQUIRE(queue.Enqueue({.id = "next"}));
    CHECK(queue.Snapshot()[1].state == TransferState::Queued);
    REQUIRE(queue.Skip("conflict"));
    REQUIRE(WaitFor(queue, 1, TransferState::Completed));
    const auto result = queue.Snapshot()[0];
    CHECK(result.state == TransferState::Skipped);
    REQUIRE(result.result.has_value());
    CHECK(result.result->remotePath == "original.txt");
    CHECK_FALSE(result.result->localPath.has_value());
}

TEST_CASE("Keep Both accepts only the currently reviewed destination", "[fs][queue]") {
    FileTransferQueue queue([](const TransferJob& job, const TransferControl&) -> TransferResult {
        const FsEntry target{"report.txt", FsKind::File, 92, 1234, "revision"};
        if (!job.reviewedConflict)
            throw TransferNameConflict({"report.txt", target, "report (1).txt"});
        if (job.reviewedConflict->previewPath == "report (1).txt")
            throw TransferNameConflict({"report (1).txt", target, "report (2).txt"});
        return TransferResult{.remotePath = job.reviewedConflict->previewPath};
    });
    REQUIRE(queue.Enqueue({.id = "transfer", .sizeBytes = 48, .sourceModifiedAt = 4567}));
    REQUIRE(WaitFor(queue, 0, TransferState::Conflict));
    const auto first = queue.Snapshot().front();
    REQUIRE(first.conflictReview);
    REQUIRE(first.conflictReview->target);
    CHECK(first.conflictReview->target->sizeBytes == 92);
    CHECK(first.conflictReview->target->modifiedAt == 1234);
    CHECK(first.job.sourceModifiedAt == 4567);
    REQUIRE(queue.KeepBoth("transfer", first.reviewNumber));

    REQUIRE(WaitFor(queue, 0, TransferState::Conflict));
    const auto second = queue.Snapshot().front();
    REQUIRE(second.conflictReview);
    CHECK(second.conflictReview->previewPath == "report (2).txt");
    CHECK_FALSE(queue.KeepBoth("transfer", first.reviewNumber));
    REQUIRE(queue.KeepBoth("transfer", second.reviewNumber));

    REQUIRE(WaitFor(queue, 0, TransferState::Completed));
    const auto completed = queue.Snapshot().front();
    REQUIRE(completed.result);
    CHECK(completed.result->remotePath == "report (2).txt");
}
