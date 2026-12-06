#pragma once

#include <vector>

#include <boost/asio/ip/tcp.hpp>

namespace sundeck::sync {

struct ConnectionRoute {
    boost::asio::ip::tcp::endpoint endpoint;
    unsigned long interfaceIndex = 0;
};

// Prefer usable physical interfaces for private IPv4 destinations. Keep the
// system route as a fallback, and use it directly for other addresses.
std::vector<ConnectionRoute> ConnectionRoutes(
    const boost::asio::ip::tcp::resolver::results_type& endpoints);
void OpenRouteSocket(boost::asio::ip::tcp::socket& socket, const ConnectionRoute& route,
                     boost::system::error_code& error);

}  // namespace sundeck::sync
