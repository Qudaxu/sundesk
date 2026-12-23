#include <catch2/catch_test_macros.hpp>

#include <windows.h>

#include <cstdint>
#include <string>
#include <vector>

#include "cursor/CursorBitmapMath.hpp"
#include "cursor/CursorDeflate.hpp"
#include "cursor/CursorHelperProtocol.hpp"
#include "cursor/CursorIsolationPolicy.hpp"
#include "cursor/CursorLruCache.hpp"
#include "cursor/CursorProtocol.hpp"
#include "cursor/CursorWin32.hpp"

using namespace sundeck::cursor;

namespace {

constexpr const char* kTestLeaseId = "550e8400-e29b-41d4-a716-446655440000";
constexpr const char* kTestSessionId = "660e8400-e29b-41d4-a716-446655440001";
const std::string kTestHash(64, 'a');

}  // namespace

TEST_CASE("Cursor protocol encode/parse round-trip and strict bounds", "[cursor]") {
    const auto prep = EncodePrepare(1, kTestSessionId, 192, 32, 128);
    CHECK(prep.find("\"type\":\"cursor_prepare\"") != std::string::npos);
    CHECK(prep.find("\"win_dpi\":192") != std::string::npos);

    const std::string ackJson = R"({
        "type": "cursor_prepare_ack",
        "req_seq": 1,
        "lease_id": "550e8400-e29b-41d4-a716-446655440000",
        "lease_epoch": 3,
        "session_epoch": 7,
        "ttl_ms": 5000,
        "dock_edge_warning": true,
        "initial_shape": {
            "type": "cursor_shape_update",
            "seq": 1,
            "lease_id": "550e8400-e29b-41d4-a716-446655440000",
            "lease_epoch": 3,
            "mode": "mac_bitmap",
            "host_cursor_visibility": "unknown",
            "hash_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "width": 28,
            "height": 40,
            "hotspot_x": 5,
            "hotspot_y": 5,
            "mac_backing_scale": 1.0,
            "pixel_format": "rgba8_premul",
            "alpha_premultiplied": true,
            "bitmap_deflate_base64": "AwA="
        }
    })";
    auto parsed = ParseInboundMessage(ackJson);
    REQUIRE(parsed.has_value());
    REQUIRE(std::holds_alternative<PrepareAck>(*parsed));
    const auto& ack = std::get<PrepareAck>(*parsed);
    CHECK(ack.lease_id == kTestLeaseId);
    CHECK(ack.lease_epoch == 3);
    CHECK(ack.ttl_ms == 5000);
    CHECK(ack.dock_edge_warning);
    CHECK(ack.initial_shape.has_value());

    // Reject cursor_prepare_ack missing required initial_shape.
    const std::string ackMissingShape = R"({
        "type": "cursor_prepare_ack",
        "req_seq": 1,
        "lease_id": "550e8400-e29b-41d4-a716-446655440000",
        "lease_epoch": 3,
        "session_epoch": 7,
        "ttl_ms": 5000,
        "dock_edge_warning": true
    })";
    CHECK_FALSE(ParseInboundMessage(ackMissingShape).has_value());

    // Verify EncodeReady always carries initial_hash_sha256.
    const auto readyJson = EncodeReady(2, kTestLeaseId, 3, kTestHash);
    CHECK(readyJson.find("\"initial_hash_sha256\"") != std::string::npos);

    // Reject unknown fields.
    const std::string badUnknown = R"({"type":"cursor_activated","lease_id":"550e8400-e29b-41d4-a716-446655440000","lease_epoch":1,"ttl_ms":5000,"extra":1})";
    CHECK_FALSE(ParseInboundMessage(badUnknown).has_value());

    // Reject oversized shape dimensions (>128).
    const std::string badDim = R"({
        "type":"cursor_shape_update","seq":1,
        "lease_id":"550e8400-e29b-41d4-a716-446655440000","lease_epoch":1,
        "mode":"mac_bitmap","host_cursor_visibility":"unknown",
        "hash_sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "width":256,"height":32
    })";
    CHECK_FALSE(ParseInboundMessage(badDim).has_value());
}

TEST_CASE("Cursor raw DEFLATE matches Mac COMPRESSION_ZLIB and blocks bombs", "[cursor]") {
    // Generated on macOS via compression_encode_buffer(..., COMPRESSION_ZLIB) for 4x4 RGBA pixels.
    const std::string b64 = "+8/A8B8MGf7/bwCC/2DefxAFFGNgcFAQaOASkXM4kWL0HywMUg8EDSAEhAA=";
    const auto compressed = DecodeBase64Strict(b64, kMaxCursorDecompressedBytes);
    REQUIRE(compressed.has_value());

    const std::vector<std::uint8_t> expected = {
        255,0,0,255,   0,255,0,255,   0,0,255,255,   128,128,128,128,
        255,255,0,255, 0,255,255,255, 255,0,255,255, 0,0,0,0,
        64,32,16,128,  10,20,30,64,   200,100,50,255, 255,255,255,255,
        0,0,0,255,     0,0,0,0,       128,0,0,128,   0,128,0,128
    };
    const auto raw = InflateRawDeflate(*compressed, expected.size(), kMaxCursorDecompressedBytes);
    REQUIRE(raw.has_value());
    CHECK(*raw == expected);

    // Reject size mismatch / bomb cap / truncated stream.
    CHECK_FALSE(InflateRawDeflate(*compressed, 16, 16).has_value());
    CHECK_FALSE(InflateRawDeflate(*compressed, expected.size() + 4, kMaxCursorDecompressedBytes).has_value());
    auto truncated = *compressed;
    truncated.pop_back();
    CHECK_FALSE(InflateRawDeflate(truncated, expected.size(), kMaxCursorDecompressedBytes).has_value());

    // High-entropy raw DEFLATE payload slightly larger than 65,536 bytes must pass base64 decode
    // under the compressed wire limit (67,500B), while InflateRawDeflate guards 65,536B output.
    constexpr std::size_t kMaxCompressedBytes = (kMaxCursorDeflateBase64Chars / 4) * 3;
    const std::size_t slightlyOverRaw = kMaxCursorDecompressedBytes + 5;
    REQUIRE(slightlyOverRaw <= kMaxCompressedBytes);
    const std::string b64OverRaw((slightlyOverRaw / 3) * 4, 'A');
    const auto decodedOverRaw = DecodeBase64Strict(b64OverRaw, kMaxCompressedBytes);
    REQUIRE(decodedOverRaw.has_value());
    CHECK(decodedOverRaw->size() == slightlyOverRaw);
    CHECK_FALSE(DecodeBase64Strict(b64OverRaw, kMaxCursorDecompressedBytes).has_value());
}

TEST_CASE("Cursor premultiplied bitmap math, DPI scaling, and AND mask", "[cursor]") {
    // Retina 2x Mac cursor (32x32 px == 16x16 pt) on Windows 200% DPI (192) => 32x32 px (no double scaling).
    const auto size = ComputeTargetCursorSize(32, 32, 4.0, 2.0, 2.0, 192, 32);
    CHECK(size.width == 32);
    CHECK(size.height == 32);
    CHECK(size.hotspot_x == 4);
    CHECK(size.hotspot_y == 2);

    // CGSGetGlobalCursorData 1x logical-point buffer (28x40, hotspot 5,5) on Windows 200% DPI (192) => 56x80, hotspot (10,10).
    const auto logicalSize = ComputeTargetCursorSize(28, 40, 5.0, 5.0, 1.0, 192, 32);
    CHECK(logicalSize.width == 56);
    CHECK(logicalSize.height == 80);
    CHECK(logicalSize.hotspot_x == 10);
    CHECK(logicalSize.hotspot_y == 10);

    // Non-square cursor hitting maxDim (128) must scale uniformly to preserve aspect ratio.
    const auto clampedMax = ComputeTargetCursorSize(28, 40, 5.0, 5.0, 1.0, 192, 64);
    CHECK(clampedMax.width == 90);
    CHECK(clampedMax.height == 128);
    CHECK(clampedMax.hotspot_x == 16);
    CHECK(clampedMax.hotspot_y == 16);

    // 2x2 RGBA premul: pixel(0,0) red opaque, pixel(1,0) transparent, pixel(0,1) semi-premul, pixel(1,1) blue opaque.
    const std::vector<std::uint8_t> src = {
        255, 0, 0, 255,    0, 0, 0, 0,
        64, 32, 16, 128,   0, 0, 255, 255
    };
    const auto scaled = BuildWindowsCursorBitmap(src, 2, 2, 0.0, 0.0, PixelFormat::Rgba8Premul, 2.0, 192, 32);
    CHECK(scaled.width == 16);  // clamped to minDim 16
    CHECK(scaled.height == 16);
    REQUIRE(scaled.bgra_premul.size() == 16 * 16 * 4);
    // DWORD-aligned 1bpp mask: 16 pixels -> 4 bytes per row * 16 rows = 64 bytes.
    REQUIRE(scaled.and_mask.size() == 64);
    // Top-left pixel is opaque red -> BGRA (0, 0, 255, 255), AND mask bit 0.
    CHECK(scaled.bgra_premul[0] == 0);
    CHECK(scaled.bgra_premul[1] == 0);
    CHECK(scaled.bgra_premul[2] == 255);
    CHECK(scaled.bgra_premul[3] == 255);
    CHECK((scaled.and_mask[0] & 0x80) == 0);
    // Top-right corner is transparent -> AND mask bit 1 (pixel x=15 -> byte 1, bit 0).
    CHECK((scaled.and_mask[1] & 0x01) != 0);
}

TEST_CASE("Cursor LRU cache and Win32 HCURSOR handles survive 100k switches without leak", "[cursor]") {
    int evictions = 0;
    {
        CursorLruCache<std::string, int> cache(64, [&](const std::string&, int&) { ++evictions; });
        for (int i = 0; i < 100000; ++i) {
            cache.Put("k" + std::to_string(i % 80), i);
        }
        CHECK(cache.Size() == 64);
        CHECK(evictions > 99000);
    }

    // Real Win32 GDI/USER handle stability test (warmup + 1000 creations + copies + destroys).
    const std::vector<std::uint8_t> src(16 * 16 * 4, 128);
    const auto bmp = BuildWindowsCursorBitmap(src, 16, 16, 2.0, 2.0, PixelFormat::Rgba8Premul, 1.0, 96, 32);
    {
        HCURSOR warm = CreateCursorFromBitmap(bmp);
        REQUIRE(warm != nullptr);
        (void)DescribeCursorHandle(warm);
        HCURSOR warmCopy = ::CopyIcon(warm);
        REQUIRE(warmCopy != nullptr);
        ::DestroyIcon(warmCopy);
        ::DestroyIcon(warm);
    }
    const DWORD gdiBefore = ::GetGuiResources(::GetCurrentProcess(), GR_GDIOBJECTS);
    const DWORD userBefore = ::GetGuiResources(::GetCurrentProcess(), GR_USEROBJECTS);
    for (int i = 0; i < 1000; ++i) {
        HCURSOR cur = CreateCursorFromBitmap(bmp);
        REQUIRE(cur != nullptr);
        const auto snap = DescribeCursorHandle(cur);
        CHECK(snap.valid);
        HCURSOR copy = ::CopyIcon(cur);
        REQUIRE(copy != nullptr);
        ::DestroyIcon(copy);
        ::DestroyIcon(cur);
    }
    const DWORD gdiAfter = ::GetGuiResources(::GetCurrentProcess(), GR_GDIOBJECTS);
    const DWORD userAfter = ::GetGuiResources(::GetCurrentProcess(), GR_USEROBJECTS);
    CHECK(gdiAfter == gdiBefore);
    CHECK(userAfter == userBefore);
}

TEST_CASE("Cursor 5-condition isolation rejects IBEAM, dock hover, and stale epoch", "[cursor]") {
    IsolationInputs base;
    base.feature_enabled = true;
    base.lease_active = true;
    base.helper_ready = true;
    base.target_window_foreground = true;
    base.cursor_showing = true;
    base.cursor_slot_is_arrow = true;
    base.point_hits_target_window = true;
    base.point_inside_target_client_rect = true;
    base.point_over_floating_dock = false;
    base.active_lease_id = kTestLeaseId;
    base.active_lease_epoch = 4;
    base.incoming_lease_id = kTestLeaseId;
    base.incoming_lease_epoch = 4;

    CHECK(CanApplyLocalCursor(base));

    auto ibeam = base;
    ibeam.cursor_slot_is_arrow = false;
    CHECK_FALSE(CanApplyLocalCursor(ibeam));
    // When cursor is already visible (even over IDC_IBEAM), do NOT prompt Ctrl+Alt+Shift+C.
    CHECK_FALSE(ShouldShowLocalCursorHint(true, true, true, false));
    // When cursor is hidden in Moonlight foreground, DO prompt Ctrl+Alt+Shift+C.
    CHECK(ShouldShowLocalCursorHint(true, true, false, false));

    auto dockHover = base;
    dockHover.point_over_floating_dock = true;
    CHECK_FALSE(CanApplyLocalCursor(dockHover));

    // FloatingDock holding foreground focus with visible Moonlight allows apply when pointer is over Moonlight.
    auto dockFocused = base;
    dockFocused.target_window_foreground = false;
    dockFocused.dock_window_foreground = true;
    dockFocused.target_window_visible = true;
    CHECK(CanApplyLocalCursor(dockFocused));

    // Hidden/minimized Moonlight with dock focused must be rejected.
    auto dockFocusedHidden = dockFocused;
    dockFocusedHidden.target_window_visible = false;
    CHECK_FALSE(CanApplyLocalCursor(dockFocusedHidden));

    auto staleEpoch = base;
    staleEpoch.incoming_lease_epoch = 3;
    CHECK_FALSE(CanApplyLocalCursor(staleEpoch));

    CHECK(ShouldShowLocalCursorHint(true, true, false, true));
}

TEST_CASE("Helper pipe name validation and framing bounds", "[cursor]") {
    CHECK(IsValidHelperPipeName("\\\\.\\pipe\\SunDeckCursorHelper_0123456789abcdef0123456789abcdef"));
    CHECK_FALSE(IsValidHelperPipeName("\\\\.\\pipe\\SunDeckCursorHelper_short"));
    CHECK_FALSE(IsValidHelperPipeName("\\\\.\\pipe\\OtherPipe_0123456789abcdef0123456789abcdef"));
    const auto framed = FrameHelperMessage("{\"op\":\"ping\"}");
    REQUIRE(framed.size() == 4 + 13);
    std::string oversized(kMaxHelperPipeFrameBytes + 1, 'x');
    CHECK(FrameHelperMessage(oversized).empty());
}
