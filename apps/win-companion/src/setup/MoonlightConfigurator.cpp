#include "setup/MoonlightConfigurator.hpp"

#include <windows.h>
#include <bcrypt.h>
#include <winhttp.h>

#include <algorithm>
#include <array>
#include <cctype>
#include <chrono>
#include <cstring>
#include <fstream>
#include <future>
#include <set>
#include <stdexcept>
#include <thread>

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

std::string WideToUtf8(std::wstring_view wide) {
    if (wide.empty()) return {};
    const int len = ::WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                                          nullptr, 0, nullptr, nullptr);
    std::string out(static_cast<std::size_t>(len > 0 ? len : 0), '\0');
    if (len > 0) {
        ::WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                              out.data(), len, nullptr, nullptr);
    }
    return out;
}

struct MoonlightWindowCloseContext {
    DWORD processId;
};

BOOL CALLBACK CloseMoonlightPairWindow(HWND window, LPARAM parameter) {
    auto* context = reinterpret_cast<MoonlightWindowCloseContext*>(parameter);
    DWORD processId = 0;
    ::GetWindowThreadProcessId(window, &processId);
    if (processId == context->processId) {
        ::PostMessageW(window, WM_CLOSE, 0, 0);
    }
    return TRUE;
}

void RequestMoonlightPairClose(DWORD processId) {
    MoonlightWindowCloseContext context{processId};
    ::EnumWindows(CloseMoonlightPairWindow, reinterpret_cast<LPARAM>(&context));
}

std::filesystem::path DefaultBackupPath() {
    wchar_t base[MAX_PATH] = {};
    if (::GetEnvironmentVariableW(L"LOCALAPPDATA", base, MAX_PATH) > 0) {
        return std::filesystem::path(base) / L"SunDeck" / L"moonlight_reg_backup.json";
    }
    return std::filesystem::path(L"C:\\SunDeck\\moonlight_reg_backup.json");
}

void AtomicWriteString(const std::filesystem::path& path, const std::string& content) {
    std::error_code ec;
    std::filesystem::create_directories(path.parent_path(), ec);
    if (ec) {
        throw std::runtime_error("failed to create backup directory");
    }
    auto temp = path;
    temp += L".tmp";
    {
        std::ofstream out(temp, std::ios::binary | std::ios::trunc);
        out.write(content.data(), static_cast<std::streamsize>(content.size()));
        out.flush();
        if (!out) {
            throw std::runtime_error("failed to write temporary backup file");
        }
    }
    if (!::MoveFileExW(temp.c_str(), path.c_str(),
                       MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        std::filesystem::remove(temp, ec);
        throw std::runtime_error("failed to atomically replace moonlight backup file");
    }
}

std::wstring QuoteCommandLineArg(const std::wstring& arg) {
    if (arg.empty()) return L"\"\"";
    if (arg.find_first_of(L" \t\"") == std::wstring::npos) return arg;
    std::wstring out = L"\"";
    unsigned backslashes = 0;
    for (wchar_t ch : arg) {
        if (ch == L'\\') {
            ++backslashes;
        } else if (ch == L'"') {
            out.append(backslashes * 2 + 1, L'\\');
            out.push_back(L'"');
            backslashes = 0;
        } else {
            out.append(backslashes, L'\\');
            out.push_back(ch);
            backslashes = 0;
        }
    }
    out.append(backslashes * 2, L'\\');
    out.push_back(L'"');
    return out;
}

std::wstring BuildCommandLine(const std::filesystem::path& exe, const std::vector<std::string>& args) {
    std::wstring cmd = QuoteCommandLineArg(exe.wstring());
    for (const auto& arg : args) {
        cmd.push_back(L' ');
        cmd += QuoteCommandLineArg(Utf8ToWide(arg));
    }
    return cmd;
}

std::string GenerateFourDigitPin() {
    std::array<unsigned char, 4> random{};
    const auto status = ::BCryptGenRandom(nullptr, random.data(), static_cast<ULONG>(random.size()),
                                          BCRYPT_USE_SYSTEM_PREFERRED_RNG);
    if (status < 0) throw std::runtime_error("failed to generate Moonlight pairing PIN");
    std::uint32_t value = 0;
    std::memcpy(&value, random.data(), sizeof(value));
    std::string pin = std::to_string(value % 10000);
    pin.insert(pin.begin(), 4 - pin.size(), '0');
    return pin;
}

enum class MoonlightListResult { Success, Rejected, TimedOut, FailedToRun };

MoonlightListResult RunMoonlightList(const std::filesystem::path& moonlightExe,
                                     const std::string& host, DWORD timeoutMs) {
    const auto args = BuildMoonlightListArgs(host);
    SECURITY_ATTRIBUTES sa{};
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;
    HANDLE nullHandle = ::CreateFileW(L"NUL", GENERIC_READ | GENERIC_WRITE,
                                      FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
                                      OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (nullHandle == INVALID_HANDLE_VALUE) return MoonlightListResult::FailedToRun;

    STARTUPINFOW si{};
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    si.hStdInput = nullHandle;
    si.hStdOutput = nullHandle;
    si.hStdError = nullHandle;

    PROCESS_INFORMATION pi{};
    auto cmdLine = BuildCommandLine(moonlightExe, args);
    const BOOL started = ::CreateProcessW(
        moonlightExe.c_str(), cmdLine.data(), nullptr, nullptr, TRUE,
        CREATE_NO_WINDOW, nullptr, moonlightExe.parent_path().c_str(), &si, &pi);
    ::CloseHandle(nullHandle);
    if (!started) return MoonlightListResult::FailedToRun;

    const DWORD waitResult = ::WaitForSingleObject(pi.hProcess, timeoutMs);
    DWORD exitCode = 1;
    MoonlightListResult result = MoonlightListResult::FailedToRun;
    if (waitResult == WAIT_TIMEOUT) {
        ::TerminateProcess(pi.hProcess, 1);
        ::WaitForSingleObject(pi.hProcess, 1000);
        result = MoonlightListResult::TimedOut;
    } else if (waitResult == WAIT_OBJECT_0 && ::GetExitCodeProcess(pi.hProcess, &exitCode)) {
        result = exitCode == 0 ? MoonlightListResult::Success : MoonlightListResult::Rejected;
    }
    ::CloseHandle(pi.hThread);
    ::CloseHandle(pi.hProcess);
    return result;
}

std::wstring JoinSubkey(const std::wstring& root, std::string_view relativeSubkey) {
    const auto rel = Utf8ToWide(relativeSubkey);
    if (rel.empty()) return root;
    if (root.empty()) return rel;
    return root + L"\\" + rel;
}

bool IsDigitsOnly(std::string_view text) {
    if (text.empty()) return false;
    return std::all_of(text.begin(), text.end(), [](unsigned char c) {
        return std::isdigit(c) != 0;
    });
}

RegistrySnapshot ReadAllFromSubkey(const std::wstring& subkey) {
    RegistrySnapshot snap;
    HKEY key = nullptr;
    if (::RegOpenKeyExW(HKEY_CURRENT_USER, subkey.c_str(), 0, KEY_READ, &key) != ERROR_SUCCESS) {
        return snap;
    }

    DWORD valueCount = 0;
    DWORD maxNameLen = 0;
    DWORD maxDataLen = 0;
    if (::RegQueryInfoKeyW(key, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr,
                           &valueCount, &maxNameLen, &maxDataLen, nullptr, nullptr) == ERROR_SUCCESS) {
        std::vector<wchar_t> nameBuf(static_cast<std::size_t>(maxNameLen) + 2, L'\0');
        std::vector<BYTE> dataBuf(static_cast<std::size_t>(maxDataLen) + 4, 0);
        for (DWORD i = 0; i < valueCount; ++i) {
            DWORD nameLen = static_cast<DWORD>(nameBuf.size());
            DWORD dataLen = static_cast<DWORD>(dataBuf.size());
            DWORD type = 0;
            const LSTATUS st = ::RegEnumValueW(key, i, nameBuf.data(), &nameLen, nullptr,
                                               &type, dataBuf.data(), &dataLen);
            if (st != ERROR_SUCCESS) continue;
            const std::string keyName = WideToUtf8(std::wstring_view(nameBuf.data(), nameLen));
            if (type == REG_DWORD && dataLen >= sizeof(DWORD)) {
                DWORD val = 0;
                std::memcpy(&val, dataBuf.data(), sizeof(DWORD));
                snap[keyName] = static_cast<std::uint32_t>(val);
            } else if (type == REG_SZ) {
                const std::size_t wcount = dataLen / sizeof(wchar_t);
                std::wstring_view wsv(reinterpret_cast<const wchar_t*>(dataBuf.data()), wcount);
                while (!wsv.empty() && wsv.back() == L'\0') wsv.remove_suffix(1);
                snap[keyName] = WideToUtf8(wsv);
            }
        }
    }
    ::RegCloseKey(key);
    return snap;
}

void WriteValuesToSubkey(const std::wstring& subkey, const RegistrySnapshot& values) {
    HKEY key = nullptr;
    const LSTATUS st = ::RegCreateKeyExW(HKEY_CURRENT_USER, subkey.c_str(), 0, nullptr,
                                         REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr, &key, nullptr);
    if (st != ERROR_SUCCESS) {
        throw std::runtime_error("failed to open/create Moonlight registry key");
    }

    for (const auto& [name, val] : values) {
        const auto wname = Utf8ToWide(name);
        if (const auto* str = std::get_if<std::string>(&val)) {
            const auto wval = Utf8ToWide(*str);
            const DWORD byteLen = static_cast<DWORD>((wval.size() + 1) * sizeof(wchar_t));
            ::RegSetValueExW(key, wname.c_str(), 0, REG_SZ,
                             reinterpret_cast<const BYTE*>(wval.c_str()), byteLen);
        } else if (const auto* num = std::get_if<std::uint32_t>(&val)) {
            const DWORD dwordVal = static_cast<DWORD>(*num);
            ::RegSetValueExW(key, wname.c_str(), 0, REG_DWORD,
                             reinterpret_cast<const BYTE*>(&dwordVal), sizeof(DWORD));
        }
    }
    ::RegCloseKey(key);
}

void DeleteValuesFromSubkey(const std::wstring& subkey, const std::vector<std::string>& keys) {
    HKEY key = nullptr;
    if (::RegOpenKeyExW(HKEY_CURRENT_USER, subkey.c_str(), 0, KEY_WRITE, &key) != ERROR_SUCCESS) {
        return;
    }
    for (const auto& name : keys) {
        const auto wname = Utf8ToWide(name);
        ::RegDeleteValueW(key, wname.c_str());
    }
    ::RegCloseKey(key);
}

}  // namespace

Win32HkcuRegistryStore::Win32HkcuRegistryStore(std::wstring subkey)
    : subkey_(std::move(subkey)) {}

RegistrySnapshot Win32HkcuRegistryStore::ReadAll() const {
    return ReadAllFromSubkey(subkey_);
}

void Win32HkcuRegistryStore::WriteAll(const RegistrySnapshot& values) {
    WriteValuesToSubkey(subkey_, values);
}

void Win32HkcuRegistryStore::DeleteKeys(const std::vector<std::string>& keys) {
    DeleteValuesFromSubkey(subkey_, keys);
}

std::vector<std::string> Win32HkcuRegistryStore::ListSubkeys(
    const std::string& relativeSubkey) const {
    std::vector<std::string> names;
    const auto fullSubkey = JoinSubkey(subkey_, relativeSubkey);
    HKEY key = nullptr;
    if (::RegOpenKeyExW(HKEY_CURRENT_USER, fullSubkey.c_str(), 0, KEY_READ, &key) != ERROR_SUCCESS) {
        return names;
    }

    DWORD subkeyCount = 0;
    DWORD maxSubkeyLen = 0;
    if (::RegQueryInfoKeyW(key, nullptr, nullptr, nullptr, &subkeyCount, &maxSubkeyLen,
                           nullptr, nullptr, nullptr, nullptr, nullptr, nullptr) == ERROR_SUCCESS) {
        std::vector<wchar_t> nameBuf(static_cast<std::size_t>(maxSubkeyLen) + 2, L'\0');
        for (DWORD i = 0; i < subkeyCount; ++i) {
            DWORD nameLen = static_cast<DWORD>(nameBuf.size());
            if (::RegEnumKeyExW(key, i, nameBuf.data(), &nameLen, nullptr,
                                nullptr, nullptr, nullptr) == ERROR_SUCCESS) {
                names.push_back(WideToUtf8(std::wstring_view(nameBuf.data(), nameLen)));
            }
        }
    }
    ::RegCloseKey(key);
    return names;
}

RegistrySnapshot Win32HkcuRegistryStore::ReadSubkeyValues(
    const std::string& relativeSubkey,
    const std::vector<std::string>& valueNames) const {
    RegistrySnapshot snap;
    const auto fullSubkey = JoinSubkey(subkey_, relativeSubkey);
    HKEY key = nullptr;
    if (::RegOpenKeyExW(HKEY_CURRENT_USER, fullSubkey.c_str(), 0, KEY_READ, &key) != ERROR_SUCCESS) {
        return snap;
    }

    for (const auto& name : valueNames) {
        const auto wname = Utf8ToWide(name);
        DWORD type = 0;
        DWORD dataLen = 0;
        if (::RegQueryValueExW(key, wname.c_str(), nullptr, &type, nullptr, &dataLen) != ERROR_SUCCESS) {
            continue;
        }
        if (type == REG_DWORD) {
            if (dataLen < sizeof(DWORD)) continue;
            DWORD val = 0;
            DWORD readLen = sizeof(val);
            if (::RegQueryValueExW(key, wname.c_str(), nullptr, &type,
                                   reinterpret_cast<BYTE*>(&val), &readLen) == ERROR_SUCCESS) {
                snap[name] = static_cast<std::uint32_t>(val);
            }
        } else if (type == REG_SZ) {
            if (dataLen == 0) {
                snap[name] = std::string{};
                continue;
            }
            std::vector<BYTE> buf(static_cast<std::size_t>(dataLen) + sizeof(wchar_t), 0);
            DWORD readLen = dataLen;
            if (::RegQueryValueExW(key, wname.c_str(), nullptr, &type,
                                   buf.data(), &readLen) == ERROR_SUCCESS) {
                const std::size_t wcount = readLen / sizeof(wchar_t);
                std::wstring_view wsv(reinterpret_cast<const wchar_t*>(buf.data()), wcount);
                while (!wsv.empty() && wsv.back() == L'\0') wsv.remove_suffix(1);
                snap[name] = WideToUtf8(wsv);
            }
        }
    }
    ::RegCloseKey(key);
    return snap;
}

void Win32HkcuRegistryStore::WriteSubkeyValues(
    const std::string& relativeSubkey,
    const RegistrySnapshot& values) {
    WriteValuesToSubkey(JoinSubkey(subkey_, relativeSubkey), values);
}

void Win32HkcuRegistryStore::DeleteSubkeyValues(
    const std::string& relativeSubkey,
    const std::vector<std::string>& valueNames) {
    DeleteValuesFromSubkey(JoinSubkey(subkey_, relativeSubkey), valueNames);
}

MoonlightConfigurator::MoonlightConfigurator(std::unique_ptr<IRegistryStore> registryStore,
                                             std::filesystem::path backupFilePath)
    : registryStore_(std::move(registryStore)),
      backupFilePath_(std::move(backupFilePath)) {}

MoonlightConfigurator MoonlightConfigurator::Default() {
    return MoonlightConfigurator(
        std::make_unique<Win32HkcuRegistryStore>(),
        DefaultBackupPath());
}

MonitorMetrics MoonlightConfigurator::ReadPrimaryMonitorMetrics() {
    MonitorMetrics metrics;
    DEVMODEW dm{};
    dm.dmSize = sizeof(dm);
    if (::EnumDisplaySettingsW(nullptr, ENUM_CURRENT_SETTINGS, &dm)) {
        if (dm.dmPelsWidth >= 640) metrics.width = static_cast<int>(dm.dmPelsWidth);
        if (dm.dmPelsHeight >= 480) metrics.height = static_cast<int>(dm.dmPelsHeight);
        if (dm.dmDisplayFrequency >= 30) {
            metrics.refresh_hz = static_cast<int>(dm.dmDisplayFrequency);
            metrics.max_refresh_hz = metrics.refresh_hz;
        }
    }
    DEVMODEW mode{};
    mode.dmSize = sizeof(mode);
    for (DWORD i = 0; ::EnumDisplaySettingsW(nullptr, i, &mode); ++i) {
        if (mode.dmPelsWidth == static_cast<DWORD>(metrics.width) &&
            mode.dmPelsHeight == static_cast<DWORD>(metrics.height) &&
            mode.dmDisplayFrequency >= 30 &&
            static_cast<int>(mode.dmDisplayFrequency) > metrics.max_refresh_hz) {
            metrics.max_refresh_hz = static_cast<int>(mode.dmDisplayFrequency);
        }
    }
    return metrics;
}

bool MoonlightConfigurator::HasBackup() const {
    std::error_code ec;
    return std::filesystem::is_regular_file(backupFilePath_, ec) && !ec;
}

bool MoonlightConfigurator::EnsureBackupExists() {
    if (HasBackup()) return false;
    const auto snapshot = registryStore_->ReadAll();
    RegistryBackupDocument doc;
    doc.entries = snapshot;
    AtomicWriteString(backupFilePath_, SerializeRegistryBackupDocument(doc));
    return true;
}

ApplyPresetResult MoonlightConfigurator::ApplyPreset(const MonitorMetrics& monitor,
                                                     const StreamPresetOptions& options,
                                                     const GpuDecodeCapability& gpu,
                                                     bool isLanConnection) {
    return ApplyPreset(
        monitor,
        options,
        gpu,
        isLanConnection ? RouteTier::Lan : RouteTier::DirectP2P);
}

ApplyPresetResult MoonlightConfigurator::ApplyPreset(const MonitorMetrics& monitor,
                                                     const StreamPresetOptions& options,
                                                     const GpuDecodeCapability& gpu,
                                                     RouteTier routeTier) {
    ApplyPresetResult res;
    res.backup_created = EnsureBackupExists();
    res.settings = ComputeMoonlightTargetSettings(monitor, options, gpu, routeTier);
    const auto existing = registryStore_->ReadAll();
    const auto target = TargetRegistryValues(res.settings);
    const auto diff = ComputeRegistryDiff(existing, target);
    res.changed_count = diff.size();
    if (!diff.empty()) {
        registryStore_->WriteAll(target);
    }
    return res;
}

HostRoamingUpdateResult MoonlightConfigurator::UpdateHostAddressByUuid(
    const std::string& uniqueId,
    const std::string& host,
    bool isLan,
    std::uint16_t port) {
    HostRoamingUpdateResult result;
    if (NormalizeUuidForMatch(uniqueId).empty()) {
        return result;
    }

    auto childNames = registryStore_->ListSubkeys("hosts");
    std::vector<std::string> numericNames;
    for (const auto& name : childNames) {
        if (IsDigitsOnly(name)) {
            numericNames.push_back(name);
        }
    }
    std::sort(numericNames.begin(), numericNames.end(), [](const std::string& a, const std::string& b) {
        if (a.size() != b.size()) return a.size() < b.size();
        return a < b;
    });

    std::vector<std::string> queryNames;
    queryNames.push_back("uuid");
    for (const auto& allowedKey : AllowedHostRoamingKeys()) {
        queryNames.push_back(allowedKey);
    }

    std::map<std::string, RegistrySnapshot> hostSnapshots;
    for (const auto& idx : numericNames) {
        const std::string relSubkey = "hosts\\" + idx;
        hostSnapshots.emplace(relSubkey, registryStore_->ReadSubkeyValues(relSubkey, queryNames));
    }

    const auto matchedSubkey = FindMatchingHostSubkey(hostSnapshots, uniqueId);
    if (!matchedSubkey) {
        return result;
    }

    result.matched = true;
    result.matched_subkey = *matchedSubkey;

    const auto& existingHost = hostSnapshots.at(*matchedSubkey);
    const auto patch = ComputeHostRoamingPatch(host, isLan, port);
    const auto diff = ComputeRegistryDiff(existingHost, patch);
    result.changed_count = diff.size();
    if (diff.empty()) {
        return result;
    }

    (void)EnsureBackupExists();
    RegistryBackupDocument doc;
    if (std::ifstream in(backupFilePath_, std::ios::binary); in) {
        const std::string jsonText((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
        if (!jsonText.empty()) {
            doc = DeserializeRegistryBackupDocument(jsonText);
        }
    } else {
        doc.entries = registryStore_->ReadAll();
    }

    if (!doc.host_entries.contains(*matchedSubkey)) {
        doc.host_entries[*matchedSubkey] = FilterSafeHostBackupValues(existingHost);
        AtomicWriteString(backupFilePath_, SerializeRegistryBackupDocument(doc));
        result.backup_updated = true;
    }

    registryStore_->WriteSubkeyValues(*matchedSubkey, patch);
    result.updated = true;
    return result;
}

bool MoonlightConfigurator::RestoreBackup() {
    if (!HasBackup()) return false;
    std::ifstream in(backupFilePath_, std::ios::binary);
    if (!in) return false;
    const std::string jsonText((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    const auto doc = DeserializeRegistryBackupDocument(jsonText);

    const auto current = registryStore_->ReadAll();
    const auto probeTarget = TargetRegistryValues(MoonlightTargetSettings{});
    std::vector<std::string> keysToDelete;
    for (const auto& entry : current) {
        if (!doc.entries.contains(entry.first) && probeTarget.contains(entry.first)) {
            keysToDelete.push_back(entry.first);
        }
    }
    if (!keysToDelete.empty()) {
        registryStore_->DeleteKeys(keysToDelete);
    }
    if (!doc.entries.empty()) {
        registryStore_->WriteAll(doc.entries);
    }

    for (const auto& [subkey, originalHostValues] : doc.host_entries) {
        const auto safeBackup = FilterSafeHostBackupValues(originalHostValues);
        const auto currentHost = registryStore_->ReadSubkeyValues(subkey, AllowedHostRoamingKeys());
        std::vector<std::string> hostKeysToDelete;
        for (const auto& allowedKey : AllowedHostRoamingKeys()) {
            if (currentHost.contains(allowedKey) && !safeBackup.contains(allowedKey)) {
                hostKeysToDelete.push_back(allowedKey);
            }
        }
        if (!hostKeysToDelete.empty()) {
            registryStore_->DeleteSubkeyValues(subkey, hostKeysToDelete);
        }
        if (!safeBackup.empty()) {
            registryStore_->WriteSubkeyValues(subkey, safeBackup);
        }
    }
    return true;
}

SunshineProbeResult MoonlightConfigurator::ProbeSunshineServerInfo(const std::string& host, int timeoutMs) {
    SunshineProbeResult result;
    if (!IsSafeCliHost(host)) return result;

    // A VPN or proxy can accept TCP while the actual Sunshine host is unreachable.
    using HttpHandle = std::unique_ptr<void, decltype(&::WinHttpCloseHandle)>;
    HttpHandle session(::WinHttpOpen(L"SunDeck-Windows", WINHTTP_ACCESS_TYPE_NO_PROXY,
                                   WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0),
                       ::WinHttpCloseHandle);
    if (!session ||
        !::WinHttpSetTimeouts(session.get(), timeoutMs, timeoutMs, timeoutMs, timeoutMs)) {
        return result;
    }

    const auto server = Utf8ToWide(FormatWinHttpHost(host));
    HttpHandle connection(::WinHttpConnect(session.get(), server.c_str(), kDefaultSunshineHttpPort, 0),
                          ::WinHttpCloseHandle);
    if (!connection) return result;

    HttpHandle request(::WinHttpOpenRequest(connection.get(), L"GET", L"/serverinfo",
                                           nullptr, WINHTTP_NO_REFERER,
                                           WINHTTP_DEFAULT_ACCEPT_TYPES, 0),
                       ::WinHttpCloseHandle);
    DWORD redirectPolicy = WINHTTP_OPTION_REDIRECT_POLICY_NEVER;
    if (!request ||
        !::WinHttpSetOption(request.get(), WINHTTP_OPTION_REDIRECT_POLICY, &redirectPolicy,
                            sizeof(redirectPolicy)) ||
        !::WinHttpSendRequest(request.get(), WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                              WINHTTP_NO_REQUEST_DATA, 0, 0, 0) ||
        !::WinHttpReceiveResponse(request.get(), nullptr)) {
        return result;
    }
    DWORD status = 0;
    DWORD statusSize = sizeof(status);
    if (!::WinHttpQueryHeaders(request.get(), WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                               WINHTTP_HEADER_NAME_BY_INDEX, &status, &statusSize,
                               WINHTTP_NO_HEADER_INDEX) || status != 200) {
        return result;
    }

    std::string response;
    std::array<char, 1024> buffer{};
    while (response.size() < 16384) {
        DWORD read = 0;
        if (!::WinHttpReadData(request.get(), buffer.data(), static_cast<DWORD>(buffer.size()),
                               &read) || read == 0) {
            break;
        }
        response.append(buffer.data(), read);
        if (const auto uniqueId = ParseSunshineServerInfoUniqueId(response)) {
            result.reachable = true;
            result.unique_id = *uniqueId;
            return result;
        }
    }
    if (const auto uniqueId = ParseSunshineServerInfoUniqueId(response)) {
        result.reachable = true;
        result.unique_id = *uniqueId;
    }
    return result;
}

bool MoonlightConfigurator::ProbeSunshine(const std::string& host, int timeoutMs) {
    return ProbeSunshineServerInfo(host, timeoutMs).reachable;
}

bool MoonlightConfigurator::LaunchMoonlightStream(
    const std::filesystem::path& moonlightExe,
    const std::string& host,
    const std::string& appName,
    const MoonlightTargetSettings& settings,
    std::string* errorMessage, unsigned long* processId) {
    std::error_code ec;
    if (!std::filesystem::is_regular_file(moonlightExe, ec)) {
        if (errorMessage) *errorMessage = "未找到 Moonlight.exe";
        return false;
    }
    std::vector<std::string> args;
    try {
        args = BuildMoonlightStreamArgs(host, appName, settings);
    } catch (const std::exception& err) {
        if (errorMessage) *errorMessage = err.what();
        return false;
    }

    auto cmdLine = BuildCommandLine(moonlightExe, args);
    STARTUPINFOW si{};
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi{};
    if (!::CreateProcessW(moonlightExe.c_str(), cmdLine.data(), nullptr, nullptr, FALSE,
                          0, nullptr, moonlightExe.parent_path().c_str(), &si, &pi)) {
        if (errorMessage) *errorMessage = "启动 Moonlight 失败（CreateProcessW）。";
        return false;
    }
    if (processId) *processId = pi.dwProcessId;
    ::CloseHandle(pi.hThread);
    ::CloseHandle(pi.hProcess);
    return true;
}

MoonlightPairOutcome MoonlightConfigurator::PairMoonlightWithSunshine(
    const std::filesystem::path& moonlightExe,
    const std::string& host,
    bool isLanConnection,
    const std::function<bool(const std::string& pin, std::string& errOut)>& submitPin) {
    MoonlightPairOutcome outcome;
    std::error_code ec;
    if (!std::filesystem::is_regular_file(moonlightExe, ec)) {
        outcome.message = "未找到 Moonlight.exe";
        return outcome;
    }

    std::vector<std::string> args;
    std::string pin;
    const DWORD listTimeoutMs = isLanConnection ? 5000 : 30000;
    try {
        switch (RunMoonlightList(moonlightExe, host, listTimeoutMs)) {
            case MoonlightListResult::Success:
                return {true, true, "Moonlight 已配对就绪"};
            case MoonlightListResult::TimedOut:
                outcome.message = "等待 Mac 上的 Moonlight 应用列表超时，请稍后重试。";
                return outcome;
            case MoonlightListResult::FailedToRun:
                outcome.message = "未能运行 Moonlight 应用列表检查。";
                return outcome;
            case MoonlightListResult::Rejected:
                break;
        }
        pin = GenerateFourDigitPin();
        args = BuildMoonlightPairArgs(host, pin);
    } catch (const std::exception& err) {
        outcome.message = err.what();
        return outcome;
    }

    SECURITY_ATTRIBUTES sa{};
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;
    HANDLE readPipe = nullptr;
    HANDLE writePipe = nullptr;
    if (!::CreatePipe(&readPipe, &writePipe, &sa, 0)) {
        outcome.message = "无法创建配对输出管道。";
        return outcome;
    }
    ::SetHandleInformation(readPipe, HANDLE_FLAG_INHERIT, 0);

    STARTUPINFOW si{};
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_SHOWNORMAL;
    si.hStdOutput = writePipe;
    si.hStdError = writePipe;

    PROCESS_INFORMATION pi{};
    auto cmdLine = BuildCommandLine(moonlightExe, args);
    const BOOL started = ::CreateProcessW(
        moonlightExe.c_str(), cmdLine.data(), nullptr, nullptr, TRUE,
        CREATE_NO_WINDOW, nullptr, moonlightExe.parent_path().c_str(), &si, &pi);
    ::CloseHandle(writePipe);
    if (!started) {
        ::CloseHandle(readPipe);
        outcome.message = "无法启动 Moonlight 配对进程。";
        return outcome;
    }

    std::string collected;
    bool submitted = false;
    bool submitResolved = false;
    bool pairSubmissionSucceeded = false;
    bool closeRequested = false;
    std::string submitError;
    std::future<bool> submitFuture;
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(60);
    auto nextPairVerification = std::chrono::steady_clock::now();
    const auto requestCloseAfterPairing = [&] {
        const auto now = std::chrono::steady_clock::now();
        if (!closeRequested && pairSubmissionSucceeded && now >= nextPairVerification &&
            collected.find("phrase=pairchallenge") != std::string::npos) {
            nextPairVerification = now + std::chrono::milliseconds(500);
            if (RunMoonlightList(moonlightExe, host, listTimeoutMs) == MoonlightListResult::Success) {
                RequestMoonlightPairClose(pi.dwProcessId);
                closeRequested = true;
            }
        }
    };

    while (std::chrono::steady_clock::now() < deadline) {
        DWORD avail = 0;
        if (::PeekNamedPipe(readPipe, nullptr, 0, nullptr, &avail, nullptr) && avail > 0) {
            char buf[512]{};
            DWORD bytesRead = 0;
            if (::ReadFile(readPipe, buf, sizeof(buf) - 1, &bytesRead, nullptr) && bytesRead > 0) {
                collected.append(buf, bytesRead);
                if (!submitted && collected.find("phrase=getservercert") != std::string::npos) {
                    submitted = true;
                    submitFuture = std::async(std::launch::async, [&] {
                        return submitPin(pin, submitError);
                    });
                }
            }
        }
        if (submitFuture.valid() && !submitResolved &&
            submitFuture.wait_for(std::chrono::milliseconds(0)) == std::future_status::ready) {
            submitResolved = true;
            if (!submitFuture.get()) {
                ::TerminateProcess(pi.hProcess, 1);
                break;
            }
            pairSubmissionSucceeded = true;
        }
        requestCloseAfterPairing();
        const DWORD waitRes = ::WaitForSingleObject(pi.hProcess, 50);
        if (waitRes == WAIT_OBJECT_0) {
            // Drain any remaining bytes.
            DWORD availEnd = 0;
            while (::PeekNamedPipe(readPipe, nullptr, 0, nullptr, &availEnd, nullptr) && availEnd > 0) {
                char buf[512]{};
                DWORD bytesRead = 0;
                if (!::ReadFile(readPipe, buf, sizeof(buf) - 1, &bytesRead, nullptr) || bytesRead == 0) break;
                collected.append(buf, bytesRead);
            }
            break;
        }
    }

    if (submitFuture.valid() && !submitResolved) {
        submitResolved = true;
        if (submitFuture.get()) {
            pairSubmissionSucceeded = true;
        }
    }
    requestCloseAfterPairing();

    DWORD exitCode = 1;
    if (::WaitForSingleObject(pi.hProcess, closeRequested ? 5000 : 1000) == WAIT_TIMEOUT) {
        ::TerminateProcess(pi.hProcess, 1);
    } else {
        ::GetExitCodeProcess(pi.hProcess, &exitCode);
    }
    ::CloseHandle(pi.hThread);
    ::CloseHandle(pi.hProcess);
    ::CloseHandle(readPipe);

    if (!submitError.empty()) {
        outcome.ok = false;
        outcome.message = submitError;
        return outcome;
    }
    if (exitCode == 0 && closeRequested) {
        outcome.ok = true;
        outcome.message = "Moonlight 配对成功";
        return outcome;
    }
    outcome.ok = false;
    outcome.message = collected.find("already paired") != std::string::npos
        ? "Moonlight 已配对"
        : pairSubmissionSucceeded
            ? "Sunshine 已接受配对码，但 Moonlight 未完成证书授权或配对落盘。请检查 Moonlight 窗口提示后重试。"
            : submitted
                ? "配对码提交或 Moonlight 握手未完成，请确认 Mac 端画面服务已运行后重试。"
                : "未检测到 Moonlight 配对请求，请确认 Mac 端画面服务已运行后重试。";
    if (collected.find("already paired") != std::string::npos) {
        outcome.ok = true;
        outcome.already_paired = true;
    }
    return outcome;
}

bool MoonlightConfigurator::ReconnectMoonlight(
    const std::filesystem::path& moonlightExe,
    const std::string& host,
    const std::string& appName,
    const MoonlightTargetSettings& settings,
    const std::function<void()>& disconnectFn,
    const std::function<bool()>& isWindowOpenFn,
    std::string* errorMessage) {
    if (disconnectFn) disconnectFn();
    if (isWindowOpenFn) {
        for (int i = 0; i < 30; ++i) {
            if (!isWindowOpenFn()) break;
            std::this_thread::sleep_for(std::chrono::milliseconds(100));
        }
    }
    return LaunchMoonlightStream(moonlightExe, host, appName, settings, errorMessage);
}

}  // namespace sundeck::setup
