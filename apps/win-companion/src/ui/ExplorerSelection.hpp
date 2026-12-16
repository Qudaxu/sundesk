#pragma once

#include <string>

#include <windows.h>

namespace sundeck::win {

[[nodiscard]] std::wstring ChooseMoonlightExecutableWithDialog(HWND owner);

}  // namespace sundeck::win
