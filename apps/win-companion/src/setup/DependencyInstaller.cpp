#include "setup/DependencyInstaller.hpp"

#include "ui/WinI18n.hpp"

#include <windows.h>
#include <shellapi.h>
#include <winhttp.h>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

#include <nlohmann/json.hpp>

#include "hook/MoonlightDetector.hpp"

#pragma comment(lib, "winhttp.lib")

namespace sundeck::setup {
namespace {

std::wstring Utf8ToWide(std::string_view utf8) {
    if (utf8.empty()) return {};
    const int len = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                                          nullptr, 0);
    std::wstring out(static_cast<std::size_t>(len > 0 ? len : 0), L'\0');
    if (len > 0) {
        ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                              out.data(), len);
    }
    return out;
}

std::optional<std::filesystem::path> TailscaleServiceCliPath() {
    constexpr wchar_t serviceKey[] = L"SYSTEM\\CurrentControlSet\\Services\\Tailscale";
    constexpr DWORD valueTypes = RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ;
    DWORD bytes = 0;
    if (::RegGetValueW(HKEY_LOCAL_MACHINE, serviceKey, L"ImagePath",
                       valueTypes, nullptr, nullptr, &bytes) != ERROR_SUCCESS || bytes == 0) {
        return std::nullopt;
    }
    std::wstring command(bytes / sizeof(wchar_t), L'\0');
    if (::RegGetValueW(HKEY_LOCAL_MACHINE, serviceKey, L"ImagePath",
                       valueTypes, nullptr, command.data(), &bytes) != ERROR_SUCCESS) {
        return std::nullopt;
    }

    int argc = 0;
    auto** argv = ::CommandLineToArgvW(command.c_str(), &argc);
    if (argv == nullptr) return std::nullopt;
    std::filesystem::path daemon = argc > 0 ? argv[0] : L"";
    ::LocalFree(argv);
    if (!daemon.is_absolute() || ::CompareStringOrdinal(
            daemon.filename().c_str(), -1, L"tailscaled.exe", -1, TRUE) != CSTR_EQUAL) {
        return std::nullopt;
    }
    return daemon.parent_path() / L"tailscale.exe";
}

struct ProcessRunResult {
    bool launched = false;
    DWORD exit_code = 1;
    std::string output;
};

ProcessRunResult RunHiddenCommand(std::wstring commandLine, DWORD timeoutMs) {
    ProcessRunResult result;
    SECURITY_ATTRIBUTES sa{};
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;
    HANDLE readPipe = nullptr;
    HANDLE writePipe = nullptr;
    if (!::CreatePipe(&readPipe, &writePipe, &sa, 0)) {
        return result;
    }
    ::SetHandleInformation(readPipe, HANDLE_FLAG_INHERIT, 0);

    STARTUPINFOW si{};
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    si.hStdOutput = writePipe;
    si.hStdError = writePipe;

    PROCESS_INFORMATION pi{};
    const BOOL ok = ::CreateProcessW(
        nullptr, commandLine.data(), nullptr, nullptr, TRUE,
        CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi);
    ::CloseHandle(writePipe);
    if (!ok) {
        ::CloseHandle(readPipe);
        return result;
    }

    result.launched = true;
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeoutMs);
    while (std::chrono::steady_clock::now() < deadline) {
        DWORD avail = 0;
        while (::PeekNamedPipe(readPipe, nullptr, 0, nullptr, &avail, nullptr) && avail > 0) {
            char buf[1024]{};
            DWORD read = 0;
            if (!::ReadFile(readPipe, buf, sizeof(buf) - 1, &read, nullptr) || read == 0) break;
            result.output.append(buf, read);
        }
        if (::WaitForSingleObject(pi.hProcess, 50) == WAIT_OBJECT_0) {
            break;
        }
    }

    if (::WaitForSingleObject(pi.hProcess, 200) == WAIT_TIMEOUT) {
        ::TerminateProcess(pi.hProcess, 1);
    } else {
        ::GetExitCodeProcess(pi.hProcess, &result.exit_code);
    }

    DWORD availEnd = 0;
    while (::PeekNamedPipe(readPipe, nullptr, 0, nullptr, &availEnd, nullptr) && availEnd > 0) {
        char buf[1024]{};
        DWORD read = 0;
        if (!::ReadFile(readPipe, buf, sizeof(buf) - 1, &read, nullptr) || read == 0) break;
        result.output.append(buf, read);
    }

    ::CloseHandle(pi.hThread);
    ::CloseHandle(pi.hProcess);
    ::CloseHandle(readPipe);
    return result;
}

bool HttpGetBytes(const std::wstring& host,
                  const std::wstring& path,
                  std::string& outBody) {
    outBody.clear();
    HINTERNET session = ::WinHttpOpen(L"SunDeck-Win/0.1", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                                      WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!session) return false;
    HINTERNET conn = ::WinHttpConnect(session, host.c_str(), INTERNET_DEFAULT_HTTPS_PORT, 0);
    if (!conn) {
        ::WinHttpCloseHandle(session);
        return false;
    }
    HINTERNET req = ::WinHttpOpenRequest(conn, L"GET", path.c_str(), nullptr,
                                         WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES,
                                         WINHTTP_FLAG_SECURE);
    if (!req) {
        ::WinHttpCloseHandle(conn);
        ::WinHttpCloseHandle(session);
        return false;
    }
    const wchar_t* headers = L"Accept: application/vnd.github+json\r\nUser-Agent: SunDeck-Win\r\n";
    BOOL ok = ::WinHttpSendRequest(req, headers, static_cast<DWORD>(-1L),
                                   WINHTTP_NO_REQUEST_DATA, 0, 0, 0);
    if (ok) ok = ::WinHttpReceiveResponse(req, nullptr);
    DWORD statusCode = 0;
    DWORD statusSize = sizeof(statusCode);
    if (ok) {
        ::WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                              nullptr, &statusCode, &statusSize,
                              WINHTTP_NO_HEADER_INDEX);
    }
    if (ok && statusCode >= 200 && statusCode < 300) {
        DWORD avail = 0;
        while (::WinHttpQueryDataAvailable(req, &avail) && avail > 0) {
            std::string chunk(avail, '\0');
            DWORD read = 0;
            if (!::WinHttpReadData(req, chunk.data(), avail, &read) || read == 0) break;
            outBody.append(chunk.data(), read);
            if (outBody.size() > 128ULL * 1024ULL * 1024ULL) {
                ok = FALSE;
                break;
            }
        }
    } else {
        ok = FALSE;
    }

    ::WinHttpCloseHandle(req);
    ::WinHttpCloseHandle(conn);
    ::WinHttpCloseHandle(session);
    return ok == TRUE;
}

bool TryDownloadOfficialMoonlightInstaller(std::filesystem::path& outInstallerPath) {
    std::string releaseJson;
    if (!HttpGetBytes(L"api.github.com", L"/repos/moonlight-stream/moonlight-qt/releases/latest",
                      releaseJson)) {
        return false;
    }
    const auto parsed = nlohmann::json::parse(releaseJson, nullptr, false);
    if (parsed.is_discarded() || !parsed.contains("assets") || !parsed.at("assets").is_array()) {
        return false;
    }

    std::string downloadUrl;
    std::string assetName;
    for (const auto& asset : parsed.at("assets")) {
        if (!asset.contains("name") || !asset.contains("browser_download_url")) continue;
        const auto name = asset.at("name").get<std::string>();
        const auto url = asset.at("browser_download_url").get<std::string>();
        if (name.find("MoonlightSetup") != std::string::npos &&
            name.ends_with(".exe") &&
            url.rfind("https://github.com/", 0) == 0) {
            assetName = name;
            downloadUrl = url;
            break;
        }
    }
    if (downloadUrl.empty()) return false;

    const auto wurl = Utf8ToWide(downloadUrl);
    URL_COMPONENTS uc{};
    uc.dwStructSize = sizeof(uc);
    wchar_t hostBuf[256]{};
    wchar_t pathBuf[1024]{};
    uc.lpszHostName = hostBuf;
    uc.dwHostNameLength = 256;
    uc.lpszUrlPath = pathBuf;
    uc.dwUrlPathLength = 1024;
    if (!::WinHttpCrackUrl(wurl.c_str(), 0, 0, &uc)) return false;

    std::string exeBytes;
    if (!HttpGetBytes(hostBuf, pathBuf, exeBytes) || exeBytes.empty()) return false;

    wchar_t tempDir[MAX_PATH]{};
    if (::GetTempPathW(MAX_PATH, tempDir) == 0) return false;
    outInstallerPath = std::filesystem::path(tempDir) / Utf8ToWide(assetName);
    std::ofstream out(outInstallerPath, std::ios::binary | std::ios::trunc);
    out.write(exeBytes.data(), static_cast<std::streamsize>(exeBytes.size()));
    out.flush();
    return static_cast<bool>(out);
}

}  // namespace

DependencyInstallOutcome DependencyInstaller::InstallMoonlight() {
    if (sundeck::win::DetectMoonlightExecutable().has_value()) {
        return {InstallOutcomeKind::AlreadyInstalled,
                win::i18n::U8Str("Official Moonlight detected", "已检测到官方 Moonlight"), ""};
    }

    const auto wingetRes = RunHiddenCommand(
        L"winget.exe install --id MoonlightGameStreamingProject.Moonlight -e "
        L"--accept-package-agreements --accept-source-agreements",
        180000);
    if (wingetRes.launched && wingetRes.exit_code == 0 &&
        sundeck::win::DetectMoonlightExecutable().has_value()) {
        return {InstallOutcomeKind::WingetInstalled,
                win::i18n::U8Str("Installed official Moonlight via winget", "已通过 winget 安装官方 Moonlight"), ""};
    }

    std::filesystem::path installerPath;
    if (TryDownloadOfficialMoonlightInstaller(installerPath)) {
        const auto hInst = ::ShellExecuteW(nullptr, L"open", installerPath.c_str(),
                                           nullptr, nullptr, SW_SHOWNORMAL);
        if (reinterpret_cast<INT_PTR>(hInst) > 32) {
            return {InstallOutcomeKind::InstallerLaunched,
                    win::i18n::U8Str(
                        "Downloaded and launched official Moonlight installer. Complete the wizard to continue.",
                        "已下载并启动官方 Moonlight 安装程序，请在弹出向导中完成安装。"), ""};
        }
    }

    OpenExternalUrl(kMoonlightReleasesWeb);
    return {InstallOutcomeKind::FallbackBrowser,
            win::i18n::U8Str(
                "Opened the official Moonlight download page. Install it and return here to continue automatically.",
                "已为您打开官方下载页，请下载安装 Moonlight 后等待自动检测完成。"),
            kMoonlightReleasesWeb};
}

std::optional<std::filesystem::path> DependencyInstaller::DetectTailscaleExecutable() {
    std::vector<std::filesystem::path> candidates;
    wchar_t progFiles[MAX_PATH]{};
    if (::GetEnvironmentVariableW(L"ProgramFiles", progFiles, MAX_PATH) > 0) {
        candidates.emplace_back(std::filesystem::path(progFiles) / L"Tailscale" / L"tailscale.exe");
    }
    candidates.emplace_back(L"C:\\Program Files\\Tailscale\\tailscale.exe");
    candidates.emplace_back(L"C:\\Program Files (x86)\\Tailscale\\tailscale.exe");
    if (const auto serviceCli = TailscaleServiceCliPath()) {
        candidates.push_back(*serviceCli);
    }

    for (const auto& c : candidates) {
        std::error_code ec;
        if (std::filesystem::is_regular_file(c, ec) && !ec) {
            return c;
        }
    }

    wchar_t found[MAX_PATH]{};
    if (::SearchPathW(nullptr, L"tailscale.exe", nullptr, MAX_PATH, found, nullptr) > 0) {
        return std::filesystem::path(found);
    }
    return std::nullopt;
}

TailscaleSnapshot DependencyInstaller::QueryTailscaleStatus() {
    const auto exe = DetectTailscaleExecutable();
    if (!exe) {
        TailscaleSnapshot snap;
        snap.installed = false;
        return snap;
    }
    const auto cmd = L"\"" + exe->wstring() + L"\" status --json";
    const auto res = RunHiddenCommand(cmd, 8000);
    if (!res.launched || res.output.empty()) {
        TailscaleSnapshot snap;
        snap.installed = true;
        snap.backend_state = "Stopped";
        return snap;
    }
    return ParseTailscaleStatusJson(res.output);
}

DependencyInstallOutcome DependencyInstaller::InstallOrLaunchTailscale() {
    if (const auto exe = DetectTailscaleExecutable()) {
        const auto guiExe = exe->parent_path() / L"tailscale-ipn.exe";
        if (std::filesystem::exists(guiExe)) {
            ::ShellExecuteW(nullptr, L"open", guiExe.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
        }
        return {InstallOutcomeKind::AlreadyInstalled,
                win::i18n::U8Str("Tailscale launched — sign in to the same account as your Mac", "已启动 Tailscale，请登录同一账号"), ""};
    }

    const auto wingetRes = RunHiddenCommand(
        L"winget.exe install --id Tailscale.Tailscale -e "
        L"--accept-package-agreements --accept-source-agreements",
        180000);
    if (wingetRes.launched && wingetRes.exit_code == 0 && DetectTailscaleExecutable().has_value()) {
        if (const auto exe = DetectTailscaleExecutable()) {
            const auto guiExe = exe->parent_path() / L"tailscale-ipn.exe";
            if (std::filesystem::exists(guiExe)) {
                ::ShellExecuteW(nullptr, L"open", guiExe.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
            }
        }
        return {InstallOutcomeKind::WingetInstalled,
                win::i18n::U8Str("Tailscale installed — sign in to scan your Mac automatically", "已安装 Tailscale，请登录账号后等待自动扫描"), ""};
    }

    OpenExternalUrl(kTailscaleDownloadWeb);
    return {InstallOutcomeKind::FallbackBrowser,
            win::i18n::U8Str(
                "Opened the official Tailscale download page. Install and sign in to continue automatically.",
                "已为您打开 Tailscale 官方下载页，安装并登录同一账号后将自动继续。"),
            kTailscaleDownloadWeb};
}

void DependencyInstaller::OpenExternalUrl(const std::string& url) {
    if (url.rfind("https://", 0) != 0 && url.rfind("http://", 0) != 0) return;
    const auto wurl = Utf8ToWide(url);
    ::ShellExecuteW(nullptr, L"open", wurl.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
}

}  // namespace sundeck::setup
