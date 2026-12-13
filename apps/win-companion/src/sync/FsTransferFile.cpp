#include "sync/FsTransferFile.hpp"

#include <algorithm>
#include <array>
#include <cerrno>
#include <cstring>
#include <utility>
#include <vector>

#include <openssl/rand.h>

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#include "sync/Sha256.hpp"
#include "sync/SyncError.hpp"

namespace sundeck::sync {
namespace {

namespace fs = std::filesystem;

[[noreturn]] void IoError() {
    throw SyncError("FILE_IO_ERROR", "Local file access or atomic commit failed.", 0, true);
}

[[noreturn]] void InsufficientSpace() {
    throw SyncError("FILE_INSUFFICIENT_SPACE", "The selected local drive has insufficient space.", 507, true);
}

[[noreturn]] void SourceChanged() {
    throw SyncError("FS_SOURCE_CHANGED", "The selected local source changed. Refresh the selection.", 409);
}

std::string TempName() {
    std::array<unsigned char, 16> random{};
    if (RAND_bytes(random.data(), static_cast<int>(random.size())) != 1) IoError();
    constexpr char hex[] = "0123456789abcdef";
    std::string result = ".sundeck-download-";
    for (const auto byte : random) {
        result += hex[byte >> 4];
        result += hex[byte & 15];
    }
    return result + ".tmp";
}

}  // namespace

std::string NumberedTransferFilename(std::string_view name, unsigned int attempt) {
    if (attempt == 0) return std::string(name);
    const auto lastDot = name.rfind('.');
    const auto stemLength = lastDot != std::string_view::npos && lastDot > 0 ? lastDot : name.size();
    auto stem = name.substr(0, stemLength);
    auto extension = name.substr(stemLength);
    const std::string suffix = " (" + std::to_string(attempt) + ")";
    // Preserve the extension when a long name needs a suffix. Keep UTF-8 code points intact.
    const auto trim = [](std::string_view& value, std::size_t length) {
        if (value.size() <= length) return;
        while (length && (static_cast<unsigned char>(value[length]) & 0xc0) == 0x80) --length;
        value = value.substr(0, length);
    };
    constexpr std::size_t maxBytes = 255;
    trim(extension, maxBytes - suffix.size() - 1);
    trim(stem, maxBytes - extension.size() - suffix.size());
    return std::string(stem) + suffix + std::string(extension);
}

namespace {

#ifdef _WIN32
using NativeHandle = HANDLE;
const NativeHandle invalidHandle = INVALID_HANDLE_VALUE;
void Close(NativeHandle value) noexcept { CloseHandle(value); }
#else
using NativeHandle = int;
constexpr NativeHandle invalidHandle = -1;
void Close(NativeHandle value) noexcept { close(value); }
#endif

class Handle {
public:
    explicit Handle(NativeHandle value = invalidHandle) : value_(value) {}
    ~Handle() { if (*this) Close(value_); }
    Handle(Handle&& other) noexcept : value_(std::exchange(other.value_, invalidHandle)) {}
    Handle& operator=(Handle&& other) noexcept {
        if (*this) Close(value_);
        value_ = std::exchange(other.value_, invalidHandle);
        return *this;
    }
    explicit operator bool() const { return value_ != invalidHandle; }
    NativeHandle get() const { return value_; }

private:
    NativeHandle value_;
};

void ValidateComponent(const fs::path& component) {
    if (component.empty() || component == "." || component == "..")
        throw SyncError("FS_PATH_FORBIDDEN", "Invalid local transfer path.");
}

#ifdef _WIN32

void CheckRegular(NativeHandle file, bool directory) {
    FILE_ATTRIBUTE_TAG_INFO info{};
    if (!GetFileInformationByHandleEx(file, FileAttributeTagInfo, &info, sizeof(info)) ||
        GetFileType(file) != FILE_TYPE_DISK ||
        (info.FileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE)) != 0 ||
        ((info.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) != directory)
        throw SyncError("FS_PATH_FORBIDDEN", "Local transfer encountered an unsupported file or directory.");
}

class Directory {
public:
    explicit Directory(const fs::path& input) : displayPath(input) {
        const auto value = input.native();
        std::size_t rootLength = 0;
        std::wstring path = value;
        if (value.starts_with(L"\\\\?\\Volume{")) {
            const auto end = value.find(L"}\\");
            if (end == std::wstring::npos) IoError();
            rootLength = end + 2;
        } else if (value.size() >= 3 && value[1] == L':' && value[2] == L'\\') {
            path = L"\\\\?\\" + value;
            rootLength = 7;
        } else {
            throw SyncError("FS_PATH_FORBIDDEN", "Select a directory on a local Windows drive.");
        }
        nativePath = path.substr(0, rootLength);
        Pin();
        for (const auto& component : fs::path(path.substr(rootLength))) {
            ValidateComponent(component);
            nativePath /= component;
            Pin();
        }
    }

    fs::path displayPath;
    fs::path nativePath;
    HANDLE get() const { return pins_.back().get(); }

private:
    void Pin() {
        Handle handle(CreateFileW(nativePath.c_str(), FILE_READ_ATTRIBUTES, FILE_SHARE_READ,
                                  nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS |
                                  FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
        if (!handle) IoError();
        CheckRegular(handle.get(), true);
        pins_.push_back(std::move(handle));
    }

    std::vector<Handle> pins_;
};

Handle OpenSource(const Directory& directory, const fs::path& name) {
    ValidateComponent(name);
    if (name.native().find(L':') != std::wstring::npos)
        throw SyncError("FS_PATH_FORBIDDEN", "Local alternate streams are outside the transfer scope.");
    const auto path = directory.nativePath / name;
    Handle file(CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING,
                            FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN, nullptr));
    if (!file) IoError();
    CheckRegular(file.get(), false);
    return file;
}

struct Version {
    std::uint64_t size;
    std::uint64_t fileIndex;
    LONGLONG created;
    LONGLONG changed;
    LONGLONG modified;
    bool operator==(const Version&) const = default;
};

Version Inspect(NativeHandle file) {
    FILE_BASIC_INFO basic{};
    FILE_STANDARD_INFO standard{};
    BY_HANDLE_FILE_INFORMATION identity{};
    if (!GetFileInformationByHandle(file, &identity) || !GetFileInformationByHandleEx(file, FileBasicInfo, &basic, sizeof(basic)) ||
        !GetFileInformationByHandleEx(file, FileStandardInfo, &standard, sizeof(standard)) ||
        standard.EndOfFile.QuadPart < 0) SourceChanged();
    const auto fileIndex = (std::uint64_t{identity.nFileIndexHigh} << 32) | identity.nFileIndexLow;
    return {static_cast<std::uint64_t>(standard.EndOfFile.QuadPart), fileIndex,
            basic.CreationTime.QuadPart, basic.ChangeTime.QuadPart, basic.LastWriteTime.QuadPart};
}

Handle OpenTemp(const Directory& directory, const fs::path& name) {
    const auto path = directory.nativePath / name;
    Handle file(CreateFileW(path.c_str(), GENERIC_WRITE | DELETE, 0, nullptr, CREATE_NEW,
                            FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
    if (!file && GetLastError() == ERROR_DISK_FULL) InsufficientSpace();
    if (!file) IoError();
    return file;
}

void DeleteTemp(NativeHandle file, const Directory&, const fs::path&) noexcept {
    FILE_DISPOSITION_INFO remove{TRUE};
    SetFileInformationByHandle(file, FileDispositionInfo, &remove, sizeof(remove));
}

bool RenameExclusively(NativeHandle file, const Directory& directory,
                       const fs::path&, const fs::path& target) {
    const auto length = target.native().size() * sizeof(wchar_t);
    const auto total = sizeof(FILE_RENAME_INFO) + length;
    auto storage = std::make_unique<std::byte[]>(total);
    auto* info = reinterpret_cast<FILE_RENAME_INFO*>(storage.get());
    info->ReplaceIfExists = FALSE;
    info->RootDirectory = directory.get();
    info->FileNameLength = static_cast<DWORD>(length);
    std::memcpy(info->FileName, target.c_str(), length);
    if (SetFileInformationByHandle(file, FileRenameInfo, info, static_cast<DWORD>(total)))
        return true;
    const DWORD error = GetLastError();
    if (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS) return false;
    // Some filesystems report access denied for an existing directory or reparse point.
    if (error == ERROR_ACCESS_DENIED &&
        GetFileAttributesW((directory.nativePath / target).c_str()) != INVALID_FILE_ATTRIBUTES) return false;
    if (error == ERROR_DISK_FULL) InsufficientSpace();
    IoError();
}

#else

class Directory {
public:
    explicit Directory(const fs::path& input) : displayPath(input) {
        if (!input.is_absolute()) throw SyncError("FS_PATH_FORBIDDEN", "Local transfer path must be absolute.");
        Handle current(open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC));
        if (!current) IoError();
        for (const auto& component : input.relative_path()) {
            ValidateComponent(component);
            Handle child(openat(current.get(), component.c_str(), O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC));
            if (!child) throw SyncError("FS_PATH_FORBIDDEN", "Invalid local transfer directory.");
            current = std::move(child);
        }
        handle_ = std::move(current);
    }

    int get() const { return handle_.get(); }
    fs::path displayPath;

private:
    Handle handle_;
};

Handle OpenSource(const Directory& directory, const fs::path& name) {
    ValidateComponent(name);
    Handle file(openat(directory.get(), name.c_str(), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC));
    struct stat info{};
    if (!file || fstat(file.get(), &info) != 0 || !S_ISREG(info.st_mode))
        throw SyncError("FS_PATH_FORBIDDEN", "The selected local source is not a regular file.");
    return file;
}

#ifdef __APPLE__
#define SUNDECK_STAT_TIME(data, key) (data).st_##key##timespec
#else
#define SUNDECK_STAT_TIME(data, key) (data).st_##key##tim
#endif

struct Version {
    std::uint64_t size;
    timespec changed;
    timespec modified;
    dev_t device;
    ino_t inode;
    bool operator==(const Version& other) const {
        return size == other.size && device == other.device && inode == other.inode &&
            changed.tv_sec == other.changed.tv_sec && changed.tv_nsec == other.changed.tv_nsec &&
            modified.tv_sec == other.modified.tv_sec && modified.tv_nsec == other.modified.tv_nsec;
    }
};

Version Inspect(NativeHandle file) {
    struct stat info{};
    if (fstat(file, &info) != 0 || info.st_size < 0) SourceChanged();
    return {static_cast<std::uint64_t>(info.st_size), SUNDECK_STAT_TIME(info, c),
            SUNDECK_STAT_TIME(info, m), info.st_dev, info.st_ino};
}

Handle OpenTemp(const Directory& directory, const fs::path& name) {
    Handle file(openat(directory.get(), name.c_str(), O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0600));
    if (!file && errno == ENOSPC) InsufficientSpace();
    if (!file) IoError();
    return file;
}

void DeleteTemp(NativeHandle, const Directory& directory, const fs::path& name) noexcept {
    unlinkat(directory.get(), name.c_str(), 0);
}

bool RenameExclusively(NativeHandle, const Directory& directory,
                       const fs::path& temporary, const fs::path& target) {
    if (linkat(directory.get(), temporary.c_str(), directory.get(), target.c_str(), 0) == 0) {
        unlinkat(directory.get(), temporary.c_str(), 0);
        return true;
    }
    if (errno == EEXIST) return false;
    if (errno == ENOSPC) InsufficientSpace();
    IoError();
}
#endif

}  // namespace

struct FsUploadFile::State {
    explicit State(const fs::path& source)
        : directory(source.parent_path()), name(source.filename()), file(OpenSource(directory, name)),
          version(Inspect(file.get())) {}

    Directory directory;
    fs::path name;
    Handle file;
    Version version;
};

#ifdef _WIN32
std::string WindowsFileRevision(std::uint64_t fileIndex, std::int64_t created,
                                std::int64_t changed, std::int64_t modified) {
    return Sha256::Hex(std::to_string(fileIndex) + "/" + std::to_string(created) + "/" +
                       std::to_string(changed) + "/" + std::to_string(modified));
}
#endif

FsUploadFile::FsUploadFile(const fs::path& source, std::uint64_t expectedSize, std::string_view expectedRevision)
    : state_(std::make_unique<State>(source)) {
    const auto& version = state_->version;
    if (version.size != expectedSize) SourceChanged();
    if (expectedRevision.empty()) return;
#ifdef _WIN32
    if (expectedRevision != WindowsFileRevision(version.fileIndex, version.created, version.changed, version.modified))
        SourceChanged();
#else
    SourceChanged();
#endif
}

FsUploadFile::~FsUploadFile() = default;

void FsUploadFile::Read(std::span<std::byte> data) {
    while (!data.empty()) {
#ifdef _WIN32
        DWORD count = 0;
        if (!ReadFile(state_->file.get(), data.data(), static_cast<DWORD>(data.size()), &count, nullptr)) IoError();
#else
        const auto count = read(state_->file.get(), data.data(), data.size());
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) IoError();
#endif
        if (count == 0) SourceChanged();
        data = data.subspan(static_cast<std::size_t>(count));
    }
}

void FsUploadFile::Rewind() {
#ifdef _WIN32
    if (!SetFilePointerEx(state_->file.get(), LARGE_INTEGER{}, nullptr, FILE_BEGIN)) IoError();
#else
    if (lseek(state_->file.get(), 0, SEEK_SET) != 0) IoError();
#endif
}

void FsUploadFile::CheckUnchanged() const {
    if (Inspect(state_->file.get()) != state_->version) SourceChanged();
#ifndef _WIN32
    auto current = OpenSource(state_->directory, state_->name);
    if (Inspect(current.get()) != state_->version) SourceChanged();
#endif
}

struct FsDownloadFile::State {
    State(const fs::path& destination, std::string_view requestedName, std::uint64_t expected,
          const DiskFreeSpaceProbe& diskProbe)
        : name(SanitizeWindowsFilename(requestedName)), directory(destination), temporary(PathFromUtf8(TempName())),
          expectedSize(expected) {
        std::optional<std::uint64_t> available;
        if (diskProbe) {
            available = diskProbe(directory.displayPath);
        } else {
            std::error_code error;
#ifdef _WIN32
            const auto usage = fs::space(directory.nativePath, error);
#else
            const auto usage = fs::space(directory.displayPath, error);
#endif
            if (!error) available = usage.available;
        }
        if (available && *available < expectedSize) InsufficientSpace();
        file = OpenTemp(directory, temporary);
    }

    ~State() { if (file && !committed) DeleteTemp(file.get(), directory, temporary); }

    std::string name;
    Directory directory;
    fs::path temporary;
    Handle file;
    std::uint64_t expectedSize;
    std::uint64_t received = 0;
    bool prepared = false;
    bool committed = false;
};

FsDownloadFile::FsDownloadFile(const fs::path& directory, std::string_view requestedName,
                               std::uint64_t expectedSize, const DiskFreeSpaceProbe& diskProbe)
    : state_(std::make_unique<State>(directory, requestedName, expectedSize, diskProbe)) {}

FsDownloadFile::~FsDownloadFile() = default;

void FsDownloadFile::Write(std::span<const std::byte> data) {
    if (state_->prepared || data.size() > state_->expectedSize - state_->received)
        throw SyncError("FS_SOURCE_CHANGED", "Download exceeds the selected file size.", 409);
    while (!data.empty()) {
#ifdef _WIN32
        DWORD count = 0;
        if (!WriteFile(state_->file.get(), data.data(), static_cast<DWORD>(data.size()), &count, nullptr)) {
            if (GetLastError() == ERROR_DISK_FULL) InsufficientSpace();
            IoError();
        }
#else
        const auto count = write(state_->file.get(), data.data(), data.size());
        if (count < 0 && errno == EINTR) continue;
        if (count < 0 && errno == ENOSPC) InsufficientSpace();
        if (count < 0) IoError();
#endif
        if (!count) IoError();
        state_->received += static_cast<std::size_t>(count);
        data = data.subspan(static_cast<std::size_t>(count));
    }
}

void FsDownloadFile::PrepareCommit() {
    if (state_->committed || state_->received != state_->expectedSize)
        throw SyncError("FS_SOURCE_CHANGED", "Download is incomplete.", 409, true);
    if (state_->prepared) return;
#ifdef _WIN32
    if (!FlushFileBuffers(state_->file.get())) {
        if (GetLastError() == ERROR_DISK_FULL) InsufficientSpace();
        IoError();
    }
#else
    if (fsync(state_->file.get()) != 0) {
        if (errno == ENOSPC) InsufficientSpace();
        IoError();
    }
#endif
    state_->prepared = true;
}

fs::path FsDownloadFile::Commit(bool requireAbsent) {
    PrepareCommit();
    for (unsigned int attempt = 0; attempt < (requireAbsent ? 1u : 10000u); ++attempt) {
        const auto target = PathFromUtf8(NumberedTransferFilename(state_->name, attempt));
        auto result = state_->directory.displayPath / target;
        if (RenameExclusively(state_->file.get(), state_->directory, state_->temporary, target)) {
            state_->committed = true;
            state_->file = Handle{};
            return result;
        }
    }
    throw SyncError("FS_CONFLICT", requireAbsent ? "The destination name is now in use."
                                                  : "No available keep-both name.", 409);
}

}  // namespace sundeck::sync
