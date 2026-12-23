#pragma once

#include <cstddef>
#include <cstdint>
#include <optional>
#include <vector>

namespace sundeck::cursor {

/// Decompresses RFC 1951 raw DEFLATE bytes (matching Apple `COMPRESSION_ZLIB` output,
/// with NO RFC 1950 zlib header). Enforces a strict upper bound on output length.
[[nodiscard]] std::optional<std::vector<std::uint8_t>> InflateRawDeflate(
    const std::vector<std::uint8_t>& compressed,
    std::size_t expectedBytes,
    std::size_t maxOutputBytes = 65536);

}  // namespace sundeck::cursor
