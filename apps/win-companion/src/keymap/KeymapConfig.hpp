// KeymapConfig.hpp — keymap_profiles.json model, schema validation and atomic
// persistence for SunDeck Windows Companion.
//
// The wire/storage format strictly follows packages/protocol-schemas/keymap.schema.json
// (JSON Schema Draft 2020-12). This header is platform-independent (part of
// `sundeck_keymap_core`): file persistence uses std::filesystem + atomic rename
// (MSVC implements rename via MoveFileExW(MOVEFILE_REPLACE_EXISTING), giving us
// the atomic-replace semantics mandated by AGENTS.md without <windows.h>).

#pragma once

#include <cstdint>
#include <filesystem>
#include <map>
#include <optional>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

#include <nlohmann/json.hpp>

#include "keymap/VirtualKeys.hpp"

namespace sundeck::keymap {

// ---- Model ----------------------------------------------------------------

enum class KeymapMode {
    kUuOffice,
    kMacPhysical,
    kBypass,
    kCustom,
};

[[nodiscard]] std::string_view ModeToToken(KeymapMode mode);
[[nodiscard]] KeymapMode ModeFromToken(std::string_view token);  // throws KeymapConfigError

struct ComboRewriteRule {
    std::vector<std::uint16_t> triggerModifiers;  // >=1, all must be physically held
    std::vector<std::uint16_t> triggerKeys;       // >=1
    std::vector<std::uint16_t> outputModifiers;   // >=1
    std::optional<std::uint16_t> outputKey;        // nullopt => reuse trigger key
};

struct KeymapProfile {
    std::string id;    // ^[a-z0-9_-]{1,64}$
    std::string name;  // 1..128 chars
    KeymapMode mode = KeymapMode::kCustom;
    bool interceptSystemKeys = false;
    std::map<std::uint16_t, std::uint16_t> singleKeyMap;  // physical vk -> injected vk
    std::vector<ComboRewriteRule> comboRewrites;
};

struct KeymapConfig {
    std::string activeProfile;  // id of the active profile
    std::optional<std::vector<std::uint16_t>> switchHotkey;  // e.g. {RCtrl, RShift, M}
    std::optional<std::vector<std::uint16_t>> pauseHotkey;   // e.g. {RCtrl, RShift, P}
    std::vector<KeymapProfile> profiles;

    [[nodiscard]] const KeymapProfile* FindProfile(std::string_view id) const;
};

// Raised for any schema violation or JSON decode failure, with a human-readable
// reason suitable for redacted logging.
class KeymapConfigError : public std::runtime_error {
public:
    explicit KeymapConfigError(std::string reason)
        : std::runtime_error("keymap config error: " + reason) {}
};

// ---- Built-in three-mode defaults (PRD §6.2) -------------------------------

// Returns the confirmed default configuration: uu_office / mac_physical / bypass
// with RCtrl+RShift+M switch hotkey and RCtrl+RShift+P pause hotkey.
[[nodiscard]] KeymapConfig BuildDefaultConfig();

// ---- JSON <-> model (schema-validated) --------------------------------------

// Validates a raw JSON document against the keymap.schema.json ruleset and
// decodes it. Throws KeymapConfigError on the first violation.
[[nodiscard]] KeymapConfig ConfigFromJson(const nlohmann::json& doc);

// Encodes a config back to schema-shaped JSON (inverse of ConfigFromJson).
[[nodiscard]] nlohmann::json ConfigToJson(const KeymapConfig& config);

// ---- Persistence -------------------------------------------------------------

// Atomically writes the config: parent directories are created, content goes to
// a temp file in the same directory, then std::filesystem::rename commits it.
// Throws std::filesystem errors / KeymapConfigError on failure.
void SaveConfigTo(const std::filesystem::path& path, const KeymapConfig& config);

// Loads and validates a config file. On missing file, unreadable file or any
// schema violation, silently falls back to BuildDefaultConfig() (fail-open so a
// corrupted config never bricks the keyboard hook) and reports why via
// `fallbackReason` when provided.
[[nodiscard]] KeymapConfig LoadConfigFrom(const std::filesystem::path& path,
                                          std::string* fallbackReason = nullptr);

}  // namespace sundeck::keymap
