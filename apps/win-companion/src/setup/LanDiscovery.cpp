#include "setup/LanDiscovery.hpp"

#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <windns.h>
#include <iphlpapi.h>

#include <algorithm>
#include <atomic>
#include <cstring>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <vector>

namespace sundeck::setup {
namespace {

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

std::string CleanDisplayName(std::string instanceName) {
    const auto suffix = std::string("._sundeck._tcp.local");
    if (const auto pos = instanceName.find(suffix); pos != std::string::npos) {
        instanceName = instanceName.substr(0, pos);
    }
    return instanceName;
}

}  // namespace

struct LanDiscovery::Impl {
    std::mutex mutex;
    std::atomic<bool> running = false;
    DNS_SERVICE_CANCEL browseCancel{};
    bool hasBrowseCancel = false;
    std::set<std::wstring> pendingResolves;
    std::vector<DNS_SERVICE_CANCEL> resolveCancels;
    std::map<std::string, DiscoveredMacHost> hosts;

    static void WINAPI BrowseCallback(DWORD status, PVOID context, PDNS_RECORD records) {
        auto* self = static_cast<Impl*>(context);
        if (!self || !self->running.load()) {
            if (records) ::DnsRecordListFree(records, DnsFreeRecordList);
            return;
        }
        if (status == ERROR_SUCCESS && records) {
            for (PDNS_RECORD rec = records; rec != nullptr; rec = rec->pNext) {
                if (rec->wType == DNS_TYPE_PTR && rec->Data.PTR.pNameHost != nullptr) {
                    self->StartResolve(rec->Data.PTR.pNameHost);
                }
            }
        }
        if (records) {
            ::DnsRecordListFree(records, DnsFreeRecordList);
        }
    }

    static void WINAPI ResolveCallback(DWORD status, PVOID context, PDNS_SERVICE_INSTANCE instance) {
        auto* self = static_cast<Impl*>(context);
        if (status == ERROR_SUCCESS && instance && self && self->running.load()) {
            DiscoveredMacHost item;
            if (instance->pszInstanceName) {
                item.instance_name = WideToUtf8(instance->pszInstanceName);
                item.server_name = CleanDisplayName(item.instance_name);
            }
            item.port = instance->wPort > 0 ? instance->wPort : 48100;

            if (instance->ip4Address != nullptr) {
                IN_ADDR addr{};
                addr.S_un.S_addr = *instance->ip4Address;
                char buf[INET_ADDRSTRLEN]{};
                if (::inet_ntop(AF_INET, &addr, buf, sizeof(buf))) {
                    item.host = buf;
                }
            } else if (instance->pszHostName != nullptr) {
                item.host = WideToUtf8(instance->pszHostName);
                if (!item.host.empty() && item.host.back() == '.') {
                    item.host.pop_back();
                }
            }

            for (DWORD i = 0; i < instance->dwPropertyCount; ++i) {
                if (instance->keys && instance->values &&
                    instance->keys[i] && instance->values[i]) {
                    const auto k = WideToUtf8(instance->keys[i]);
                    const auto v = WideToUtf8(instance->values[i]);
                    if (k == "fp") item.fp_prefix = v;
                }
            }

            if (!item.host.empty()) {
                std::lock_guard lock(self->mutex);
                self->hosts[item.instance_name.empty() ? item.host : item.instance_name] = std::move(item);
            }
        }
        if (instance) {
            ::DnsServiceFreeInstance(instance);
        }
    }

    void StartResolve(const wchar_t* instanceName) {
        std::wstring query(instanceName);
        DNS_SERVICE_CANCEL* cancelPtr = nullptr;
        {
            std::lock_guard lock(mutex);
            if (!pendingResolves.insert(query).second) return;
            resolveCancels.emplace_back();
            cancelPtr = &resolveCancels.back();
        }
        DNS_SERVICE_RESOLVE_REQUEST req{};
        req.Version = DNS_QUERY_REQUEST_VERSION1;
        req.InterfaceIndex = 0;
        req.QueryName = query.data();
        req.pResolveCompletionCallback = &Impl::ResolveCallback;
        req.pQueryContext = this;
        (void)::DnsServiceResolve(&req, cancelPtr);
    }
};

LanDiscovery::LanDiscovery() : impl_(std::make_unique<Impl>()) {}

LanDiscovery::~LanDiscovery() {
    Stop();
}

void LanDiscovery::Start() {
    if (impl_->running.exchange(true)) return;

    DNS_SERVICE_BROWSE_REQUEST req{};
    req.Version = DNS_QUERY_REQUEST_VERSION1;
    req.InterfaceIndex = 0;
    req.QueryName = L"_sundeck._tcp.local";
    req.pBrowseCallback = &Impl::BrowseCallback;
    req.pQueryContext = impl_.get();

    const DNS_STATUS st = ::DnsServiceBrowse(&req, &impl_->browseCancel);
    impl_->hasBrowseCancel = (st == DNS_REQUEST_PENDING);
}

void LanDiscovery::Stop() {
    if (!impl_->running.exchange(false)) return;
    if (impl_->hasBrowseCancel) {
        ::DnsServiceBrowseCancel(&impl_->browseCancel);
        impl_->hasBrowseCancel = false;
    }
}

std::vector<DiscoveredMacHost> LanDiscovery::Snapshot() const {
    std::lock_guard lock(impl_->mutex);
    std::vector<DiscoveredMacHost> out;
    out.reserve(impl_->hosts.size());
    for (const auto& entry : impl_->hosts) {
        out.push_back(entry.second);
    }
    return out;
}

bool LanDiscovery::HasDirectIPv4Route(const std::string& host) {
    IN_ADDR address{};
    if (::InetPtonA(AF_INET, host.c_str(), &address) != 1) return false;

    MIB_IPFORWARDROW route{};
    return ::GetBestRoute(address.S_un.S_addr, 0, &route) == NO_ERROR &&
           route.dwForwardType == MIB_IPROUTE_TYPE_DIRECT &&
           route.dwForwardMask != 0;
}

bool LanDiscovery::IsLocalAddress(const std::string& host) {
    IN_ADDR ipv4{};
    IN6_ADDR ipv6{};
    const bool isIPv4 = ::InetPtonA(AF_INET, host.c_str(), &ipv4) == 1;
    if (!isIPv4 && ::InetPtonA(AF_INET6, host.c_str(), &ipv6) != 1) return false;

    MIB_UNICASTIPADDRESS_TABLE* rawTable = nullptr;
    const auto family = static_cast<ADDRESS_FAMILY>(isIPv4 ? AF_INET : AF_INET6);
    if (::GetUnicastIpAddressTable(family, &rawTable) != NO_ERROR || !rawTable) return false;
    const std::unique_ptr<MIB_UNICASTIPADDRESS_TABLE, decltype(&::FreeMibTable)>
        table(rawTable, &::FreeMibTable);
    for (ULONG index = 0; index < table->NumEntries; ++index) {
        const auto& address = table->Table[index].Address;
        if (isIPv4 ? address.Ipv4.sin_addr.S_un.S_addr == ipv4.S_un.S_addr
                   : std::memcmp(&address.Ipv6.sin6_addr, &ipv6, sizeof(ipv6)) == 0) {
            return true;
        }
    }
    return false;
}

bool LanDiscovery::ProbeHostPort(const std::string& host, std::uint16_t port, int timeoutMs) {
    if (host.empty() || port == 0) return false;
    WSADATA wsa{};
    if (::WSAStartup(MAKEWORD(2, 2), &wsa) != 0) return false;
    struct WsaGuard {
        ~WsaGuard() { ::WSACleanup(); }
    } wsaGuard;

    addrinfo hints{};
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_protocol = IPPROTO_TCP;

    addrinfo* result = nullptr;
    const auto portStr = std::to_string(port);
    if (::getaddrinfo(host.c_str(), portStr.c_str(), &hints, &result) != 0 || !result) {
        return false;
    }

    bool reachable = false;
    for (addrinfo* ptr = result; ptr != nullptr; ptr = ptr->ai_next) {
        SOCKET sock = ::socket(ptr->ai_family, ptr->ai_socktype, ptr->ai_protocol);
        if (sock == INVALID_SOCKET) continue;

        u_long nonBlocking = 1;
        ::ioctlsocket(sock, FIONBIO, &nonBlocking);

        const int rc = ::connect(sock, ptr->ai_addr, static_cast<int>(ptr->ai_addrlen));
        if (rc == 0) {
            reachable = true;
            ::closesocket(sock);
            break;
        }
        if (::WSAGetLastError() == WSAEWOULDBLOCK) {
            fd_set writeSet{};
            FD_ZERO(&writeSet);
            FD_SET(sock, &writeSet);
            timeval tv{};
            tv.tv_sec = timeoutMs / 1000;
            tv.tv_usec = (timeoutMs % 1000) * 1000;
            if (::select(0, nullptr, &writeSet, nullptr, &tv) > 0) {
                int soError = 1;
                int len = sizeof(soError);
                if (::getsockopt(sock, SOL_SOCKET, SO_ERROR,
                                 reinterpret_cast<char*>(&soError), &len) == 0 &&
                    soError == 0) {
                    reachable = true;
                }
            }
        }
        ::closesocket(sock);
        if (reachable) break;
    }
    ::freeaddrinfo(result);
    return reachable;
}

}  // namespace sundeck::setup
