#include "ui/ExplorerSelection.hpp"

#include "ui/WinI18n.hpp"

#include <filesystem>

#include "hook/MoonlightDetector.hpp"

#include <shobjidl.h>
#include <shlobj.h>
#include <wil/com.h>
#include <wil/resource.h>

namespace sundeck::win {
std::wstring ChooseMoonlightExecutableWithDialog(HWND owner) {
    wil::com_ptr<IFileOpenDialog> dialog;
    if (FAILED(::CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(dialog.put())))) return {};
    DWORD options = 0;
    const COMDLG_FILTERSPEC filter{i18n::W(L"Moonlight Client", L"Moonlight 客户端"), L"Moonlight.exe"};
    if (FAILED(dialog->GetOptions(&options)) ||
        FAILED(dialog->SetOptions(options | FOS_FILEMUSTEXIST | FOS_PATHMUSTEXIST | FOS_FORCEFILESYSTEM)) ||
        FAILED(dialog->SetTitle(i18n::W(L"Select Moonlight.exe", L"选择 Moonlight.exe"))) ||
        FAILED(dialog->SetFileTypes(1, &filter)) || FAILED(dialog->Show(owner))) return {};
    wil::com_ptr<IShellItem> item;
    wil::unique_cotaskmem_string path;
    if (FAILED(dialog->GetResult(item.put())) || !item ||
        FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, path.put())) || !path) return {};
    std::error_code error;
    if (!std::filesystem::is_regular_file(path.get(), error) || error || !IsMoonlightExecutablePath(path.get())) return {};
    return path.get();
}

}  // namespace sundeck::win
