#include "cursor/CursorHelperProtocol.hpp"

#include <cctype>
#include <cstring>

namespace sundeck::cursor {

std::string FrameHelperMessage(std::string_view jsonPayload) {
    if (jsonPayload.size() > kMaxHelperPipeFrameBytes) return {};
    std::string out;
    out.resize(4 + jsonPayload.size());
    const std::uint32_t len = static_cast<std::uint32_t>(jsonPayload.size());
    std::memcpy(out.data(), &len, 4);
    std::memcpy(out.data() + 4, jsonPayload.data(), jsonPayload.size());
    return out;
}

bool IsValidHelperPipeName(std::string_view pipeName) {
    constexpr std::string_view kPrefix = "\\\\.\\pipe\\SunDeckCursorHelper_";
    if (!pipeName.starts_with(kPrefix)) return false;
    const auto suffix = pipeName.substr(kPrefix.size());
    if (suffix.size() < 16 || suffix.size() > 64) return false;
    for (unsigned char c : suffix) {
        if (!std::isxdigit(c)) return false;
    }
    return true;
}

}  // namespace sundeck::cursor
