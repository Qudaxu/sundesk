#pragma once

#include <cstdint>
#include <filesystem>
#include <memory>
#include <span>
#include <string>
#include <string_view>

#include "sync/FileDownloadReceiver.hpp"

namespace sundeck::sync {

#ifdef _WIN32
[[nodiscard]] std::string WindowsFileRevision(std::uint64_t fileIndex, std::int64_t created,
                                              std::int64_t changed, std::int64_t modified);
#endif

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
                   std::uint64_t expectedSize, const DiskFreeSpaceProbe& diskProbe = {});
    ~FsDownloadFile();
    void Write(std::span<const std::byte> data);
    [[nodiscard]] std::filesystem::path Commit(bool requireAbsent = false);

private:
    struct State;
    std::unique_ptr<State> state_;
};

}  // namespace sundeck::sync
