#pragma once

#include <string>
#include <vector>

#include <windows.h>

#include "cursor/CursorBitmapMath.hpp"

namespace sundeck::cursor {

struct CursorHandleSnapshot {
    std::string fingerprint_sha256;
    int width = 0;
    int height = 0;
    int hotspot_x = 0;
    int hotspot_y = 0;
    bool valid = false;
};

/// Creates a Win32 color cursor using top-down 32bpp BI_RGB premultiplied BGRA DIB
/// and DWORD-aligned 1bpp AND mask (`fIcon = FALSE`). Releases intermediate bitmaps immediately.
[[nodiscard]] HCURSOR CreateCursorFromBitmap(const ScaledCursorBitmap& bitmap);

/// Extracts normalized color + mask + dimensions + hotspot and computes its SHA-256 fingerprint.
/// Always deletes HBITMAPs returned by GetIconInfo.
[[nodiscard]] CursorHandleSnapshot DescribeCursorHandle(HCURSOR cursor);

/// Returns true if the active Windows arrow cursor scheme uses an animated cursor (`.ani`).
[[nodiscard]] bool IsAnimatedArrowCursorScheme();

/// Reads `HKCU\Control Panel\Cursors\CursorBaseSize`, clamped to `[16, 256]`, defaulting to `32`.
[[nodiscard]] int ReadWindowsCursorBaseSize();

}  // namespace sundeck::cursor
