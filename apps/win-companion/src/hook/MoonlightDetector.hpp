#pragma once

#include <filesystem>
#include <optional>
#include <span>

namespace sundeck::win {

[[nodiscard]] bool IsMoonlightExecutablePath(const std::filesystem::path& path);
[[nodiscard]] std::optional<std::filesystem::path> SelectMoonlightExecutable(
    std::span<const std::filesystem::path> candidates);
[[nodiscard]] std::optional<std::filesystem::path> DetectMoonlightExecutable();

}  // namespace sundeck::win
