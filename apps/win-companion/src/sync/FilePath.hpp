#pragma once

#include <cstdint>
#include <filesystem>
#include <functional>
#include <optional>
#include <string>
#include <string_view>

namespace sundeck::sync {

using DiskFreeSpaceProbe = std::function<std::optional<std::uint64_t>(const std::filesystem::path&)>;

[[nodiscard]] std::filesystem::path PathFromUtf8(std::string_view utf8);
[[nodiscard]] std::string Utf8FromPath(const std::filesystem::path& path);

// Rejects traversal and normalizes illegal characters, trailing spaces or dots, and reserved names.
// Throws SyncError("FILE_INVALID_FILENAME", ...) if rawName violates traversal/control/length rules.
[[nodiscard]] std::string SanitizeWindowsFilename(std::string_view rawName);

}  // namespace sundeck::sync
