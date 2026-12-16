#include <catch2/catch_test_macros.hpp>

#include <algorithm>
#include <cctype>
#include <iterator>
#include <filesystem>
#include <fstream>
#include <span>

#include <windows.h>
#include <winioctl.h>

#include "sync/CredentialStore.hpp"
#include "sync/FilePath.hpp"
#include "sync/FsTransferFile.hpp"
#include "sync/LocalFileBrowser.hpp"
#include "sync/SyncError.hpp"

using namespace sundeck::sync;

namespace {

class TemporaryLocalTree {
public:
    TemporaryLocalTree() : path(std::filesystem::temp_directory_path() / CredentialStore::NewUuid()) {
        std::filesystem::create_directories(path);
    }
    ~TemporaryLocalTree() {
        RemoveDirectoryW((path / L"junction").c_str());
        std::error_code ignored;
        std::filesystem::remove_all(path, ignored);
    }

    FsRoot Root() const {
        const auto roots = LocalFsRoots();
        auto drive = Utf8FromPath(path.root_name());
        if (!drive.empty()) drive[0] = static_cast<char>(std::toupper(static_cast<unsigned char>(drive[0])));
        const auto found = std::ranges::find_if(roots, [&](const FsRoot& root) {
            return root.name == drive;
        });
        REQUIRE(found != roots.end());
        return *found;
    }

    std::string Relative() const {
        const auto relative = path.relative_path().generic_u8string();
        return std::string(relative.begin(), relative.end());
    }

    std::filesystem::path path;
};

bool CreateJunction(const std::filesystem::path& link, const std::filesystem::path& target) {
    std::filesystem::create_directory(link);
    const auto directory = CreateFileW(link.c_str(), GENERIC_WRITE, 0, nullptr, OPEN_EXISTING,
        FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (directory == INVALID_HANDLE_VALUE) return false;

    struct {
        DWORD tag;
        USHORT dataLength;
        USHORT reserved;
        USHORT substituteOffset;
        USHORT substituteLength;
        USHORT printOffset;
        USHORT printLength;
        WCHAR paths[2048];
    } buffer{};
    const auto substitute = L"\\??\\" + target.native();
    const auto& print = target.native();
    REQUIRE(substitute.size() + print.size() + 2 < std::size(buffer.paths));
    buffer.tag = IO_REPARSE_TAG_MOUNT_POINT;
    buffer.substituteLength = static_cast<USHORT>(substitute.size() * sizeof(wchar_t));
    buffer.printOffset = static_cast<USHORT>(buffer.substituteLength + sizeof(wchar_t));
    buffer.printLength = static_cast<USHORT>(print.size() * sizeof(wchar_t));
    buffer.dataLength = static_cast<USHORT>(8 + buffer.printOffset + buffer.printLength + sizeof(wchar_t));
    std::ranges::copy(substitute, buffer.paths);
    std::ranges::copy(print, buffer.paths + substitute.size() + 1);
    DWORD returned = 0;
    const bool result = DeviceIoControl(directory, FSCTL_SET_REPARSE_POINT, &buffer,
        8 + buffer.dataLength, nullptr, 0, &returned, nullptr);
    CloseHandle(directory);
    return result;
}

}  // namespace

TEST_CASE("A Windows download commits only to an absent name under a directory lease", "[fs][download][overwrite]") {
    const TemporaryLocalTree tree;
    const auto lease = LocalFsOpenDirectory(tree.Root().id, tree.Relative());
    FsDownloadFile first(lease.path(), "report.txt", 3);
    FsDownloadFile second(lease.path(), "report.txt", 3);
    first.Write(std::as_bytes(std::span<const char>("one", 3)));
    second.Write(std::as_bytes(std::span<const char>("two", 3)));
    REQUIRE(first.Commit(true) == lease.path() / L"report.txt");
    CHECK_THROWS_AS(second.Commit(true), SyncError);
    std::ifstream result(tree.path / L"report.txt");
    std::string contents;
    result >> contents;
    CHECK(contents == "one");
}

TEST_CASE("A reviewed Windows download can replace a file while its directory lease is held", "[fs][download][overwrite][ntfs]") {
    const TemporaryLocalTree tree;
    if (!CanSafelyOverwrite(tree.path)) SKIP("A local NTFS volume with TxF is required.");
    const auto target = tree.path / L"report.txt";
    std::ofstream(target) << "local";
    const auto root = tree.Root();
    const auto relative = tree.Relative();
    auto lease = LocalFsOpenDirectory(root.id, relative);
    const auto reviewed = LocalFsStat(lease, relative + "/report.txt");
    REQUIRE(reviewed);
    FsDownloadFile writer(lease.path(), "report.txt", 3, {}, reviewed->revision);
    writer.Write(std::as_bytes(std::span<const char>("new", 3)));
    REQUIRE(writer.Commit() == lease.path() / L"report.txt");
    std::ifstream result(target);
    std::string contents;
    result >> contents;
    CHECK(contents == "new");
}

TEST_CASE("A Windows directory lease prevents renaming the destination and its ancestors", "[fs][download][overwrite]") {
    const TemporaryLocalTree tree;
    const auto parent = tree.path / L"parent";
    const auto child = parent / L"child";
    std::filesystem::create_directories(child);
    auto lease = LocalFsOpenDirectory(tree.Root().id, tree.Relative() + "/parent/child");

    const auto movedChild = parent / L"moved-child";
    const bool childMoved = MoveFileW(child.c_str(), movedChild.c_str());
    if (childMoved) MoveFileW(movedChild.c_str(), child.c_str());
    CHECK_FALSE(childMoved);

    const auto movedParent = tree.path / L"moved-parent";
    const bool parentMoved = MoveFileW(parent.c_str(), movedParent.c_str());
    if (parentMoved) MoveFileW(movedParent.c_str(), parent.c_str());
    CHECK_FALSE(parentMoved);
}

TEST_CASE("Windows local browse lists and makes directories below an opaque physical root") {
    const TemporaryLocalTree tree;
    const auto root = tree.Root();
    const auto path = tree.Relative();
    std::ofstream(tree.path / L"visible.txt") << "visible";
    std::ofstream(tree.path / L"hidden.txt") << "hidden";
    REQUIRE(SetFileAttributesW((tree.path / L"hidden.txt").c_str(), FILE_ATTRIBUTE_HIDDEN));
    LocalFsMkdir(root.id, path, "文档");

    const auto visible = LocalFsList(root.id, path, false);
    REQUIRE(visible.size() == 2);
    CHECK(std::ranges::any_of(visible, [&](const LocalBrowseEntry& item) {
        return item.path == path + "/文档" && item.kind == FsKind::Directory;
    }));
    CHECK(std::ranges::any_of(visible, [&](const LocalBrowseEntry& item) {
        return item.path == path + "/visible.txt" && item.kind == FsKind::File && item.sizeBytes == 7;
    }));
    CHECK(LocalFsList(root.id, path, true).size() == 3);
    CHECK_THROWS_AS(LocalFsMkdir(root.id, path, "文档"), SyncError);
    CHECK_THROWS_AS(LocalFsMkdir(root.id, path, "CON.txt"), SyncError);
    CHECK_THROWS_AS(LocalFsMkdir(root.id, path, "LPT³.txt"), SyncError);
    CHECK_THROWS_AS(LocalFsMkdir(root.id, path, "../escape"), SyncError);
    CHECK_THROWS_AS(LocalFsList(root.id, path + "/..", false), SyncError);
    CHECK_THROWS_AS(LocalFsList(root.id, "/" + path, false), SyncError);
    CHECK_THROWS_AS(LocalFsMkdir("", "", "must-not-create"), SyncError);
}

TEST_CASE("Windows local list and mkdir do not traverse a junction") {
    const TemporaryLocalTree tree;
    const TemporaryLocalTree outside;
    const auto link = tree.path / L"junction";
    if (!CreateJunction(link, outside.path)) SKIP("Fixture requires a local filesystem that supports junctions.");
    const auto root = tree.Root();
    const auto path = tree.Relative();

    CHECK(LocalFsList(root.id, path, true).empty());
    CHECK_THROWS_AS(LocalFsList(root.id, path + "/junction", true), SyncError);
    CHECK_THROWS_AS(LocalFsMkdir(root.id, path + "/junction", "blocked"), SyncError);
    CHECK_THROWS_AS(LocalFsMkdir(root.id, path, "junction"), SyncError);
    CHECK_FALSE(std::filesystem::exists(outside.path / L"blocked"));
}

TEST_CASE("Windows upload rejects a same-size replacement made after browsing") {
    const TemporaryLocalTree tree;
    const auto root = tree.Root();
    const auto path = tree.Relative();
    const auto source = tree.path / L"selected.txt";
    std::ofstream(source) << "original";
    const auto entries = LocalFsList(root.id, path, false);
    REQUIRE(entries.size() == 1);
    REQUIRE_FALSE(entries.front().revision.empty());
    REQUIRE_NOTHROW(FsUploadFile(source, entries.front().sizeBytes, entries.front().revision));

    std::filesystem::rename(source, tree.path / L"old.txt");
    std::ofstream(source) << "replaced";
    REQUIRE(std::filesystem::file_size(source) == entries.front().sizeBytes);
    CHECK_THROWS_AS(FsUploadFile(source, entries.front().sizeBytes, entries.front().revision), SyncError);
}
