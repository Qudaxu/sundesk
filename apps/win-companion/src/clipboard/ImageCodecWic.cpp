#include "clipboard/ImageCodecWic.hpp"

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <limits>
#include <stdexcept>

#include <windows.h>
#include <wincodec.h>
#include <wil/com.h>

namespace sundeck::clipboard {
namespace {

wil::com_ptr<IWICImagingFactory> Factory() {
    wil::com_ptr<IWICImagingFactory> factory;
    if (FAILED(::CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(factory.put())))) {
        throw std::runtime_error("unable to create WIC imaging factory");
    }
    return factory;
}

void Check(HRESULT result, const char* message) {
    if (FAILED(result)) throw std::runtime_error(message);
}

std::size_t CheckedImageBytes(std::uint64_t width, std::uint64_t height) {
    const auto bytes = width * height * 4;
    if (width == 0 || height == 0 || bytes > std::numeric_limits<std::size_t>::max() ||
        bytes > 256ULL * 1024 * 1024) {
        throw std::runtime_error("clipboard image dimensions are invalid");
    }
    return static_cast<std::size_t>(bytes);
}

}  // namespace

std::vector<std::byte> ImageCodecWic::EncodePngFromDib(std::span<const std::byte> dib) {
    if (dib.size() < sizeof(BITMAPINFOHEADER)) throw std::runtime_error("DIB header is missing");
    const auto* header = reinterpret_cast<const BITMAPINFOHEADER*>(dib.data());
    const bool supportedCompression = header->biCompression == BI_RGB ||
        (header->biBitCount == 32 && header->biCompression == BI_BITFIELDS);
    if (header->biSize < sizeof(BITMAPINFOHEADER) || header->biWidth <= 0 || header->biHeight == 0 ||
        header->biHeight == std::numeric_limits<LONG>::min() ||
        (header->biBitCount != 24 && header->biBitCount != 32) || !supportedCompression) {
        throw std::runtime_error("unsupported DIB layout");
    }
    const auto width = static_cast<std::uint32_t>(header->biWidth);
    const auto height = static_cast<std::uint32_t>(header->biHeight < 0 ? -header->biHeight : header->biHeight);
    const auto stride = ((static_cast<std::uint64_t>(width) * header->biBitCount + 31) / 32) * 4;
    const auto sourceSize = stride * height;
    const std::size_t pixelOffset = header->biSize +
        (header->biSize == sizeof(BITMAPINFOHEADER) && header->biCompression != BI_RGB ? 12 : 0);
    if (pixelOffset > dib.size() || sourceSize > dib.size() - pixelOffset) {
        throw std::runtime_error("DIB pixel data is truncated");
    }
    const auto outputSize = CheckedImageBytes(width, height);
    std::vector<std::byte> topDown(outputSize);
    const auto* source = reinterpret_cast<const unsigned char*>(dib.data()) + pixelOffset;
    for (std::uint32_t y = 0; y < height; ++y) {
        const auto sourceY = header->biHeight > 0 ? height - 1 - y : y;
        const auto* inputRow = source + sourceY * stride;
        auto* outputRow = reinterpret_cast<unsigned char*>(topDown.data()) +
                          static_cast<std::size_t>(y) * width * 4;
        for (std::uint32_t x = 0; x < width; ++x) {
            const auto* pixel = inputRow + static_cast<std::size_t>(x) * (header->biBitCount / 8);
            outputRow[x * 4] = pixel[0];
            outputRow[x * 4 + 1] = pixel[1];
            outputRow[x * 4 + 2] = pixel[2];
            outputRow[x * 4 + 3] = 255;
        }
    }

    auto factory = Factory();
    wil::com_ptr<IWICBitmap> bitmap;
    Check(factory->CreateBitmapFromMemory(width, height, GUID_WICPixelFormat32bppBGRA,
                                           width * 4, static_cast<UINT>(topDown.size()),
                                           reinterpret_cast<BYTE*>(topDown.data()), bitmap.put()),
          "WIC bitmap creation failed");
    wil::com_ptr<IStream> stream;
    Check(::CreateStreamOnHGlobal(nullptr, TRUE, stream.put()), "image stream creation failed");
    wil::com_ptr<IWICStream> wicStream;
    Check(factory->CreateStream(wicStream.put()), "WIC stream creation failed");
    Check(wicStream->InitializeFromIStream(stream.get()), "WIC stream initialization failed");
    wil::com_ptr<IWICBitmapEncoder> encoder;
    Check(factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, encoder.put()),
          "PNG encoder creation failed");
    Check(encoder->Initialize(wicStream.get(), WICBitmapEncoderNoCache), "PNG encoder initialization failed");
    wil::com_ptr<IWICBitmapFrameEncode> frame;
    Check(encoder->CreateNewFrame(frame.put(), nullptr), "PNG frame creation failed");
    Check(frame->Initialize(nullptr), "PNG frame initialization failed");
    Check(frame->WriteSource(bitmap.get(), nullptr), "PNG encoding failed");
    Check(frame->Commit(), "PNG frame commit failed");
    Check(encoder->Commit(), "PNG encoder commit failed");

    HGLOBAL global = nullptr;
    Check(::GetHGlobalFromStream(stream.get(), &global), "encoded image buffer access failed");
    const auto size = ::GlobalSize(global);
    const auto* data = static_cast<const std::byte*>(::GlobalLock(global));
    if (data == nullptr) throw std::runtime_error("encoded image buffer lock failed");
    std::vector<std::byte> result(data, data + size);
    ::GlobalUnlock(global);
    return result;
}

std::vector<std::byte> ImageCodecWic::DecodeToDib(std::span<const std::byte> encodedImage) {
    if (encodedImage.empty() || encodedImage.size() > 10485760) {
        throw std::runtime_error("encoded clipboard image size is invalid");
    }
    auto factory = Factory();
    wil::com_ptr<IWICStream> stream;
    Check(factory->CreateStream(stream.put()), "WIC stream creation failed");
    Check(stream->InitializeFromMemory(const_cast<BYTE*>(reinterpret_cast<const BYTE*>(encodedImage.data())),
                                       static_cast<DWORD>(encodedImage.size())),
          "WIC input stream initialization failed");
    wil::com_ptr<IWICBitmapDecoder> decoder;
    Check(factory->CreateDecoderFromStream(stream.get(), nullptr, WICDecodeMetadataCacheOnLoad,
                                           decoder.put()),
          "clipboard image decoding failed");
    wil::com_ptr<IWICBitmapFrameDecode> frame;
    Check(decoder->GetFrame(0, frame.put()), "clipboard image frame is missing");
    wil::com_ptr<IWICFormatConverter> converter;
    Check(factory->CreateFormatConverter(converter.put()), "WIC converter creation failed");
    Check(converter->Initialize(frame.get(), GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone,
                                nullptr, 0.0, WICBitmapPaletteTypeCustom),
          "clipboard image conversion failed");
    UINT width = 0;
    UINT height = 0;
    Check(converter->GetSize(&width, &height), "clipboard image dimensions unavailable");
    const auto pixelBytes = CheckedImageBytes(width, height);
    wil::com_ptr<IWICBitmap> bitmap;
    Check(factory->CreateBitmapFromSource(converter.get(), WICBitmapCacheOnLoad, bitmap.put()),
          "WIC bitmap materialization failed");
    WICRect rect{0, 0, static_cast<INT>(width), static_cast<INT>(height)};
    wil::com_ptr<IWICBitmapLock> lock;
    Check(bitmap->Lock(&rect, WICBitmapLockRead, lock.put()), "WIC bitmap lock failed");
    UINT stride = 0;
    UINT bufferSize = 0;
    BYTE* buffer = nullptr;
    Check(lock->GetStride(&stride), "WIC stride unavailable");
    Check(lock->GetDataPointer(&bufferSize, &buffer), "WIC pixels unavailable");
    if (stride < width * 4 || static_cast<std::uint64_t>(stride) * height > bufferSize) {
        throw std::runtime_error("WIC pixel buffer is truncated");
    }

    std::vector<std::byte> result(sizeof(BITMAPINFOHEADER) + pixelBytes);
    auto* header = reinterpret_cast<BITMAPINFOHEADER*>(result.data());
    header->biSize = sizeof(BITMAPINFOHEADER);
    header->biWidth = static_cast<LONG>(width);
    header->biHeight = static_cast<LONG>(height);
    header->biPlanes = 1;
    header->biBitCount = 32;
    header->biCompression = BI_RGB;
    header->biSizeImage = static_cast<DWORD>(pixelBytes);
    auto* pixels = reinterpret_cast<BYTE*>(result.data()) + sizeof(BITMAPINFOHEADER);
    for (UINT y = 0; y < height; ++y) {
        std::memcpy(pixels + static_cast<std::size_t>(height - 1 - y) * width * 4,
                    buffer + static_cast<std::size_t>(y) * stride,
                    static_cast<std::size_t>(width) * 4);
    }
    return result;
}

}  // namespace sundeck::clipboard
