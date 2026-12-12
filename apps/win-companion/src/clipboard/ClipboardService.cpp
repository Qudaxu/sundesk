#include "clipboard/ClipboardService.hpp"

#include <cstring>
#include <stdexcept>

#include "clipboard/ImageCodecWic.hpp"
#include "logging/AsyncLogger.hpp"
#include "sync/Sha256.hpp"

namespace sundeck::clipboard {
namespace {

std::string WideToUtf8(std::wstring_view value) {
    if (value.empty()) return {};
    const auto size = ::WideCharToMultiByte(CP_UTF8, 0, value.data(), static_cast<int>(value.size()),
                                            nullptr, 0, nullptr, nullptr);
    if (size <= 0) throw std::runtime_error("clipboard UTF-16 conversion failed");
    std::string result(static_cast<std::size_t>(size), '\0');
    ::WideCharToMultiByte(CP_UTF8, 0, value.data(), static_cast<int>(value.size()),
                          result.data(), size, nullptr, nullptr);
    return result;
}

std::wstring Utf8ToWide(std::string_view value) {
    if (value.empty()) return {};
    const auto size = ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(),
                                            static_cast<int>(value.size()), nullptr, 0);
    if (size <= 0) throw std::runtime_error("remote clipboard UTF-8 is invalid");
    std::wstring result(static_cast<std::size_t>(size), L'\0');
    ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()),
                          result.data(), size);
    return result;
}

std::vector<std::byte> ReadGlobal(HGLOBAL global) {
    if (global == nullptr) return {};
    const auto* data = static_cast<const std::byte*>(::GlobalLock(global));
    if (data == nullptr) return {};
    const auto size = ::GlobalSize(global);
    std::vector<std::byte> result(data, data + size);
    ::GlobalUnlock(global);
    return result;
}

void SetGlobal(UINT format, const void* data, std::size_t size) {
    HGLOBAL global = ::GlobalAlloc(GMEM_MOVEABLE, std::max<std::size_t>(size, 1));
    if (global == nullptr) throw std::runtime_error("clipboard allocation failed");
    auto* destination = ::GlobalLock(global);
    if (destination == nullptr) {
        ::GlobalFree(global);
        throw std::runtime_error("clipboard allocation lock failed");
    }
    if (size > 0) std::memcpy(destination, data, size);
    ::GlobalUnlock(global);
    if (::SetClipboardData(format, global) == nullptr) {
        ::GlobalFree(global);
        throw std::runtime_error("SetClipboardData failed");
    }
}

class ClipboardClose {
public:
    ~ClipboardClose() { Close(); }
    void Close() {
        if (active_) {
            ::CloseClipboard();
            active_ = false;
        }
    }
private:
    bool active_ = true;
};

}  // namespace

ClipboardService::ClipboardService() = default;
ClipboardService::~ClipboardService() { Stop(); }

bool ClipboardService::Start(HWND messageWindow, LocalText onText, LocalImage onImage) {
    Stop();
    window_ = messageWindow;
    onText_ = std::move(onText);
    onImage_ = std::move(onImage);
    listening_ = ::AddClipboardFormatListener(window_) == TRUE;
    return listening_;
}

void ClipboardService::Stop() {
    if (listening_) {
        ::RemoveClipboardFormatListener(window_);
        listening_ = false;
    }
    window_ = nullptr;
    onText_ = {};
    onImage_ = {};
}

void ClipboardService::SetPaused(bool paused) noexcept {
    if (paused_ != paused) suppressedSequence_ = ::GetClipboardSequenceNumber();
    paused_ = paused;
}

void ClipboardService::SetPeerEligible(bool eligible) noexcept {
    if (peerEligible_ != eligible) suppressedSequence_ = ::GetClipboardSequenceNumber();
    peerEligible_ = eligible;
}

bool ClipboardService::OpenWithRetry() {
    for (int attempt = 0; attempt < 5; ++attempt) {
        if (::OpenClipboard(window_) == TRUE) return true;
        if (attempt != 4) ::Sleep(15);
    }
    return false;
}

bool ClipboardService::HasSensitiveMarkers() const {
    static const UINT excluded = ::RegisterClipboardFormatW(L"ExcludeClipboardContentFromMonitorProcessing");
    static const UINT history = ::RegisterClipboardFormatW(L"CanIncludeInClipboardHistory");
    if (::IsClipboardFormatAvailable(excluded) == TRUE) return true;
    if (::IsClipboardFormatAvailable(history) == TRUE) {
        const auto data = ReadGlobal(::GetClipboardData(history));
        if (data.size() >= sizeof(DWORD)) {
            DWORD allowed = 1;
            std::memcpy(&allowed, data.data(), sizeof(allowed));
            if (allowed == 0) return true;
        }
    }
    return false;
}

void ClipboardService::HandleClipboardUpdate() {
    if (paused_ || !peerEligible_ || !listening_) return;
    const auto sequence = ::GetClipboardSequenceNumber();
    if (suppressedSequence_ == sequence) return;
    suppressedSequence_.reset();
    if (antiLoop_.ShouldIgnoreLocalEvent(sequence)) return;
    if (!OpenWithRetry()) return;
    try {
        ClipboardClose close;
        if (HasSensitiveMarkers()) return;
        if (::IsClipboardFormatAvailable(CF_UNICODETEXT) == TRUE) {
            const auto bytes = ReadGlobal(::GetClipboardData(CF_UNICODETEXT));
            if (bytes.size() < sizeof(wchar_t)) return;
            std::wstring text;
            text.resize(bytes.size() / sizeof(wchar_t));
            std::memcpy(text.data(), bytes.data(), text.size() * sizeof(wchar_t));
            const auto terminator = text.find(L'\0');
            if (terminator != std::wstring::npos) text.resize(terminator);
            auto utf8 = WideToUtf8(text);
            if (utf8.empty() || utf8.size() > 1048576) return;
            const auto digest = sundeck::sync::Sha256::HashNormalizedText(utf8);
            if (antiLoop_.ShouldSuppressByHash(digest)) return;
            close.Close();
            if (onText_) onText_(std::move(utf8), digest);
            return;
        }

        static const UINT pngFormat = ::RegisterClipboardFormatW(L"PNG");
        std::vector<std::byte> png;
        if (::IsClipboardFormatAvailable(pngFormat) == TRUE) {
            png = ReadGlobal(::GetClipboardData(pngFormat));
        } else if (::IsClipboardFormatAvailable(CF_DIBV5) == TRUE) {
            png = ImageCodecWic::EncodePngFromDib(ReadGlobal(::GetClipboardData(CF_DIBV5)));
        } else if (::IsClipboardFormatAvailable(CF_DIB) == TRUE) {
            png = ImageCodecWic::EncodePngFromDib(ReadGlobal(::GetClipboardData(CF_DIB)));
        } else {
            return;
        }
        if (png.empty() || png.size() > 10485760) return;
        const auto digest = sundeck::sync::Sha256::Hex(std::span(png.data(), png.size()));
        if (antiLoop_.ShouldSuppressByHash(digest)) return;
        close.Close();
        if (onImage_) onImage_(std::move(png), digest);
    } catch (const std::exception& error) {
        sundeck::log::Log()->warn("clipboard read skipped: {}", error.what());
    }
}

void ClipboardService::ApplyRemoteText(const std::string& text, const std::string& sha256) {
    if (text.size() > 1048576 || sundeck::sync::Sha256::HashNormalizedText(text) != sha256) {
        throw std::runtime_error("remote clipboard text failed size or SHA-256 validation");
    }
    antiLoop_.BeginRemoteApply(sha256);
    bool opened = false;
    try {
        if (!OpenWithRetry()) throw std::runtime_error("OpenClipboard failed after retries");
        opened = true;
        const auto wide = Utf8ToWide(text);
        if (::EmptyClipboard() == FALSE) throw std::runtime_error("EmptyClipboard failed");
        SetGlobal(CF_UNICODETEXT, wide.c_str(), (wide.size() + 1) * sizeof(wchar_t));
        ::CloseClipboard();
        opened = false;
        antiLoop_.EndRemoteApply(::GetClipboardSequenceNumber());
    } catch (...) {
        if (opened) ::CloseClipboard();
        antiLoop_.CancelRemoteApply();
        throw;
    }
}

void ClipboardService::ApplyRemoteImage(const std::vector<std::byte>& encodedImage,
                                        const std::string& mime, const std::string& sha256) {
    if ((mime != "image/png" && mime != "image/jpeg") || encodedImage.empty() ||
        encodedImage.size() > 10485760 ||
        sundeck::sync::Sha256::Hex(std::span(encodedImage.data(), encodedImage.size())) != sha256) {
        throw std::runtime_error("remote clipboard image failed MIME, size, or SHA-256 validation");
    }
    const auto dib = ImageCodecWic::DecodeToDib(encodedImage);
    antiLoop_.BeginRemoteApply(sha256);
    bool opened = false;
    try {
        if (!OpenWithRetry()) throw std::runtime_error("OpenClipboard failed after retries");
        opened = true;
        if (::EmptyClipboard() == FALSE) throw std::runtime_error("EmptyClipboard failed");
        static const UINT pngFormat = ::RegisterClipboardFormatW(L"PNG");
        if (mime == "image/png") {
            SetGlobal(pngFormat, encodedImage.data(), encodedImage.size());
        }
        SetGlobal(CF_DIB, dib.data(), dib.size());
        ::CloseClipboard();
        opened = false;
        antiLoop_.EndRemoteApply(::GetClipboardSequenceNumber());
    } catch (...) {
        if (opened) ::CloseClipboard();
        antiLoop_.CancelRemoteApply();
        throw;
    }
}

}  // namespace sundeck::clipboard
