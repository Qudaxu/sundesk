#pragma once

#include <memory>
#include <optional>
#include <string>

#include <boost/asio/ip/tcp.hpp>
#include <boost/asio/ssl/context.hpp>
#include <boost/asio/ssl/stream.hpp>
#include <openssl/ssl.h>

#include "sync/CertPinning.hpp"

namespace sundeck::sync {

class TlsContext {
public:
    explicit TlsContext(CertPinning pinning);
    ~TlsContext();
    TlsContext(const TlsContext&) = delete;
    TlsContext& operator=(const TlsContext&) = delete;

    void Configure(boost::asio::ssl::stream<boost::asio::ip::tcp::socket>& stream,
                   const std::string& host);
    [[nodiscard]] boost::asio::ssl::context& nativeContext() noexcept;
    [[nodiscard]] bool fingerprintMismatch() const noexcept;
    [[nodiscard]] const std::optional<std::string>& peerFingerprint() const noexcept;
    [[nodiscard]] const std::optional<std::string>& pinnedFingerprint() const noexcept;

private:
    static int VerifyCallback(int preverified, X509_STORE_CTX* store);

    std::unique_ptr<boost::asio::ssl::context> context_;
    CertPinning pinning_;
    std::optional<std::string> peerFingerprint_;
    bool fingerprintMismatch_ = false;
};

}  // namespace sundeck::sync
