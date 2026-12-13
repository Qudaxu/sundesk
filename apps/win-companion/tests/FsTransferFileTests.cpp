#include <catch2/catch_test_macros.hpp>

#include <chrono>
#include <filesystem>
#include <fstream>

#include "sync/FsTransferFile.hpp"
#include "sync/FsTransferProtocol.hpp"
#include <nlohmann/json.hpp>
#include "sync/SyncError.hpp"

using namespace sundeck::sync;

namespace {
class Folder {
public:
    Folder() : path(std::filesystem::canonical(std::filesystem::temp_directory_path()) /
                    ("sundeck-g2-test-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()))) {
        std::filesystem::create_directory(path);
    }
    ~Folder() { std::error_code error; std::filesystem::remove_all(path, error); }
    const std::filesystem::path path;
};
}

TEST_CASE("Atomic download keeps a racing target and handles a long Chinese name", "[fs][download]") {
    Folder folder;
    std::string name;
    for (unsigned i = 0; i < 82; ++i) name += "文";
    name += ".txt";
    FsDownloadFile writer(folder.path, name, 3);
    const std::string data = "new";
    writer.Write(std::as_bytes(std::span(data.data(), data.size())));
    const auto original = folder.path / PathFromUtf8(name);
    { std::ofstream stream(original); stream << "old"; }
    const auto result = writer.Commit();
    CHECK(result != original);
    std::string originalData;
    std::ifstream(original) >> originalData;
    CHECK(originalData == "old");
    std::string received;
    std::ifstream(result) >> received;
    CHECK(received == "new");
}

TEST_CASE("Incomplete download leaves no temporary file and a zero-byte reserved name can commit", "[fs][download]") {
    Folder folder;
    {
        FsDownloadFile abandoned(folder.path, "incomplete.txt", 1);
        CHECK_THROWS_AS(abandoned.Commit(), SyncError);
    }
    CHECK(std::filesystem::is_empty(folder.path));
    FsDownloadFile empty(folder.path, "LPT¹.txt", 0);
    const auto result = empty.Commit();
    CHECK(Utf8FromPath(result.filename()) == "_LPT¹.txt");
    CHECK(std::filesystem::file_size(result) == 0);
}

TEST_CASE("An unreviewed download collision cannot select another name", "[fs][download]") {
    Folder folder;
    const auto target = folder.path / "target";
    {
        FsDownloadFile writer(folder.path, "target", 0);
        std::ofstream(target) << "local";
        CHECK_THROWS_AS(writer.Commit(true), SyncError);
    }
    auto entry = std::filesystem::directory_iterator(folder.path);
    REQUIRE(entry != std::filesystem::directory_iterator{});
    CHECK(entry->path() == target);
    CHECK(++entry == std::filesystem::directory_iterator{});
    std::string existing;
    std::ifstream(target) >> existing;
    CHECK(existing == "local");
}

TEST_CASE("A reviewed download name is checked exclusively after its data has been flushed", "[fs][download]") {
    Folder folder;
    const auto reviewed = NumberedTransferFilename("report.txt", 1);
    REQUIRE(reviewed == "report (1).txt");
    const auto target = folder.path / reviewed;
    {
        FsDownloadFile writer(folder.path, reviewed, 0);
        writer.PrepareCommit();
        std::ofstream(target) << "written while this download was awaiting commit";
        CHECK_THROWS_AS(writer.Commit(true), SyncError);
    }
    REQUIRE(std::filesystem::is_regular_file(target));
    CHECK_FALSE(std::filesystem::exists(folder.path / "report (1) (1).txt"));
    CHECK(std::filesystem::file_size(target) > 0);
}

TEST_CASE("An exclusive upload receipt cannot substitute another destination", "[fs]") {
    using namespace sundeck::sync;
    FsUploadRequest request{.path = "folder/report (1).txt",
                            .transferId = "550e8400-e29b-41d4-a716-446655440010"};
    request.requireAbsent = true;
    const auto receipt = nlohmann::json{{"transfer_id", request.transferId},
        {"path", "folder/report (2).txt"}, {"status", "completed"}}.dump();
    CHECK_THROWS_AS(ParseFsUploadReceipt(receipt, request), SyncError);
}
