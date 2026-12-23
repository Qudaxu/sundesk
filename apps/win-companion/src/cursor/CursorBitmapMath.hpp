#pragma once

#include <cstdint>
#include <vector>

#include "cursor/CursorProtocol.hpp"

namespace sundeck::cursor {

struct ScaledCursorBitmap {
    int width = 0;
    int height = 0;
    int hotspot_x = 0;
    int hotspot_y = 0;
    /// Tightly packed 32bpp premultiplied BGRA (top-down, suitable for BI_RGB negative biHeight DIB).
    std::vector<std::uint8_t> bgra_premul;
    /// 1bpp AND mask, DWORD-aligned stride per row, bit 1 where alpha == 0.
    std::vector<std::uint8_t> and_mask;
};

struct TargetCursorSize {
    int width = 32;
    int height = 32;
    int hotspot_x = 0;
    int hotspot_y = 0;
};

/// Computes Windows target cursor dimensions from Mac backing pixel size and DPI settings,
/// avoiding double-scaling between Retina 2x and Windows 200% DPI.
[[nodiscard]] TargetCursorSize ComputeTargetCursorSize(
    int macWidthPx,
    int macHeightPx,
    double macHotspotX,
    double macHotspotY,
    double macBackingScale,
    int winDpi,
    int winCursorBaseSize = 32,
    int minDim = 16,
    int maxDim = 128);

/// Scales premultiplied cursor pixels (preserving premultiplied alpha to avoid halos),
/// swaps RGBA->BGRA if needed, and builds a DWORD-aligned 1bpp AND mask.
[[nodiscard]] ScaledCursorBitmap BuildWindowsCursorBitmap(
    const std::vector<std::uint8_t>& srcPixels,
    int srcWidth,
    int srcHeight,
    double srcHotspotX,
    double srcHotspotY,
    PixelFormat srcFormat,
    double macBackingScale,
    int winDpi,
    int winCursorBaseSize = 32);

/// Computes a stable SHA-256 fingerprint hex over cursor color bytes, mask bytes, dimensions, and hotspot.
[[nodiscard]] std::string ComputeCursorFingerprintSha256(
    int width,
    int height,
    int hotspotX,
    int hotspotY,
    const std::vector<std::uint8_t>& colorBytes,
    const std::vector<std::uint8_t>& maskBytes);

}  // namespace sundeck::cursor
