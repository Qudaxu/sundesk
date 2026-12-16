#pragma once

#include <cstdint>
#include <filesystem>
#include <memory>
#include <optional>
#include <span>
#include <string>
#include <string_view>

#include "sync/FilePath.hpp"

namespace sundeck::sync {

#ifdef _WIN32
[[nodiscard]] std::string WindowsFileRevision(std::uint64_t fileIndex, std::int64_t created,
                                              std::int64_t changed, std::int64_t modified);
#endif

[[nodiscard]] std::string NumberedTransferFilename(std::string_view name, unsigned int attempt);
[[nodiscard]] bool CanSafelyOverwrite(const std::filesystem::path& directory);

class FsUploadFile {
public:
    FsUploadFile(const std::filesystem::path& source, std::uint64_t expectedSize,
                 std::string_view expectedRevision = {});
    ~FsUploadFile();
    void Read(std::span<std::byte> data);
    void Rewind();
    void CheckUnchanged() const;

private:
    struct State;
    std::unique_ptr<State> state_;
};

class FsDownloadFile {
public:
    FsDownloadFile(const std::filesystem::path& directory, std::string_view requestedName,
                   std::uint64_t expectedSize, const DiskFreeSpaceProbe& diskProbe = {},
                   std::optional<std::string_view> overwriteRevision = std::nullopt);
    ~FsDownloadFile();
    void Write(std::span<const std::byte> data);
    void PrepareCommit();
    [[nodiscard]] std::filesystem::path Commit(bool requireAbsent = false);

private:
    struct State;
    std::unique_ptr<State> state_;
};

}  // namespace sundeck::sync
