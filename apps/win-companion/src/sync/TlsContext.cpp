#include "sync/TlsContext.hpp"

#include <array>
#include <stdexcept>

#include <openssl/x509.h>
#include <boost/asio/ip/address.hpp>

#include "sync/Sha256.hpp"

namespace sundeck::sync {
namespace {

int ExDataIndex() {
    static const int index = SSL_get_ex_new_index(0, nullptr, nullptr, nullptr, nullptr);
    return index;
}

}  // namespace

TlsContext::TlsContext(CertPinning pinning)
    : context_(std::make_unique<boost::asio::ssl::context>(boost::asio::ssl::context::tls_client)),
      pinning_(std::move(pinning)) {
    SSL_CTX_set_min_proto_version(context_->native_handle(), TLS1_2_VERSION);
    SSL_CTX_set_verify(context_->native_handle(), SSL_VERIFY_PEER, nullptr);
}

TlsContext::~TlsContext() = default;

boost::asio::ssl::context& TlsContext::nativeContext() noexcept { return *context_; }

void TlsContext::Configure(boost::asio::ssl::stream<boost::asio::ip::tcp::socket>& stream,
                           const std::string& host) {
    auto* ssl = stream.native_handle();
    SSL_set_ex_data(ssl, ExDataIndex(), this);
    SSL_set_verify(ssl, SSL_VERIFY_PEER, &TlsContext::VerifyCallback);
    boost::system::error_code addressError;
    (void)boost::asio::ip::make_address(host, addressError);
    if (addressError) SSL_set_tlsext_host_name(ssl, host.c_str());
}

int TlsContext::VerifyCallback(int /*preverified*/, X509_STORE_CTX* store) {
    auto* ssl = static_cast<SSL*>(X509_STORE_CTX_get_ex_data(store, SSL_get_ex_data_X509_STORE_CTX_idx()));
    auto* self = ssl != nullptr ? static_cast<TlsContext*>(SSL_get_ex_data(ssl, ExDataIndex())) : nullptr;
    if (self == nullptr) return 0;
    const int depth = X509_STORE_CTX_get_error_depth(store);
    if (depth != 0) return 1;
    auto* certificate = X509_STORE_CTX_get_current_cert(store);
    if (certificate == nullptr) return 0;
    std::array<unsigned char, EVP_MAX_MD_SIZE> digest{};
    unsigned int length = 0;
    if (X509_digest(certificate, EVP_sha256(), digest.data(), &length) != 1 || length != 32) return 0;
    constexpr char digits[] = "0123456789abcdef";
    std::string hex;
    hex.reserve(64);
    for (unsigned int i = 0; i < length; ++i) {
        hex.push_back(digits[digest[i] >> 4]);
        hex.push_back(digits[digest[i] & 0x0F]);
    }
    self->peerFingerprint_ = hex;
    if (!self->pinning_.VerifyPeer(hex)) {
        self->fingerprintMismatch_ = true;
        return 0;
    }
    return 1;
}

bool TlsContext::fingerprintMismatch() const noexcept { return fingerprintMismatch_; }
const std::optional<std::string>& TlsContext::peerFingerprint() const noexcept { return peerFingerprint_; }
const std::optional<std::string>& TlsContext::pinnedFingerprint() const noexcept {
    return pinning_.pinnedFingerprint();
}

}  // namespace sundeck::sync
