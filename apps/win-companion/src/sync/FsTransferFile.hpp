#pragma once

#include <cstdint>
#include <filesystem>
#include <memory>
#include <span>
#include <string_view>

#include "sync/FileDownloadReceiver.hpp"

namespace sundeck::sync {

class FsUploadFile {
public:
    FsUploadFile(const std::filesystem::path& source, std::uint64_t expectedSize);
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
    [[nodiscard]] std::filesystem::path Commit();

private:
    struct State;
    std::unique_ptr<State> state_;
};

}  // namespace sundeck::sync
