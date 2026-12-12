#include "sync/FileBrowseProtocol.hpp"

#include <algorithm>
#include <regex>
#include <unordered_set>

#include "sync/SafeJson.hpp"
#include "sync/SyncError.hpp"

namespace sundeck::sync {
namespace {

using Json = nlohmann::json;

[[noreturn]] void InvalidReply() {
    throw SyncError("PROTO_BAD_REQUEST", "Invalid file browser response.");
}

[[noreturn]] void InvalidRequest() {
    throw SyncError("PROTO_BAD_REQUEST", "Invalid file browser request.");
}

Json Parse(std::string_view body) {
    std::vector<std::unordered_set<std::string>> objects;
    auto result = Json::parse(body.begin(), body.end(), [&](int depth, auto event, auto& value) {
        if (depth > 8) InvalidReply();
        switch (event) {
            case Json::parse_event_t::object_start: objects.emplace_back(); break;
            case Json::parse_event_t::object_end: objects.pop_back(); break;
            case Json::parse_event_t::key:
                if (!objects.back().insert(value.template get<std::string>()).second) InvalidReply();
                break;
            default: break;
        }
        return true;
    }, false);
    if (result.is_discarded()) InvalidReply();
    return result;
}

bool ExactKeys(const Json& object, std::initializer_list<std::string_view> keys) {
    return object.is_object() && object.size() == keys.size() &&
        std::ranges::all_of(keys, [&](auto key) { return object.contains(key); });
}

std::uint64_t ReadNonnegative(const Json& json, std::string_view key) {
    const auto value = JsonInt64(json, key, -1);
    if (value < 0) InvalidReply();
    return static_cast<std::uint64_t>(value);
}

FsEntry ReadEntry(const Json& item) {
    if (!ExactKeys(item, {"path", "kind", "size_bytes", "modified_at", "revision"})) InvalidReply();
    auto path = JsonString(item, "path");
    auto revision = JsonString(item, "revision");
    auto kind = JsonString(item, "kind");
    if (!IsFsPath(path) || !IsFsText(revision, 128) || (kind != "file" && kind != "directory"))
        InvalidReply();
    return {std::move(path), kind == "file" ? FsKind::File : FsKind::Directory,
            ReadNonnegative(item, "size_bytes"), ReadNonnegative(item, "modified_at"), std::move(revision)};
}

std::vector<FsEntry> ReadEntries(std::string_view body, std::size_t limit) {
    const auto json = Parse(body);
    if (!ExactKeys(json, {"entries"}) || !json["entries"].is_array() || json["entries"].size() > limit)
        InvalidReply();
    std::vector<FsEntry> entries;
    entries.reserve(json["entries"].size());
    for (const auto& item : json["entries"]) entries.push_back(ReadEntry(item));
    return entries;
}

}  // namespace

bool IsFsText(std::string_view text, std::size_t maxScalars) {
    if (text.empty()) return false;
    std::size_t count = 0;
    for (std::size_t i = 0; i < text.size();) {
        if (++count > maxScalars) return false;
        const auto lead = static_cast<unsigned char>(text[i++]);
        if (lead < 0x80) continue;
        const int tail = lead < 0xe0 ? 1 : lead < 0xf0 ? 2 : 3;
        if (lead < 0xc2 || lead > 0xf4 || static_cast<std::size_t>(tail) > text.size() - i) return false;
        constexpr unsigned mask[] = {0, 0x1f, 0x0f, 0x07};
        constexpr unsigned minimum[] = {0, 0x80, 0x800, 0x10000};
        unsigned scalar = lead & mask[tail];
        for (int j = 0; j < tail; ++j) {
            const auto next = static_cast<unsigned char>(text[i++]);
            if ((next & 0xc0) != 0x80) return false;
            scalar = (scalar << 6) | (next & 0x3f);
        }
        if (scalar < minimum[tail] || scalar > 0x10ffff || (scalar >= 0xd800 && scalar <= 0xdfff)) return false;
    }
    return true;
}

bool IsFsUuid(std::string_view value) {
    static const std::regex pattern(
        "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$");
    return std::regex_match(value.begin(), value.end(), pattern);
}

bool IsFsPath(std::string_view path) {
    if (!IsFsText(path, 4096) || path.ends_with('/') ||
        std::ranges::any_of(path, [](unsigned char c) { return c < 0x20 || c == '\\'; })) return false;
    while (!path.empty()) {
        const auto slash = path.find('/');
        const auto component = path.substr(0, slash);
        if (component.empty() || component == "." || component == "..") return false;
        if (slash == std::string_view::npos) return true;
        path.remove_prefix(slash + 1);
    }
    return false;
}

std::vector<FsRoot> ParseFsRoots(std::string_view body) {
    const auto json = Parse(body);
    if (!ExactKeys(json, {"roots"}) || !json["roots"].is_array() || json["roots"].size() > 1)
        InvalidReply();
    if (json["roots"].empty()) return {};
    const auto& item = json["roots"].front();
    if (!ExactKeys(item, {"root_id", "name"})) InvalidReply();
    auto id = JsonString(item, "root_id");
    auto name = JsonString(item, "name");
    if (!IsFsUuid(id) || !IsFsText(name, 255)) InvalidReply();
    return {{std::move(id), std::move(name)}};
}

std::string MakeFsListRequest(std::string_view root, std::string_view path, bool showHidden) {
    if (!IsFsUuid(root) || (!path.empty() && !IsFsPath(path))) InvalidRequest();
    return Json{{"root_id", root}, {"path", path}, {"show_hidden", showHidden}}.dump();
}

std::string MakeFsMkdirRequest(std::string_view root, std::string_view path) {
    if (!IsFsUuid(root) || !IsFsPath(path)) InvalidRequest();
    return Json{{"root_id", root}, {"path", path}}.dump();
}

std::string MakeFsStatBatchRequest(std::string_view root, const std::vector<std::string>& paths) {
    if (!IsFsUuid(root) || paths.empty() || paths.size() > 128) InvalidRequest();
    std::unordered_set<std::string_view> seen;
    for (const auto& path : paths) {
        if (!IsFsPath(path) || !seen.insert(path).second) InvalidRequest();
    }
    return Json{{"root_id", root}, {"paths", paths}}.dump();
}

std::vector<FsEntry> ParseFsList(std::string_view body, std::string_view parent) {
    auto entries = ReadEntries(body, 4096);
    std::unordered_set<std::string_view> seen;
    for (const auto& entry : entries) {
        const auto slash = entry.path.rfind('/');
        const auto prefix = slash == std::string::npos ? std::string_view{} : std::string_view(entry.path).substr(0, slash);
        if (prefix != parent || !seen.insert(entry.path).second) InvalidReply();
    }
    return entries;
}

std::vector<FsEntry> ParseFsStatBatch(std::string_view body, const std::vector<std::string>& paths) {
    auto entries = ReadEntries(body, 128);
    if (!std::ranges::equal(entries, paths, {}, &FsEntry::path)) InvalidReply();
    return entries;
}

FsEntry ParseFsMkdir(std::string_view body, std::string_view path) {
    auto entry = ReadEntry(Parse(body));
    if (entry.kind != FsKind::Directory || entry.path != path) InvalidReply();
    return entry;
}

}  // namespace sundeck::sync
