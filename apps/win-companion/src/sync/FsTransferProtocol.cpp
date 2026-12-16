#include "sync/FsTransferProtocol.hpp"

#include <algorithm>
#include <regex>
#include <unordered_set>

#include <nlohmann/json.hpp>
#include <openssl/evp.h>

#include "sync/SyncError.hpp"

namespace sundeck::sync {
namespace {

using Json = nlohmann::json;

[[noreturn]] void InvalidTransfer() {
    throw SyncError("PROTO_BAD_REQUEST", "Invalid file transfer request or response.");
}

bool IsIdentifier(std::string_view id) {
    static const std::regex uuid(
        "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$");
    return std::regex_match(id.begin(), id.end(), uuid);
}

bool IsTransferPath(std::string_view path) {
    const auto scalars = std::ranges::count_if(path, [](unsigned char byte) { return (byte & 0xc0) != 0x80; });
    if (path.empty() || path.ends_with('/') || scalars > 4096 ||
        std::ranges::any_of(path, [](unsigned char byte) { return byte < 0x20 || byte == '\\'; })) return false;
    while (!path.empty()) {
        const auto slash = path.find('/');
        const auto component = path.substr(0, slash);
        if (component.empty() || component == "." || component == "..") return false;
        if (slash == path.npos) return true;
        path.remove_prefix(slash + 1);
    }
    return false;
}

std::string Dump(const Json& body) {
    try {
        return body.dump();
    } catch (const Json::exception&) {
        InvalidTransfer();
    }
}

void Validate(std::string_view root, std::string_view path, std::uint64_t size, std::uint64_t limit) {
    if (!IsIdentifier(root) || !IsTransferPath(path)) InvalidTransfer();
    if (size > std::min<std::uint64_t>(4294967296ULL, limit))
        throw SyncError("FILE_TOO_LARGE", "File exceeds the negotiated size limit.");
}

std::string_view Parent(std::string_view path) {
    const auto slash = path.rfind('/');
    return slash == path.npos ? std::string_view{} : path.substr(0, slash);
}

bool Digest(std::string_view value) {
    return value.size() == 64 && std::ranges::all_of(value, [](char ch) {
        return ('0' <= ch && ch <= '9') || ('a' <= ch && ch <= 'f');
    });
}

}  // namespace

std::string MakeFsUploadMetadata(const FsUploadRequest& request, std::string_view digest) {
    Validate(request.rootId, request.path, request.sizeBytes, request.maxBytes);
    const bool overwrite = request.conflict == TransferConflict::Overwrite;
    if (!IsIdentifier(request.transferId) || !Digest(digest) ||
        (overwrite ? request.overwriteRevision.empty() || request.overwriteRevision.size() > 128 :
                     !request.overwriteRevision.empty())) InvalidTransfer();
    Json metadata{{"root_id", request.rootId}, {"path", request.path}, {"transfer_id", request.transferId},
                  {"size_bytes", request.sizeBytes}, {"sha256", digest},
                  {"conflict", overwrite ? "overwrite" : "keep_both"}};
    if (overwrite) metadata["revision"] = request.overwriteRevision;
    const auto raw = Dump(metadata);
    std::string result((raw.size() + 2) / 3 * 4 + 1, '\0');
    const auto length = EVP_EncodeBlock(reinterpret_cast<unsigned char*>(result.data()),
        reinterpret_cast<const unsigned char*>(raw.data()), static_cast<int>(raw.size()));
    if (length < 0) InvalidTransfer();
    result.resize(static_cast<std::size_t>(length));
    std::ranges::replace(result, '+', '-');
    std::ranges::replace(result, '/', '_');
    while (result.ends_with('=')) result.pop_back();
    if (result.size() > 16384) InvalidTransfer();
    return result;
}

std::string MakeFsDownloadRequest(const FsDownloadRequest& request) {
    Validate(request.rootId, request.path, request.sizeBytes, request.maxBytes);
    if (request.revision.empty() || request.revision.size() > 128) InvalidTransfer();
    return Dump({{"root_id", request.rootId}, {"path", request.path}, {"revision", request.revision}});
}

FsTransferReceipt ParseFsUploadReceipt(std::string_view body, const FsUploadRequest& request) {
    std::unordered_set<std::string> keys;
    auto receipt = Json::parse(body.begin(), body.end(), [&](int depth, Json::parse_event_t event, Json& value) {
        if (depth > 1) InvalidTransfer();
        if (event == Json::parse_event_t::key && !keys.insert(value.get<std::string>()).second) InvalidTransfer();
        return true;
    }, false);
    if (!receipt.is_object() || receipt.size() != 3 || !receipt.contains("transfer_id") ||
        !receipt.contains("path") || !receipt.contains("status") || receipt["transfer_id"] != request.transferId ||
        receipt["status"] != "completed" || !receipt["path"].is_string()) InvalidTransfer();
    auto path = receipt["path"].get<std::string>();
    if (!IsTransferPath(path) || Parent(path) != Parent(request.path) ||
        ((request.requireAbsent || request.conflict == TransferConflict::Overwrite) && path != request.path))
        InvalidTransfer();
    return {request.transferId, std::move(path)};
}

}  // namespace sundeck::sync
