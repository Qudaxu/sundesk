#pragma once

#include <functional>
#include <string>

#include <boost/asio/ip/tcp.hpp>
#include <boost/asio/ssl/stream.hpp>

namespace sundeck::sync {

enum class ProbeResult { Supported, Incompatible, Unavailable };

// Caller owns the authenticated TLS stream and enforces its connection deadline.
void AsyncProbe(boost::asio::ssl::stream<boost::asio::ip::tcp::socket>& stream,
                const std::string& hostHeader, std::function<void(ProbeResult)> done);

}  // namespace sundeck::sync
