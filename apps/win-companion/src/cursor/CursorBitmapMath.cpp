#include "cursor/CursorBitmapMath.hpp"

#include <algorithm>
#include <cmath>

#include "sync/Sha256.hpp"

namespace sundeck::cursor {
namespace {

void AppendLe32(std::vector<std::uint8_t>& out, std::uint32_t v) {
    out.push_back(static_cast<std::uint8_t>(v & 0xFF));
    out.push_back(static_cast<std::uint8_t>((v >> 8) & 0xFF));
    out.push_back(static_cast<std::uint8_t>((v >> 16) & 0xFF));
    out.push_back(static_cast<std::uint8_t>((v >> 24) & 0xFF));
}

}  // namespace

TargetCursorSize ComputeTargetCursorSize(
    int macWidthPx,
    int macHeightPx,
    double macHotspotX,
    double macHotspotY,
    double macBackingScale,
    int winDpi,
    int winCursorBaseSize,
    int minDim,
    int maxDim) {
    const double safeScale = std::clamp(macBackingScale, 0.5, 4.0);
    const double safeDpi = static_cast<double>(std::clamp(winDpi, 48, 576));
    const double safeBase = static_cast<double>(std::clamp(winCursorBaseSize, 16, 256));
    const double factor = (safeDpi / 96.0) * (safeBase / 32.0) / safeScale;

    const double rawW = static_cast<double>(macWidthPx) * factor;
    const double rawH = static_cast<double>(macHeightPx) * factor;
    const double rawMax = std::max(rawW, rawH);
    const double rawMin = std::min(rawW, rawH);
    double clampScale = 1.0;
    if (rawMax > static_cast<double>(maxDim) && rawMax > 0.0) {
        clampScale = static_cast<double>(maxDim) / rawMax;
    } else if (rawMin < static_cast<double>(minDim) && rawMin > 0.0) {
        clampScale = std::min(
            static_cast<double>(minDim) / rawMin,
            static_cast<double>(maxDim) / rawMax);
    }

    TargetCursorSize out;
    out.width = std::clamp(static_cast<int>(std::lround(rawW * clampScale)), 1, maxDim);
    out.height = std::clamp(static_cast<int>(std::lround(rawH * clampScale)), 1, maxDim);

    const double sx = macWidthPx > 0 ? static_cast<double>(out.width) / static_cast<double>(macWidthPx) : 1.0;
    const double sy = macHeightPx > 0 ? static_cast<double>(out.height) / static_cast<double>(macHeightPx) : 1.0;
    out.hotspot_x = std::clamp(static_cast<int>(std::lround(macHotspotX * sx)), 0, std::max(0, out.width - 1));
    out.hotspot_y = std::clamp(static_cast<int>(std::lround(macHotspotY * sy)), 0, std::max(0, out.height - 1));
    return out;
}

ScaledCursorBitmap BuildWindowsCursorBitmap(
    const std::vector<std::uint8_t>& srcPixels,
    int srcWidth,
    int srcHeight,
    double srcHotspotX,
    double srcHotspotY,
    PixelFormat srcFormat,
    double macBackingScale,
    int winDpi,
    int winCursorBaseSize) {
    ScaledCursorBitmap result;
    if (srcWidth <= 0 || srcHeight <= 0 ||
        srcPixels.size() != static_cast<std::size_t>(srcWidth) * static_cast<std::size_t>(srcHeight) * 4) {
        return result;
    }

    const auto target = ComputeTargetCursorSize(
        srcWidth, srcHeight, srcHotspotX, srcHotspotY, macBackingScale, winDpi, winCursorBaseSize);
    result.width = target.width;
    result.height = target.height;
    result.hotspot_x = target.hotspot_x;
    result.hotspot_y = target.hotspot_y;
    result.bgra_premul.resize(static_cast<std::size_t>(target.width) * static_cast<std::size_t>(target.height) * 4);

    // First keep source in premultiplied BGRA order.
    const bool swapRB = (srcFormat == PixelFormat::Rgba8Premul);
    const double xRatio = static_cast<double>(srcWidth) / static_cast<double>(target.width);
    const double yRatio = static_cast<double>(srcHeight) / static_cast<double>(target.height);

    for (int y = 0; y < target.height; ++y) {
        const double sy = std::min(static_cast<double>(srcHeight - 1), (static_cast<double>(y) + 0.5) * yRatio - 0.5);
        const int y0 = std::max(0, static_cast<int>(std::floor(sy)));
        const int y1 = std::min(srcHeight - 1, y0 + 1);
        const double fy = std::max(0.0, sy - static_cast<double>(y0));

        for (int x = 0; x < target.width; ++x) {
            const double sx = std::min(static_cast<double>(srcWidth - 1), (static_cast<double>(x) + 0.5) * xRatio - 0.5);
            const int x0 = std::max(0, static_cast<int>(std::floor(sx)));
            const int x1 = std::min(srcWidth - 1, x0 + 1);
            const double fx = std::max(0.0, sx - static_cast<double>(x0));

            const std::size_t p00 = (static_cast<std::size_t>(y0) * static_cast<std::size_t>(srcWidth) + static_cast<std::size_t>(x0)) * 4;
            const std::size_t p10 = (static_cast<std::size_t>(y0) * static_cast<std::size_t>(srcWidth) + static_cast<std::size_t>(x1)) * 4;
            const std::size_t p01 = (static_cast<std::size_t>(y1) * static_cast<std::size_t>(srcWidth) + static_cast<std::size_t>(x0)) * 4;
            const std::size_t p11 = (static_cast<std::size_t>(y1) * static_cast<std::size_t>(srcWidth) + static_cast<std::size_t>(x1)) * 4;
            const std::size_t outIdx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(target.width) + static_cast<std::size_t>(x)) * 4;

            for (int c = 0; c < 4; ++c) {
                const int srcC = swapRB ? (c == 0 ? 2 : (c == 2 ? 0 : c)) : c;
                const double top = static_cast<double>(srcPixels[p00 + srcC]) * (1.0 - fx) +
                                   static_cast<double>(srcPixels[p10 + srcC]) * fx;
                const double bot = static_cast<double>(srcPixels[p01 + srcC]) * (1.0 - fx) +
                                   static_cast<double>(srcPixels[p11 + srcC]) * fx;
                const double val = std::round(top * (1.0 - fy) + bot * fy);
                result.bgra_premul[outIdx + c] = static_cast<std::uint8_t>(std::clamp(val, 0.0, 255.0));
            }
            // Enforce premultiplied invariant (R,G,B <= A) after rounding.
            const auto a = result.bgra_premul[outIdx + 3];
            result.bgra_premul[outIdx + 0] = std::min(result.bgra_premul[outIdx + 0], a);
            result.bgra_premul[outIdx + 1] = std::min(result.bgra_premul[outIdx + 1], a);
            result.bgra_premul[outIdx + 2] = std::min(result.bgra_premul[outIdx + 2], a);
        }
    }

    // Build DWORD-aligned 1bpp top-down AND mask: bit=1 where alpha == 0.
    const std::size_t maskRowBytes = ((static_cast<std::size_t>(target.width) + 31) / 32) * 4;
    result.and_mask.assign(maskRowBytes * static_cast<std::size_t>(target.height), 0);
    for (int y = 0; y < target.height; ++y) {
        for (int x = 0; x < target.width; ++x) {
            const std::size_t px = (static_cast<std::size_t>(y) * static_cast<std::size_t>(target.width) + static_cast<std::size_t>(x)) * 4;
            if (result.bgra_premul[px + 3] == 0) {
                const std::size_t byteIdx = static_cast<std::size_t>(y) * maskRowBytes + static_cast<std::size_t>(x / 8);
                result.and_mask[byteIdx] |= static_cast<std::uint8_t>(0x80 >> (x & 7));
            }
        }
    }

    return result;
}

std::string ComputeCursorFingerprintSha256(
    int width,
    int height,
    int hotspotX,
    int hotspotY,
    const std::vector<std::uint8_t>& colorBytes,
    const std::vector<std::uint8_t>& maskBytes) {
    std::vector<std::uint8_t> buf;
    buf.reserve(24 + colorBytes.size() + maskBytes.size());
    AppendLe32(buf, static_cast<std::uint32_t>(width));
    AppendLe32(buf, static_cast<std::uint32_t>(height));
    AppendLe32(buf, static_cast<std::uint32_t>(hotspotX));
    AppendLe32(buf, static_cast<std::uint32_t>(hotspotY));
    AppendLe32(buf, static_cast<std::uint32_t>(colorBytes.size()));
    AppendLe32(buf, static_cast<std::uint32_t>(maskBytes.size()));
    buf.insert(buf.end(), colorBytes.begin(), colorBytes.end());
    buf.insert(buf.end(), maskBytes.begin(), maskBytes.end());
    return sundeck::sync::Sha256::Hex(std::string_view(reinterpret_cast<const char*>(buf.data()), buf.size()));
}

}  // namespace sundeck::cursor
