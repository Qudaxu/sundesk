#pragma once

#include <windows.h>

#include <string>

namespace sundeck::win::i18n {

/// Returns true only when the active Windows UI language is Chinese; English is default/fallback.
inline bool IsChineseUI() {
    const LANGID langId = ::GetUserDefaultUILanguage();
    return PRIMARYLANGID(langId) == LANG_CHINESE;
}

inline const wchar_t* W(const wchar_t* en, const wchar_t* zh) {
    return IsChineseUI() ? zh : en;
}

inline const char* U8(const char* en, const char* zh) {
    return IsChineseUI() ? zh : en;
}

inline std::string U8Str(const char* en, const char* zh) {
    return std::string(U8(en, zh));
}

}  // namespace sundeck::win::i18n
