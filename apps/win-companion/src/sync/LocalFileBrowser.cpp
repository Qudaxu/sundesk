#include "sync/LocalFileBrowser.hpp"

#include <algorithm>
#include <array>
#include <filesystem>
#include <memory>
#include <utility>

#include <windows.h>
#include <shlobj.h>
#include <winternl.h>

#include "sync/FilePath.hpp"
#include "sync/FsTransferFile.hpp"
#include "sync/Sha256.hpp"
#include "sync/SyncError.hpp"

namespace sundeck::sync {
namespace {

struct CloseFile {
    void operator()(HANDLE handle) const { CloseHandle(handle); }
};

using FileHandle = std::unique_ptr<void, CloseFile>;

struct RootLocation {
    std::string key;
    std::string label;
    std::filesystem::path path;
};

struct Directory {
    std::wstring path;
    std::vector<FileHandle> handles;
};

[[noreturn]] void Forbidden() {
    throw SyncError("FS_PATH_FORBIDDEN", "Invalid or unavailable local folder.");
}

[[noreturn]] void DirectoryError(DWORD error) {
    if (error == ERROR_ACCESS_DENIED || error == ERROR_PRIVILEGE_NOT_HELD || error == ERROR_WRITE_PROTECT)
        throw SyncError("LOCAL_FS_PERMISSION_REQUIRED", "Windows denied access to this folder.");
    if (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS)
        throw SyncError("FS_CONFLICT", "An item with that name already exists.");
    if (error == ERROR_DISK_FULL || error == ERROR_HANDLE_DISK_FULL)
        throw SyncError("FS_INSUFFICIENT_SPACE", "The local drive is full.");
    if (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND || error == ERROR_INVALID_NAME ||
        error == ERROR_DIRECTORY || error == ERROR_NOT_READY) Forbidden();
    throw SyncError("LOCAL_FS_UNAVAILABLE", "The local folder is unavailable.", 0, true);
}

bool SafeComponent(std::wstring_view component) {
    if (component.empty() || component.size() > 255 || component.back() == L'.' || component.back() == L' ' ||
        component.find_first_of(L"<>:\"/\\|?*") != std::wstring_view::npos ||
        std::ranges::any_of(component, [](wchar_t c) { return c < L' ' || c == 0x7f; })) return false;

    auto stem = std::wstring(component.substr(0, component.find(L'.')));
    while (!stem.empty() && stem.back() == L' ') stem.pop_back();
    std::ranges::transform(stem, stem.begin(), [](wchar_t c) {
        return c >= L'a' && c <= L'z' ? static_cast<wchar_t>(c - (L'a' - L'A')) : c;
    });
    constexpr std::array reserved{L"AUX", L"CON", L"NUL", L"PRN", L"CONIN$", L"CONOUT$"};
    if (std::ranges::find(reserved, stem) != reserved.end()) return false;
    return !(stem.size() == 4 && (stem.starts_with(L"COM") || stem.starts_with(L"LPT")) &&
             std::wstring_view(L"0123456789¹²³").find(stem.back()) != std::wstring_view::npos);
}

std::wstring StrictWide(std::string_view text) {
    if (text.empty() || text.size() > 4096) Forbidden();
    const auto bytes = static_cast<int>(text.size());
    const int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), bytes, nullptr, 0);
    if (size == 0) Forbidden();
    std::wstring value(size, L'\0');
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), bytes, value.data(), size) != size)
        Forbidden();
    return value;
}

std::vector<RootLocation> RootLocations() {
    std::vector<RootLocation> locations;
    auto appendKnownFolder = [&](const KNOWNFOLDERID& folder, std::string key, std::string label) {
        PWSTR raw = nullptr;
        const HRESULT result = SHGetKnownFolderPath(folder, KF_FLAG_DONT_VERIFY, nullptr, &raw);
        const std::unique_ptr<wchar_t, decltype(&CoTaskMemFree)> path(raw, CoTaskMemFree);
        if (SUCCEEDED(result) && path) locations.push_back({std::move(key), std::move(label), path.get()});
    };
    appendKnownFolder(FOLDERID_Desktop, "desktop", "Desktop");
    appendKnownFolder(FOLDERID_Documents, "documents", "Documents");
    appendKnownFolder(FOLDERID_Downloads, "downloads", "Downloads");
    const DWORD drives = GetLogicalDrives();
    for (unsigned i = 0; i < 26; ++i) {
        if ((drives & (DWORD{1} << i)) == 0) continue;
        const std::string label{static_cast<char>('A' + i), ':'};
        const std::wstring root{static_cast<wchar_t>(L'A' + i), L':', L'\\'};
        const auto type = GetDriveTypeW(root.c_str());
        if (type == DRIVE_FIXED || type == DRIVE_REMOVABLE || type == DRIVE_CDROM)
            locations.push_back({label, label, root});
    }
    return locations;
}

void RequireDirectory(HANDLE handle) {
    FILE_ATTRIBUTE_TAG_INFO info{};
    if (!GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &info, sizeof(info)))
        DirectoryError(GetLastError());
    if ((info.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 ||
        (info.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0) Forbidden();
}

FileHandle OpenVolumeRoot(const std::wstring& volume) {
    const auto raw = CreateFileW(volume.c_str(), FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS, nullptr);
    if (raw == INVALID_HANDLE_VALUE) DirectoryError(GetLastError());
    FileHandle handle(raw);
    RequireDirectory(raw);
    return handle;
}

FileHandle RelativeDirectory(HANDLE parent, std::wstring_view component, bool create) {
    // Win32 path-based create APIs reopen the ancestors. The native single-
    // component operation uses the already-open parent directory instead.
    const auto library = GetModuleHandleW(L"ntdll.dll");
    static const auto open = library ? reinterpret_cast<decltype(&NtCreateFile)>(
        GetProcAddress(library, "NtCreateFile")) : nullptr;
    static const auto dosError = library ? reinterpret_cast<decltype(&RtlNtStatusToDosError)>(
        GetProcAddress(library, "RtlNtStatusToDosError")) : nullptr;
    if (!open || !dosError) DirectoryError(ERROR_NOT_SUPPORTED);

    const auto length = static_cast<USHORT>(component.size() * sizeof(wchar_t));
    UNICODE_STRING name{length, length, const_cast<wchar_t*>(component.data())};
    OBJECT_ATTRIBUTES attributes{sizeof(OBJECT_ATTRIBUTES), parent, &name, OBJ_CASE_INSENSITIVE, nullptr, nullptr};
    IO_STATUS_BLOCK statusBlock{};
    HANDLE raw = nullptr;
    const ULONG options = FILE_OPEN_REPARSE_POINT | FILE_SYNCHRONOUS_IO_NONALERT |
        (create ? FILE_DIRECTORY_FILE : 0);
    const auto status = open(&raw, FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES | SYNCHRONIZE,
        &attributes, &statusBlock, nullptr, FILE_ATTRIBUTE_NORMAL, FILE_SHARE_READ,
        create ? FILE_CREATE : FILE_OPEN, options, nullptr, 0);
    if (status < 0) DirectoryError(dosError(status));
    FileHandle handle(raw);
    RequireDirectory(raw);
    return handle;
}

void Enter(Directory& directory, std::wstring_view component) {
    if (!SafeComponent(component)) Forbidden();
    auto handle = RelativeDirectory(directory.handles.back().get(), component, false);
    if (!directory.path.ends_with(L'\\')) directory.path += L'\\';
    directory.path += component;
    directory.handles.push_back(std::move(handle));
}

Directory OpenRoot(const RootLocation& location) {
    const auto drive = location.path.root_path().native();
    if (drive.size() != 3 || drive[1] != L':' || drive[2] != L'\\') Forbidden();
    // Resolve the drive to a volume GUID once. UNC, substituted drives, and
    // unmounted volumes do not enter the directory walk.
    std::array<wchar_t, MAX_PATH> volume{};
    if (!GetVolumeNameForVolumeMountPointW(drive.c_str(), volume.data(), static_cast<DWORD>(volume.size())))
        DirectoryError(GetLastError());
    Directory directory{volume.data(), {}};
    directory.handles.push_back(OpenVolumeRoot(directory.path));
    for (const auto& component : location.path.relative_path()) {
        if (!component.empty()) Enter(directory, component.native());
    }
    return directory;
}

std::string OpaqueRootId(const RootLocation& location, const Directory& directory) {
    BY_HANDLE_FILE_INFORMATION info{};
    if (!GetFileInformationByHandle(directory.handles.back().get(), &info)) DirectoryError(GetLastError());
    const auto identity = Utf8FromPath(directory.path) + "/" +
        std::to_string(info.dwVolumeSerialNumber) + "/" + std::to_string(info.nFileIndexHigh) + "/" +
        std::to_string(info.nFileIndexLow) + "/" + std::to_string(info.ftCreationTime.dwHighDateTime) + "/" +
        std::to_string(info.ftCreationTime.dwLowDateTime);
    return location.key + "/" + Sha256::Hex(identity);
}

Directory OpenPath(std::string_view id, std::string_view path) {
    const auto key = id.substr(0, id.find('/'));
    const auto locations = RootLocations();
    const auto location = std::ranges::find(locations, key, &RootLocation::key);
    if (location == locations.end()) Forbidden();
    auto directory = OpenRoot(*location);
    if (OpaqueRootId(*location, directory) != id) Forbidden();
    if (path.empty()) return directory;
    auto widePath = StrictWide(path);
    std::wstring_view remainder(widePath);
    while (true) {
        const auto slash = remainder.find(L'/');
        Enter(directory, remainder.substr(0, slash));
        if (slash == std::wstring_view::npos) return directory;
        remainder.remove_prefix(slash + 1);
    }
}

std::uint64_t UnixSeconds(LARGE_INTEGER time) {
    constexpr std::int64_t unixEpoch = 116444736000000000LL;
    const auto ticks = time.QuadPart;
    return ticks < unixEpoch ? 0 : (ticks - unixEpoch) / 10000000;
}

}  // namespace

struct LocalDirectoryLease::State {
    Directory directory;
};

LocalDirectoryLease::LocalDirectoryLease(std::unique_ptr<State> state) : state_(std::move(state)) {}
LocalDirectoryLease::LocalDirectoryLease(LocalDirectoryLease&&) noexcept = default;
LocalDirectoryLease& LocalDirectoryLease::operator=(LocalDirectoryLease&&) noexcept = default;
LocalDirectoryLease::~LocalDirectoryLease() = default;

std::filesystem::path LocalDirectoryLease::path() const {
    return state_->directory.path;
}

void* LocalDirectoryLease::nativeHandle() const {
    return state_->directory.handles.back().get();
}

LocalDirectoryLease LocalFsOpenDirectory(std::string_view root, std::string_view path) {
    return LocalDirectoryLease(std::make_unique<LocalDirectoryLease::State>(
        LocalDirectoryLease::State{OpenPath(root, path)}));
}

std::optional<FsEntry> LocalFsStat(const LocalDirectoryLease& directory, std::string_view path) {
    const auto name = StrictWide(path.substr(path.rfind('/') + 1));
    if (!SafeComponent(name)) Forbidden();
    // The lease pins all parent directories. Open the final entry without following reparse points.
    const auto leaf = directory.path() / name;
    const auto raw = CreateFileW(leaf.c_str(), FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING,
        FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS, nullptr);
    if (raw == INVALID_HANDLE_VALUE) {
        const auto error = GetLastError();
        if (error == ERROR_FILE_NOT_FOUND) return std::nullopt;
        DirectoryError(error);
    }
    FileHandle handle(raw);
    FILE_BASIC_INFO basic{};
    BY_HANDLE_FILE_INFORMATION identity{};
    if (!GetFileInformationByHandleEx(raw, FileBasicInfo, &basic, sizeof(basic)) ||
        !GetFileInformationByHandle(raw, &identity)) DirectoryError(GetLastError());
    if ((basic.FileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE)) != 0) Forbidden();
    const bool isDirectory = (basic.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
    const auto fileIndex = (static_cast<std::uint64_t>(identity.nFileIndexHigh) << 32) | identity.nFileIndexLow;
    const auto size = (static_cast<std::uint64_t>(identity.nFileSizeHigh) << 32) | identity.nFileSizeLow;
    return FsEntry{std::string(path), isDirectory ? FsKind::Directory : FsKind::File,
        isDirectory ? 0 : size, UnixSeconds(basic.LastWriteTime),
        WindowsFileRevision(fileIndex, basic.CreationTime.QuadPart, basic.ChangeTime.QuadPart, basic.LastWriteTime.QuadPart)};
}

std::vector<FsRoot> LocalFsRoots() {
    std::vector<FsRoot> roots;
    for (const auto& location : RootLocations()) {
        try {
            const auto directory = OpenRoot(location);
            roots.push_back({OpaqueRootId(location, directory), location.label});
        } catch (const SyncError&) {
            // An offline or redirected location is unavailable. Other
            // locations remain independently discoverable.
        }
    }
    return roots;
}

std::vector<LocalBrowseEntry> LocalFsList(std::string_view root, std::string_view path, bool showHidden) {
    const auto directory = LocalFsOpenDirectory(root, path);
    const auto handle = directory.nativeHandle();
    auto infoClass = FileIdBothDirectoryRestartInfo;
    alignas(FILE_ID_BOTH_DIR_INFO) std::array<std::byte, 64 * 1024> buffer{};
    std::vector<LocalBrowseEntry> result;
    while (GetFileInformationByHandleEx(handle, infoClass, buffer.data(), static_cast<DWORD>(buffer.size()))) {
        infoClass = FileIdBothDirectoryInfo;
        for (auto item = reinterpret_cast<const FILE_ID_BOTH_DIR_INFO*>(buffer.data());;) {
            const std::wstring_view component(item->FileName, item->FileNameLength / sizeof(wchar_t));
            const auto attributes = item->FileAttributes;
            const bool hidden = (attributes & (FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM)) != 0 ||
                component.starts_with(L'.');
            if ((attributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE)) == 0 &&
                (showHidden || !hidden) && SafeComponent(component)) {
                const auto name = Utf8FromPath(std::filesystem::path(component));
                if (result.size() == 4096)
                    throw SyncError("LOCAL_FS_TOO_MANY_ENTRIES", "This folder has too many items to display.");
                const bool isDirectory = (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
                result.push_back({path.empty() ? name : std::string(path) + "/" + name,
                                  isDirectory ? FsKind::Directory : FsKind::File,
                                  isDirectory ? 0 : static_cast<std::uint64_t>(item->EndOfFile.QuadPart),
                                  UnixSeconds(item->LastWriteTime),
                                  isDirectory ? std::string{} : WindowsFileRevision(
                                      static_cast<std::uint64_t>(item->FileId.QuadPart), item->CreationTime.QuadPart,
                                      item->ChangeTime.QuadPart, item->LastWriteTime.QuadPart)});
            }
            if (item->NextEntryOffset == 0) break;
            item = reinterpret_cast<const FILE_ID_BOTH_DIR_INFO*>(
                reinterpret_cast<const std::byte*>(item) + item->NextEntryOffset);
        }
    }
    const DWORD error = GetLastError();
    if (error != ERROR_NO_MORE_FILES) DirectoryError(error);
    return result;
}

void LocalFsMkdir(std::string_view root, std::string_view parent, std::string_view name) {
    auto folder = StrictWide(name);
    if (!SafeComponent(folder)) Forbidden();
    const auto directory = LocalFsOpenDirectory(root, parent);
    RelativeDirectory(directory.nativeHandle(), folder, true);
}

}  // namespace sundeck::sync
