#include "sync/FsTransferFile.hpp"

#include <algorithm>
#include <array>
#include <bit>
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
#include <ktmw32.h>
#include <winternl.h>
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

[[noreturn]] void OverwriteUnavailable() {
    throw SyncError("LOCAL_FS_OVERWRITE_UNAVAILABLE", "Safe replacement is unavailable for this local folder.");
}

#ifdef _WIN32
[[noreturn]] void DestinationChanged(const char* stage = "validation", DWORD nativeCode = 0) {
    SyncError error("FS_CONFLICT", "The reviewed destination changed or cannot be replaced. Review it again.", 409);
    error.diagnosticStage = stage;
    error.diagnosticNativeCode = nativeCode;
    throw error;
}
#endif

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

// A full path reopens the destination directory for writing, conflicting with
// the browser lease. A native simple-name rename stays in the file's own
// directory without reopening its parents or relaxing their share modes.
DWORD RenameWindowsFileExclusively(NativeHandle file, const fs::path& target) {
    ValidateComponent(target);
    if (target.has_parent_path() || target.native().find(L':') != std::wstring::npos)
        return ERROR_INVALID_NAME;
    using SetInformation = NTSTATUS (NTAPI*)(HANDLE, PIO_STATUS_BLOCK, PVOID, ULONG, FILE_INFORMATION_CLASS);
    using DosError = ULONG (NTAPI*)(NTSTATUS);
    static const auto library = GetModuleHandleW(L"ntdll.dll");
    static const auto set = std::bit_cast<SetInformation>(GetProcAddress(library, "NtSetInformationFile"));
    static const auto dosError = std::bit_cast<DosError>(GetProcAddress(library, "RtlNtStatusToDosError"));
    if (!set || !dosError) return ERROR_NOT_SUPPORTED;
    const auto length = target.native().size() * sizeof(wchar_t);
    const auto total = sizeof(FILE_RENAME_INFO) + length;
    auto storage = std::make_unique<std::byte[]>(total);
    auto* info = reinterpret_cast<FILE_RENAME_INFO*>(storage.get());
    info->ReplaceIfExists = FALSE;
    info->RootDirectory = nullptr;
    info->FileNameLength = static_cast<DWORD>(length);
    std::memcpy(info->FileName, target.c_str(), length);
    IO_STATUS_BLOCK result{};
    constexpr auto renameInformation = static_cast<FILE_INFORMATION_CLASS>(10); // FileRenameInformation
    const auto status = set(file, &result, info, static_cast<ULONG>(total), renameInformation);
    return status == 0 ? ERROR_SUCCESS : dosError(status);
}

fs::path VolumePath(HANDLE file);

bool RenameExclusively(NativeHandle file, const Directory& directory,
                       const fs::path&, const fs::path& target) {
    const auto error = RenameWindowsFileExclusively(file, target);
    if (error == ERROR_SUCCESS) return true;
    if (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS) return false;
    // Some filesystems report access denied for an existing directory or reparse point.
    if (error == ERROR_ACCESS_DENIED &&
        GetFileAttributesW((directory.nativePath / target).c_str()) != INVALID_FILE_ATTRIBUTES) return false;
    if (error == ERROR_DISK_FULL) InsufficientSpace();
    IoError();
}

template<typename Function>
Function TransactionFunction(HMODULE library, const char* name) {
    return library ? std::bit_cast<Function>(GetProcAddress(library, name)) : nullptr;
}

struct TransactionApi {
    const HMODULE manager = LoadLibraryExW(L"KtmW32.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    const decltype(&CreateTransaction) create =
        TransactionFunction<decltype(&CreateTransaction)>(manager, "CreateTransaction");
    const decltype(&CommitTransaction) commit =
        TransactionFunction<decltype(&CommitTransaction)>(manager, "CommitTransaction");
    const decltype(&RollbackTransaction) rollback =
        TransactionFunction<decltype(&RollbackTransaction)>(manager, "RollbackTransaction");
    const decltype(&CreateFileTransactedW) open = TransactionFunction<decltype(&CreateFileTransactedW)>(
        GetModuleHandleW(L"Kernel32.dll"), "CreateFileTransactedW");
    ~TransactionApi() { if (manager) FreeLibrary(manager); }
};

const TransactionApi& LoadTransactionApi() {
    static const TransactionApi api;
    return api;
}

fs::path VolumePath(HANDLE file) {
    std::wstring path(32768, L'\0');
    const DWORD length = GetFinalPathNameByHandleW(file, path.data(), static_cast<DWORD>(path.size()),
                                                  VOLUME_NAME_GUID | FILE_NAME_NORMALIZED);
    if (length == 0 || length >= path.size()) return {};
    path.resize(length);
    return fs::path(std::move(path));
}

[[noreturn]] void TransactionFailure(DWORD error) {
    if (error == ERROR_DISK_FULL || error == ERROR_HANDLE_DISK_FULL) InsufficientSpace();
    if (error == ERROR_CALL_NOT_IMPLEMENTED || error == ERROR_INVALID_FUNCTION ||
        error == ERROR_NOT_SUPPORTED || error == ERROR_TRANSACTIONS_UNSUPPORTED_REMOTE ||
        error == ERROR_RM_NOT_ACTIVE || error == ERROR_EFS_NOT_ALLOWED_IN_TRANSACTION)
        OverwriteUnavailable();
    IoError();
}

[[noreturn]] void TargetOperationFailed(DWORD error, const char* stage) {
    if (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS ||
        error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND || error == ERROR_ACCESS_DENIED ||
        error == ERROR_SHARING_VIOLATION || error == ERROR_TRANSACTIONAL_CONFLICT)
        DestinationChanged(stage, error);
    TransactionFailure(error);
}

class DownloadTransaction {
public:
    explicit DownloadTransaction(const Directory& directory) {
        std::array<wchar_t, 16> fileSystem{};
        DWORD flags = 0;
        if (!GetVolumeInformationByHandleW(directory.get(), nullptr, 0, nullptr, nullptr, &flags,
                                           fileSystem.data(), static_cast<DWORD>(fileSystem.size())) ||
            !(flags & FILE_SUPPORTS_TRANSACTIONS) || std::wstring_view(fileSystem.data()) != L"NTFS" ||
            !api_.create || !api_.commit || !api_.rollback || !api_.open)
            OverwriteUnavailable();

        // Use the pinned volume's GUID path so a drive-letter reassignment cannot redirect TxF.
        path_ = VolumePath(directory.get());
        if (path_.empty()) OverwriteUnavailable();
        transaction_ = Handle(api_.create(nullptr, nullptr, TRANSACTION_DO_NOT_PROMOTE, 0, 0, 0, nullptr));
        if (!transaction_) OverwriteUnavailable();
    }
    ~DownloadTransaction() { if (!committed_ && transaction_) api_.rollback(transaction_.get()); }
    DownloadTransaction(const DownloadTransaction&) = delete;
    DownloadTransaction& operator=(const DownloadTransaction&) = delete;

    Handle CreateStage(const fs::path& name) const {
        auto file = Open(path_ / name, CREATE_NEW, FILE_ATTRIBUTE_NORMAL);
        if (!file) TransactionFailure(GetLastError());
        return file;
    }

    void StageReplacement(NativeHandle staged, const fs::path& target, std::string_view revision) const {
        const auto destination = path_ / target;
        auto old = Open(destination, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS);
        if (!old) TargetOperationFailed(GetLastError(), "open_target");

        FILE_BASIC_INFO basic{};
        BY_HANDLE_FILE_INFORMATION identity{};
        if (GetFileType(old.get()) != FILE_TYPE_DISK ||
            !GetFileInformationByHandleEx(old.get(), FileBasicInfo, &basic, sizeof(basic)) ||
            !GetFileInformationByHandle(old.get(), &identity) ||
            (basic.FileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE |
                                     FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_READONLY)) != 0 ||
            identity.nNumberOfLinks != 1)
            DestinationChanged("target_metadata");

        // An 8.3 alias can disappear with the old file, even though the spelling that was
        // reviewed differs from the name being removed. Require the resolved name to match.
        const auto resolved = VolumePath(old.get());
        if (resolved.empty() ||
            CompareStringOrdinal(resolved.c_str(), -1, destination.c_str(), -1, TRUE) != CSTR_EQUAL)
            DestinationChanged("target_path");
        const auto fileIndex = (std::uint64_t{identity.nFileIndexHigh} << 32) | identity.nFileIndexLow;
        if (fileIndex == 0 || revision != WindowsFileRevision(fileIndex, basic.CreationTime.QuadPart,
                                                             basic.ChangeTime.QuadPart, basic.LastWriteTime.QuadPart))
            DestinationChanged("target_revision");

        const auto backup = PathFromUtf8(TempName());
        auto error = RenameWindowsFileExclusively(old.get(), backup);
        if (error != ERROR_SUCCESS) TargetOperationFailed(error, "rename_target");
        error = RenameWindowsFileExclusively(staged, target);
        if (error != ERROR_SUCCESS) TargetOperationFailed(error, "rename_stage");
        FILE_DISPOSITION_INFO remove{TRUE};
        if (!SetFileInformationByHandle(old.get(), FileDispositionInfo, &remove, sizeof(remove)))
            TargetOperationFailed(GetLastError(), "remove_target");
    }

    void Commit() {
        if (!api_.commit(transaction_.get())) TransactionFailure(GetLastError());
        committed_ = true;
    }

private:
    Handle Open(const fs::path& path, DWORD disposition, DWORD flags) const {
        // A TxF writer acquires an exclusive transactional lock when opened for modification.
        // Zero share access also excludes existing read and write mappings and handles.
        return Handle(api_.open(path.c_str(), GENERIC_WRITE | DELETE, 0, nullptr, disposition,
                                flags | FILE_FLAG_OPEN_REPARSE_POINT, nullptr,
                                transaction_.get(), nullptr, nullptr));
    }

    const TransactionApi& api_ = LoadTransactionApi();
    fs::path path_;
    Handle transaction_;
    bool committed_ = false;
};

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

bool CanSafelyOverwrite(const fs::path& directory) {
#ifdef _WIN32
    try {
        const Directory pinned(directory);
        const DownloadTransaction transaction(pinned);
        const auto stage = transaction.CreateStage(PathFromUtf8(TempName()));
        return static_cast<bool>(stage);
    } catch (const SyncError&) {
        return false;
    }
#else
    (void)directory;
    return false;
#endif
}

struct FsDownloadFile::State {
    State(const fs::path& destination, std::string_view requestedName, std::uint64_t expected,
          const DiskFreeSpaceProbe& diskProbe, std::optional<std::string_view> revision)
        : name(SanitizeWindowsFilename(requestedName)), directory(destination), temporary(PathFromUtf8(TempName())),
          expectedSize(expected) {
        if (revision) {
#ifdef _WIN32
            if (revision->empty() || name != requestedName) DestinationChanged();
            overwriteRevision = *revision;
#else
            OverwriteUnavailable();
#endif
        }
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
#ifdef _WIN32
        if (revision) {
            transaction.emplace(directory);
            file = transaction->CreateStage(temporary);
            return;
        }
#endif
        file = OpenTemp(directory, temporary);
    }

    ~State() {
#ifdef _WIN32
        if (transaction) return;  // The file handle closes before the volume rolls back the stage.
#endif
        if (file && !committed) DeleteTemp(file.get(), directory, temporary);
    }

    std::string name;
    Directory directory;
    fs::path temporary;
#ifdef _WIN32
    std::optional<DownloadTransaction> transaction;
    std::string overwriteRevision;
#endif
    Handle file;
    std::uint64_t expectedSize;
    std::uint64_t received = 0;
    bool prepared = false;
    bool committed = false;
};

FsDownloadFile::FsDownloadFile(const fs::path& directory, std::string_view requestedName,
                               std::uint64_t expectedSize, const DiskFreeSpaceProbe& diskProbe,
                               std::optional<std::string_view> overwriteRevision)
    : state_(std::make_unique<State>(directory, requestedName, expectedSize, diskProbe, overwriteRevision)) {}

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
    if (state_->committed || !state_->file || state_->received != state_->expectedSize)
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
#ifdef _WIN32
    if (state_->transaction) {
        const auto target = PathFromUtf8(state_->name);
        auto result = state_->directory.displayPath / target;
        try {
            if (requireAbsent) DestinationChanged();
            state_->transaction->StageReplacement(state_->file.get(), target, state_->overwriteRevision);
            state_->file = Handle{};
            state_->transaction->Commit();
        } catch (...) {
            state_->file = Handle{};
            state_->transaction.reset();
            throw;
        }
        state_->committed = true;
        return result;
    }
#endif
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
