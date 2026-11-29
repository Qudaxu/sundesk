#include "hook/MoonlightDetector.hpp"

#include <windows.h>
#include <psapi.h>

#include <cwchar>
#include <string>
#include <vector>

namespace sundeck::win {
namespace {

std::optional<std::filesystem::path> RunningMoonlightExecutable() {
    std::vector<DWORD> processIds(4096);
    DWORD bytesReturned = 0;
    if (!::EnumProcesses(processIds.data(),
                         static_cast<DWORD>(processIds.size() * sizeof(DWORD)),
                         &bytesReturned)) {
        return std::nullopt;
    }

    const std::size_t count = bytesReturned / sizeof(DWORD);
    for (std::size_t i = 0; i < count; ++i) {
        const DWORD pid = processIds[i];
        if (pid == 0) continue;
        const HANDLE process = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
        if (process == nullptr) continue;
        std::wstring image(32768, L'\0');
        DWORD size = static_cast<DWORD>(image.size());
        const BOOL ok = ::QueryFullProcessImageNameW(process, 0, image.data(), &size);
        ::CloseHandle(process);
        if (ok && IsMoonlightExecutablePath(std::filesystem::path(image.c_str()))) {
            return std::filesystem::path(image.c_str());
        }
    }
    return std::nullopt;
}

}  // namespace

bool IsMoonlightExecutablePath(const std::filesystem::path& path) {
    return ::_wcsicmp(path.filename().c_str(), L"Moonlight.exe") == 0;
}

std::optional<std::filesystem::path> SelectMoonlightExecutable(
    std::span<const std::filesystem::path> candidates) {
    for (const auto& candidate : candidates) {
        std::error_code ec;
        if (IsMoonlightExecutablePath(candidate) &&
            std::filesystem::is_regular_file(candidate, ec) && !ec) {
            return candidate;
        }
    }
    return std::nullopt;
}

std::optional<std::filesystem::path> DetectMoonlightExecutable() {
    std::vector<std::filesystem::path> candidates = {
        L"C:\\Program Files\\Moonlight Game Streaming Project\\Moonlight.exe",
        L"C:\\Program Files\\Moonlight Game Streaming\\Moonlight.exe",
        L"C:\\Program Files (x86)\\Moonlight Game Streaming\\Moonlight.exe",
    };
    wchar_t localAppData[MAX_PATH] = {};
    if (::GetEnvironmentVariableW(L"LOCALAPPDATA", localAppData, MAX_PATH) > 0) {
        candidates.emplace_back(std::filesystem::path(localAppData) /
                                L"Programs" / L"Moonlight" / L"Moonlight.exe");
    }
    if (auto installed = SelectMoonlightExecutable(candidates)) return installed;
    return RunningMoonlightExecutable();
}

}  // namespace sundeck::win
