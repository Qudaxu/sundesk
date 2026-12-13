#pragma once

#include <filesystem>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "sync/FileBrowseProtocol.hpp"

namespace sundeck::sync {

struct LocalBrowseEntry {
    std::string path;
    FsKind kind;
    std::uint64_t sizeBytes;
    std::uint64_t modifiedAt;
    std::string revision;
};

class LocalDirectoryLease {
public:
    LocalDirectoryLease(LocalDirectoryLease&&) noexcept;
    LocalDirectoryLease& operator=(LocalDirectoryLease&&) noexcept;
    ~LocalDirectoryLease();

    [[nodiscard]] std::filesystem::path path() const;
    [[nodiscard]] void* nativeHandle() const;

private:
    struct State;
    explicit LocalDirectoryLease(std::unique_ptr<State> state);
    friend LocalDirectoryLease LocalFsOpenDirectory(std::string_view, std::string_view);
    std::unique_ptr<State> state_;
};

// Native paths stay inside the Windows process. Requests identify a discovered
// location by its opaque ID and use slash-separated relative paths.
[[nodiscard]] std::vector<FsRoot> LocalFsRoots();
[[nodiscard]] LocalDirectoryLease LocalFsOpenDirectory(std::string_view root, std::string_view path);
[[nodiscard]] std::optional<FsEntry> LocalFsStat(
    const LocalDirectoryLease& directory, std::string_view path);
[[nodiscard]] std::vector<LocalBrowseEntry> LocalFsList(
    std::string_view root, std::string_view path, bool showHidden);
void LocalFsMkdir(std::string_view root, std::string_view parent, std::string_view name);

}  // namespace sundeck::sync
