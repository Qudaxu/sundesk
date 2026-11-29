#include <catch2/catch_test_macros.hpp>

#include <array>
#include <filesystem>
#include <fstream>
#include <string>

#include <windows.h>

#include "hook/MoonlightDetector.hpp"

TEST_CASE("Moonlight detection accepts existing custom install paths") {
    const auto root = std::filesystem::temp_directory_path() /
        ("sundeck-moonlight-detector-" + std::to_string(::GetCurrentProcessId()));
    std::error_code ec;
    std::filesystem::remove_all(root, ec);
    std::filesystem::create_directories(root / L"custom");
    const auto custom = root / L"custom" / L"Moonlight.exe";
    std::ofstream(custom) << "test";

    CHECK(sundeck::win::IsMoonlightExecutablePath(L"D:\\Moonlight\\Moonlight.exe"));
    CHECK(sundeck::win::IsMoonlightExecutablePath(root / L"custom" / L"moonlight.EXE"));
    CHECK_FALSE(sundeck::win::IsMoonlightExecutablePath(root / L"custom" / L"NotMoonlight.exe"));

    const std::array candidates = {
        root / L"missing" / L"Moonlight.exe",
        custom,
    };
    const auto selected = sundeck::win::SelectMoonlightExecutable(candidates);
    REQUIRE(selected.has_value());
    CHECK(*selected == custom);

    std::filesystem::remove_all(root, ec);
}
