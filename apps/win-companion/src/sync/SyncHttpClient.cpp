#include "sync/SyncHttpClient.hpp"

#include <algorithm>
#include <array>
#include <chrono>
#include <cstring>
#include <exception>
#include <fstream>
#include <memory>
#include <regex>

#include <boost/asio/steady_timer.hpp>
#include <boost/beast/core.hpp>
#include <boost/beast/http.hpp>
#include <boost/beast/ssl.hpp>
#include <boost/beast/version.hpp>

#include "sync/CredentialStore.hpp"
#include "sync/ConnectionRoutes.hpp"
#include "sync/MultipartBuilder.hpp"
#include "sync/FsTransferFile.hpp"
#include "sync/Sha256.hpp"
#include "sync/ProtocolProbe.hpp"

namespace sundeck::sync {
namespace {

namespace asio = boost::asio;
namespace beast = boost::beast;
namespace http = beast::http;
using tcp = asio::ip::tcp;
using sslStream = asio::ssl::stream<tcp::socket>;

std::unique_ptr<sslStream> ConnectTls(asio::io_context& io, TlsContext& tls,
                                      const std::string& host,
                                      const std::vector<ConnectionRoute>& routes, ConnectionRoute& selected) {
    boost::system::error_code error = asio::error::host_unreachable;
    bool tcpConnected = false;
    for (const auto& route : routes) {
        auto stream = std::make_unique<sslStream>(io, tls.nativeContext());
        tls.Configure(*stream, host);
        OpenRouteSocket(stream->next_layer(), route, error);
        if (error) continue;
        asio::steady_timer deadline(io, std::chrono::seconds(3));
        deadline.async_wait([&](const boost::system::error_code& timerError) {
            if (timerError) return;
            boost::system::error_code ignored;
            stream->next_layer().close(ignored);
        });
        stream->next_layer().async_connect(route.endpoint, [&](const boost::system::error_code& connectError) {
            if (connectError) {
                error = connectError;
                deadline.cancel();
                return;
            }
            tcpConnected = true;
            stream->async_handshake(asio::ssl::stream_base::client,
                [&](const boost::system::error_code& handshakeError) {
                    error = handshakeError;
                    deadline.cancel();
                });
        });
        io.restart();
        io.run();
        if (!error) {
            selected = route;
            return stream;
        }
        if (tls.fingerprintMismatch() || tls.peerFingerprint()) break;
    }
    if (tls.fingerprintMismatch()) throw boost::system::system_error(error, "handshake");
    throw SyncError("NETWORK_UNAVAILABLE",
                    tcpConnected ? "已建立 TCP 连接，但无法完成与 Mac 的安全握手。"
                                 : "无法连接 Mac。请检查路由器是否允许两个网段互通。",
                    0, true);
}

struct ProbeExchange {
    http::request<http::empty_body> request{http::verb::get, "/api/v1/protocol", 11};
    beast::flat_buffer buffer;
    http::response_parser<http::string_body> response;

    ProbeResult Result() const {
        const auto& reply = response.get();
        if (reply.result_int() >= 500 || reply.result_int() == 429) return ProbeResult::Unavailable;
        if (reply.result() != http::status::ok) return ProbeResult::Incompatible;
        const auto json = nlohmann::json::parse(reply.body(), nullptr, false);
        return SupportsGeneration2(json) ? ProbeResult::Supported : ProbeResult::Incompatible;
    }
};

std::unique_ptr<sslStream> ConnectNegotiated(asio::io_context& io, TlsContext& tls,
                                              const PairingTarget& target) {
    tcp::resolver resolver(io);
    tcp::resolver::results_type endpoints;
    asio::steady_timer deadline(io, std::chrono::seconds(3));
    deadline.async_wait([&](boost::system::error_code ec) { if (!ec) resolver.cancel(); });
    resolver.async_resolve(target.host, target.PortString(),
        [&](boost::system::error_code ec, tcp::resolver::results_type resolved) {
            deadline.cancel();
            if (!ec) endpoints = std::move(resolved);
        });
    io.restart();
    io.run();
    if (endpoints.empty()) throw SyncError("NETWORK_UNAVAILABLE", "无法解析 Mac 地址，请检查网络后重试。", 0, true);

    ConnectionRoute selected;
    auto probe = ConnectTls(io, tls, target.host, ConnectionRoutes(endpoints), selected);
    ProbeResult result = ProbeResult::Unavailable;
    deadline.expires_after(std::chrono::seconds(3));
    deadline.async_wait([&](boost::system::error_code ec) {
        if (ec) return;
        boost::system::error_code ignored;
        probe->next_layer().close(ignored);
    });
    AsyncProbe(*probe, target.HostHeader(), [&](ProbeResult outcome) {
        deadline.cancel();
        result = outcome;
    });
    io.restart();
    io.run();
    probe.reset();
    if (result == ProbeResult::Incompatible)
        throw SyncError("PROTO_UNSUPPORTED_VERSION", "请更新 Mac 上的 SunDeck 受控基座后重试，已有配对将保留。");
    if (result != ProbeResult::Supported)
        throw SyncError("NETWORK_UNAVAILABLE", "无法确认 Mac 版本，请检查网络后重试。", 0, true);
    // Pin the second handshake to the same route and TLS identity, including manual TOFU.
    return ConnectTls(io, tls, target.host, {selected}, selected);
}

constexpr std::uint64_t kMaxImageBytes = 10485760;
constexpr std::uint64_t kMaxFileBytes = 4294967296ULL;

[[noreturn]] void ThrowTransport(const std::string& message) {
    throw SyncError("NETWORK_UNAVAILABLE", message, 0, true);
}

std::string FilenameUtf8(const std::filesystem::path& path) {
    const auto native = path.filename().u8string();
    return std::string(native.begin(), native.end());
}

ServerStatusResponse VerifiedStatus(const SyncCredentials& credentials, const std::string& body) {
    const auto result = ServerStatusResponseFromJson(nlohmann::json::parse(body));
    if (result.server_id != credentials.server_id)
        throw SyncError("LICENSE_TARGET_MISMATCH", "Mac identity changed. Review the target.");
    return result;
}

void CheckJsonStatus(const HttpResponse& response) {
    if (response.status >= 200 && response.status < 300) return;
    try {
        const auto error = ErrorResponseFromJson(nlohmann::json::parse(
            std::string(reinterpret_cast<const char*>(response.body.data()), response.body.size())));
        throw SyncError(error.error.code, error.error.message, response.status, error.error.retryable);
    } catch (const SyncError&) {
        throw;
    } catch (const std::exception&) {
        throw SyncError("PROTO_BAD_REQUEST", "HTTP request failed with status " +
                        std::to_string(response.status), response.status,
                        response.status >= 500 || response.status == 429);
    }
}

}  // namespace

void AsyncProbe(sslStream& stream, const std::string& hostHeader,
                std::function<void(ProbeResult)> done) {
    auto exchange = std::make_shared<ProbeExchange>();
    exchange->request.set(http::field::host, hostHeader);
    exchange->request.keep_alive(false);
    exchange->response.body_limit(4096);
    http::async_write(stream, exchange->request,
        [exchange, &stream, done](boost::system::error_code ec, std::size_t) {
            if (ec) return done(ProbeResult::Unavailable);
            http::async_read(stream, exchange->buffer, exchange->response,
                [exchange, done](boost::system::error_code readError, std::size_t) {
                    done(readError ? ProbeResult::Unavailable : exchange->Result());
                });
        });
}

SyncHttpClient::SyncHttpClient() = default;

std::vector<std::byte> SyncHttpClient::Bytes(std::string_view value) {
    std::vector<std::byte> result(value.size());
    if (!value.empty()) std::memcpy(result.data(), value.data(), value.size());
    return result;
}

std::string SyncHttpClient::Text(const std::vector<std::byte>& value) {
    if (value.empty()) return {};
    return std::string(reinterpret_cast<const char*>(value.data()), value.size());
}

HttpResponse SyncHttpClient::Perform(
    const PairingTarget& target, TlsContext& tls, const std::string& method,
    const std::string& path, const std::string& token, const std::string& contentType,
    const std::vector<std::byte>& body,
    const std::vector<std::pair<std::string, std::string>>& headers,
    const std::function<bool()>& targetStillCurrent, std::uint64_t bodyLimit) {
    try {
        auto connection = ConnectNegotiated(io_, tls, target);
        if (targetStillCurrent && !targetStillCurrent())
            throw SyncError("LICENSE_TARGET_MISMATCH", "Mac connection changed. Review the target.");
        auto& stream = *connection;

        http::request<http::string_body> request;
        request.version(11);
        request.method(method == "POST" ? http::verb::post :
                       method == "DELETE" ? http::verb::delete_ : http::verb::get);
        request.target(path);
        request.set(http::field::host, target.HostHeader());
        request.set("X-SunDeck-Generation", "2");
        request.set(http::field::user_agent, "SunDeck-Windows/0.1.0");
        request.set(http::field::accept, "application/json");
        if (!token.empty()) request.set(http::field::authorization, "Bearer " + token);
        if (!contentType.empty()) request.set(http::field::content_type, contentType);
        for (const auto& [name, value] : headers) request.set(name, value);
        request.body() = Text(body);
        request.prepare_payload();
        beast::flat_buffer buffer;
        http::response_parser<http::dynamic_body> parser;
        parser.body_limit(bodyLimit);
        boost::system::error_code exchangeError;
        asio::steady_timer deadline(io_, std::chrono::seconds(15));
        deadline.async_wait([&](boost::system::error_code error) {
            if (error) return;
            boost::system::error_code ignored;
            stream.next_layer().close(ignored);
        });
        http::async_write(stream, request, [&](boost::system::error_code error, std::size_t) {
            if (error) {
                exchangeError = error;
                deadline.cancel();
                return;
            }
            http::async_read(stream, buffer, parser, [&](boost::system::error_code error, std::size_t) {
                exchangeError = error;
                deadline.cancel();
            });
        });
        io_.restart();
        io_.run();
        if (exchangeError) throw boost::system::system_error(exchangeError);
        const auto& response = parser.get();
        HttpResponse result;
        result.status = response.result_int();
        result.contentType = std::string(response[http::field::content_type]);
        const auto responseText = beast::buffers_to_string(response.body().data());
        result.body = Bytes(responseText);
        return result;
    } catch (const SyncError&) {
        throw;
    } catch (const std::exception& error) {
        if (tls.fingerprintMismatch()) {
            throw SyncError(std::string(kFingerprintMismatchError),
                            "Server certificate fingerprint does not match the pinned identity.");
        }
        ThrowTransport(error.what());
    }
}

void SyncHttpClient::CheckStatus(const HttpResponse& response) { CheckJsonStatus(response); }

PairResponse SyncHttpClient::Pair(const PairingTarget& target, const std::string& /*pin*/,
                                  const PairRequest& request, TlsContext& tls) {
    const auto response = Perform(target, tls, "POST", "/api/v1/pair", "", "application/json",
                                  Bytes(ToJson(request).dump()));
    CheckStatus(response);
    auto parsed = PairResponseFromJson(nlohmann::json::parse(Text(response.body)));
    if (!tls.pinnedFingerprint() || parsed.cert_sha256 != *tls.pinnedFingerprint()) {
        throw SyncError(std::string(kFingerprintMismatchError),
                        "Pairing response certificate identity does not match the TLS peer.");
    }
    return parsed;
}

CompanionSessionState SyncHttpClient::SessionStatus(const SyncCredentials& credentials,
                                                     const SessionIdentity& identity) {
    TlsContext tls(CertPinning::Pinned(credentials.cert_sha256));
    const auto reply = Perform(credentials.Target(), tls, "GET", "/api/v1/session/" + identity.session_id,
                               credentials.token, "", {});
    CheckStatus(reply);
    auto state = SessionStateFromJson(nlohmann::json::parse(Text(reply.body)));
    if (state.identity != identity) throw SyncError("SESSION_NOT_OWNER", "Stale or unrelated session status.");
    return state;
}

void SyncHttpClient::Unpair(const SyncCredentials& credentials) {
    TlsContext tls(CertPinning::Pinned(credentials.cert_sha256));
    const auto response = Perform(credentials.Target(), tls, "DELETE", "/api/v1/pair",
                                  credentials.token, "", {});
    CheckStatus(response);
}

ServerStatusResponse SyncHttpClient::Status(const SyncCredentials& credentials) {
    TlsContext tls(CertPinning::Pinned(credentials.cert_sha256));
    const auto response = Perform(credentials.Target(), tls, "GET", "/api/v1/status",
                                  credentials.token, "", {});
    CheckStatus(response);
    return VerifiedStatus(credentials, Text(response.body));
}

ServerStatusResponse SyncHttpClient::Activate(const SyncCredentials& credentials, const std::string& key,
                                                const std::function<bool()>& targetStillCurrent) {
    TlsContext tls(CertPinning::Pinned(credentials.cert_sha256));
    const nlohmann::json body{{"server_id", credentials.server_id}, {"license_key", key}};
    const auto response = Perform(credentials.Target(), tls, "POST", "/api/v1/license/activate",
                                  credentials.token, "application/json", Bytes(body.dump()), {}, targetStillCurrent);
    CheckStatus(response);
    return VerifiedStatus(credentials, Text(response.body));
}

std::string SyncHttpClient::Browse(const SyncCredentials& credentials, std::string_view operation,
                                   std::string body, const std::function<bool()>& targetStillCurrent) {
    auto requireTarget = [&] {
        if (!targetStillCurrent || !targetStillCurrent())
            throw SyncError("FS_TARGET_CHANGED", "The selected Mac connection changed.");
    };
    requireTarget();
    if (credentials.token.empty() || credentials.server_id.empty() || credentials.cert_sha256.empty())
        throw SyncError("SYNC_UNAUTHORIZED", "The selected Mac must be paired.");

    TlsContext tls(CertPinning::Pinned(credentials.cert_sha256));
    const bool get = operation == "roots";
    // Each list entry echoes its parent. Allow 4096 paths of up to 4096 UTF-8
    // bytes plus JSON escaping and metadata. Other browse replies are smaller.
    const std::uint64_t limit = operation == "list" ? 36 * 1024 * 1024 : 2 * 1024 * 1024;
    const auto response = Perform(
        credentials.Target(), tls, get ? "GET" : "POST", "/api/v1/fs/" + std::string(operation),
        credentials.token, get ? "" : "application/json", Bytes(body), {}, [&] {
            requireTarget();
            return true;
        }, limit);
    requireTarget();
    CheckStatus(response);
    if (response.status != (operation == "mkdir" ? 201u : 200u) ||
        response.contentType.substr(0, response.contentType.find(';')) != "application/json")
        throw SyncError("PROTO_BAD_REQUEST", "Invalid file browser response.");
    return Text(response.body);
}

std::vector<FsRoot> SyncHttpClient::FsRoots(const SyncCredentials& credentials,
                                            const std::function<bool()>& targetStillCurrent) {
    return ParseFsRoots(Browse(credentials, "roots", {}, targetStillCurrent));
}

std::vector<FsEntry> SyncHttpClient::FsList(const SyncCredentials& credentials, std::string_view root,
                                            std::string_view path, bool showHidden,
                                            const std::function<bool()>& targetStillCurrent) {
    return ParseFsList(Browse(credentials, "list", MakeFsListRequest(root, path, showHidden),
                              targetStillCurrent), path);
}

std::vector<FsEntry> SyncHttpClient::FsStatBatch(const SyncCredentials& credentials, std::string_view root,
                                                 const std::vector<std::string>& paths,
                                                 const std::function<bool()>& targetStillCurrent) {
    return ParseFsStatBatch(Browse(credentials, "stat-batch", MakeFsStatBatchRequest(root, paths),
                                   targetStillCurrent), paths);
}

FsEntry SyncHttpClient::FsMkdir(const SyncCredentials& credentials, std::string_view root,
                                std::string_view path, const std::function<bool()>& targetStillCurrent) {
    return ParseFsMkdir(Browse(credentials, "mkdir", MakeFsMkdirRequest(root, path), targetStillCurrent), path);
}

SunshinePairResponse SyncHttpClient::SubmitSunshinePin(
    const SyncCredentials& credentials,
    const std::string& pin,
    const std::string& clientName) {
    SunshinePairRequest req{pin, clientName};
    TlsContext tls(CertPinning::Pinned(credentials.cert_sha256));
    const auto response = Perform(credentials.Target(), tls, "POST", "/api/v1/sunshine/pair",
                                  credentials.token, "application/json",
                                  Bytes(ToJson(req).dump()));
    CheckStatus(response);
    return SunshinePairResponseFromJson(nlohmann::json::parse(Text(response.body)));
}

BlobUploadResponse SyncHttpClient::UploadBlob(const SyncCredentials& credentials,
                                              const std::vector<std::byte>& bytes,
                                              const std::string& mime,
                                              const std::string& sha256) {
    if (bytes.empty() || bytes.size() > kMaxImageBytes) {
        throw SyncError("CLIPBOARD_PAYLOAD_TOO_LARGE", "Clipboard image exceeds 10 MiB or is empty.");
    }
    if ((mime != "image/png" && mime != "image/jpeg") ||
        Sha256::Hex(std::span(bytes.data(), bytes.size())) != sha256) {
        throw SyncError("CLIPBOARD_HASH_MISMATCH", "Clipboard image digest or MIME is invalid.");
    }
    TlsContext tls(CertPinning::Pinned(credentials.cert_sha256));
    const auto response = Perform(credentials.Target(), tls, "POST", "/api/v1/blobs",
                                  credentials.token, mime, bytes, {{"X-Content-SHA256", sha256}});
    CheckStatus(response);
    return BlobUploadResponseFromJson(nlohmann::json::parse(Text(response.body)));
}

std::vector<std::byte> SyncHttpClient::DownloadBlob(const SyncCredentials& credentials,
                                                    const std::string& fileUrl,
                                                    const std::string& expectedSha256,
                                                    const std::string& expectedMime) {
    TlsContext tls(CertPinning::Pinned(credentials.cert_sha256));
    const auto response = Perform(credentials.Target(), tls, "GET", fileUrl,
                                  credentials.token, "", {});
    CheckStatus(response);
    if (response.body.empty() || response.body.size() > kMaxImageBytes) {
        throw SyncError("CLIPBOARD_PAYLOAD_TOO_LARGE", "Downloaded image exceeds 10 MiB or is empty.");
    }
    if (response.contentType != expectedMime ||
        Sha256::Hex(std::span(response.body.data(), response.body.size())) != expectedSha256) {
        throw SyncError("CLIPBOARD_HASH_MISMATCH", "Downloaded image failed MIME or SHA-256 validation.");
    }
    return response.body;
}

FileUploadResponse SyncHttpClient::UploadFile(const SyncCredentials& credentials,
                                              const std::filesystem::path& file,
                                              const Progress& progress) {
    std::error_code ec;
    const auto fileSize = std::filesystem::file_size(file, ec);
    if (ec || !std::filesystem::is_regular_file(file)) {
        throw SyncError("FILE_IO_ERROR", "Upload source is not a readable regular file.", 0, true);
    }
    if (fileSize > kMaxFileBytes) {
        throw SyncError("FILE_TOO_LARGE", "Upload file exceeds the 4 GiB protocol limit.");
    }
    std::ifstream input(file, std::ios::binary);
    if (!input) throw SyncError("FILE_IO_ERROR", "Unable to open upload source.", 0, true);
    Sha256 hash;
    std::array<char, 64 * 1024> buffer{};
    while (input) {
        input.read(buffer.data(), buffer.size());
        const auto count = input.gcount();
        if (count > 0) {
            hash.Update(std::as_bytes(std::span(buffer.data(), static_cast<std::size_t>(count))));
        }
    }
    if (!input.eof()) throw SyncError("FILE_IO_ERROR", "Failed while hashing upload source.", 0, true);
    const auto digest = hash.FinalHex();
    input.clear();
    input.seekg(0);
    if (!input) throw SyncError("FILE_IO_ERROR", "Unable to rewind upload source.", 0, true);

    MultipartBuilder multipart(FilenameUtf8(file), fileSize);
    MultipartStream multipartStream(multipart, input);
    TlsContext tls(CertPinning::Pinned(credentials.cert_sha256));
    try {
        auto connection = ConnectNegotiated(io_, tls, credentials.Target());
        auto& stream = *connection;

        http::request<http::buffer_body> request;
        request.version(11);
        request.method(http::verb::post);
        request.target("/api/v1/files/upload");
        request.set(http::field::host, credentials.Target().HostHeader());
        request.set("X-SunDeck-Generation", "2");
        request.set(http::field::user_agent, "SunDeck-Windows/0.1.0");
        request.set(http::field::authorization, "Bearer " + credentials.token);
        request.set(http::field::content_type, multipart.contentType());
        request.set("X-File-Name", MultipartBuilder::PercentEncodeFilename(FilenameUtf8(file)));
        request.set("X-File-SHA256", digest);
        request.set("X-File-Size", std::to_string(fileSize));
        request.content_length(multipart.contentLength());
        request.body().data = nullptr;
        request.body().size = 0;
        request.body().more = true;

        http::request_serializer<http::buffer_body> serializer{request};
        http::write_header(stream, serializer);
        std::uint64_t sent = 0;
        while (!serializer.is_done()) {
            const auto count = multipartStream.ReadSome(buffer);
            request.body().data = buffer.data();
            request.body().size = count;
            request.body().more = !multipartStream.done();
            boost::system::error_code writeError;
            http::write(stream, serializer, writeError);
            if (writeError && writeError != http::error::need_buffer) {
                throw boost::system::system_error(writeError);
            }
            sent += count;
            if (progress) {
                const auto fileSent = sent <= multipart.header().size() ? 0ULL :
                    std::min<std::uint64_t>(fileSize, sent - multipart.header().size());
                progress(fileSent, fileSize);
            }
        }

        beast::flat_buffer readBuffer;
        http::response<http::dynamic_body> response;
        http::read(stream, readBuffer, response);
        HttpResponse result;
        result.status = response.result_int();
        result.contentType = std::string(response[http::field::content_type]);
        result.body = Bytes(beast::buffers_to_string(response.body().data()));
        CheckStatus(result);
        auto parsed = FileUploadResponseFromJson(nlohmann::json::parse(Text(result.body)));
        if (parsed.sha256 != digest || parsed.size_bytes != fileSize) {
            throw SyncError("FILE_HASH_MISMATCH", "Server upload confirmation does not match the local file.");
        }
        return parsed;
    } catch (const SyncError&) {
        throw;
    } catch (const std::exception& error) {
        if (tls.fingerprintMismatch()) {
            throw SyncError(std::string(kFingerprintMismatchError),
                            "Server certificate fingerprint changed during upload.");
        }
        ThrowTransport(error.what());
    }
}

FileDownloadCommitResult SyncHttpClient::DownloadFile(
    const SyncCredentials& credentials,
    const FileOffer& offer,
    const std::filesystem::path& destinationDir,
    const Progress& progress,
    const std::atomic<bool>* cancelFlag,
    const DiskFreeSpaceProbe& diskProbe) {
    static const std::regex kDownloadPathRegex(
        "^/api/v1/files/download/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$");
    if (!std::regex_match(offer.download_url, kDownloadPathRegex)) {
        throw SyncError("PROTO_BAD_REQUEST", "Invalid or unsafe download_url in file_offer.");
    }
    if (offer.size_bytes > kMaxFileBytes) {
        throw SyncError("FILE_TOO_LARGE", "Offered file exceeds the 4 GiB protocol limit.");
    }

    const auto sanitizedName = SanitizeWindowsFilename(offer.file_name);
    EnsureSufficientDiskSpace(destinationDir, offer.size_bytes, diskProbe);

    TlsContext tls(CertPinning::Pinned(credentials.cert_sha256));
    try {
        auto connection = ConnectNegotiated(io_, tls, credentials.Target());
        auto& stream = *connection;

        http::request<http::empty_body> request{http::verb::get, offer.download_url, 11};
        request.set(http::field::host, credentials.Target().HostHeader());
        request.set("X-SunDeck-Generation", "2");
        request.set(http::field::user_agent, "SunDeck-Windows/0.1.0");
        request.set(http::field::authorization, "Bearer " + credentials.token);
        request.set(http::field::connection, "close");
        http::write(stream, request);

        beast::flat_buffer readBuffer;
        http::response_parser<http::buffer_body> headerParser;
        headerParser.body_limit(kMaxFileBytes + 65536);
        http::read_header(stream, readBuffer, headerParser);

        const unsigned int status = headerParser.get().result_int();
        if (status >= 300 && status < 400) {
            throw SyncError("PROTO_BAD_REQUEST", "HTTP redirects are forbidden on file downloads.", status, false);
        }
        if (status < 200 || status >= 300) {
            std::string errorBody;
            std::array<char, 8192> errBuf{};
            while (!headerParser.is_done() && errorBody.size() < 65536) {
                headerParser.get().body().data = errBuf.data();
                headerParser.get().body().size = errBuf.size();
                boost::system::error_code readErr;
                http::read_some(stream, readBuffer, headerParser, readErr);
                const std::size_t got = errBuf.size() - headerParser.get().body().size;
                if (got > 0) errorBody.append(errBuf.data(), got);
                if (readErr && readErr != http::error::need_buffer) break;
            }
            HttpResponse errResp;
            errResp.status = status;
            errResp.body = Bytes(errorBody);
            CheckStatus(errResp);
            throw SyncError("PROTO_BAD_REQUEST", "Download failed with HTTP status " + std::to_string(status), status, false);
        }

        if (headerParser.content_length().has_value() && *headerParser.content_length() != offer.size_bytes) {
            throw SyncError("FILE_HASH_MISMATCH",
                            "Download Content-Length does not match file_offer size.", 422, true);
        }

        StreamingFileDownloadWriter writer(destinationDir, offer.transfer_id, sanitizedName);
        if (progress) {
            progress(0, offer.size_bytes);
        }

        std::array<std::byte, 64 * 1024> chunk{};
        while (!headerParser.is_done()) {
            if (cancelFlag != nullptr && cancelFlag->load()) {
                writer.Abort();
                throw SyncError("FILE_OFFER_CANCELLED", "File download cancelled.", 0, false);
            }
            headerParser.get().body().data = chunk.data();
            headerParser.get().body().size = chunk.size();
            boost::system::error_code readErr;
            http::read_some(stream, readBuffer, headerParser, readErr);
            const std::size_t received = chunk.size() - headerParser.get().body().size;
            if (received > 0) {
                if (writer.bytesWritten() + received > offer.size_bytes) {
                    writer.Abort();
                    throw SyncError("FILE_HASH_MISMATCH",
                                    "Downloaded stream exceeded declared file_offer size.", 422, true);
                }
                writer.WriteChunk(std::span<const std::byte>(chunk.data(), received));
                if (progress) {
                    progress(writer.bytesWritten(), offer.size_bytes);
                }
            }
            if (readErr && readErr != http::error::need_buffer && readErr != http::error::end_of_stream) {
                throw boost::system::system_error(readErr);
            }
            if (readErr == http::error::end_of_stream && !headerParser.is_done()) {
                throw SyncError("NETWORK_UNAVAILABLE", "Download stream ended prematurely.", 0, true);
            }
        }

        auto committed = writer.Commit(offer.size_bytes, offer.sha256);
        return committed;
    } catch (const SyncError&) {
        throw;
    } catch (const std::exception& error) {
        if (tls.fingerprintMismatch()) {
            throw SyncError(std::string(kFingerprintMismatchError),
                            "Server certificate fingerprint changed during download.");
        }
        ThrowTransport(error.what());
    }
}


namespace {

constexpr std::size_t kTransferChunkBytes = 64 * 1024;
constexpr std::size_t kMaxTransferReply = 64 * 1024;

template<class Start>
boost::system::error_code TransferStep(asio::io_context& io, sslStream& stream,
                                       const TransferControl& control, Start start) {
    control.Checkpoint();
    bool finished = false;
    boost::system::error_code result;
    std::exception_ptr cancelled;
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(15);
    io.restart();
    start([&](boost::system::error_code error, std::size_t) {
        result = error;
        finished = true;
    });
    bool timedOut = false;
    while (!finished) {
        io.run_for(std::chrono::milliseconds(80));
        if (finished) break;
        try {
            control.Checkpoint();
        } catch (...) {
            cancelled = std::current_exception();
        }
        timedOut = std::chrono::steady_clock::now() >= deadline;
        if (cancelled || timedOut) {
            boost::system::error_code ignored;
            stream.next_layer().close(ignored);
            io.run();
            break;
        }
    }
    if (cancelled) std::rethrow_exception(cancelled);
    control.Checkpoint();
    return timedOut ? boost::system::error_code(asio::error::timed_out) : result;
}

void RequireTransferStep(boost::system::error_code error) {
    if (error) throw boost::system::system_error(error);
}

template<class Body>
http::request<Body> TransferRequest(const SyncCredentials& credentials,
                                    std::string_view path, std::string_view contentType) {
    http::request<Body> request{http::verb::post, path, 11};
    request.set(http::field::host, credentials.Target().HostHeader());
    request.set("X-SunDeck-Generation", "2");
    request.set(http::field::user_agent, "SunDeck-Windows/0.1.0");
    request.set(http::field::authorization, "Bearer " + credentials.token);
    request.set(http::field::content_type, contentType);
    request.keep_alive(false);
    return request;
}

[[noreturn]] void TransferTransportFailure(const TlsContext& tls) {
    if (tls.fingerprintMismatch())
        throw SyncError(std::string(kFingerprintMismatchError),
                        "The Mac certificate does not match the pinned identity.");
    ThrowTransport("The file transfer connection ended or timed out.");
}

bool ValidBinaryTransfer(const http::response_parser<http::buffer_body>& parser, std::uint64_t expected) {
    const auto& response = parser.get();
    return response.result() == http::status::ok && response.count(http::field::content_type) == 1 &&
        response[http::field::content_type] == "application/octet-stream" &&
        response.count(http::field::content_length) == 1 && parser.content_length() == expected &&
        !response.count(http::field::transfer_encoding) && !response.count(http::field::content_encoding);
}

}  // namespace

FsTransferReceipt SyncHttpClient::FsUpload(const SyncCredentials& credentials, const FsUploadRequest& request,
                                           const std::filesystem::path& source, const TransferControl& control,
                                           std::string_view localRevision) {
    // Validate selection and negotiated length before opening or hashing the source.
    constexpr auto emptySha256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
    (void)MakeFsUploadMetadata(request, emptySha256);
    control.Checkpoint();
    FsUploadFile input(source, request.sizeBytes, localRevision);
    std::array<std::byte, kTransferChunkBytes> buffer{};
    const auto read = [&](std::uint64_t remaining) {
        const auto count = static_cast<std::size_t>(std::min<std::uint64_t>(remaining, buffer.size()));
        auto chunk = std::span(buffer).first(count);
        control.Checkpoint();
        input.Read(chunk);
        return chunk;
    };

    Sha256 preparing;
    for (std::uint64_t remaining = request.sizeBytes; remaining > 0;) {
        const auto chunk = read(remaining);
        preparing.Update(chunk);
        remaining -= chunk.size();
    }
    input.CheckUnchanged();
    input.Rewind();
    const auto digest = preparing.FinalHex();
    auto metadata = MakeFsUploadMetadata(request, digest);
    control.Checkpoint();

    TlsContext tls(CertPinning::Pinned(credentials.cert_sha256));
    try {
        auto connection = ConnectNegotiated(io_, tls, credentials.Target());
        auto& stream = *connection;
        auto message = TransferRequest<http::empty_body>(credentials, "/api/v1/fs/upload", "application/octet-stream");
        message.set("X-SunDeck-Metadata", metadata);
        if (request.requireAbsent) message.set("X-SunDeck-Require-Absent", "1");
        message.content_length(request.sizeBytes);
        http::request_serializer<http::empty_body> header{message};

        input.CheckUnchanged();
        // A zero-byte upload starts at its request head. Nonempty files start at the first body chunk.
        if (request.sizeBytes == 0) control.BeginStream();
        RequireTransferStep(TransferStep(io_, stream, control, [&](auto done) {
            http::async_write_header(stream, header, done);
        }));

        Sha256 sending;
        std::uint64_t sent = 0;
        boost::system::error_code writeError;
        while (sent < request.sizeBytes) {
            const auto chunk = read(request.sizeBytes - sent);
            input.CheckUnchanged();
            sending.Update(chunk);
            if (chunk.size() == request.sizeBytes - sent && sending.FinalHex() != digest)
                throw SyncError("FS_SOURCE_CHANGED", "The upload source changed while it was being sent.", 409);
            if (sent == 0) control.BeginStream();
            writeError = TransferStep(io_, stream, control, [&](auto done) {
                asio::async_write(stream, asio::buffer(chunk.data(), chunk.size()), done);
            });
            if (writeError) break;
            sent += chunk.size();
            control.Progress(sent);
        }

        // If the host rejected the request head, its bounded error may already be waiting for us.
        beast::flat_buffer replyBuffer(kMaxTransferReply);
        http::response_parser<http::string_body> parser;
        parser.header_limit(32768);
        parser.body_limit(kMaxTransferReply);
        RequireTransferStep(TransferStep(io_, stream, control, [&](auto done) {
            http::async_read(stream, replyBuffer, parser, done);
        }));
        const auto& reply = parser.get();
        CheckStatus({reply.result_int(), {}, Bytes(reply.body())});
        RequireTransferStep(writeError);
        if (sent != request.sizeBytes)
            throw SyncError("PROTO_BAD_REQUEST", "The host acknowledged an incomplete upload.");
        auto receipt = ParseFsUploadReceipt(reply.body(), request);
        control.Commit([] {});
        return receipt;
    } catch (const boost::system::system_error&) {
        TransferTransportFailure(tls);
    }
}

std::filesystem::path SyncHttpClient::FsDownload(
    const SyncCredentials& credentials, const FsDownloadRequest& request,
    const std::filesystem::path& destinationDir, const TransferControl& control,
    const DiskFreeSpaceProbe& diskProbe) {
    auto payload = MakeFsDownloadRequest(request);
    if (request.conflict == TransferConflict::Overwrite)
        throw SyncError("FS_CONFLICT", "This local filesystem has no verified conditional replacement operation.", 409);
    control.Checkpoint();
    const auto slash = request.path.rfind('/');
    const auto filename = slash == std::string::npos ? std::string_view(request.path)
                                                     : std::string_view(request.path).substr(slash + 1);
    FsDownloadFile writer(destinationDir, filename, request.sizeBytes, diskProbe);

    TlsContext tls(CertPinning::Pinned(credentials.cert_sha256));
    try {
        auto connection = ConnectNegotiated(io_, tls, credentials.Target());
        auto& stream = *connection;
        auto message = TransferRequest<http::string_body>(credentials, "/api/v1/fs/download", "application/json");
        message.body() = std::move(payload);
        message.prepare_payload();
        RequireTransferStep(TransferStep(io_, stream, control, [&](auto done) {
            http::async_write(stream, message, done);
        }));

        beast::flat_buffer replyBuffer(kTransferChunkBytes);
        http::response_parser<http::buffer_body> parser;
        parser.body_limit(std::max<std::uint64_t>(request.sizeBytes, kMaxTransferReply));
        RequireTransferStep(TransferStep(io_, stream, control, [&](auto done) {
            http::async_read_header(stream, replyBuffer, parser, done);
        }));

        std::array<std::byte, kTransferChunkBytes> buffer{};
        const auto readChunk = [&]() -> std::span<const std::byte> {
            parser.get().body().data = buffer.data();
            parser.get().body().size = buffer.size();
            const auto error = TransferStep(io_, stream, control, [&](auto done) {
                http::async_read_some(stream, replyBuffer, parser, done);
            });
            if (error != http::error::need_buffer) RequireTransferStep(error);
            return std::span(buffer).first(buffer.size() - parser.get().body().size);
        };
        const auto status = parser.get().result_int();
        if (status < 200 || status >= 300) {
            std::string errorBody;
            while (!parser.is_done() && errorBody.size() < kMaxTransferReply) {
                const auto chunk = readChunk();
                errorBody.append(reinterpret_cast<const char*>(chunk.data()),
                                 std::min(chunk.size(), kMaxTransferReply - errorBody.size()));
            }
            CheckStatus({status, {}, Bytes(errorBody)});
        }
        if (!ValidBinaryTransfer(parser, request.sizeBytes))
            throw SyncError("PROTO_BAD_REQUEST", "The download response does not match the selected file.");
        control.BeginStream();
        std::uint64_t received = 0;
        while (!parser.is_done()) {
            const auto chunk = readChunk();
            writer.Write(chunk);
            received += chunk.size();
            control.Progress(received);
        }
        if (replyBuffer.size() != 0)
            throw SyncError("PROTO_BAD_REQUEST", "The download exceeded its declared Content-Length.");
        std::filesystem::path result;
        control.Commit([&] { result = writer.Commit(request.requireAbsent); });
        return result;
    } catch (const boost::system::system_error&) {
        TransferTransportFailure(tls);
    }
}

}  // namespace sundeck::sync
