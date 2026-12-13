#pragma once

#include <string_view>

#include <WebView2.h>
#include <wil/com.h>
#include <wil/resource.h>
#include <wrl.h>

namespace sundeck::win {

inline void LimitWebViewNavigation(ICoreWebView2Controller* controller, ICoreWebView2* webview) {
    wil::com_ptr<ICoreWebView2Controller4> externalDrop;
    if (SUCCEEDED(controller->QueryInterface(IID_PPV_ARGS(externalDrop.put()))) && externalDrop) {
        (void)externalDrop->put_AllowExternalDrop(FALSE);
    }

    using Microsoft::WRL::Callback;
    EventRegistrationToken navigationToken{};
    const auto navigation = Callback<ICoreWebView2NavigationStartingEventHandler>(
        [](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* args) -> HRESULT {
            wil::unique_cotaskmem_string uri;
            if (SUCCEEDED(args->get_Uri(&uri)) && uri &&
                std::wstring_view(uri.get()).starts_with(L"file:")) {
                return args->put_Cancel(TRUE);
            }
            return S_OK;
        });
    if (navigation) (void)webview->add_NavigationStarting(navigation.Get(), &navigationToken);

    // SunDeck file transfers are performed by the native sync service.
    wil::com_ptr<ICoreWebView2_4> downloads;
    if (SUCCEEDED(webview->QueryInterface(IID_PPV_ARGS(downloads.put()))) && downloads) {
        EventRegistrationToken downloadToken{};
        const auto download = Callback<ICoreWebView2DownloadStartingEventHandler>(
            [](ICoreWebView2*, ICoreWebView2DownloadStartingEventArgs* args) -> HRESULT {
                (void)args->put_Handled(TRUE);
                return args->put_Cancel(TRUE);
            });
        if (download) (void)downloads->add_DownloadStarting(download.Get(), &downloadToken);
    }
}

} // namespace sundeck::win
