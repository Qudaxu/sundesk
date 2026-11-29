#pragma once

#include <string>
#include <vector>

#include <windows.h>

namespace sundeck::win {

[[nodiscard]] std::vector<std::wstring> SelectedExplorerFiles();
[[nodiscard]] std::vector<std::wstring> ChooseFilesWithDialog(HWND owner);
[[nodiscard]] std::wstring ChooseMoonlightExecutableWithDialog(HWND owner);
[[nodiscard]] std::vector<std::wstring> ExplorerSelectionOrDialog(HWND owner);

}  // namespace sundeck::win
