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

TEST_CASE("Keep Both only applies automatically to matching conflicts in the reviewed selection", "[fs][queue]") {
    const auto conflict = [](const TransferJob& job) {
        const auto path = job.remotePath;
        return TransferConflictReview{path, FsEntry{path, FsKind::File, 42, 1234, "original"},
            path + " (1)", true};
    };
    FileTransferQueue queue([&](const TransferJob& job, const TransferControl&) -> TransferResult {
        if (!job.reviewedConflict) throw TransferNameConflict(conflict(job));
        return {.remotePath = job.reviewedConflict->previewPath};
    }, [&](const TransferJob& job, const TransferControl&) -> std::optional<TransferConflictReview> {
        return conflict(job);
    });

    REQUIRE(queue.EnqueueSelection({{.id = "first", .remotePath = "report.txt"},
                                    {.id = "same selection", .remotePath = "notes.txt"}}));
    REQUIRE(queue.Enqueue({.id = "separate selection", .remotePath = "other.txt"}));
    REQUIRE(WaitFor(queue, 0, TransferState::Conflict));
    const auto first = queue.Snapshot()[0];
    CHECK(first.batchEligible);
    CHECK_FALSE(queue.KeepBoth("first", first.reviewNumber + 1, true));
    REQUIRE(queue.KeepBoth("first", first.reviewNumber, true));
    REQUIRE(WaitFor(queue, 0, TransferState::Completed));
    REQUIRE(WaitFor(queue, 1, TransferState::Completed));
    CHECK(queue.Snapshot()[1].result->remotePath == "notes.txt (1)");
    REQUIRE(WaitFor(queue, 2, TransferState::Conflict));
    CHECK_FALSE(queue.Snapshot()[2].batchEligible);
}

TEST_CASE("Batch Skip stops at an unreviewed or changed collision", "[fs][queue]") {
    const auto conflict = [](const TransferJob& job) {
        const auto path = job.remotePath;
        return TransferConflictReview{path, FsEntry{path, FsKind::File, 42, 1234, "original"},
            path + " (1)", true};
    };
    auto changed = conflict({.remotePath = "changed.txt"});
    bool discoveredAfterPreflight = false;
    SECTION("the file at the original destination was replaced") {
        changed.target->revision = "replacement";
    }
    SECTION("the reviewed numbered destination became occupied") {
        changed.previewPath = "changed.txt (2)";
    }
    SECTION("the destination entry is now a directory") {
        changed.target->kind = FsKind::Directory;
    }
    SECTION("the destination entry cannot be identified") {
        changed.target.reset();
    }
    SECTION("a candidate was taken during the transfer attempt") {
        changed.initialCollision = false;
    }
    SECTION("the collision first appeared after selection preflight") {
        discoveredAfterPreflight = true;
    }

    FileTransferQueue queue([&](const TransferJob& job, const TransferControl&) -> TransferResult {
        if (job.id == "changed") throw TransferNameConflict(changed);
        throw TransferNameConflict(conflict(job));
    }, [&](const TransferJob& job, const TransferControl&) -> std::optional<TransferConflictReview> {
        if (job.id == "changed" && discoveredAfterPreflight) return std::nullopt;
        return conflict(job);
    });
    REQUIRE(queue.EnqueueSelection({{.id = "first", .remotePath = "first.txt"},
                                    {.id = "same", .remotePath = "same.txt"},
                                    {.id = "changed", .remotePath = "changed.txt"},
                                    {.id = "last", .remotePath = "last.txt"}}));
    REQUIRE(WaitFor(queue, 0, TransferState::Conflict));
    REQUIRE(queue.Skip("first", queue.Snapshot()[0].reviewNumber, true));
    REQUIRE(WaitFor(queue, 1, TransferState::Skipped));
    const auto skipped = queue.Snapshot()[1];
    REQUIRE(skipped.result);
    CHECK(skipped.result->remotePath == "same.txt");
    CHECK_FALSE(skipped.result->localPath);
    REQUIRE(WaitFor(queue, 2, TransferState::Conflict));
    const auto conflictRow = queue.Snapshot()[2];
    CHECK_FALSE(conflictRow.batchEligible);
    REQUIRE(queue.Skip("changed", conflictRow.reviewNumber));
    REQUIRE(WaitFor(queue, 3, TransferState::Conflict));
}

TEST_CASE("An individual decision leaves other selected conflicts waiting for review", "[fs][queue]") {
    const auto inspect = [](const TransferJob& job, const TransferControl&) {
        const auto path = job.remotePath;
        return TransferConflictReview{path, FsEntry{path, FsKind::File, 42, 1234, "original"},
            path + " (1)", true};
    };
    FileTransferQueue queue([&](const TransferJob& job, const TransferControl& control) -> TransferResult {
        throw TransferNameConflict(inspect(job, control));
    }, inspect);
    REQUIRE(queue.EnqueueSelection({{.id = "first", .remotePath = "first.txt"},
                                    {.id = "second", .remotePath = "second.txt"}}));
    REQUIRE(WaitFor(queue, 0, TransferState::Conflict));
    REQUIRE(queue.Skip("first", queue.Snapshot()[0].reviewNumber));
    REQUIRE(WaitFor(queue, 1, TransferState::Conflict));
}

TEST_CASE("A revoked selection can only retry with individual decisions", "[fs][queue]") {
    const auto inspect = [](const TransferJob& job, const TransferControl&) {
        const auto path = job.remotePath;
        return TransferConflictReview{path, FsEntry{path, FsKind::File, 42, 1234, "original"},
            path + " (1)", true};
    };
    std::promise<void> started;
    std::promise<void> resume;
    auto wait = resume.get_future();
    FileTransferQueue queue([&](const TransferJob& job, const TransferControl& control) -> TransferResult {
        if (job.reviewedConflict) {
            started.set_value();
            wait.wait_for(2s);
            control.Checkpoint();
        }
        throw TransferNameConflict(inspect(job, control));
    }, inspect);
    REQUIRE(queue.EnqueueSelection({{.id = "first", .remotePath = "first.txt"},
                                    {.id = "second", .remotePath = "second.txt"}}));
    REQUIRE(WaitFor(queue, 0, TransferState::Conflict));
    const auto oldReview = queue.Snapshot()[0].reviewNumber;
    REQUIRE(queue.KeepBoth("first", oldReview, true));
    const auto active = started.get_future().wait_for(2s);
    queue.SetAccess(TransferAccess::Revoked);
    resume.set_value();
    REQUIRE(active == std::future_status::ready);
    REQUIRE(WaitFor(queue, 0, TransferState::Failed));
    REQUIRE(WaitFor(queue, 1, TransferState::Failed));
    CHECK_FALSE(queue.Retry("second"));
    queue.SetAccess(TransferAccess::Available);
    REQUIRE(queue.Retry("second"));
    REQUIRE(WaitFor(queue, 1, TransferState::Conflict));
    const auto second = queue.Snapshot()[1];
    CHECK_FALSE(second.batchEligible);
    CHECK_FALSE(queue.Skip("second", oldReview));
}

TEST_CASE("A native transfer selection cannot span destinations or directions", "[fs][queue]") {
    FileTransferQueue queue([](const TransferJob&, const TransferControl&) {
        return TransferResult{};
    });
    auto second = TransferJob{.id = "second", .remotePath = "reports/second.txt", .localPath = "sources/second.txt"};
    SECTION("mixed directions") {
        second.direction = TransferDirection::Download;
    }
    SECTION("multiple destination folders") {
        second.remotePath = "photos/second.txt";
    }
    SECTION("multiple source folders") {
        second.localPath = "archive/second.txt";
    }
    REQUIRE_FALSE(queue.EnqueueSelection({{.id = "first", .remotePath = "reports/first.txt", .localPath = "sources/first.txt"},
                                          second}));
    CHECK(queue.Snapshot().empty());
}

TEST_CASE("Overwrite confirms only the current regular Windows destination", "[fs][queue][overwrite]") {
    FileTransferQueue queue([](const TransferJob& job, const TransferControl&) -> TransferResult {
        if (!job.reviewedConflict)
            throw TransferNameConflict({"report.txt", FsEntry{"report.txt", FsKind::File, 92, 1234, "revision"}, "report (1).txt", true});
        REQUIRE(job.conflict == TransferConflict::Overwrite);
        REQUIRE(job.reviewedConflict->target->revision == "revision");
        return {.remotePath = "report.txt"};
    });
    REQUIRE(queue.Enqueue({.id = "download", .direction = TransferDirection::Download}));
    REQUIRE(WaitFor(queue, 0, TransferState::Conflict));
    auto review = queue.Snapshot().front();
    CHECK_FALSE(queue.Overwrite("download", review.reviewNumber + 1));
    REQUIRE(queue.Overwrite("download", review.reviewNumber));
    REQUIRE(WaitFor(queue, 0, TransferState::Completed));
}

TEST_CASE("Overwrite rejects uploads and non-file conflicts", "[fs][queue][overwrite]") {
    for (const auto direction : {TransferDirection::Upload, TransferDirection::Download}) {
        FileTransferQueue queue([direction](const TransferJob&, const TransferControl&) -> TransferResult {
            const auto kind = direction == TransferDirection::Upload ? FsKind::File : FsKind::Directory;
            throw TransferNameConflict({"target", FsEntry{"target", kind, 0, 1, "revision"}, "other", true});
        });
        REQUIRE(queue.Enqueue({.id = "job", .direction = direction}));
        REQUIRE(WaitFor(queue, 0, TransferState::Conflict));
        CHECK_FALSE(queue.Overwrite("job", queue.Snapshot().front().reviewNumber));
    }
}

TEST_CASE("Each overwrite requires a fresh individual review after a destination changes", "[fs][queue][overwrite]") {
    FileTransferQueue queue([](const TransferJob& job, const TransferControl&) -> TransferResult {
        const auto revision = job.reviewedConflict ? "new" : "old";
        throw TransferNameConflict({job.remotePath, FsEntry{job.remotePath, FsKind::File, 2, 1, revision}, "other", true});
    });
    REQUIRE(queue.Enqueue({.id = "one", .direction = TransferDirection::Download, .remotePath = "one"}));
    REQUIRE(WaitFor(queue, 0, TransferState::Conflict));
    const auto first = queue.Snapshot().front().reviewNumber;
    REQUIRE(queue.Overwrite("one", first));
    REQUIRE(WaitFor(queue, 0, TransferState::Conflict));
    const auto second = queue.Snapshot().front();
    CHECK(second.reviewNumber != first);
    REQUIRE(second.conflictReview->target);
    CHECK(second.conflictReview->target->revision == "new");
    CHECK_FALSE(queue.Overwrite("one", first));
}
