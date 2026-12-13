#include "sync/FilePath.hpp"

#include <cctype>
#include <set>

#ifdef _WIN32
#include <windows.h>
#endif

#include "sync/SyncError.hpp"

namespace sundeck::sync {
namespace {

bool IsAsciiSpace(char c) noexcept {
    return c == ' ' || c == '\t';
}

std::string ToUpperAscii(std::string_view value) {
    std::string out;
    out.reserve(value.size());
    for (unsigned char ch : value) {
        out.push_back(static_cast<char>(std::toupper(ch)));
    }
    return out;
}

bool IsWindowsReservedDeviceName(std::string_view name) {
    // Windows checks the stem before the first dot (e.g. "CON.txt", "nul.tar.gz", "COM1").
    const auto dotPos = name.find('.');
    auto base = (dotPos == std::string_view::npos) ? name : name.substr(0, dotPos);
    while (!base.empty() && IsAsciiSpace(base.back())) base.remove_suffix(1);
    if (base.empty()) return false;
    const auto upper = ToUpperAscii(base);
    static const std::set<std::string> reserved = {
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    };
    return reserved.contains(upper) || upper == "CONIN$" || upper == "CONOUT$" ||
        ((upper.starts_with("COM") || upper.starts_with("LPT")) &&
         (upper.substr(3) == "¹" || upper.substr(3) == "²" || upper.substr(3) == "³"));
}

}  // namespace

std::filesystem::path PathFromUtf8(std::string_view utf8) {
#ifdef _WIN32
    if (utf8.empty()) return {};
    const int needed = ::MultiByteToWideChar(
        CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
    if (needed <= 0) return {};
    std::wstring wide(static_cast<std::size_t>(needed), L'\0');
    ::MultiByteToWideChar(
        CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), wide.data(), needed);
    return std::filesystem::path(std::move(wide));
#else
    return std::filesystem::path(std::u8string(utf8.begin(), utf8.end()));
#endif
}

std::string Utf8FromPath(const std::filesystem::path& path) {
    const auto u8 = path.u8string();
    return std::string(u8.begin(), u8.end());
}

std::string SanitizeWindowsFilename(std::string_view rawName) {
    if (rawName.empty() || rawName.size() > 255) {
        throw SyncError("FILE_INVALID_FILENAME",
                        "Filename is empty or exceeds 255 UTF-8 bytes.");
    }
    for (unsigned char ch : rawName) {
        if (ch == '\0' || ch < 0x20 || ch == 0x7F) {
            throw SyncError("FILE_INVALID_FILENAME",
                            "Filename contains disallowed NUL or control characters.");
        }
    }
    if (rawName.find('/') != std::string_view::npos ||
        rawName.find('\\') != std::string_view::npos ||
        rawName.find("..") != std::string_view::npos) {
        throw SyncError("FILE_INVALID_FILENAME",
                        "Filename contains disallowed path traversal or separator characters.");
    }

    std::string cleaned;
    cleaned.reserve(rawName.size() + 1);
    for (char ch : rawName) {
        switch (ch) {
            case '<':
            case '>':
            case ':':
            case '"':
            case '|':
            case '?':
            case '*':
                cleaned.push_back('_');
                break;
            default:
                cleaned.push_back(ch);
                break;
        }
    }

    while (!cleaned.empty() && IsAsciiSpace(cleaned.front())) {
        cleaned.erase(cleaned.begin());
    }
    while (!cleaned.empty() && (IsAsciiSpace(cleaned.back()) || cleaned.back() == '.')) {
        cleaned.pop_back();
    }

    if (cleaned.empty() || cleaned == "." || cleaned == "..") {
        throw SyncError("FILE_INVALID_FILENAME",
                        "Filename is invalid after sanitization.");
    }

    if (IsWindowsReservedDeviceName(cleaned)) {
        cleaned.insert(cleaned.begin(), '_');
    }

    if (cleaned.size() > 255) {
        throw SyncError("FILE_INVALID_FILENAME",
                        "Sanitized filename exceeds 255 UTF-8 bytes.");
    }

    return cleaned;
}

}  // namespace sundeck::sync
