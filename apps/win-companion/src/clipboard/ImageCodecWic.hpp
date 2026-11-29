#pragma once

#include <cstddef>
#include <span>
#include <vector>

namespace sundeck::clipboard {

class ImageCodecWic {
public:
    [[nodiscard]] static std::vector<std::byte> EncodePngFromDib(
        std::span<const std::byte> dib);
    [[nodiscard]] static std::vector<std::byte> DecodeToDib(
        std::span<const std::byte> encodedImage);
};

}  // namespace sundeck::clipboard
