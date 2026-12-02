#pragma once

#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <functional>
#include <optional>
#include <span>
#include <string>
#include <string_view>

#include "sync/Sha256.hpp"

namespace sundeck::sync {

using DiskFreeSpaceProbe = std::function<std::optional<std::uint64_t>(const std::filesystem::path&)>;

struct FileDownloadCommitResult {
    std::string saved_name;
    std::filesystem::path saved_path;
    std::uint64_t size_bytes = 0;
    std::string sha256;
};

[[nodiscard]] std::filesystem::path PathFromUtf8(std::string_view utf8);
[[nodiscard]] std::string Utf8FromPath(const std::filesystem::path& path);
[[nodiscard]] std::filesystem::path DefaultInboxDirectory();

// Enforces §8.5 cross-platform path-traversal rejection + Windows filename sanitization
// (illegal characters replaced, trailing whitespace/dots stripped, reserved DOS device names prefixed).
// Throws SyncError("FILE_INVALID_FILENAME", ...) if rawName violates traversal/control/length rules.
[[nodiscard]] std::string SanitizeWindowsFilename(std::string_view rawName);

[[nodiscard]] bool IsPathStrictlyInsideDirectory(const std::filesystem::path& directory,
                                                 const std::filesystem::path& candidate);

[[nodiscard]] std::filesystem::path ResolveUniqueFilePath(const std::filesystem::path& directory,
                                                          std::string_view sanitizedFilename);

void EnsureSufficientDiskSpace(const std::filesystem::path& directory,
                               std::uint64_t requiredBytes,
                               const DiskFreeSpaceProbe& probe = {});

class StreamingFileDownloadWriter {
public:
    StreamingFileDownloadWriter(std::filesystem::path destinationDir,
                                std::string transferId,
                                std::string sanitizedFilename);
    ~StreamingFileDownloadWriter();
    StreamingFileDownloadWriter(const StreamingFileDownloadWriter&) = delete;
    StreamingFileDownloadWriter& operator=(const StreamingFileDownloadWriter&) = delete;

    void WriteChunk(std::span<const std::byte> data);
    [[nodiscard]] FileDownloadCommitResult Commit(std::uint64_t expectedSize,
                                                  std::string_view expectedSha256);
    void Abort() noexcept;

    [[nodiscard]] const std::filesystem::path& tempPath() const noexcept { return tempPath_; }
    [[nodiscard]] std::uint64_t bytesWritten() const noexcept { return bytesWritten_; }

private:
    std::filesystem::path destinationDir_;
    std::string transferId_;
    std::string sanitizedFilename_;
    std::filesystem::path tempPath_;
    std::ofstream stream_;
    Sha256 hash_;
    std::uint64_t bytesWritten_ = 0;
    bool committed_ = false;
};

}  // namespace sundeck::sync
