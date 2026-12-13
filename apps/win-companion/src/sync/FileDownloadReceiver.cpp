#include "sync/FileDownloadReceiver.hpp"

#include <algorithm>
#include <array>
#include <cctype>
#include <cstdlib>
#include <set>
#include <system_error>

#ifdef _WIN32
#include <windows.h>
#endif

#include "sync/SyncError.hpp"

namespace sundeck::sync {
namespace {

bool IsAsciiSpace(char c) noexcept {
    return c == ' ' || c == '\t';
}

std::string ToUpperAscii(std::string_view value) {
    std::string out;
    out.reserve(value.size());
    for (unsigned char ch : value) {
        out.push_back(static_cast<char>(std::toupper(ch)));
    }
    return out;
}

bool IsWindowsReservedDeviceName(std::string_view name) {
    // Windows checks the stem before the first dot (e.g. "CON.txt", "nul.tar.gz", "COM1").
    const auto dotPos = name.find('.');
    auto base = (dotPos == std::string_view::npos) ? name : name.substr(0, dotPos);
    while (!base.empty() && IsAsciiSpace(base.back())) base.remove_suffix(1);
    if (base.empty()) return false;
    const auto upper = ToUpperAscii(base);
    static const std::set<std::string> reserved = {
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    };
    return reserved.contains(upper) || upper == "CONIN$" || upper == "CONOUT$" ||
        ((upper.starts_with("COM") || upper.starts_with("LPT")) &&
         (upper.substr(3) == "¹" || upper.substr(3) == "²" || upper.substr(3) == "³"));
}

std::pair<std::string, std::string> SplitStemAndExtension(std::string_view filename) {
    const auto dot = filename.rfind('.');
    if (dot == std::string_view::npos || dot == 0 || dot == filename.size() - 1) {
        return {std::string(filename), ""};
    }
    return {std::string(filename.substr(0, dot)), std::string(filename.substr(dot))};
}

}  // namespace

std::filesystem::path PathFromUtf8(std::string_view utf8) {
#ifdef _WIN32
    if (utf8.empty()) return {};
    const int needed = ::MultiByteToWideChar(
        CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
    if (needed <= 0) return {};
    std::wstring wide(static_cast<std::size_t>(needed), L'\0');
    ::MultiByteToWideChar(
        CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), wide.data(), needed);
    return std::filesystem::path(std::move(wide));
#else
    return std::filesystem::path(std::u8string(utf8.begin(), utf8.end()));
#endif
}

std::string Utf8FromPath(const std::filesystem::path& path) {
    const auto u8 = path.u8string();
    return std::string(u8.begin(), u8.end());
}

std::filesystem::path DefaultInboxDirectory() {
#ifdef _WIN32
    wchar_t userProfile[MAX_PATH] = {};
    if (::GetEnvironmentVariableW(L"USERPROFILE", userProfile, MAX_PATH) > 0) {
        return std::filesystem::path(userProfile) / L"Downloads" / L"SunDeckInbox";
    }
    return std::filesystem::path(L"C:\\Users\\Public\\Downloads\\SunDeckInbox");
#else
    const char* home = std::getenv("HOME");
    if (home != nullptr && *home != '\0') {
        return std::filesystem::path(home) / "Downloads" / "SunDeckInbox";
    }
    return std::filesystem::temp_directory_path() / "SunDeckInbox";
#endif
}

std::string SanitizeWindowsFilename(std::string_view rawName) {
    if (rawName.empty() || rawName.size() > 255) {
        throw SyncError("FILE_INVALID_FILENAME",
                        "Filename is empty or exceeds 255 UTF-8 bytes.");
    }
    for (unsigned char ch : rawName) {
        if (ch == '\0' || ch < 0x20 || ch == 0x7F) {
            throw SyncError("FILE_INVALID_FILENAME",
                            "Filename contains disallowed NUL or control characters.");
        }
    }
    if (rawName.find('/') != std::string_view::npos ||
        rawName.find('\\') != std::string_view::npos ||
        rawName.find("..") != std::string_view::npos) {
        throw SyncError("FILE_INVALID_FILENAME",
                        "Filename contains disallowed path traversal or separator characters.");
    }

    std::string cleaned;
    cleaned.reserve(rawName.size() + 1);
    for (char ch : rawName) {
        switch (ch) {
            case '<':
            case '>':
            case ':':
            case '"':
            case '|':
            case '?':
            case '*':
                cleaned.push_back('_');
                break;
            default:
                cleaned.push_back(ch);
                break;
        }
    }

    while (!cleaned.empty() && IsAsciiSpace(cleaned.front())) {
        cleaned.erase(cleaned.begin());
    }
    while (!cleaned.empty() && (IsAsciiSpace(cleaned.back()) || cleaned.back() == '.')) {
        cleaned.pop_back();
    }

    if (cleaned.empty() || cleaned == "." || cleaned == "..") {
        throw SyncError("FILE_INVALID_FILENAME",
                        "Filename is invalid after sanitization.");
    }

    if (IsWindowsReservedDeviceName(cleaned)) {
        cleaned.insert(cleaned.begin(), '_');
    }

    if (cleaned.size() > 255) {
        throw SyncError("FILE_INVALID_FILENAME",
                        "Sanitized filename exceeds 255 UTF-8 bytes.");
    }

    return cleaned;
}

bool IsPathStrictlyInsideDirectory(const std::filesystem::path& directory,
                                   const std::filesystem::path& candidate) {
    std::error_code ec;
    const auto baseNorm = std::filesystem::weakly_canonical(directory, ec);
    const auto resolvedBase = ec ? directory.lexically_normal() : baseNorm;
    ec.clear();
    const auto candNorm = std::filesystem::weakly_canonical(candidate, ec);
    const auto resolvedCand = ec ? candidate.lexically_normal() : candNorm;

    auto baseIt = resolvedBase.begin();
    auto candIt = resolvedCand.begin();
    for (; baseIt != resolvedBase.end(); ++baseIt, ++candIt) {
        if (candIt == resolvedCand.end() || *baseIt != *candIt) {
            return false;
        }
    }
    // Must have at least one relative child segment inside directory.
    return candIt != resolvedCand.end();
}

std::filesystem::path ResolveUniqueFilePath(const std::filesystem::path& directory,
                                            std::string_view sanitizedFilename) {
    const auto first = directory / PathFromUtf8(sanitizedFilename);
    std::error_code ec;
    if (!std::filesystem::exists(first, ec)) {
        return first;
    }

    const auto [stem, ext] = SplitStemAndExtension(sanitizedFilename);
    for (int index = 1; index < 100000; ++index) {
        const std::string numbered = stem + " (" + std::to_string(index) + ")" + ext;
        const auto next = directory / PathFromUtf8(numbered);
        ec.clear();
        if (!std::filesystem::exists(next, ec)) {
            return next;
        }
    }
    throw SyncError("FILE_IO_ERROR", "Unable to allocate unique destination filename.", 500, true);
}

void EnsureSufficientDiskSpace(const std::filesystem::path& directory,
                               std::uint64_t requiredBytes,
                               const DiskFreeSpaceProbe& probe) {
    std::error_code ec;
    std::filesystem::create_directories(directory, ec);
    if (ec) {
        throw SyncError("FILE_IO_ERROR", "Failed to create SunDeckInbox directory.", 500, true);
    }

    if (probe) {
        if (const auto available = probe(directory); available.has_value() && *available < requiredBytes) {
            throw SyncError("FILE_INSUFFICIENT_SPACE",
                            "Insufficient free disk space in SunDeckInbox.", 507, false);
        }
        return;
    }

#ifdef _WIN32
    ULARGE_INTEGER freeBytesAvailable{};
    if (::GetDiskFreeSpaceExW(directory.c_str(), &freeBytesAvailable, nullptr, nullptr) != FALSE) {
        if (freeBytesAvailable.QuadPart < requiredBytes) {
            throw SyncError("FILE_INSUFFICIENT_SPACE",
                            "Insufficient free disk space in SunDeckInbox.", 507, false);
        }
    }
#else
    const auto info = std::filesystem::space(directory, ec);
    if (!ec && info.available < requiredBytes) {
        throw SyncError("FILE_INSUFFICIENT_SPACE",
                        "Insufficient free disk space in SunDeckInbox.", 507, false);
    }
#endif
}

StreamingFileDownloadWriter::StreamingFileDownloadWriter(
    std::filesystem::path destinationDir,
    std::string transferId,
    std::string sanitizedFilename)
    : destinationDir_(std::move(destinationDir)),
      transferId_(std::move(transferId)),
      sanitizedFilename_(std::move(sanitizedFilename)) {
    std::error_code ec;
    std::filesystem::create_directories(destinationDir_, ec);
    if (ec) {
        throw SyncError("FILE_IO_ERROR", "Unable to prepare SunDeckInbox directory.", 500, true);
    }

    tempPath_ = destinationDir_ / PathFromUtf8(".sundeck-download-" + transferId_ + ".tmp");
    if (!IsPathStrictlyInsideDirectory(destinationDir_, tempPath_)) {
        throw SyncError("FILE_INVALID_FILENAME", "Temporary download path escaped destination directory.");
    }

    stream_.open(tempPath_, std::ios::binary | std::ios::trunc);
    if (!stream_) {
        throw SyncError("FILE_IO_ERROR", "Unable to create temporary download file.", 500, true);
    }
}

StreamingFileDownloadWriter::~StreamingFileDownloadWriter() {
    Abort();
}

void StreamingFileDownloadWriter::WriteChunk(std::span<const std::byte> data) {
    if (committed_) {
        throw SyncError("FILE_IO_ERROR", "Cannot write to a committed download writer.", 500, false);
    }
    if (data.empty()) return;
    stream_.write(reinterpret_cast<const char*>(data.data()),
                  static_cast<std::streamsize>(data.size()));
    if (!stream_) {
        Abort();
        throw SyncError("FILE_IO_ERROR", "Failed writing downloaded file chunk to disk.", 500, true);
    }
    hash_.Update(data);
    bytesWritten_ += data.size();
}

FileDownloadCommitResult StreamingFileDownloadWriter::Commit(
    std::uint64_t expectedSize,
    std::string_view expectedSha256) {
    if (committed_) {
        throw SyncError("FILE_IO_ERROR", "Download writer already committed.", 500, false);
    }
    stream_.flush();
    const bool streamOk = static_cast<bool>(stream_);
    stream_.close();
    if (!streamOk) {
        Abort();
        throw SyncError("FILE_IO_ERROR", "Failed flushing downloaded temporary file.", 500, true);
    }

    const auto actualSha256 = hash_.FinalHex();
    if (bytesWritten_ != expectedSize || actualSha256 != expectedSha256) {
        Abort();
        throw SyncError("FILE_HASH_MISMATCH",
                        "Downloaded file size or SHA-256 verification failed.", 422, true);
    }

    const auto [stem, ext] = SplitStemAndExtension(sanitizedFilename_);
    for (int attempt = 0; attempt < 100000; ++attempt) {
        const std::string candidateName = (attempt == 0)
            ? sanitizedFilename_
            : (stem + " (" + std::to_string(attempt) + ")" + ext);
        const auto candidatePath = destinationDir_ / PathFromUtf8(candidateName);
        if (!IsPathStrictlyInsideDirectory(destinationDir_, candidatePath)) {
            Abort();
            throw SyncError("FILE_INVALID_FILENAME", "Target path escaped destination directory.");
        }

        std::error_code ec;
        if (std::filesystem::exists(candidatePath, ec)) {
            continue;
        }

#ifdef _WIN32
        // Never pass MOVEFILE_REPLACE_EXISTING so existing files are never overwritten.
        if (::MoveFileExW(tempPath_.c_str(), candidatePath.c_str(), MOVEFILE_WRITE_THROUGH) != FALSE) {
            committed_ = true;
            return {candidateName, candidatePath, bytesWritten_, actualSha256};
        }
        const DWORD lastErr = ::GetLastError();
        if (lastErr == ERROR_ALREADY_EXISTS || lastErr == ERROR_FILE_EXISTS) {
            continue;
        }
        Abort();
        throw SyncError("FILE_IO_ERROR", "Atomic file commit failed (MoveFileExW).", 500, true);
#else
        std::filesystem::rename(tempPath_, candidatePath, ec);
        if (!ec) {
            committed_ = true;
            return {candidateName, candidatePath, bytesWritten_, actualSha256};
        }
        Abort();
        throw SyncError("FILE_IO_ERROR", "Atomic file commit failed.", 500, true);
#endif
    }

    Abort();
    throw SyncError("FILE_IO_ERROR", "Unable to commit downloaded file without name collision.", 500, true);
}

void StreamingFileDownloadWriter::Abort() noexcept {
    if (committed_) return;
    if (stream_.is_open()) {
        stream_.close();
    }
    if (!tempPath_.empty()) {
        std::error_code ec;
        std::filesystem::remove(tempPath_, ec);
    }
}

}  // namespace sundeck::sync
