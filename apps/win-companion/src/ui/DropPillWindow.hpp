#pragma once

#include <functional>
#include <string>
#include <vector>

#include <windows.h>

namespace sundeck::win {

class DropPillWindow {
public:
    using FilesDropped = std::function<void(std::vector<std::wstring> files)>;

    explicit DropPillWindow(FilesDropped callback);
    ~DropPillWindow();
    DropPillWindow(const DropPillWindow&) = delete;
    DropPillWindow& operator=(const DropPillWindow&) = delete;

    [[nodiscard]] bool Create(HINSTANCE instance);
    void Show(bool visible);
    void SetStatus(std::wstring status);
    void Destroy();
    [[nodiscard]] bool visible() const noexcept;

private:
    static LRESULT CALLBACK WndProcThunk(HWND hwnd, UINT message, WPARAM wParam, LPARAM lParam);
    LRESULT WndProc(HWND hwnd, UINT message, WPARAM wParam, LPARAM lParam);

    FilesDropped callback_;
    HWND hwnd_ = nullptr;
    std::wstring status_ = L"拖放文件到 Mac";
};

}  // namespace sundeck::win
