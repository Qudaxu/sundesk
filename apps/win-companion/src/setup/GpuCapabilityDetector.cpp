#include "setup/GpuCapabilityDetector.hpp"

#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>

#include <string>

namespace sundeck::setup {
namespace {

template <typename T>
struct ComPtrGuard {
    T* ptr = nullptr;
    ~ComPtrGuard() {
        if (ptr) ptr->Release();
    }
    ComPtrGuard() = default;
    ComPtrGuard(const ComPtrGuard&) = delete;
    ComPtrGuard& operator=(const ComPtrGuard&) = delete;
};

std::string WideToUtf8(std::wstring_view value) {
    if (value.empty()) return {};
    const int len = ::WideCharToMultiByte(CP_UTF8, 0, value.data(), static_cast<int>(value.size()),
                                          nullptr, 0, nullptr, nullptr);
    std::string out(static_cast<std::size_t>(len > 0 ? len : 0), '\0');
    if (len > 0) {
        ::WideCharToMultiByte(CP_UTF8, 0, value.data(), static_cast<int>(value.size()),
                              out.data(), len, nullptr, nullptr);
    }
    return out;
}

// D3D11_DECODER_PROFILE_HEVC_VLD_MAIN {5B11D51B-2F4C-4452-BCC3-09F2A1160CC0}
constexpr GUID kHevcVldMainProfile = {
    0x5b11d51b, 0x2f4c, 0x4452, {0xbc, 0xc3, 0x09, 0xf2, 0xa1, 0x16, 0x0c, 0xc0}
};

// D3D11_DECODER_PROFILE_HEVC_VLD_MAIN10 {107AF0E0-EF1A-4D19-ABA8-67A163073D13}
constexpr GUID kHevcVldMain10Profile = {
    0x107af0e0, 0xef1a, 0x4d19, {0xab, 0xa8, 0x67, 0xa1, 0x63, 0x07, 0x3d, 0x13}
};

}  // namespace

GpuDecodeCapability DetectGpuDecodeCapability() {
    GpuDecodeCapability cap;

    ComPtrGuard<IDXGIFactory1> factory;
    if (FAILED(::CreateDXGIFactory1(__uuidof(IDXGIFactory1), reinterpret_cast<void**>(&factory.ptr))) ||
        !factory.ptr) {
        cap.detail = "DXGI factory unavailable";
        return cap;
    }

    ComPtrGuard<IDXGIAdapter1> adapter;
    if (FAILED(factory.ptr->EnumAdapters1(0, &adapter.ptr)) || !adapter.ptr) {
        cap.detail = "No primary DXGI adapter found";
        return cap;
    }

    DXGI_ADAPTER_DESC1 desc{};
    if (SUCCEEDED(adapter.ptr->GetDesc1(&desc))) {
        cap.adapter_name = WideToUtf8(desc.Description);
    }

    ComPtrGuard<ID3D11Device> device;
    D3D_FEATURE_LEVEL featureLevel = D3D_FEATURE_LEVEL_11_0;
    const HRESULT devHr = ::D3D11CreateDevice(
        adapter.ptr,
        D3D_DRIVER_TYPE_UNKNOWN,
        nullptr,
        0,
        nullptr,
        0,
        D3D11_SDK_VERSION,
        &device.ptr,
        &featureLevel,
        nullptr);
    if (FAILED(devHr) || !device.ptr) {
        cap.detail = "D3D11CreateDevice failed";
        return cap;
    }

    ComPtrGuard<ID3D11VideoDevice> videoDevice;
    if (FAILED(device.ptr->QueryInterface(__uuidof(ID3D11VideoDevice),
                                          reinterpret_cast<void**>(&videoDevice.ptr))) ||
        !videoDevice.ptr) {
        cap.detail = "ID3D11VideoDevice unavailable";
        return cap;
    }

    const UINT profileCount = videoDevice.ptr->GetVideoDecoderProfileCount();
    bool hasMain = false;
    bool hasMain10 = false;
    for (UINT i = 0; i < profileCount; ++i) {
        GUID profile{};
        if (SUCCEEDED(videoDevice.ptr->GetVideoDecoderProfile(i, &profile))) {
            if (::IsEqualGUID(profile, kHevcVldMainProfile)) hasMain = true;
            if (::IsEqualGUID(profile, kHevcVldMain10Profile)) hasMain10 = true;
        }
    }
    cap.hevc_hw_decode = hasMain || hasMain10;

    auto check444 = [&](const GUID& profile) -> bool {
        BOOL ayuvSupported = FALSE;
        BOOL y410Supported = FALSE;
        (void)videoDevice.ptr->CheckVideoDecoderFormat(&profile, DXGI_FORMAT_AYUV, &ayuvSupported);
        (void)videoDevice.ptr->CheckVideoDecoderFormat(&profile, DXGI_FORMAT_Y410, &y410Supported);
        return ayuvSupported == TRUE || y410Supported == TRUE;
    };

    if (hasMain && check444(kHevcVldMainProfile)) {
        cap.hevc_444_hw_decode = true;
    } else if (hasMain10 && check444(kHevcVldMain10Profile)) {
        cap.hevc_444_hw_decode = true;
    }

    cap.detail = cap.hevc_444_hw_decode
        ? "HEVC 4:4:4 hardware decode supported"
        : (cap.hevc_hw_decode ? "HEVC 4:2:0 hardware decode only (4:4:4 unsupported)"
                              : "HEVC hardware decode unsupported");
    return cap;
}

}  // namespace sundeck::setup
