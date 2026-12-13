#include <catch2/catch_test_macros.hpp>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iterator>

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

#include "sync/FsTransferFile.hpp"
#include "sync/FsTransferProtocol.hpp"
#include <nlohmann/json.hpp>
#include "sync/SyncError.hpp"

using namespace sundeck::sync;

namespace {
class Folder {
public:
    explicit Folder(const std::filesystem::path& parent = std::filesystem::temp_directory_path())
        : path(std::filesystem::canonical(parent) /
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

TEST_CASE("The download request carries the source revision only", "[fs][download][overwrite]") {
    const FsDownloadRequest request{.rootId = "550e8400-e29b-41d4-a716-446655440011",
        .path = "report.txt", .revision = "remote-source", .sizeBytes = 0,
        .conflict = TransferConflict::Overwrite, .reviewedFilename = "report.txt",
        .overwriteRevision = "local-destination"};
    CHECK(nlohmann::json::parse(MakeFsDownloadRequest(request)) == nlohmann::json{
        {"root_id", request.rootId}, {"path", "report.txt"}, {"revision", "remote-source"}});
}

#ifdef _WIN32
namespace {

std::string ReviewedRevision(const std::filesystem::path& path) {
    const auto file = CreateFileW(path.c_str(), FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING,
        FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    REQUIRE(file != INVALID_HANDLE_VALUE);
    FILE_BASIC_INFO basic{};
    BY_HANDLE_FILE_INFORMATION identity{};
    const bool inspected = GetFileInformationByHandleEx(file, FileBasicInfo, &basic, sizeof(basic)) &&
                           GetFileInformationByHandle(file, &identity);
    CloseHandle(file);
    REQUIRE(inspected);
    const auto index = (std::uint64_t{identity.nFileIndexHigh} << 32) | identity.nFileIndexLow;
    return WindowsFileRevision(index, basic.CreationTime.QuadPart, basic.ChangeTime.QuadPart,
                               basic.LastWriteTime.QuadPart);
}

std::string Contents(const std::filesystem::path& path) {
    std::ifstream stream(path, std::ios::binary);
    REQUIRE(stream);
    return {std::istreambuf_iterator<char>(stream), std::istreambuf_iterator<char>()};
}

void RequireTransactionalVolume(const std::filesystem::path& path) {
    const auto root = path.root_path();
    DWORD flags = 0;
    REQUIRE(GetVolumeInformationW(root.c_str(), nullptr, 0, nullptr, nullptr, &flags, nullptr, 0));
    if ((flags & FILE_SUPPORTS_TRANSACTIONS) == 0) SKIP("Set TEMP and TMP to a local NTFS volume with TxF.");
    REQUIRE(CanSafelyOverwrite(path));
}

std::ptrdiff_t CountEntries(const Folder& folder) {
    return std::distance(std::filesystem::directory_iterator(folder.path),
                         std::filesystem::directory_iterator());
}

}  // namespace

TEST_CASE("An NTFS download replaces only the reviewed file after all bytes are ready",
          "[fs][download][overwrite][ntfs]") {
    Folder folder;
    RequireTransactionalVolume(folder.path);
    const auto target = folder.path / "report.txt";
    std::ofstream(target) << "local";
    FsDownloadFile writer(folder.path, "report.txt", 3, {}, ReviewedRevision(target));
    writer.Write(std::as_bytes(std::span<const char>("new", 3)));
    writer.PrepareCommit();
    CHECK(Contents(target) == "local");
    CHECK(CountEntries(folder) == 1);
    CHECK(writer.Commit() == target);
    CHECK(Contents(target) == "new");
    CHECK(CountEntries(folder) == 1);
}

TEST_CASE("NTFS rejects a newly changed destination and rolls back the download",
          "[fs][download][overwrite][ntfs]") {
    Folder folder;
    RequireTransactionalVolume(folder.path);
    const auto target = folder.path / "report.txt";
    std::ofstream(target) << "local";
    const auto revision = ReviewedRevision(target);
    FsDownloadFile writer(folder.path, "report.txt", 0, {}, revision);
    writer.PrepareCommit();

    SECTION("in-place edit") {
        std::ofstream(target, std::ios::trunc) << "edited";
        REQUIRE(ReviewedRevision(target) != revision);
        CHECK_THROWS_AS(writer.Commit(), SyncError);
        CHECK(Contents(target) == "edited");
        CHECK(CountEntries(folder) == 1);
    }
    SECTION("replacement file") {
        const auto renamed = folder.path / "original.txt";
        std::filesystem::rename(target, renamed);
        std::ofstream(target) << "new writer";
        CHECK_THROWS_AS(writer.Commit(), SyncError);
        CHECK(Contents(target) == "new writer");
        CHECK(Contents(renamed) == "local");
        CHECK(CountEntries(folder) == 2);
    }
    SECTION("removed file") {
        std::filesystem::remove(target);
        CHECK_THROWS_AS(writer.Commit(), SyncError);
        CHECK(CountEntries(folder) == 0);
    }
    SECTION("another writer holds the file open") {
        std::ofstream held(target, std::ios::app);
        REQUIRE(held);
        CHECK_THROWS_AS(writer.Commit(), SyncError);
        held.close();
        CHECK(Contents(target) == "local");
        CHECK(CountEntries(folder) == 1);
    }
    SECTION("hard link added") {
        const auto alias = folder.path / "also-report.txt";
        std::filesystem::create_hard_link(target, alias);
        CHECK_THROWS_AS(writer.Commit(), SyncError);
        CHECK(Contents(target) == "local");
        CHECK(Contents(alias) == "local");
        CHECK(CountEntries(folder) == 2);
    }
    SECTION("symbolic link substituted") {
        const auto other = folder.path / "separate.txt";
        std::ofstream(other) << "separate";
        std::filesystem::remove(target);
        if (!CreateSymbolicLinkW(target.c_str(), other.c_str(), SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE)) {
            const auto error = GetLastError();
            if (error == ERROR_PRIVILEGE_NOT_HELD) SKIP("Enable Windows Developer Mode or run elevated.");
            FAIL("CreateSymbolicLinkW failed with error " << error);
        }
        CHECK_THROWS_AS(writer.Commit(), SyncError);
        CHECK(std::filesystem::is_symlink(target));
        CHECK(Contents(other) == "separate");
        CHECK(CountEntries(folder) == 2);
    }
}

TEST_CASE("An abandoned transactional download preserves its reviewed destination",
          "[fs][download][overwrite][ntfs]") {
    Folder folder;
    RequireTransactionalVolume(folder.path);
    const auto target = folder.path / "report.txt";
    std::ofstream(target) << "local";
    {
        FsDownloadFile abandoned(folder.path, "report.txt", 1, {}, ReviewedRevision(target));
        CHECK_THROWS_AS(abandoned.Commit(), SyncError);
    }
    CHECK(Contents(target) == "local");
    CHECK(CountEntries(folder) == 1);
}
#endif

TEST_CASE("Conditional download refuses replacement where transactions are unavailable", "[fs][download][overwrite]") {
#ifdef _WIN32
    std::wstring dir(32768, L'\0');
    const auto length = GetEnvironmentVariableW(L"SUNDECK_TEST_OVERWRITE_UNSUPPORTED_DIR",
                                               dir.data(), static_cast<DWORD>(dir.size()));
    if (!length) SKIP("Set SUNDECK_TEST_OVERWRITE_UNSUPPORTED_DIR to a writable non-TxF volume such as exFAT.");
    REQUIRE(length < dir.size());
    dir.resize(length);
    Folder folder(dir);
#else
    Folder folder;
#endif
    const auto target = folder.path / "target";
    std::ofstream(target) << "local";

    CHECK_FALSE(CanSafelyOverwrite(folder.path));
    CHECK_THROWS_AS(FsDownloadFile(folder.path, "target", 0, {}, std::string_view{"reviewed"}), SyncError);

    std::string original;
    std::ifstream(target) >> original;
    CHECK(original == "local");
    CHECK(std::distance(std::filesystem::directory_iterator(folder.path),
                        std::filesystem::directory_iterator()) == 1);
}
