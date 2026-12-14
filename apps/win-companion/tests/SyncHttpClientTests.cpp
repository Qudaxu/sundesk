#include <catch2/catch_test_macros.hpp>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <filesystem>
#include <fstream>
#include <memory>
#include <mutex>
#include <optional>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

#include <boost/asio/ip/tcp.hpp>
#include <boost/asio/ssl/context.hpp>
#include <boost/asio/ssl/stream.hpp>
#include <boost/beast/core.hpp>
#include <boost/beast/http.hpp>
#include <boost/beast/websocket.hpp>
#include <boost/beast/websocket/ssl.hpp>
#include <openssl/evp.h>
#include <openssl/x509.h>

#ifdef _WIN32
#include <iostream>
#include <windows.h>
#include "sync/LocalFileBrowser.hpp"
#endif
#include "sync/Sha256.hpp"
#include "sync/SyncHttpClient.hpp"
#include "sync/SyncClientService.hpp"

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

constexpr auto kSupported = R"({"generation":2,"features":["fs","session_owner","host_license"],"protocol_version":"v1"})";

void Accept(tcp::acceptor& acceptor, tcp::socket& socket) {
    acceptor.non_blocking(true);
    const auto end = std::chrono::steady_clock::now() + std::chrono::seconds(8);
    for (;;) {
        boost::system::error_code ec;
        acceptor.accept(socket, ec);
        if (!ec) return;
        if (ec != asio::error::would_block || std::chrono::steady_clock::now() >= end)
            throw boost::system::system_error(ec);
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
}

void ServeProbe(tcp::acceptor& acceptor, asio::ssl::context& context,
                http::status status = http::status::ok, std::string body = kSupported) {
    asio::ssl::stream<tcp::socket> stream(acceptor.get_executor(), context);
    Accept(acceptor, stream.next_layer());
    stream.handshake(asio::ssl::stream_base::server);
    beast::flat_buffer buffer;
    http::request<http::string_body> request;
    http::read(stream, buffer, request);
    if (request.method() != http::verb::get || request.target() != "/api/v1/protocol" ||
        !request.body().empty() || request.count(http::field::authorization) ||
        request.count("X-Client-Id") || request.count("X-SunDeck-Generation")) {
        throw std::runtime_error("expected anonymous protocol probe");
    }
    if (status == http::status::unknown) {
        std::this_thread::sleep_for(std::chrono::milliseconds(3500));
        return;
    }
    http::response<http::string_body> response{status, 11};
    response.set(http::field::content_type, "application/json");
    response.body() = std::move(body);
    response.prepare_payload();
    http::write(stream, response);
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
    [[nodiscard]] const std::string& metadataHeader() const noexcept { return metadataHeader_; }
    [[nodiscard]] const std::string& requestTarget() const noexcept { return requestTarget_; }
    [[nodiscard]] const std::string& requestLength() const noexcept { return requestLength_; }
    [[nodiscard]] const std::string& requestMime() const noexcept { return requestMime_; }

private:
    void Run() {
        try {
            ServeProbe(acceptor_, context_);
            asio::ssl::stream<tcp::socket> stream(io_, context_);
            Accept(acceptor_, stream.next_layer());
            stream.handshake(asio::ssl::stream_base::server);
            beast::flat_buffer buffer;
            http::request_parser<http::dynamic_body> parser;
            parser.body_limit(64 * 1024 * 1024);
            http::read(stream, buffer, parser);
            auto request = parser.release();
            if (request["X-SunDeck-Generation"] != "2" || request.count("X-SunDeck-Generation") != 1)
                throw std::runtime_error("missing generation");
            if (request.target() == "/api/v1/license/activate" && !request.count(http::field::authorization))
                throw std::runtime_error("missing activation authentication");
            body_ = beast::buffers_to_string(request.body().data());
            digestHeader_ = std::string(request["X-File-SHA256"]);
            metadataHeader_ = std::string(request["X-SunDeck-Metadata"]);
            requestTarget_ = std::string(request.target());
            requestLength_ = std::string(request[http::field::content_length]);
            requestMime_ = std::string(request[http::field::content_type]);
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
    std::string metadataHeader_;
    std::string requestTarget_;
    std::string requestLength_;
    std::string requestMime_;
};

struct TemporaryDirectory {
    explicit TemporaryDirectory(const std::string& suffix) {
        path = std::filesystem::temp_directory_path() / ("sundeck-dl-inbox-" + suffix);
        std::error_code ignored;
        std::filesystem::remove_all(path, ignored);
        std::filesystem::create_directories(path, ignored);
    }
    ~TemporaryDirectory() {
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
    [[nodiscard]] const std::string& requestAuthorization() const noexcept { return requestAuthorization_; }
    [[nodiscard]] http::verb requestMethod() const noexcept { return requestMethod_; }
    [[nodiscard]] const std::string& error() const noexcept { return error_; }
    [[nodiscard]] const std::string& requestBody() const noexcept { return requestBody_; }

private:
    void Run() {
        try {
            ServeProbe(acceptor_, context_);
            asio::ssl::stream<tcp::socket> stream(io_, context_);
            Accept(acceptor_, stream.next_layer());
            stream.handshake(asio::ssl::stream_base::server);
            beast::flat_buffer buffer;
            http::request<http::string_body> request;
            http::read(stream, buffer, request);
            if (request["X-SunDeck-Generation"] != "2" || request.count("X-SunDeck-Generation") != 1)
                throw std::runtime_error("missing generation");
            requestTarget_ = std::string(request.target());
            requestBody_ = std::move(request.body());
            requestAuthorization_ = std::string(request[http::field::authorization]);
            requestMethod_ = request.method();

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
    std::string requestBody_;
    std::string requestAuthorization_;
    http::verb requestMethod_ = http::verb::unknown;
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

}  // namespace

TEST_CASE("TLS generation probe withholds PIN and bearer on incompatible or silent hosts") {
    using namespace sundeck::sync;
    auto certificate = MakeCertificate();
    asio::ssl::context context(asio::ssl::context::tls_server);
    SSL_CTX_use_certificate(context.native_handle(), certificate.certificate.get());
    SSL_CTX_use_PrivateKey(context.native_handle(), certificate.key.get());
    asio::io_context io;
    tcp::acceptor acceptor(io, {asio::ip::make_address("127.0.0.1"), 0});
    const auto credentials = LoopbackCreds(acceptor.local_endpoint().port(), certificate.fingerprint);
    auto status = http::status::not_found;
    std::string body = "old Mac";
    bool pair = false;
    SECTION("first manual pair") { pair = true; }
    SECTION("saved pairing") {}
    SECTION("duplicate feature") {
        status = http::status::ok;
        body = R"({"generation":2,"features":["fs","fs","session_owner","host_license"],"protocol_version":"v1"})";
    }
    SECTION("timeout") { status = http::status::unknown; }

    std::string error;
    std::jthread peer([&] {
        try { ServeProbe(acceptor, context, status, body); }
        catch (const std::exception& ex) { error = ex.what(); }
        acceptor.close();
    });
    SyncHttpClient client;
    try {
        if (pair) {
            TlsContext tls(CertPinning::TrustOnFirstUse());
            (void)client.Pair(credentials.Target(), "123456",
                {"123456", credentials.client_id, "Windows", "windows", "0.1.0"}, tls);
        } else {
            (void)client.Status(credentials);
        }
        FAIL("probe should have stopped the operation");
    } catch (const SyncError& ex) {
        const bool timeout = status == http::status::unknown;
        CHECK(ex.code == (timeout ? "NETWORK_UNAVAILABLE" : "PROTO_UNSUPPORTED_VERSION"));
        CHECK(ex.retryable == timeout);
    }
    peer.join();
    REQUIRE(error.empty());
}

TEST_CASE("saved pairing survives rollback and G2 WebSocket ignores retired file messages") {
    using namespace sundeck::sync;
    auto certificate = MakeCertificate();
    asio::ssl::context context(asio::ssl::context::tls_server);
    SSL_CTX_use_certificate(context.native_handle(), certificate.certificate.get());
    SSL_CTX_use_PrivateKey(context.native_handle(), certificate.key.get());
    asio::io_context io;
    tcp::acceptor acceptor(io, {asio::ip::make_address("127.0.0.1"), 0});
    const auto credentials = LoopbackCreds(acceptor.local_endpoint().port(), certificate.fingerprint);
    TemporaryDirectory dir(CredentialStore::NewUuid());
    CredentialStore store(dir.path / "devices.dat");
    SavedDevices saved;
    saved.activeId = credentials.server_id;
    saved.devices.emplace(saved.activeId, credentials);
    store.Save(saved);
    std::atomic<bool> updateMac = false;
    std::atomic<bool> retiredTransfer = false;
    std::mutex mutex;
    std::condition_variable readFence;
    bool sawLegacyCode = false;
    std::string sessionId;
    std::string sessionStatus;
    unsigned snapshots = 0;
    SyncClientService::Callbacks callbacks;
    callbacks.onEvent = [&](const nlohmann::json& event) {
        const auto code = event.value("code", "");
        if (code == "PROTO_UNSUPPORTED_VERSION") updateMac = true;
        if (event.value("type", "").starts_with("download_")) retiredTransfer = true;
        if (event.value("type", "") == "companion_session") {
            std::lock_guard lock(mutex);
            sessionId = event.value("session_id", "");
            sessionStatus = event.value("status", "");
            readFence.notify_all();
        }
        if (event.value("type", "") == "remote_state_sync") {
            std::lock_guard lock(mutex);
            ++snapshots;
            readFence.notify_all();
        }
        if (code == "FILE_OFFER_EXPIRED") {
            std::lock_guard lock(mutex);
            sawLegacyCode = true;
            readFence.notify_all();
        }
    };
    SyncClientService service(store, callbacks, sundeck::license::LicenseStore(dir.path / "license.dat"));
    service.Start();
    ServeProbe(acceptor, context, http::status::not_found, "legacy");
    ServeProbe(acceptor, context);
    CHECK(updateMac.load());
    beast::websocket::stream<asio::ssl::stream<tcp::socket>> ws(io, context);
    Accept(acceptor, ws.next_layer().next_layer());
    ws.next_layer().handshake(asio::ssl::stream_base::server);
    beast::flat_buffer buffer;
    http::request<http::empty_body> upgrade;
    http::read(ws.next_layer(), buffer, upgrade);
    CHECK(upgrade.target() == "/api/v1/ws");
    CHECK(upgrade["X-SunDeck-Generation"] == "2");
    CHECK(upgrade.count("X-SunDeck-Generation") == 1);
    CHECK(upgrade[http::field::authorization] == "Bearer " + credentials.token);
    ws.accept(upgrade);
    const nlohmann::json retiredOffer{{"type", "file_offer"},
        {"transfer_id", "550e8400-e29b-41d4-a716-446655440020"}, {"file_name", "retired.bin"},
        {"size_bytes", 1}, {"sha256", std::string(64, 'a')},
        {"download_url", "/api/v1/files/download/550e8400-e29b-41d4-a716-446655440020"},
        {"expires_at", 4102444800LL}, {"timestamp", 1732500000}};
    const nlohmann::json retiredAck{{"type", "file_transfer_ack"},
        {"transfer_id", "550e8400-e29b-41d4-a716-446655440020"}, {"status", "cancelled"},
        {"timestamp", 1732500000}};
    for (const auto& frame : {retiredOffer, retiredAck}) ws.write(asio::buffer(frame.dump()));
    // A known old error remains readable and confirms both earlier frames were received.
    const auto fence = R"({"type":"error","error":{"code":"FILE_OFFER_EXPIRED","message":"Historical error","retryable":false}})";
    ws.write(asio::buffer(std::string_view(fence)));
    {
        std::unique_lock lock(mutex);
        REQUIRE(readFence.wait_for(lock, std::chrono::seconds(3), [&] { return sawLegacyCode; }));
    }
    CHECK_FALSE(retiredTransfer.load());
    // Let the automatic status refresh finish before tearing down the service.
    ServeProbe(acceptor, context);
    asio::ssl::stream<tcp::socket> statusStream(io, context);
    Accept(acceptor, statusStream.next_layer());
    statusStream.handshake(asio::ssl::stream_base::server);
    http::request<http::string_body> statusRequest;
    http::read(statusStream, buffer, statusRequest);
    CHECK(statusRequest.target() == "/api/v1/status");
    http::response<http::string_body> status(http::status::internal_server_error, 11);
    status.body() = "{}";
    status.prepare_payload();
    http::write(statusStream, status);
    // Reclaim may be observed via the snapshot before any session_state update.
    service.BeginStreamIntent();
    std::unique_lock lock(mutex);
    const auto received = [&](auto predicate) {
        return readFence.wait_for(lock, std::chrono::seconds(3), predicate);
    };
    REQUIRE(received([&] { return sessionStatus == "pending"; }));
    auto confirmation = SessionIntent({credentials.server_id, credentials.client_id, sessionId});
    confirmation["type"] = "session_state";
    confirmation["status"] = "confirmed";
    confirmation["reason"] = nullptr;
    RemoteStateSync snapshot;
    snapshot.status = "sync";
    snapshot.reason = "session_changed";
    snapshot.timestamp = 1732500103;
    snapshot.state.server_id = credentials.server_id;
    snapshot.state.license_tier = "pro";
    snapshot.state.keymap_mode = "uu_office";
    snapshot.state.display_scale_mode = "auto";
    snapshot.state.capabilities = {true, true, true, 10485760, kMaxFileTransferBytes};
    const auto sendSnapshot = [&](bool paused) {
        snapshot.state.remote_data_paused = paused;
        const auto before = snapshots;
        ws.write(asio::buffer(ToJson(snapshot).dump()));
        REQUIRE(received([&] { return snapshots > before; }));
    };
    ws.write(asio::buffer(confirmation.dump()));
    sendSnapshot(false);
    REQUIRE(sessionStatus == "confirmed");
    REQUIRE(service.CanExchangeClipboard());
    sendSnapshot(true);
    CHECK_FALSE(service.CanExchangeClipboard());
    CHECK(sessionStatus == "unknown");
    ws.write(asio::buffer(confirmation.dump()));
    sendSnapshot(false);
    CHECK_FALSE(service.CanExchangeClipboard());
    CHECK(sessionStatus == "unknown");
    const auto oldSession = sessionId;
    service.BeginStreamIntent();
    REQUIRE(received([&] { return sessionStatus == "pending" && sessionId != oldSession; }));
    confirmation["session_id"] = sessionId;
    ws.write(asio::buffer(confirmation.dump()));
    REQUIRE(received([&] { return sessionStatus == "confirmed"; }));
    CHECK(service.CanExchangeClipboard());
    lock.unlock();
    CHECK(store.Load().devices.at(saved.activeId).token == credentials.token);
}

TEST_CASE("manual pairing refuses a replacement certificate after an anonymous probe") {
    using namespace sundeck::sync;
    auto first = MakeCertificate();
    auto second = MakeCertificate();
    asio::ssl::context context(asio::ssl::context::tls_server);
    SSL_CTX_use_certificate(context.native_handle(), first.certificate.get());
    SSL_CTX_use_PrivateKey(context.native_handle(), first.key.get());
    asio::io_context io;
    tcp::acceptor acceptor(io, {asio::ip::make_address("127.0.0.1"), 0});
    const auto credentials = LoopbackCreds(acceptor.local_endpoint().port(), first.fingerprint);
    std::string error;
    std::jthread peer([&] {
        try {
            ServeProbe(acceptor, context);
            SSL_CTX_use_certificate(context.native_handle(), second.certificate.get());
            SSL_CTX_use_PrivateKey(context.native_handle(), second.key.get());
            asio::ssl::stream<tcp::socket> stream(io, context);
            Accept(acceptor, stream.next_layer());
            boost::system::error_code ec;
            stream.handshake(asio::ssl::stream_base::server, ec);
            if (!ec) error = "client trusted the second certificate";
        } catch (const std::exception& ex) {
            error = ex.what();
        }
        acceptor.close();
    });
    TlsContext tls(CertPinning::TrustOnFirstUse());
    SyncHttpClient client;
    try {
        (void)client.Pair(credentials.Target(), "123456",
            {"123456", credentials.client_id, "Windows", "windows", "0.1.0"}, tls);
        FAIL("replacement certificate must abort pairing");
    } catch (const SyncError& ex) {
        CHECK(ex.code == "AUTH_TLS_FINGERPRINT_MISMATCH");
        CHECK(tls.pinnedFingerprint() == first.fingerprint);
    }
    peer.join();
    CHECK(error.empty());
}

TEST_CASE("Activation transmits only to the reviewed host and rejects another Mac's status") {
    using namespace sundeck::sync;
    auto certificate = MakeCertificate();
    asio::ssl::context context(asio::ssl::context::tls_server);
    SSL_CTX_use_certificate(context.native_handle(), certificate.certificate.get());
    SSL_CTX_use_PrivateKey(context.native_handle(), certificate.key.get());
    ServerStatusResponse status;
    status.server_id = LoopbackCreds(0, certificate.fingerprint).server_id;
    status.server_name = "Loopback";
    status.server_version = "2";
    status.license_tier = "pro";
    status.capabilities = {true, true, true, 10485760, 4294967296ULL};
    bool wrong = false;
    SECTION("matching identity") {}
    SECTION("same name, other identity") { wrong = true; status.server_id.back() = '9'; }
    LoopbackUploadServer server(context, ToJson(status).dump());
    const auto credentials = LoopbackCreds(server.port(), certificate.fingerprint);
    SyncHttpClient client;
    if (wrong) {
        REQUIRE_THROWS_AS(client.Activate(credentials, "test-code"), SyncError);
    } else {
        REQUIRE(client.Activate(credentials, "test-code").license_tier == "pro");
    }
    server.Wait();
    REQUIRE(server.error().empty());
    const auto body = nlohmann::json::parse(server.body());
    REQUIRE(body.size() == 2);
    REQUIRE(body.at("server_id") == credentials.server_id);
    REQUIRE(body.at("license_key") == "test-code");
}

TEST_CASE("Legacy activation checks the reviewed Mac and only removes acknowledged, read-back copies") {
    using namespace sundeck::sync;
    namespace ws = beast::websocket;
    auto certificate = MakeCertificate();
    asio::ssl::context context(asio::ssl::context::tls_server);
    SSL_CTX_use_certificate(context.native_handle(), certificate.certificate.get());
    SSL_CTX_use_PrivateKey(context.native_handle(), certificate.key.get());
    asio::io_context io;
    tcp::acceptor acceptor(io, {asio::ip::make_address("127.0.0.1"), 0});
    const auto credentials = LoopbackCreds(acceptor.local_endpoint().port(), certificate.fingerprint);
    auto other = credentials;
    other.server_id.back() = '9';
    TemporaryDirectory dir(CredentialStore::NewUuid());
    const auto legacyPath = dir.path / "license.dat";
    const sundeck::license::LicenseStore legacy(legacyPath);
    const auto perDevice = legacy.ForDevice(credentials.server_id);
    const std::string key = "SUNDECK1.synthetic_example.synthetic_signature";
    legacy.Save({key, "manual"});
    perDevice.Save({"unrelated-device-code", "mac_sync"});
    CredentialStore store(dir.path / "devices.dat");
    SavedDevices saved;
    saved.activeId = credentials.server_id;
    saved.devices.emplace(credentials.server_id, credentials);
    saved.devices.emplace(other.server_id, other);
    store.Save(saved);

    bool loseReply = false;
    bool wrongReadback = false;
    SECTION("acknowledged activation and matching Pro readback") {}
    SECTION("lost activation reply when the host was already Pro") { loseReply = true; }
    SECTION("readback names another same-name Mac") { wrongReadback = true; }
    const bool cleaned = !loseReply && !wrongReadback;
    ServerStatusResponse status;
    status.server_id = credentials.server_id;
    status.server_name = credentials.server_name;
    status.server_version = "2";
    status.license_tier = "pro";
    status.capabilities = {true, true, true, 10485760, 4294967296ULL};
    auto initial = status;
    if (!loseReply) {
        initial.license_tier = "trial";
        initial.trial_days_remaining = 2;
        initial.trial_expires_at = 4000000000LL;
    }

    std::mutex mutex;
    std::condition_variable eventsReady;
    std::vector<nlohmann::json> events;
    const auto waitEvent = [&](const auto& predicate) -> std::optional<nlohmann::json> {
        std::unique_lock lock(mutex);
        const auto matches = [&] { return std::find_if(events.begin(), events.end(), predicate); };
        if (!eventsReady.wait_for(lock, std::chrono::seconds(10), [&] { return matches() != events.end(); }))
            return std::nullopt;
        return *matches();
    };
    std::string peerError;
    std::jthread peer([&] {
        try {
            const auto request = [&](std::string_view target, const ServerStatusResponse* response) {
                ServeProbe(acceptor, context);
                asio::ssl::stream<tcp::socket> stream(io, context);
                Accept(acceptor, stream.next_layer());
                stream.handshake(asio::ssl::stream_base::server);
                beast::flat_buffer buffer;
                http::request<http::string_body> req;
                http::read(stream, buffer, req);
                if (std::string_view(req.target().data(), req.target().size()) != target || req["X-SunDeck-Generation"] != "2" ||
                    req[http::field::authorization] != "Bearer " + credentials.token)
                    throw std::runtime_error("unexpected route, generation or authentication");
                if (target == "/api/v1/license/activate") {
                    const auto expected = nlohmann::json{{"server_id", credentials.server_id}, {"license_key", key}};
                    if (req.method() != http::verb::post || nlohmann::json::parse(req.body(), nullptr, false) != expected)
                        throw std::runtime_error("unexpected activation payload or identity");
                    if (!std::filesystem::exists(legacyPath))
                        throw std::runtime_error("legacy copy removed before activation");
                } else if (req.method() != http::verb::get || !req.body().empty()) {
                    throw std::runtime_error("status should carry no activation payload");
                }
                if (!response) return;
                http::response<http::string_body> reply{http::status::ok, 11};
                reply.body() = ToJson(*response).dump();
                reply.prepare_payload();
                http::write(stream, reply);
            };
            ServeProbe(acceptor, context);
            ws::stream<asio::ssl::stream<tcp::socket>> socket(io, context);
            Accept(acceptor, socket.next_layer().next_layer());
            socket.next_layer().handshake(asio::ssl::stream_base::server);
            socket.accept();
            request("/api/v1/status", &initial);
            request("/api/v1/status", &initial);
            request("/api/v1/license/activate", loseReply ? nullptr : &status);
            if (!std::filesystem::exists(legacyPath))
                throw std::runtime_error("legacy copy removed before readback");
            auto readback = status;
            if (wrongReadback) readback.server_id = other.server_id;
            request("/api/v1/status", &readback);
            (void)waitEvent([](const auto& event) { return event.value("type", "") == "license_feedback"; });
        } catch (const std::exception& error) {
            peerError = error.what();
        }
    });
    SyncClientService service(store, { [&](const auto& event) {
        std::lock_guard lock(mutex);
        events.push_back(event);
        eventsReady.notify_all();
    }, {}, {} }, legacy);
    service.Start();
    const auto snapshot = waitEvent([&](const auto& event) {
        return event.value("type", "") == "license" && event.value("tier", "") == initial.license_tier;
    });
    REQUIRE(snapshot);
    const auto generation = snapshot->at("device_generation").get<std::uint64_t>();
    const auto connection = snapshot->at("connection_generation").get<std::uint64_t>();
    const auto options = waitEvent([](const auto& event) { return event.value("type", "") == "legacy_licenses"; });
    REQUIRE(options);
    const auto revision = options->at("records").at(0).at("revision").get<std::string>();
    service.MigrateLegacyLicense(credentials.server_id, generation, connection - 1, "global", revision);
    service.MigrateLegacyLicense(credentials.server_id, generation, connection, "global", revision);
    const auto result = waitEvent([](const auto& event) { return event.value("type", "") == "license_feedback"; });
    REQUIRE(result);
    CHECK(result->at("ok") == cleaned);
    peer.join();
    CHECK(peerError.empty());
    CHECK(std::filesystem::exists(legacyPath) == !cleaned);
    CHECK(perDevice.Load().has_value());
    CHECK_FALSE(legacy.ForDevice(other.server_id).Load());
    if (!cleaned) {
        REQUIRE(legacy.Load());
        CHECK(legacy.Load()->license_key == key);
    }
    const std::lock_guard lock(mutex);
    for (const auto& event : events) CHECK(event.dump().find(key) == std::string::npos);
}

TEST_CASE("G2 upload sends fixed-length raw bytes, base64url metadata and a zero-byte receipt", "[fs][tls]") {
    using namespace sundeck::sync;
    const auto certificate = MakeCertificate();
    asio::ssl::context context(asio::ssl::context::tls_server);
    SSL_CTX_use_certificate(context.native_handle(), certificate.certificate.get());
    SSL_CTX_use_PrivateKey(context.native_handle(), certificate.key.get());
    const std::string transferId = "550e8400-e29b-41d4-a716-446655440010";
    const std::string root = "550e8400-e29b-41d4-a716-446655440011";
    const std::string remote = "folder/发送.txt";
    const auto receipt = nlohmann::json{{"transfer_id", transferId}, {"path", remote}, {"status", "completed"}}.dump();

    for (const auto& payload : {std::string(), std::string(170 * 1024, 's')}) {
        LoopbackUploadServer server(context, receipt);
        TemporaryDirectory temp("g2-upload");
        const auto source = std::filesystem::canonical(temp.path) / "source.bin";
        { std::ofstream stream(source, std::ios::binary); stream << payload; }
        const SyncCredentials credentials{.token = "fixture", .host = "127.0.0.1",
                                           .port = server.port(), .cert_sha256 = certificate.fingerprint};
        SyncHttpClient client;
        const auto uploaded = client.FsUpload(credentials, {root, remote, transferId, payload.size()}, source);
        server.Wait();
        REQUIRE(server.error().empty());
        CHECK(uploaded.transferId == transferId);
        CHECK(uploaded.path == remote);
        CHECK(server.requestTarget() == "/api/v1/fs/upload");
        CHECK(server.requestLength() == std::to_string(payload.size()));
        CHECK(server.requestMime() == "application/octet-stream");
        CHECK(server.body() == payload);
        REQUIRE_FALSE(server.metadataHeader().empty());
        CHECK(server.metadataHeader().find_first_of("+/=") == std::string::npos);
        auto base64 = server.metadataHeader();
        std::ranges::replace(base64, '-', '+');
        std::ranges::replace(base64, '_', '/');
        const auto padding = (4 - base64.size() % 4) % 4;
        base64.append(padding, '=');
        std::string bytes(base64.size(), '\0');
        const auto decodedLength = EVP_DecodeBlock(reinterpret_cast<unsigned char*>(bytes.data()),
            reinterpret_cast<const unsigned char*>(base64.data()), static_cast<int>(base64.size()));
        REQUIRE(decodedLength > 0);
        bytes.resize(static_cast<std::size_t>(decodedLength) - padding);
        const auto metadata = nlohmann::json::parse(bytes);
        CHECK(metadata == nlohmann::json{{"root_id", root}, {"path", remote}, {"transfer_id", transferId},
            {"size_bytes", payload.size()}, {"sha256", Sha256::Hex(payload)}, {"conflict", "keep_both"}});
    }
}

TEST_CASE("G2 download sends a revision and hides incomplete or cancelled files", "[fs][tls]") {
    using namespace sundeck::sync;
    const auto certificate = MakeCertificate();
    asio::ssl::context context(asio::ssl::context::tls_server);
    SSL_CTX_use_certificate(context.native_handle(), certificate.certificate.get());
    SSL_CTX_use_PrivateKey(context.native_handle(), certificate.key.get());
    const std::string root = "550e8400-e29b-41d4-a716-446655440011";
    const std::string payload(156 * 1024, 'g');
    const FsDownloadRequest request{root, "folder/CON.txt", "picked-revision", payload.size()};
    TemporaryDirectory temp("g2-download");
    const auto destination = std::filesystem::canonical(temp.path);
    SyncHttpClient client;

    {
        LoopbackDownloadServer server(context, http::status::ok, payload);
        const SyncCredentials credentials{.token = "fixture", .host = "127.0.0.1",
                                           .port = server.port(), .cert_sha256 = certificate.fingerprint};
        TransferControl control;
        control.progress = [](std::uint64_t) { throw SyncError("FILE_OFFER_CANCELLED", "fixture"); };
        CHECK_THROWS_AS(client.FsDownload(credentials, request, destination, control), SyncError);
        server.Wait();
        CHECK(std::filesystem::is_empty(destination));
    }
    {
        LoopbackDownloadServer server(context, http::status::ok, payload, "text/plain");
        const SyncCredentials credentials{.token = "fixture", .host = "127.0.0.1",
                                           .port = server.port(), .cert_sha256 = certificate.fingerprint};
        CHECK_THROWS_AS(client.FsDownload(credentials, request, destination), SyncError);
        server.Wait();
        CHECK(std::filesystem::is_empty(destination));
    }
    {
        LoopbackDownloadServer server(context, http::status::ok, payload);
        const SyncCredentials credentials{.token = "fixture", .host = "127.0.0.1",
                                           .port = server.port(), .cert_sha256 = certificate.fingerprint};
        const auto path = client.FsDownload(credentials, request, destination);
        server.Wait();
        REQUIRE(server.error().empty());
        CHECK(server.requestTarget() == "/api/v1/fs/download");
        CHECK(nlohmann::json::parse(server.requestBody()) == nlohmann::json{
            {"root_id", root}, {"path", "folder/CON.txt"}, {"revision", "picked-revision"}});
        CHECK(path.filename() == "_CON.txt");
        CHECK(std::filesystem::file_size(path) == payload.size());
    }
}

TEST_CASE("A reviewed G2 download saves only to its displayed numbered name", "[fs][tls]") {
    using namespace sundeck::sync;
    const auto certificate = MakeCertificate();
    asio::ssl::context context(asio::ssl::context::tls_server);
    REQUIRE(SSL_CTX_use_certificate(context.native_handle(), certificate.certificate.get()) == 1);
    REQUIRE(SSL_CTX_use_PrivateKey(context.native_handle(), certificate.key.get()) == 1);
    const std::string payload("new");
    const FsDownloadRequest request{.rootId = "550e8400-e29b-41d4-a716-446655440011",
        .path = "report.txt", .revision = "selected", .sizeBytes = payload.size(),
        .requireAbsent = true, .reviewedFilename = "report (1).txt"};
    TemporaryDirectory temp("g2-reviewed-download");
    const auto destination = std::filesystem::canonical(temp.path);
    const auto target = destination / "report (1).txt";
    std::ofstream(destination / "report.txt") << "original";
    SyncHttpClient client;

    {
        LoopbackDownloadServer server(context, http::status::ok, payload);
        const SyncCredentials credentials{.token = "fixture", .host = "127.0.0.1",
            .port = server.port(), .cert_sha256 = certificate.fingerprint};
        TransferControl control;
        control.commit = [&](const auto& rename) {
            std::ofstream(target) << "created after review";
            rename();
        };
        CHECK_THROWS_AS(client.FsDownload(credentials, request, destination, control), SyncError);
        server.Wait();
        CHECK_FALSE(std::filesystem::exists(destination / "report (2).txt"));
        std::string bytes;
        std::getline(std::ifstream(target), bytes);
        CHECK(bytes == "created after review");
    }
    std::filesystem::remove(target);
    {
        LoopbackDownloadServer server(context, http::status::ok, payload);
        const SyncCredentials credentials{.token = "fixture", .host = "127.0.0.1",
            .port = server.port(), .cert_sha256 = certificate.fingerprint};
        CHECK(client.FsDownload(credentials, request, destination) == target);
        server.Wait();
        CHECK(std::filesystem::file_size(target) == payload.size());
    }
}

TEST_CASE("G2 browse uses the paired TLS identity and token after the anonymous probe") {
    using namespace sundeck::sync;
    const auto cert = MakeCertificate();
    asio::ssl::context context(asio::ssl::context::tls_server);
    REQUIRE(SSL_CTX_use_certificate(context.native_handle(), cert.certificate.get()) == 1);
    REQUIRE(SSL_CTX_use_PrivateKey(context.native_handle(), cert.key.get()) == 1);
    SyncHttpClient client;
    const auto current = [] { return true; };
    constexpr auto root = "b45ec129-300b-4335-a479-b7175c6aadd4";

    SECTION("reads roots using the token") {
        LoopbackDownloadServer server(context, http::status::ok,
            R"({"roots":[{"root_id":"b45ec129-300b-4335-a479-b7175c6aadd4","name":"Projects"}]})", "application/json");
        const auto credentials = LoopbackCreds(server.port(), cert.fingerprint);
        const auto roots = client.FsRoots(credentials, current);
        server.Wait();
        REQUIRE(server.error().empty());
        REQUIRE(roots.size() == 1);
        CHECK(roots.front().id == root);
        CHECK(server.requestTarget() == "/api/v1/fs/roots");
        CHECK(server.requestAuthorization() == "Bearer " + credentials.token);
        CHECK(server.requestMethod() == http::verb::get);
        CHECK(server.requestBody().empty());
    }

    SECTION("lists the requested folder and returns a 4 GiB plus one file") {
        LoopbackDownloadServer server(context, http::status::ok,
            R"({"entries":[{"path":"Sub/movie.mov","kind":"file","size_bytes":4294967297,"modified_at":1,"revision":"r1"}]})",
            "application/json");
        const auto credentials = LoopbackCreds(server.port(), cert.fingerprint);
        const auto entries = client.FsList(credentials, root, "Sub", true, current);
        server.Wait();
        REQUIRE(server.error().empty());
        REQUIRE(entries.size() == 1);
        CHECK(entries.front().sizeBytes == 4294967297ULL);
        CHECK(server.requestTarget() == "/api/v1/fs/list");
        CHECK(server.requestAuthorization() == "Bearer " + credentials.token);
        CHECK(server.requestMethod() == http::verb::post);
        const nlohmann::json body{{"root_id", root}, {"path", "Sub"}, {"show_hidden", true}};
        CHECK(nlohmann::json::parse(server.requestBody()) == body);
    }

    SECTION("clears a late response when the selected connection changes") {
        LoopbackDownloadServer server(context, http::status::ok, R"({"roots":[]})", "application/json");
        const auto credentials = LoopbackCreds(server.port(), cert.fingerprint);
        int checks = 0;
        REQUIRE_THROWS_AS(client.FsRoots(credentials, [&] { return ++checks < 3; }), SyncError);
        server.Wait();
        CHECK(server.error().empty());
        CHECK(server.requestTarget() == "/api/v1/fs/roots");
    }
}

#ifdef _WIN32

// Invoked explicitly by the isolated Swift test host. Never read or write a
// real pairing store. The temporary bearer arrives over stdin only.
TEST_CASE("Windows transfers with an isolated Mac host", "[.lan]") {
    using namespace sundeck::sync;
    if (!GetEnvironmentVariableW(L"SUNDECK_TEST_LAN", nullptr, 0)) SKIP("Requires the isolated Swift host");
    const auto input = nlohmann::json::parse(std::cin);
    const SyncCredentials credentials{.token = input.at("token").get<std::string>(),
        .server_id = input.at("server_id").get<std::string>(),
        .host = input.at("host").get<std::string>(), .port = input.at("port").get<std::uint16_t>(),
        .cert_sha256 = input.at("fingerprint").get<std::string>()};
    const auto root = input.at("root").get<std::string>();
    TemporaryDirectory temp(CredentialStore::NewUuid());
    const auto relative = temp.path.relative_path().generic_u8string();
    const std::string folder(relative.begin(), relative.end());
    const auto drives = LocalFsRoots();
    const auto drive = std::ranges::find_if(drives, [&](const auto& item) {
        return item.name == temp.path.root_name().string();
    });
    REQUIRE(drive != drives.end());
    auto lease = LocalFsOpenDirectory(drive->id, folder);
    SyncHttpClient client;
    std::string block(1024 * 1024, 0);
    for (size_t i = 0; i < block.size(); ++i) block[i] = static_cast<char>(i & 255);
    for (const auto bytes : {0ULL, 1024ULL, 4294967296ULL}) {
        const auto name = std::to_string(bytes) + ".bin";
        const auto source = temp.path / "source.bin";
        Sha256 expected;
        {
            std::ofstream file(source, std::ios::binary);
            for (auto left = bytes; left;) {
                const auto count = std::min<std::size_t>(left, block.size());
                file.write(block.data(), count);
                expected.Update(std::string_view(block.data(), count));
                left -= count;
            }
            file.close();
            REQUIRE(file.good());
        }
        const auto receipt = client.FsUpload(credentials, {root, name, CredentialStore::NewUuid(), bytes}, source);
        REQUIRE(receipt.path == name);
        const auto entries = client.FsStatBatch(credentials, root, {name}, [] { return true; });
        REQUIRE(entries.size() == 1);
        REQUIRE(entries.front().sizeBytes == bytes);
        FsDownloadRequest request{root, name, entries.front().revision, bytes};
        request.requireAbsent = true;
        if (bytes == 1024) {
            std::ofstream(temp.path / name) << "original";
            const auto reviewed = LocalFsStat(lease, folder + "/" + name);
            REQUIRE(reviewed);
            request.conflict = TransferConflict::Overwrite;
            request.requireAbsent = false;
            request.reviewedFilename = name;
            request.overwriteRevision = reviewed->revision;
        }
        const auto saved = client.FsDownload(credentials, request, lease.path());
        REQUIRE(saved == lease.path() / name);
        REQUIRE(std::filesystem::file_size(saved) == bytes);
        std::ifstream file(saved, std::ios::binary);
        Sha256 actual;
        std::string buffer(block.size(), 0);
        while (file.read(buffer.data(), buffer.size()) || file.gcount())
            actual.Update(std::string_view(buffer.data(), file.gcount()));
        REQUIRE(file.eof());
        const auto digest = actual.FinalHex();
        REQUIRE(digest == expected.FinalHex());
        std::cout << "Verified " << bytes << " bytes SHA-256 " << digest << std::endl;
    }
}
#endif
