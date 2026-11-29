#include "ui/DropPillWindow.hpp"

#include <shellapi.h>

namespace sundeck::win {
namespace {
constexpr wchar_t kClassName[] = L"SunDeckDropPillWindow";
}

DropPillWindow::DropPillWindow(FilesDropped callback) : callback_(std::move(callback)) {}
DropPillWindow::~DropPillWindow() { Destroy(); }

bool DropPillWindow::Create(HINSTANCE instance) {
    static bool registered = false;
    if (!registered) {
        WNDCLASSEXW wc{};
        wc.cbSize = sizeof(wc);
        wc.lpfnWndProc = &DropPillWindow::WndProcThunk;
        wc.hInstance = instance;
        wc.hCursor = ::LoadCursorW(nullptr, IDC_HAND);
        wc.lpszClassName = kClassName;
        if (::RegisterClassExW(&wc) == 0) return false;
        registered = true;
    }
    RECT work{};
    ::SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
    constexpr int width = 230;
    constexpr int height = 64;
    hwnd_ = ::CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_ACCEPTFILES,
        kClassName, L"SunDeck", WS_POPUP, work.right - width - 28, work.bottom - height - 36,
        width, height, nullptr, nullptr, instance, this);
    if (hwnd_ == nullptr) return false;
    ::DragAcceptFiles(hwnd_, TRUE);
    return true;
}

void DropPillWindow::Show(bool visible) {
    if (hwnd_ != nullptr) ::ShowWindow(hwnd_, visible ? SW_SHOWNOACTIVATE : SW_HIDE);
}

void DropPillWindow::SetStatus(std::wstring status) {
    status_ = std::move(status);
    if (hwnd_ != nullptr) ::InvalidateRect(hwnd_, nullptr, TRUE);
}

void DropPillWindow::Destroy() {
    if (hwnd_ != nullptr) {
        ::DragAcceptFiles(hwnd_, FALSE);
        ::DestroyWindow(hwnd_);
        hwnd_ = nullptr;
    }
}

bool DropPillWindow::visible() const noexcept {
    return hwnd_ != nullptr && ::IsWindowVisible(hwnd_) == TRUE;
}

LRESULT CALLBACK DropPillWindow::WndProcThunk(HWND hwnd, UINT message, WPARAM wParam, LPARAM lParam) {
    if (message == WM_NCCREATE) {
        const auto* create = reinterpret_cast<CREATESTRUCTW*>(lParam);
        ::SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    }
    auto* self = reinterpret_cast<DropPillWindow*>(::GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    return self != nullptr ? self->WndProc(hwnd, message, wParam, lParam)
                           : ::DefWindowProcW(hwnd, message, wParam, lParam);
}

LRESULT DropPillWindow::WndProc(HWND hwnd, UINT message, WPARAM wParam, LPARAM lParam) {
    switch (message) {
        case WM_DROPFILES: {
            const auto drop = reinterpret_cast<HDROP>(wParam);
            std::vector<std::wstring> files;
            const auto count = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
            for (UINT i = 0; i < count; ++i) {
                const auto length = ::DragQueryFileW(drop, i, nullptr, 0);
                std::wstring path(length + 1, L'\0');
                ::DragQueryFileW(drop, i, path.data(), length + 1);
                path.resize(length);
                files.push_back(std::move(path));
            }
            ::DragFinish(drop);
            if (callback_ && !files.empty()) callback_(std::move(files));
            return 0;
        }
        case WM_PAINT: {
            PAINTSTRUCT paint{};
            const auto dc = ::BeginPaint(hwnd, &paint);
            RECT client{};
            ::GetClientRect(hwnd, &client);
            const auto brush = ::CreateSolidBrush(RGB(20, 72, 140));
            const auto pen = ::CreatePen(PS_SOLID, 1, RGB(80, 165, 250));
            const auto oldBrush = ::SelectObject(dc, brush);
            const auto oldPen = ::SelectObject(dc, pen);
            ::RoundRect(dc, client.left, client.top, client.right, client.bottom, 28, 28);
            ::SelectObject(dc, oldBrush);
            ::SelectObject(dc, oldPen);
            ::DeleteObject(brush);
            ::DeleteObject(pen);
            ::SetBkMode(dc, TRANSPARENT);
            ::SetTextColor(dc, RGB(240, 248, 255));
            RECT text = client;
            ::InflateRect(&text, -14, 0);
            ::DrawTextW(dc, status_.c_str(), static_cast<int>(status_.size()), &text,
                        DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
            ::EndPaint(hwnd, &paint);
            return 0;
        }
        case WM_NCHITTEST:
            return HTCLIENT;
        case WM_DESTROY:
            hwnd_ = nullptr;
            return 0;
        default:
            return ::DefWindowProcW(hwnd, message, wParam, lParam);
    }
}

}  // namespace sundeck::win
