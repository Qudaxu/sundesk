#include "sync/ConnectionRoutes.hpp"

#include <iphlpapi.h>

#include <algorithm>
#include <memory>
#include <utility>

#include "setup/EndpointSelector.hpp"

namespace sundeck::sync {

std::vector<ConnectionRoute> ConnectionRoutes(
    const boost::asio::ip::tcp::resolver::results_type& endpoints) {
    MIB_IF_TABLE2* rawInterfaces = nullptr;
    if (::GetIfTable2(&rawInterfaces) != NO_ERROR) rawInterfaces = nullptr;
    const std::unique_ptr<MIB_IF_TABLE2, decltype(&::FreeMibTable)> interfaces(
        rawInterfaces, &::FreeMibTable);

    std::vector<ConnectionRoute> routes;
    for (const auto& entry : endpoints) {
        const auto endpoint = entry.endpoint();
        if (interfaces && endpoint.address().is_v4() &&
            sundeck::setup::IsLanIPv4Address(endpoint.address().to_string())) {
            SOCKADDR_INET destination{};
            destination.Ipv4.sin_family = AF_INET;
            destination.Ipv4.sin_addr.s_addr = ::htonl(endpoint.address().to_v4().to_uint());
            std::vector<std::pair<unsigned long long, unsigned long>> physicalRoutes;
            for (ULONG i = 0; i < interfaces->NumEntries; ++i) {
                const auto& adapter = interfaces->Table[i];
                if (!adapter.InterfaceAndOperStatusFlags.HardwareInterface ||
                    adapter.OperStatus != IfOperStatusUp ||
                    (adapter.Type != IF_TYPE_ETHERNET_CSMACD && adapter.Type != IF_TYPE_IEEE80211)) {
                    continue;
                }
                MIB_IPFORWARD_ROW2 route{};
                SOCKADDR_INET source{};
                if (::GetBestRoute2(nullptr, adapter.InterfaceIndex, nullptr,
                                    &destination, 0, &route, &source) != NO_ERROR ||
                    route.InterfaceIndex != adapter.InterfaceIndex) {
                    continue;
                }
                MIB_IPINTERFACE_ROW ipInterface{};
                ::InitializeIpInterfaceEntry(&ipInterface);
                ipInterface.Family = AF_INET;
                ipInterface.InterfaceIndex = adapter.InterfaceIndex;
                if (::GetIpInterfaceEntry(&ipInterface) != NO_ERROR) continue;
                const auto rank = (static_cast<unsigned long long>(32 - route.DestinationPrefix.PrefixLength) << 32) +
                                  route.Metric + ipInterface.Metric;
                physicalRoutes.emplace_back(rank, adapter.InterfaceIndex);
            }
            std::sort(physicalRoutes.begin(), physicalRoutes.end());
            for (const auto& physical : physicalRoutes) routes.push_back({endpoint, physical.second});
        }
        routes.push_back({endpoint});
    }
    return routes;
}

void OpenRouteSocket(boost::asio::ip::tcp::socket& socket, const ConnectionRoute& route,
                     boost::system::error_code& error) {
    if (socket.is_open()) socket.close(error);
    socket.open(route.endpoint.protocol(), error);
    if (error || route.interfaceIndex == 0) return;
    const auto index = ::htonl(route.interfaceIndex);
    if (::setsockopt(socket.native_handle(), IPPROTO_IP, IP_UNICAST_IF,
                     reinterpret_cast<const char*>(&index), sizeof(index)) == SOCKET_ERROR) {
        error.assign(::WSAGetLastError(), boost::system::system_category());
    }
}

}  // namespace sundeck::sync
