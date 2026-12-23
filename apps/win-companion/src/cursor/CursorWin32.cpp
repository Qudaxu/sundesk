#include "cursor/CursorWin32.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <cwctype>

namespace sundeck::cursor {
namespace {

bool ReadDIBBytes(HDC hdc, HBITMAP hbm, int& outW, int& outH, std::vector<std::uint8_t>& outBytes) {
    BITMAP bm{};
    if (!::GetObjectW(hbm, sizeof(bm), &bm) || bm.bmWidth <= 0 || bm.bmHeight == 0) {
        return false;
    }
    const int w = bm.bmWidth;
    const int h = std::abs(bm.bmHeight);
    BITMAPINFO bi{};
    bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bi.bmiHeader.biWidth = w;
    bi.bmiHeader.biHeight = -h;  // top-down
    bi.bmiHeader.biPlanes = 1;
    bi.bmiHeader.biBitCount = 32;
    bi.bmiHeader.biCompression = BI_RGB;

    outW = w;
    outH = h;
    outBytes.assign(static_cast<std::size_t>(w) * static_cast<std::size_t>(h) * 4, 0);
    const int rows = ::GetDIBits(hdc, hbm, 0, static_cast<UINT>(h), outBytes.data(), &bi, DIB_RGB_COLORS);
    return rows > 0;
}

}  // namespace

HCURSOR CreateCursorFromBitmap(const ScaledCursorBitmap& bitmap) {
    if (bitmap.width <= 0 || bitmap.height <= 0 ||
        bitmap.bgra_premul.size() != static_cast<std::size_t>(bitmap.width) * static_cast<std::size_t>(bitmap.height) * 4 ||
        bitmap.and_mask.empty()) {
        return nullptr;
    }

    BITMAPV5HEADER bi{};
    bi.bV5Size = sizeof(BITMAPV5HEADER);
    bi.bV5Width = bitmap.width;
    bi.bV5Height = -bitmap.height;  // top-down
    bi.bV5Planes = 1;
    bi.bV5BitCount = 32;
    bi.bV5Compression = BI_RGB;
    bi.bV5SizeImage = static_cast<DWORD>(bitmap.bgra_premul.size());
    bi.bV5RedMask = 0x00FF0000;
    bi.bV5GreenMask = 0x0000FF00;
    bi.bV5BlueMask = 0x000000FF;
    bi.bV5AlphaMask = 0xFF000000;

    void* dibBits = nullptr;
    HDC hdc = ::GetDC(nullptr);
    HBITMAP hColor = ::CreateDIBSection(
        hdc,
        reinterpret_cast<const BITMAPINFO*>(&bi),
        DIB_RGB_COLORS,
        &dibBits,
        nullptr,
        0);
    ::ReleaseDC(nullptr, hdc);
    if (!hColor || !dibBits) {
        if (hColor) ::DeleteObject(hColor);
        return nullptr;
    }
    std::memcpy(dibBits, bitmap.bgra_premul.data(), bitmap.bgra_premul.size());

    // CreateBitmap expects WORD-aligned (2-byte) rows; input `and_mask` is DWORD-aligned (4-byte).
    const std::size_t dwordStride = ((static_cast<std::size_t>(bitmap.width) + 31U) / 32U) * 4U;
    const std::size_t wordStride = ((static_cast<std::size_t>(bitmap.width) + 15U) / 16U) * 2U;
    std::vector<std::uint8_t> wordMask(wordStride * static_cast<std::size_t>(bitmap.height), 0);
    if (bitmap.and_mask.size() < dwordStride * static_cast<std::size_t>(bitmap.height)) {
        ::DeleteObject(hColor);
        return nullptr;
    }
    for (int y = 0; y < bitmap.height; ++y) {
        std::memcpy(wordMask.data() + static_cast<std::size_t>(y) * wordStride,
                    bitmap.and_mask.data() + static_cast<std::size_t>(y) * dwordStride,
                    wordStride);
    }
    HBITMAP hMask = ::CreateBitmap(bitmap.width, bitmap.height, 1, 1, wordMask.data());
    if (!hMask) {
        ::DeleteObject(hColor);
        return nullptr;
    }

    ICONINFO ii{};
    ii.fIcon = FALSE;
    ii.xHotspot = static_cast<DWORD>(std::clamp(bitmap.hotspot_x, 0, bitmap.width - 1));
    ii.yHotspot = static_cast<DWORD>(std::clamp(bitmap.hotspot_y, 0, bitmap.height - 1));
    ii.hbmMask = hMask;
    ii.hbmColor = hColor;

    HCURSOR hCur = reinterpret_cast<HCURSOR>(::CreateIconIndirect(&ii));
    ::DeleteObject(hColor);
    ::DeleteObject(hMask);
    return hCur;
}

CursorHandleSnapshot DescribeCursorHandle(HCURSOR cursor) {
    CursorHandleSnapshot snap;
    if (!cursor) return snap;

    ICONINFO ii{};
    if (!::GetIconInfo(cursor, &ii)) return snap;

    HDC hdc = ::GetDC(nullptr);
    int w = 0, h = 0;
    std::vector<std::uint8_t> colorBytes;
    std::vector<std::uint8_t> maskBytes;
    bool ok = (ii.hbmColor != nullptr || ii.hbmMask != nullptr);
    bool haveDims = false;
    if (ii.hbmColor) {
        if (!ReadDIBBytes(hdc, ii.hbmColor, w, h, colorBytes)) {
            ok = false;
        } else {
            haveDims = true;
        }
    }
    if (ok && ii.hbmMask) {
        int mw = 0, mh = 0;
        if (!ReadDIBBytes(hdc, ii.hbmMask, mw, mh, maskBytes)) {
            ok = false;
        } else if (!haveDims) {
            w = mw;
            h = mh;
            haveDims = true;
        }
    }
    ::ReleaseDC(nullptr, hdc);
    if (ii.hbmMask) ::DeleteObject(ii.hbmMask);
    if (ii.hbmColor) ::DeleteObject(ii.hbmColor);

    if (!ok || !haveDims || w <= 0 || h <= 0) return snap;
    snap.valid = true;
    snap.width = w;
    snap.height = h;
    snap.hotspot_x = static_cast<int>(ii.xHotspot);
    snap.hotspot_y = static_cast<int>(ii.yHotspot);
    snap.fingerprint_sha256 = ComputeCursorFingerprintSha256(w, h, snap.hotspot_x, snap.hotspot_y, colorBytes, maskBytes);
    return snap;
}

bool IsAnimatedArrowCursorScheme() {
    HKEY key = nullptr;
    if (::RegOpenKeyExW(HKEY_CURRENT_USER, L"Control Panel\\Cursors", 0, KEY_READ, &key) != ERROR_SUCCESS) {
        return false;
    }
    wchar_t value[MAX_PATH] = {};
    DWORD size = sizeof(value);
    DWORD type = 0;
    const LONG rc = ::RegQueryValueExW(key, L"Arrow", nullptr, &type, reinterpret_cast<BYTE*>(value), &size);
    ::RegCloseKey(key);
    if (rc != ERROR_SUCCESS || (type != REG_SZ && type != REG_EXPAND_SZ)) {
        return false;
    }
    std::wstring path(value);
    std::transform(path.begin(), path.end(), path.begin(), [](wchar_t ch) {
        return static_cast<wchar_t>(std::towlower(ch));
    });
    return path.size() >= 4 && path.compare(path.size() - 4, 4, L".ani") == 0;
}

int ReadWindowsCursorBaseSize() {
    HKEY key = nullptr;
    if (::RegOpenKeyExW(HKEY_CURRENT_USER, L"Control Panel\\Cursors", 0, KEY_READ, &key) != ERROR_SUCCESS) {
        return 32;
    }
    DWORD size = 0;
    DWORD dataSize = sizeof(size);
    DWORD type = 0;
    const LONG rc = ::RegQueryValueExW(key, L"CursorBaseSize", nullptr, &type, reinterpret_cast<BYTE*>(&size), &dataSize);
    ::RegCloseKey(key);
    if (rc != ERROR_SUCCESS || type != REG_DWORD) {
        return 32;
    }
    return std::clamp(static_cast<int>(size), 16, 256);
}

}  // namespace sundeck::cursor
