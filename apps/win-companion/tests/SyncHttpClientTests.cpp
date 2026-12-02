#include <catch2/catch_test_macros.hpp>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <memory>
#include <optional>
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

struct TemporaryInboxDir {
    explicit TemporaryInboxDir(const std::string& suffix) {
        path = std::filesystem::temp_directory_path() / ("sundeck-dl-inbox-" + suffix);
        std::error_code ignored;
        std::filesystem::remove_all(path, ignored);
        std::filesystem::create_directories(path, ignored);
    }
    ~TemporaryInboxDir() {
        std::error_code ignored;
        std::filesystem::remove_all(path, ignored);
    }
    std::filesystem::path path;
};

class LoopbackDownloadServer {
public:
    LoopbackDownloadServer(asio::ssl::context& context,
                           http::status status,
                           std::string body,
                           std::string contentType = "application/octet-stream",
                           bool slowChunks = false)
        : context_(context),
          acceptor_(io_, tcp::endpoint(asio::ip::make_address("127.0.0.1"), 0)),
          status_(status),
          body_(std::move(body)),
          contentType_(std::move(contentType)),
          slowChunks_(slowChunks),
          port_(acceptor_.local_endpoint().port()) {
        thread_ = std::thread([this] { Run(); });
    }

    ~LoopbackDownloadServer() { Wait(); }
    void Wait() {
        if (thread_.joinable()) thread_.join();
    }
    [[nodiscard]] std::uint16_t port() const noexcept { return port_; }
    [[nodiscard]] const std::string& requestTarget() const noexcept { return requestTarget_; }
    [[nodiscard]] const std::string& error() const noexcept { return error_; }

private:
    void Run() {
        try {
            asio::ssl::stream<tcp::socket> stream(io_, context_);
            acceptor_.accept(stream.next_layer());
            stream.handshake(asio::ssl::stream_base::server);
            beast::flat_buffer buffer;
            http::request<http::empty_body> request;
            http::read(stream, buffer, request);
            requestTarget_ = std::string(request.target());

            if (!slowChunks_) {
                http::response<http::string_body> response{status_, 11};
                response.set(http::field::content_type, contentType_);
                response.body() = body_;
                response.prepare_payload();
                http::write(stream, response);
            } else {
                http::response<http::buffer_body> response{status_, 11};
                response.set(http::field::content_type, contentType_);
                response.content_length(body_.size());
                http::response_serializer<http::buffer_body> serializer{response};
                http::write_header(stream, serializer);
                std::size_t offset = 0;
                while (offset < body_.size()) {
                    const std::size_t slice = std::min<std::size_t>(16384, body_.size() - offset);
                    response.body().data = body_.data() + offset;
                    response.body().size = slice;
                    response.body().more = (offset + slice) < body_.size();
                    boost::system::error_code writeErr;
                    http::write(stream, serializer, writeErr);
                    if (writeErr && writeErr != http::error::need_buffer) break;
                    offset += slice;
                    std::this_thread::sleep_for(std::chrono::milliseconds(5));
                }
            }
        } catch (const std::exception& error) {
            error_ = error.what();
        }
    }

    asio::io_context io_;
    asio::ssl::context& context_;
    tcp::acceptor acceptor_;
    http::status status_;
    std::string body_;
    std::string contentType_;
    bool slowChunks_;
    std::uint16_t port_;
    std::thread thread_;
    std::string requestTarget_;
    std::string error_;
};

sundeck::sync::SyncCredentials LoopbackCreds(std::uint16_t port, const std::string& fingerprint) {
    sundeck::sync::SyncCredentials credentials;
    credentials.token = std::string(64, 'b');
    credentials.server_id = "550e8400-e29b-41d4-a716-446655440001";
    credentials.server_name = "Loopback";
    credentials.host = "127.0.0.1";
    credentials.port = port;
    credentials.cert_sha256 = fingerprint;
    credentials.client_id = "550e8400-e29b-41d4-a716-446655440002";
    return credentials;
}

sundeck::sync::FileOffer MakeOffer(const std::string& transferId,
                                   const std::string& fileName,
                                   const std::string& payload) {
    sundeck::sync::FileOffer offer;
    offer.transfer_id = transferId;
    offer.file_name = fileName;
    offer.size_bytes = payload.size();
    offer.sha256 = sundeck::sync::Sha256::Hex(payload);
    offer.download_url = "/api/v1/files/download/" + transferId;
    offer.expires_at = 4000000000LL;
    offer.timestamp = 1732500000LL;
    return offer;
}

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

TEST_CASE("loopback DownloadFile streams chunks, avoids overwrite, verifies SHA-256, and handles errors and cancel") {
    auto certificate = MakeCertificate();
    asio::ssl::context serverContext(asio::ssl::context::tls_server);
    SSL_CTX_set_min_proto_version(serverContext.native_handle(), TLS1_2_VERSION);
    SSL_CTX_use_certificate(serverContext.native_handle(), certificate.certificate.get());
    SSL_CTX_use_PrivateKey(serverContext.native_handle(), certificate.key.get());

    const std::string transferId = "550e8400-e29b-41d4-a716-446655440010";
    const std::string payload(320 * 1024, 'K');
    auto spaceProbe = [](const std::filesystem::path&) -> std::optional<std::uint64_t> {
        return 1024ULL * 1024ULL * 1024ULL;
    };

    SECTION("streams multi-chunk download and auto-numbers duplicate filename") {
        TemporaryInboxDir inbox("ok");
        {
            std::ofstream existing(inbox.path / "report.bin", std::ios::binary);
            existing << "original";
        }
        LoopbackDownloadServer server(serverContext, http::status::ok, payload);
        sundeck::sync::SyncHttpClient client;
        std::uint64_t lastProgress = 0;
        const auto committed = client.DownloadFile(
            LoopbackCreds(server.port(), certificate.fingerprint),
            MakeOffer(transferId, "report.bin", payload),
            inbox.path,
            [&lastProgress](std::uint64_t received, std::uint64_t total) {
                REQUIRE(received >= lastProgress);
                REQUIRE(received <= total);
                lastProgress = received;
            },
            nullptr,
            spaceProbe);
        server.Wait();
        REQUIRE(server.error().empty());
        REQUIRE(server.requestTarget() == "/api/v1/files/download/" + transferId);
        REQUIRE(committed.saved_name == "report (1).bin");
        REQUIRE(committed.size_bytes == payload.size());
        REQUIRE(lastProgress == payload.size());
        REQUIRE_FALSE(std::filesystem::exists(inbox.path / (".sundeck-download-" + transferId + ".tmp")));
    }

    SECTION("hash mismatch deletes temporary file and throws FILE_HASH_MISMATCH") {
        TemporaryInboxDir inbox("bad-hash");
        auto offer = MakeOffer(transferId, "bad.bin", payload);
        offer.sha256 = std::string(64, '0');
        LoopbackDownloadServer server(serverContext, http::status::ok, payload);
        sundeck::sync::SyncHttpClient client;
        try {
            (void)client.DownloadFile(
                LoopbackCreds(server.port(), certificate.fingerprint),
                offer, inbox.path, {}, nullptr, spaceProbe);
            FAIL("Expected FILE_HASH_MISMATCH");
        } catch (const sundeck::sync::SyncError& err) {
            REQUIRE(err.code == "FILE_HASH_MISMATCH");
        }
        server.Wait();
        REQUIRE_FALSE(std::filesystem::exists(inbox.path / "bad.bin"));
        REQUIRE_FALSE(std::filesystem::exists(inbox.path / (".sundeck-download-" + transferId + ".tmp")));
    }

    SECTION("propagates HTTP 410 FILE_OFFER_EXPIRED and HTTP 403 LICENSE_PRO_REQUIRED") {
        TemporaryInboxDir inbox("http-errors");
        {
            const nlohmann::json expiredJson = {
                {"ok", false},
                {"error", {{"code", "FILE_OFFER_EXPIRED"}, {"message", "Expired"}, {"retryable", false}}}
            };
            LoopbackDownloadServer server(serverContext, http::status::gone, expiredJson.dump(), "application/json");
            sundeck::sync::SyncHttpClient client;
            try {
                (void)client.DownloadFile(
                    LoopbackCreds(server.port(), certificate.fingerprint),
                    MakeOffer(transferId, "expired.bin", payload),
                    inbox.path, {}, nullptr, spaceProbe);
                FAIL("Expected FILE_OFFER_EXPIRED");
            } catch (const sundeck::sync::SyncError& err) {
                REQUIRE(err.code == "FILE_OFFER_EXPIRED");
            }
            server.Wait();
        }
        {
            const nlohmann::json gateJson = {
                {"ok", false},
                {"error", {{"code", "LICENSE_PRO_REQUIRED"}, {"message", "Pro required"}, {"retryable", false}}}
            };
            LoopbackDownloadServer server(serverContext, http::status::forbidden, gateJson.dump(), "application/json");
            sundeck::sync::SyncHttpClient client;
            try {
                (void)client.DownloadFile(
                    LoopbackCreds(server.port(), certificate.fingerprint),
                    MakeOffer(transferId, "pro.bin", payload),
                    inbox.path, {}, nullptr, spaceProbe);
                FAIL("Expected LICENSE_PRO_REQUIRED");
            } catch (const sundeck::sync::SyncError& err) {
                REQUIRE(err.code == "LICENSE_PRO_REQUIRED");
            }
            server.Wait();
        }
    }

    SECTION("mid-stream cancellation removes .tmp and throws FILE_OFFER_CANCELLED") {
        TemporaryInboxDir inbox("cancel");
        LoopbackDownloadServer server(serverContext, http::status::ok, payload, "application/octet-stream", true);
        sundeck::sync::SyncHttpClient client;
        std::atomic<bool> cancelFlag{false};
        try {
            (void)client.DownloadFile(
                LoopbackCreds(server.port(), certificate.fingerprint),
                MakeOffer(transferId, "cancel.bin", payload),
                inbox.path,
                [&cancelFlag](std::uint64_t received, std::uint64_t) {
                    if (received > 0) cancelFlag.store(true);
                },
                &cancelFlag,
                spaceProbe);
            FAIL("Expected FILE_OFFER_CANCELLED");
        } catch (const sundeck::sync::SyncError& err) {
            REQUIRE(err.code == "FILE_OFFER_CANCELLED");
        }
        server.Wait();
        REQUIRE_FALSE(std::filesystem::exists(inbox.path / "cancel.bin"));
        REQUIRE_FALSE(std::filesystem::exists(inbox.path / (".sundeck-download-" + transferId + ".tmp")));
    }
}
