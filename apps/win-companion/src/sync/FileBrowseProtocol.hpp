#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

namespace sundeck::sync {

inline constexpr std::uint64_t kFsMaxFileBytes = 4294967296ULL;

enum class FsKind { File, Directory };

struct FsRoot {
    std::string id;
    std::string name;
};

struct FsEntry {
    std::string path;
    FsKind kind;
    std::uint64_t sizeBytes;
    std::uint64_t modifiedAt;
    std::string revision;
};

[[nodiscard]] bool IsFsText(std::string_view text, std::size_t maxScalars);
[[nodiscard]] bool IsFsUuid(std::string_view value);
[[nodiscard]] bool IsFsPath(std::string_view path);

[[nodiscard]] std::vector<FsRoot> ParseFsRoots(std::string_view body);
[[nodiscard]] std::string MakeFsListRequest(std::string_view root, std::string_view path, bool showHidden);
[[nodiscard]] std::string MakeFsMkdirRequest(std::string_view root, std::string_view path);
[[nodiscard]] std::string MakeFsStatBatchRequest(std::string_view root, const std::vector<std::string>& paths);
[[nodiscard]] std::vector<FsEntry> ParseFsList(std::string_view body, std::string_view parent);
[[nodiscard]] std::vector<FsEntry> ParseFsStatBatch(std::string_view body, const std::vector<std::string>& paths);
[[nodiscard]] FsEntry ParseFsMkdir(std::string_view body, std::string_view path);

}  // namespace sundeck::sync
