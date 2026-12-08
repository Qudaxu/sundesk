#include "ui/ExplorerSelection.hpp"

#include "ui/WinI18n.hpp"

#include <filesystem>

#include "hook/MoonlightDetector.hpp"

#include <shobjidl.h>
#include <shlobj.h>
#include <exdisp.h>
#include <shellapi.h>
#include <wil/com.h>
#include <wil/resource.h>

namespace sundeck::win {
namespace {

std::vector<std::wstring> FilesFromDataObject(IDataObject* object) {
    std::vector<std::wstring> files;
    if (object == nullptr) return files;
    FORMATETC format{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
    STGMEDIUM medium{};
    if (FAILED(object->GetData(&format, &medium))) return files;
    const auto drop = static_cast<HDROP>(medium.hGlobal);
    const auto count = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    for (UINT i = 0; i < count; ++i) {
        const auto length = ::DragQueryFileW(drop, i, nullptr, 0);
        std::wstring path(length + 1, L'\0');
        ::DragQueryFileW(drop, i, path.data(), length + 1);
        path.resize(length);
        std::error_code ec;
        if (std::filesystem::is_regular_file(path, ec) && !ec) files.push_back(std::move(path));
    }
    ::ReleaseStgMedium(&medium);
    return files;
}

}  // namespace

std::vector<std::wstring> SelectedExplorerFiles() {
    std::vector<std::wstring> empty;
    wil::com_ptr<IShellWindows> windows;
    if (FAILED(::CoCreateInstance(CLSID_ShellWindows, nullptr, CLSCTX_LOCAL_SERVER,
                                  IID_PPV_ARGS(windows.put())))) {
        return empty;
    }
    long count = 0;
    if (FAILED(windows->get_Count(&count))) return empty;
    const auto foreground = ::GetAncestor(::GetForegroundWindow(), GA_ROOT);
    for (long i = 0; i < count; ++i) {
        VARIANT index{};
        index.vt = VT_I4;
        index.lVal = i;
        wil::com_ptr<IDispatch> dispatch;
        if (FAILED(windows->Item(index, dispatch.put())) || !dispatch) continue;
        wil::com_ptr<IWebBrowser2> browser;
        if (FAILED(dispatch.try_query_to(browser.put())) || !browser) continue;
        SHANDLE_PTR handle = 0;
        if (FAILED(browser->get_HWND(&handle)) || reinterpret_cast<HWND>(handle) != foreground) continue;
        wil::com_ptr<IServiceProvider> provider;
        if (FAILED(browser.try_query_to(provider.put())) || !provider) continue;
        wil::com_ptr<IShellBrowser> shellBrowser;
        if (FAILED(provider->QueryService(SID_STopLevelBrowser, IID_PPV_ARGS(shellBrowser.put())))) continue;
        wil::com_ptr<IShellView> view;
        if (FAILED(shellBrowser->QueryActiveShellView(view.put())) || !view) continue;
        wil::com_ptr<IDataObject> selection;
        if (SUCCEEDED(view->GetItemObject(SVGIO_SELECTION, IID_IDataObject,
                                          reinterpret_cast<void**>(selection.put())))) {
            return FilesFromDataObject(selection.get());
        }
    }
    return empty;
}

namespace {

std::vector<std::wstring> ChooseFilesWithDialogImpl(
    HWND owner, const wchar_t* title, const wchar_t* confirmLabel,
    bool allowMultiple, const COMDLG_FILTERSPEC* filter) {
    std::vector<std::wstring> files;
    wil::com_ptr<IFileOpenDialog> dialog;
    if (FAILED(::CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(dialog.put())))) {
        return files;
    }
    DWORD options = 0;
    if (FAILED(dialog->GetOptions(&options))) return files;
    options |= FOS_FILEMUSTEXIST | FOS_PATHMUSTEXIST | FOS_FORCEFILESYSTEM;
    if (allowMultiple) options |= FOS_ALLOWMULTISELECT;
    if (FAILED(dialog->SetOptions(options)) ||
        FAILED(dialog->SetTitle(title)) ||
        (confirmLabel != nullptr && FAILED(dialog->SetOkButtonLabel(confirmLabel))) ||
        (filter != nullptr && FAILED(dialog->SetFileTypes(1, filter))) ||
        FAILED(dialog->Show(owner))) {
        return files;
    }
    wil::com_ptr<IShellItemArray> items;
    if (FAILED(dialog->GetResults(items.put())) || !items) return files;
    DWORD count = 0;
    if (FAILED(items->GetCount(&count))) return files;
    for (DWORD i = 0; i < count; ++i) {
        wil::com_ptr<IShellItem> item;
        if (FAILED(items->GetItemAt(i, item.put()))) continue;
        wil::unique_cotaskmem_string path;
        if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, path.put())) && path) {
            std::error_code ec;
            if (std::filesystem::is_regular_file(path.get(), ec) && !ec) files.emplace_back(path.get());
        }
    }
    return files;
}

}  // namespace

std::vector<std::wstring> ChooseFilesWithDialog(HWND owner) {
    return ChooseFilesWithDialogImpl(
        owner,
        i18n::W(L"Send Files to Mac", L"发送文件到 Mac"),
        i18n::W(L"Send", L"发送"),
        true,
        nullptr);
}

std::wstring ChooseMoonlightExecutableWithDialog(HWND owner) {
    const COMDLG_FILTERSPEC filter{i18n::W(L"Moonlight Client", L"Moonlight 客户端"), L"Moonlight.exe"};
    auto files = ChooseFilesWithDialogImpl(
        owner,
        i18n::W(L"Select Moonlight.exe", L"选择 Moonlight.exe"),
        nullptr,
        false,
        &filter);
    if (files.empty() || !IsMoonlightExecutablePath(files.front())) return {};
    return files.front();
}

std::vector<std::wstring> ExplorerSelectionOrDialog(HWND owner) {
    auto files = SelectedExplorerFiles();
    return files.empty() ? ChooseFilesWithDialog(owner) : files;
}

}  // namespace sundeck::win
