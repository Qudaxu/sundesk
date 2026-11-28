// KeymapConfig.cpp — implementation notes.
//
// All validation mirrors packages/protocol-schemas/keymap.schema.json exactly:
//   - top level: required [active_profile, profiles], additionalProperties=false,
//     optional [switch_hotkey, pause_hotkey]
//   - profile: required [id, name, intercept_system_keys, single_key_map,
//     combo_rewrites], additionalProperties=false, mode optional enum
//   - combo: required [trigger_modifiers, trigger_keys, output_modifiers],
//     additionalProperties=false, minItems 1 on the arrays, optional output_key
//   - VirtualKeyToken: ^(VK_[A-Z0-9_]+|[A-Z0-9]|Tab|Space|Return|Escape|Backspace)$
//     and additionally every token must resolve to a known virtual key.

#include "keymap/KeymapConfig.hpp"

#include <array>
#include <fstream>
#include <system_error>
#include <utility>

namespace sundeck::keymap {

namespace {

constexpr std::string_view kModeUuOffice = "uu_office";
constexpr std::string_view kModeMacPhysical = "mac_physical";
constexpr std::string_view kModeBypass = "bypass";
constexpr std::string_view kModeCustom = "custom";

// ---- Token table -------------------------------------------------------------
//
// Canonical "VK_*" names accepted by the schema pattern. Kept as a sorted-by-vk
// static table; lookups are linear over ~70 entries which is far from any hot
// path (config load/validate only).
struct NamedVk {
    std::uint16_t vk;
    std::string_view vkToken;   // canonical "VK_..." token
    std::string_view nameToken; // schema friendly name or "" (digits/letters handled separately)
};

constexpr std::array<NamedVk, 52> kNamedVks = {{
    {kVkCancel, "VK_CANCEL", "Cancel"},
    {kVkBack, "VK_BACK", "Backspace"},
    {kVkTab, "VK_TAB", "Tab"},
    {kVkReturn, "VK_RETURN", "Return"},
    {kVkShift, "VK_SHIFT", ""},
    {kVkControl, "VK_CONTROL", ""},
    {kVkMenu, "VK_MENU", ""},
    {kVkCapital, "VK_CAPITAL", ""},
    {kVkEscape, "VK_ESCAPE", "Escape"},
    {kVkSnapshot, "VK_SNAPSHOT", ""},
    {kVkSpace, "VK_SPACE", "Space"},
    {kVkPrior, "VK_PRIOR", ""},
    {kVkNext, "VK_NEXT", ""},
    {kVkEnd, "VK_END", ""},
    {kVkHome, "VK_HOME", ""},
    {kVkLeft, "VK_LEFT", ""},
    {kVkUp, "VK_UP", ""},
    {kVkRight, "VK_RIGHT", ""},
    {kVkDown, "VK_DOWN", ""},
    {kVkInsert, "VK_INSERT", ""},
    {kVkDelete, "VK_DELETE", ""},
    {kVkLwin, "VK_LWIN", ""},
    {kVkRwin, "VK_RWIN", ""},
    {kVkApps, "VK_APPS", ""},
    {kVkSleep, "VK_SLEEP", ""},
    {kVkMultiply, "VK_MULTIPLY", ""},
    {kVkAdd, "VK_ADD", ""},
    {kVkSeparator, "VK_SEPARATOR", ""},
    {kVkSubtract, "VK_SUBTRACT", ""},
    {kVkDecimal, "VK_DECIMAL", ""},
    {kVkDivide, "VK_DIVIDE", ""},
    {kVkNumlock, "VK_NUMLOCK", ""},
    {kVkScroll, "VK_SCROLL", ""},
    {kVkLshift, "VK_LSHIFT", ""},
    {kVkRshift, "VK_RSHIFT", ""},
    {kVkLcontrol, "VK_LCONTROL", ""},
    {kVkRcontrol, "VK_RCONTROL", ""},
    {kVkLmenu, "VK_LMENU", ""},
    {kVkRmenu, "VK_RMENU", ""},
    {kVkF1, "VK_F1", ""},
    {kVkF2, "VK_F2", ""},
    {kVkF3, "VK_F3", ""},
    {kVkF4, "VK_F4", ""},
    {kVkF5, "VK_F5", ""},
    {kVkF6, "VK_F6", ""},
    {kVkF7, "VK_F7", ""},
    {kVkF8, "VK_F8", ""},
    {kVkF9, "VK_F9", ""},
    {kVkF10, "VK_F10", ""},
    {kVkF11, "VK_F11", ""},
    {kVkF12, "VK_F12", ""},
}};

}  // namespace

std::optional<std::uint16_t> ParseVkToken(std::string_view token) {
    if (token.empty() || token.size() > 16) {
        return std::nullopt;
    }
    // Single letter / digit ("A".."Z", "0".."9").
    if (token.size() == 1) {
        const char c = token[0];
        if (c >= 'A' && c <= 'Z') return static_cast<std::uint16_t>(c);
        if (c >= '0' && c <= '9') return static_cast<std::uint16_t>(c);
        return std::nullopt;
    }
    // Friendly names from the schema token pattern.
    if (token == "Tab") return kVkTab;
    if (token == "Space") return kVkSpace;
    if (token == "Return") return kVkReturn;
    if (token == "Escape") return kVkEscape;
    if (token == "Backspace") return kVkBack;
    // "VK_[A-Z0-9_]+" — must match the pattern first, then resolve to a known key.
    if (token.size() < 4 || token.substr(0, 3) != "VK_") {
        return std::nullopt;
    }
    for (const char c : token.substr(3)) {
        const bool ok =
            (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
        if (!ok) {
            return std::nullopt;
        }
    }
    for (const auto& entry : kNamedVks) {
        if (entry.vkToken == token) {
            return entry.vk;
        }
    }
    return std::nullopt;  // syntactically valid VK_* but unknown to us — reject.
}

std::optional<std::string_view> VkTokenFor(std::uint16_t vk) {
    if (vk >= 0x30 && vk <= 0x39) {  // digits
        static constexpr std::string_view kDigits[10] = {"0", "1", "2", "3", "4",
                                                          "5", "6", "7", "8", "9"};
        return kDigits[vk - 0x30];
    }
    if (vk >= 0x41 && vk <= 0x5A) {  // letters
        static constexpr std::string_view kLetters[26] = {
            "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M",
            "N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z"};
        return kLetters[vk - 0x41];
    }
    for (const auto& entry : kNamedVks) {
        if (entry.vk == vk) {
            return entry.vkToken;
        }
    }
    return std::nullopt;
}

// ---- Mode helpers ------------------------------------------------------------

std::string_view ModeToToken(KeymapMode mode) {
    switch (mode) {
        case KeymapMode::kUuOffice: return kModeUuOffice;
        case KeymapMode::kMacPhysical: return kModeMacPhysical;
        case KeymapMode::kBypass: return kModeBypass;
        case KeymapMode::kCustom: return kModeCustom;
    }
    return kModeCustom;
}

KeymapMode ModeFromToken(std::string_view token) {
    if (token == kModeUuOffice) return KeymapMode::kUuOffice;
    if (token == kModeMacPhysical) return KeymapMode::kMacPhysical;
    if (token == kModeBypass) return KeymapMode::kBypass;
    if (token == kModeCustom) return KeymapMode::kCustom;
    throw KeymapConfigError("unknown mode '" + std::string(token) + "'");
}

// ---- Validation helpers ------------------------------------------------------

namespace {

[[noreturn]] void Reject(std::string reason) {
    throw KeymapConfigError(std::move(reason));
}

void RequireObject(const nlohmann::json& v, std::string_view where) {
    if (!v.is_object()) {
        Reject(std::string(where) + " must be an object");
    }
}

void RequireString(const nlohmann::json& v, std::string_view where) {
    if (!v.is_string()) {
        Reject(std::string(where) + " must be a string");
    }
}

void RequireBool(const nlohmann::json& v, std::string_view where) {
    if (!v.is_boolean()) {
        Reject(std::string(where) + " must be a boolean");
    }
}

[[nodiscard]] std::uint16_t RequireVkToken(const nlohmann::json& v,
                                           std::string_view where) {
    RequireString(v, where);
    const auto token = v.get<std::string>();
    const auto vk = ParseVkToken(token);
    if (!vk.has_value()) {
        Reject(std::string(where) + ": invalid VirtualKeyToken '" + token + "'");
    }
    return *vk;
}

[[nodiscard]] std::vector<std::uint16_t> RequireVkArray(const nlohmann::json& v,
                                                        std::string_view where,
                                                        std::size_t minItems) {
    if (!v.is_array()) {
        Reject(std::string(where) + " must be an array");
    }
    if (v.size() < minItems) {
        Reject(std::string(where) + " requires at least " +
               std::to_string(minItems) + " items");
    }
    std::vector<std::uint16_t> out;
    out.reserve(v.size());
    for (std::size_t i = 0; i < v.size(); ++i) {
        out.push_back(
            RequireVkToken(v[i], std::string(where) + "[" + std::to_string(i) + "]"));
    }
    return out;
}

[[nodiscard]] bool MatchesIdPattern(std::string_view id) {
    if (id.empty() || id.size() > 64) {
        return false;
    }
    for (const char c : id) {
        const bool ok = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
                        c == '_' || c == '-';
        if (!ok) {
            return false;
        }
    }
    return true;
}

void RejectUnknownKeys(const nlohmann::json& obj,
                       std::initializer_list<std::string_view> allowed,
                       std::string_view where) {
    for (const auto& [key, value] : obj.items()) {
        bool found = false;
        for (const auto& a : allowed) {
            if (key == a) {
                found = true;
                break;
            }
        }
        if (!found) {
            Reject(std::string(where) + ": unknown field '" + key + "'");
        }
    }
}

ComboRewriteRule ComboFromJson(const nlohmann::json& obj, std::size_t index) {
    const std::string where = "profiles.combo_rewrites[" + std::to_string(index) + "]";
    RequireObject(obj, where);
    RejectUnknownKeys(obj, {"trigger_modifiers", "trigger_keys", "output_modifiers",
                            "output_key"},
                      where);
    for (const char* field : {"trigger_modifiers", "trigger_keys", "output_modifiers"}) {
        if (!obj.contains(field)) {
            Reject(where + ": missing required field '" + field + "'");
        }
    }
    ComboRewriteRule rule;
    rule.triggerModifiers =
        RequireVkArray(obj.at("trigger_modifiers"), where + ".trigger_modifiers", 1);
    rule.triggerKeys =
        RequireVkArray(obj.at("trigger_keys"), where + ".trigger_keys", 1);
    rule.outputModifiers =
        RequireVkArray(obj.at("output_modifiers"), where + ".output_modifiers", 1);
    if (obj.contains("output_key")) {
        rule.outputKey = RequireVkToken(obj.at("output_key"), where + ".output_key");
    }
    return rule;
}

KeymapProfile ProfileFromJson(const nlohmann::json& obj, std::size_t index) {
    const std::string where = "profiles[" + std::to_string(index) + "]";
    RequireObject(obj, where);
    RejectUnknownKeys(obj, {"id", "name", "mode", "intercept_system_keys",
                            "single_key_map", "combo_rewrites"},
                      where);
    for (const char* field : {"id", "name", "intercept_system_keys",
                              "single_key_map", "combo_rewrites"}) {
        if (!obj.contains(field)) {
            Reject(where + ": missing required field '" + field + "'");
        }
    }

    KeymapProfile profile;
    RequireString(obj.at("id"), where + ".id");
    profile.id = obj.at("id").get<std::string>();
    if (!MatchesIdPattern(profile.id)) {
        Reject(where + ".id: must match ^[a-z0-9_-]{1,64}$");
    }

    RequireString(obj.at("name"), where + ".name");
    profile.name = obj.at("name").get<std::string>();
    if (profile.name.empty() || profile.name.size() > 128) {
        Reject(where + ".name: must be 1..128 characters");
    }

    if (obj.contains("mode")) {
        RequireString(obj.at("mode"), where + ".mode");
        profile.mode = ModeFromToken(obj.at("mode").get<std::string>());
    } else {
        profile.mode = KeymapMode::kCustom;
    }

    RequireBool(obj.at("intercept_system_keys"), where + ".intercept_system_keys");
    profile.interceptSystemKeys = obj.at("intercept_system_keys").get<bool>();

    const auto& single = obj.at("single_key_map");
    RequireObject(single, where + ".single_key_map");
    for (const auto& [key, value] : single.items()) {
        const auto from = ParseVkToken(key);
        if (!from.has_value()) {
            Reject(where + ".single_key_map: invalid key token '" + key + "'");
        }
        profile.singleKeyMap[*from] = RequireVkToken(
            value, where + ".single_key_map['" + key + "']");
    }

    const auto& combos = obj.at("combo_rewrites");
    if (!combos.is_array()) {
        Reject(where + ".combo_rewrites must be an array");
    }
    profile.comboRewrites.reserve(combos.size());
    for (std::size_t i = 0; i < combos.size(); ++i) {
        profile.comboRewrites.push_back(ComboFromJson(combos[i], i));
    }
    return profile;
}

}  // namespace

// ---- Public API --------------------------------------------------------------

const KeymapProfile* KeymapConfig::FindProfile(std::string_view id) const {
    for (const auto& p : profiles) {
        if (p.id == id) {
            return &p;
        }
    }
    return nullptr;
}

KeymapConfig ConfigFromJson(const nlohmann::json& doc) {
    RequireObject(doc, "root");
    RejectUnknownKeys(doc, {"active_profile", "switch_hotkey", "pause_hotkey",
                            "profiles"},
                      "root");
    if (!doc.contains("active_profile") || !doc.contains("profiles")) {
        Reject("root: missing required field(s) 'active_profile'/'profiles'");
    }

    KeymapConfig config;
    RequireString(doc.at("active_profile"), "active_profile");
    config.activeProfile = doc.at("active_profile").get<std::string>();
    if (!MatchesIdPattern(config.activeProfile)) {
        Reject("active_profile: must match ^[a-z0-9_-]{1,64}$");
    }

    if (doc.contains("switch_hotkey")) {
        config.switchHotkey = RequireVkArray(doc.at("switch_hotkey"), "switch_hotkey", 2);
    }
    if (doc.contains("pause_hotkey")) {
        config.pauseHotkey = RequireVkArray(doc.at("pause_hotkey"), "pause_hotkey", 2);
    }

    const auto& profiles = doc.at("profiles");
    if (!profiles.is_array() || profiles.empty()) {
        Reject("profiles: must be a non-empty array");
    }
    config.profiles.reserve(profiles.size());
    for (std::size_t i = 0; i < profiles.size(); ++i) {
        config.profiles.push_back(ProfileFromJson(profiles[i], i));
    }
    if (config.FindProfile(config.activeProfile) == nullptr) {
        Reject("active_profile '" + config.activeProfile + "' not present in profiles");
    }
    return config;
}

nlohmann::json ConfigToJson(const KeymapConfig& config) {
    nlohmann::json doc;
    doc["active_profile"] = config.activeProfile;

    auto hotkeyToJson = [](const std::optional<std::vector<std::uint16_t>>& hk) {
        nlohmann::json arr = nlohmann::json::array();
        if (hk.has_value()) {
            for (const auto vk : *hk) {
                arr.push_back(std::string(VkTokenFor(vk).value_or("VK_UNKNOWN")));
            }
        }
        return arr;
    };
    if (config.switchHotkey.has_value()) {
        doc["switch_hotkey"] = hotkeyToJson(config.switchHotkey);
    }
    if (config.pauseHotkey.has_value()) {
        doc["pause_hotkey"] = hotkeyToJson(config.pauseHotkey);
    }

    nlohmann::json profiles = nlohmann::json::array();
    for (const auto& p : config.profiles) {
        nlohmann::json profile;
        profile["id"] = p.id;
        profile["name"] = p.name;
        profile["mode"] = ModeToToken(p.mode);
        profile["intercept_system_keys"] = p.interceptSystemKeys;
        nlohmann::json single = nlohmann::json::object();
        for (const auto& [from, to] : p.singleKeyMap) {
            single[std::string(VkTokenFor(from).value_or("VK_UNKNOWN"))] =
                std::string(VkTokenFor(to).value_or("VK_UNKNOWN"));
        }
        profile["single_key_map"] = std::move(single);
        nlohmann::json combos = nlohmann::json::array();
        for (const auto& r : p.comboRewrites) {
            nlohmann::json rule;
            auto arrToJson = [](const std::vector<std::uint16_t>& vks) {
                nlohmann::json arr = nlohmann::json::array();
                for (const auto vk : vks) {
                    arr.push_back(std::string(VkTokenFor(vk).value_or("VK_UNKNOWN")));
                }
                return arr;
            };
            rule["trigger_modifiers"] = arrToJson(r.triggerModifiers);
            rule["trigger_keys"] = arrToJson(r.triggerKeys);
            rule["output_modifiers"] = arrToJson(r.outputModifiers);
            if (r.outputKey.has_value()) {
                rule["output_key"] =
                    std::string(VkTokenFor(*r.outputKey).value_or("VK_UNKNOWN"));
            }
            combos.push_back(std::move(rule));
        }
        profile["combo_rewrites"] = std::move(combos);
        profiles.push_back(std::move(profile));
    }
    doc["profiles"] = std::move(profiles);
    return doc;
}

KeymapConfig BuildDefaultConfig() {
    KeymapConfig config;
    config.activeProfile = "uu_office";
    config.switchHotkey = std::vector<std::uint16_t>{kVkRcontrol, kVkRshift, kVkM};
    config.pauseHotkey = std::vector<std::uint16_t>{kVkRcontrol, kVkRshift, kVkP};

    {
        KeymapProfile uu;
        uu.id = "uu_office";
        uu.name = "UU 办公习惯模式";
        uu.mode = KeymapMode::kUuOffice;
        uu.interceptSystemKeys = true;
        uu.singleKeyMap = {
            {kVkLwin, kVkLwin},
            {kVkLmenu, kVkLmenu},
            {kVkLcontrol, kVkLcontrol},
            {kVkDelete, kVkDelete},
            {kVkBack, kVkBack},
        };
        // LCtrl + 12 office keys -> LWin + key (Shift piggybacks when held).
        uu.comboRewrites.push_back(ComboRewriteRule{
            .triggerModifiers = {kVkLcontrol},
            .triggerKeys = {kVkC, kVkV, kVkX, kVkZ, kVkA, kVkS,
                            kVkF, kVkW, kVkT, kVkR, kVkN, kVkP},
            .outputModifiers = {kVkLwin},
        });
        // LCtrl + Y (Windows redo) -> LWin + LShift + Z (Mac redo).
        uu.comboRewrites.push_back(ComboRewriteRule{
            .triggerModifiers = {kVkLcontrol},
            .triggerKeys = {kVkY},
            .outputModifiers = {kVkLwin, kVkLshift},
            .outputKey = kVkZ,
        });
        // LAlt + Tab -> LWin + Tab (Mac app switcher; latch semantics in engine).
        uu.comboRewrites.push_back(ComboRewriteRule{
            .triggerModifiers = {kVkLmenu},
            .triggerKeys = {kVkTab},
            .outputModifiers = {kVkLwin},
            .outputKey = kVkTab,
        });
        config.profiles.push_back(std::move(uu));
    }
    {
        KeymapProfile mac;
        mac.id = "mac_physical";
        mac.name = "Mac 物理键位对齐";
        mac.mode = KeymapMode::kMacPhysical;
        mac.interceptSystemKeys = true;
        mac.singleKeyMap = {
            {kVkLmenu, kVkLwin},  // LAlt sits next to spacebar -> Command
            {kVkLwin, kVkLmenu},  // LWin -> Option
        };
        config.profiles.push_back(std::move(mac));
    }
    {
        KeymapProfile bypass;
        bypass.id = "bypass";
        bypass.name = "直通模式";
        bypass.mode = KeymapMode::kBypass;
        bypass.interceptSystemKeys = false;
        config.profiles.push_back(std::move(bypass));
    }
    return config;
}

void SaveConfigTo(const std::filesystem::path& path, const KeymapConfig& config) {
    if (path.has_parent_path()) {
        std::filesystem::create_directories(path.parent_path());
    }
    // Write to a sibling temp file, flush, then atomically rename over the
    // destination. MSVC's std::filesystem::rename maps to
    // MoveFileExW(MOVEFILE_REPLACE_EXISTING), so the visible config file is
    // never left half-written.
    std::filesystem::path tmp = path;
    tmp += ".tmp";
    {
        std::ofstream out(tmp, std::ios::binary | std::ios::trunc);
        if (!out) {
            throw KeymapConfigError("cannot open temp file '" + tmp.string() + "'");
        }
        out << ConfigToJson(config).dump(2) << '\n';
        out.flush();
        if (!out) {
            std::filesystem::remove(tmp);
            throw KeymapConfigError("failed writing temp file '" + tmp.string() + "'");
        }
    }
    std::error_code ec;
    std::filesystem::rename(tmp, path, ec);
    if (ec) {
        std::filesystem::remove(tmp);
        throw KeymapConfigError("atomic rename failed ('" + tmp.string() + "' -> '" +
                                path.string() + "'): " + ec.message());
    }
}

KeymapConfig LoadConfigFrom(const std::filesystem::path& path,
                            std::string* fallbackReason) {
    auto fail = [&](std::string reason) {
        if (fallbackReason != nullptr) {
            *fallbackReason = reason;
        }
        return BuildDefaultConfig();
    };
    std::error_code ec;
    if (!std::filesystem::exists(path, ec) || ec) {
        return fail("config file not found");
    }
    try {
        std::ifstream in(path, std::ios::binary);
        if (!in) {
            return fail("config file unreadable");
        }
        nlohmann::json doc = nlohmann::json::parse(in, nullptr, true, false);
        return ConfigFromJson(doc);
    } catch (const std::exception& e) {
        return fail(std::string("config invalid: ") + e.what());
    }
}

}  // namespace sundeck::keymap
