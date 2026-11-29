#include <catch2/catch_test_macros.hpp>

#include <array>
#include <filesystem>
#include <fstream>
#include <memory>
#include <stdexcept>
#include <string>
#include <thread>

#include <boost/asio/ip/tcp.hpp>
#include <boost/asio/ssl/context.hpp>
#include <boost/asio/ssl/stream.hpp>
#include <boost/beast/core.hpp>
#include <boost/beast/http.hpp>
#include <openssl/evp.h>
#include <openssl/x509.h>

#include "sync/Sha256.hpp"
#include "sync/SyncHttpClient.hpp"

namespace {

namespace asio = boost::asio;
namespace beast = boost::beast;
namespace http = beast::http;
using tcp = asio::ip::tcp;

struct Certificate {
    std::unique_ptr<EVP_PKEY, decltype(&EVP_PKEY_free)> key{nullptr, EVP_PKEY_free};
    std::unique_ptr<X509, decltype(&X509_free)> certificate{nullptr, X509_free};
    std::string fingerprint;
};

Certificate MakeCertificate() {
    Certificate result;
    result.key.reset(EVP_RSA_gen(2048));
    result.certificate.reset(X509_new());
    if (!result.key || !result.certificate) throw std::runtime_error("certificate allocation failed");
    X509_set_version(result.certificate.get(), 2);
    ASN1_INTEGER_set(X509_get_serialNumber(result.certificate.get()), 1);
    X509_gmtime_adj(X509_get_notBefore(result.certificate.get()), -60);
    X509_gmtime_adj(X509_get_notAfter(result.certificate.get()), 3600);
    auto* name = X509_get_subject_name(result.certificate.get());
    X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC,
                               reinterpret_cast<const unsigned char*>("SunDeck Loopback"), -1, -1, 0);
    X509_set_issuer_name(result.certificate.get(), name);
    X509_set_pubkey(result.certificate.get(), result.key.get());
    if (X509_sign(result.certificate.get(), result.key.get(), EVP_sha256()) == 0) {
        throw std::runtime_error("certificate signing failed");
    }
    std::array<unsigned char, EVP_MAX_MD_SIZE> digest{};
    unsigned int length = 0;
    if (X509_digest(result.certificate.get(), EVP_sha256(), digest.data(), &length) != 1) {
        throw std::runtime_error("certificate digest failed");
    }
    constexpr char digits[] = "0123456789abcdef";
    for (unsigned int i = 0; i < length; ++i) {
        result.fingerprint.push_back(digits[digest[i] >> 4]);
        result.fingerprint.push_back(digits[digest[i] & 0x0f]);
    }
    return result;
}

class LoopbackUploadServer {
public:
    LoopbackUploadServer(asio::ssl::context& context, std::string responseBody)
        : context_(context), acceptor_(io_, tcp::endpoint(asio::ip::make_address("127.0.0.1"), 0)),
          responseBody_(std::move(responseBody)), port_(acceptor_.local_endpoint().port()) {
        thread_ = std::thread([this] { Run(); });
    }

    ~LoopbackUploadServer() { Wait(); }
    void Wait() {
        if (thread_.joinable()) thread_.join();
    }

    [[nodiscard]] std::uint16_t port() const noexcept { return port_; }
    [[nodiscard]] const std::string& error() const noexcept { return error_; }
    [[nodiscard]] const std::string& body() const noexcept { return body_; }
    [[nodiscard]] const std::string& digestHeader() const noexcept { return digestHeader_; }

private:
    void Run() {
        try {
            asio::ssl::stream<tcp::socket> stream(io_, context_);
            acceptor_.accept(stream.next_layer());
            stream.handshake(asio::ssl::stream_base::server);
            beast::flat_buffer buffer;
            http::request_parser<http::dynamic_body> parser;
            parser.body_limit(64 * 1024 * 1024);
            http::read(stream, buffer, parser);
            auto request = parser.release();
            body_ = beast::buffers_to_string(request.body().data());
            digestHeader_ = std::string(request["X-File-SHA256"]);
            http::response<http::string_body> response{http::status::created, 11};
            response.set(http::field::content_type, "application/json");
            response.body() = responseBody_;
            response.prepare_payload();
            http::write(stream, response);
        } catch (const std::exception& error) {
            error_ = error.what();
        }
    }

    asio::io_context io_;
    asio::ssl::context& context_;
    tcp::acceptor acceptor_;
    std::string responseBody_;
    std::uint16_t port_;
    std::thread thread_;
    std::string error_;
    std::string body_;
    std::string digestHeader_;
};

struct TemporaryFile {
    explicit TemporaryFile(const std::string& contents) {
        path = std::filesystem::temp_directory_path() / "sundeck-upload-loopback.bin";
        std::ofstream output(path, std::ios::binary | std::ios::trunc);
        output << contents;
    }
    ~TemporaryFile() {
        std::error_code ignored;
        std::filesystem::remove(path, ignored);
    }
    std::filesystem::path path;
};

}  // namespace

TEST_CASE("loopback file upload streams a multipart body without needing another buffer") {
    const std::string payload(50 * 1024 * 1024, 'x');
    const auto digest = sundeck::sync::Sha256::Hex(payload);
    auto certificate = MakeCertificate();
    asio::ssl::context serverContext(asio::ssl::context::tls_server);
    SSL_CTX_set_min_proto_version(serverContext.native_handle(), TLS1_2_VERSION);
    SSL_CTX_use_certificate(serverContext.native_handle(), certificate.certificate.get());
    SSL_CTX_use_PrivateKey(serverContext.native_handle(), certificate.key.get());

    const nlohmann::json responseJson = {
        {"ok", true}, {"file_id", "550e8400-e29b-41d4-a716-446655440000"},
        {"saved_name", "sundeck-upload-loopback.bin"},
        {"saved_path", "~/Downloads/SunDeckInbox/sundeck-upload-loopback.bin"},
        {"size_bytes", payload.size()}, {"sha256", digest}};
    LoopbackUploadServer server(serverContext, responseJson.dump());
    TemporaryFile file(payload);
    sundeck::sync::SyncCredentials credentials;
    credentials.token = std::string(64, 'b');
    credentials.server_id = "550e8400-e29b-41d4-a716-446655440001";
    credentials.server_name = "Loopback";
    credentials.host = "127.0.0.1";
    credentials.port = server.port();
    credentials.cert_sha256 = certificate.fingerprint;
    credentials.client_id = "550e8400-e29b-41d4-a716-446655440002";

    sundeck::sync::SyncHttpClient client;
    try {
        const auto response = client.UploadFile(credentials, file.path);
        server.Wait();
        REQUIRE(server.error().empty());
        REQUIRE(server.digestHeader() == digest);
        REQUIRE(server.body().find(payload) != std::string::npos);
        REQUIRE(response.sha256 == digest);
    } catch (const std::exception& error) {
        server.Wait();
        FAIL(error.what());
    }
}
