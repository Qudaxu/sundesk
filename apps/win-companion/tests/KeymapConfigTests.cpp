// KeymapConfigTests.cpp — keymap.schema.json validation, built-in three-mode
// defaults, rejection of invalid documents, JSON round-trips and atomic
// persistence (Catch2 v3).

#include <catch2/catch_test_macros.hpp>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <sstream>

#include "keymap/KeymapConfig.hpp"
#include "keymap/VirtualKeys.hpp"

namespace km = sundeck::keymap;

namespace {

// Unique suffix per process run so parallel/failed runs never collide.
std::string UniqueStamp() {
    static const std::string stamp = std::to_string(
        std::chrono::duration_cast<std::chrono::nanoseconds>(
            std::chrono::steady_clock::now().time_since_epoch())
            .count());
    return stamp;
}

nlohmann::json ValidDocument() {
    return nlohmann::json::parse(R"json({
      "active_profile": "uu_office",
      "switch_hotkey": ["VK_RCONTROL", "VK_RSHIFT", "M"],
      "pause_hotkey": ["VK_RCONTROL", "VK_RSHIFT", "P"],
      "profiles": [
        {
          "id": "uu_office",
          "name": "UU 办公习惯模式",
          "mode": "uu_office",
          "intercept_system_keys": true,
          "single_key_map": {
            "VK_LWIN": "VK_LWIN",
            "VK_LMENU": "VK_LMENU",
            "VK_LCONTROL": "VK_LCONTROL",
            "VK_DELETE": "VK_DELETE",
            "VK_BACK": "VK_BACK"
          },
          "combo_rewrites": [
            {
              "trigger_modifiers": ["VK_LCONTROL"],
              "trigger_keys": ["C", "V", "X", "Z", "A", "S", "F", "W", "T", "R", "N", "P"],
              "output_modifiers": ["VK_LWIN"]
            },
            {
              "trigger_modifiers": ["VK_LCONTROL"],
              "trigger_keys": ["Y"],
              "output_modifiers": ["VK_LWIN", "VK_LSHIFT"],
              "output_key": "Z"
            },
            {
              "trigger_modifiers": ["VK_LMENU"],
              "trigger_keys": ["Tab"],
              "output_modifiers": ["VK_LWIN"],
              "output_key": "Tab"
            }
          ]
        },
        {
          "id": "mac_physical",
          "name": "Mac 物理键位对齐",
          "mode": "mac_physical",
          "intercept_system_keys": true,
          "single_key_map": {
            "VK_LMENU": "VK_LWIN",
            "VK_LWIN": "VK_LMENU"
          },
          "combo_rewrites": []
        },
        {
          "id": "bypass",
          "name": "直通模式",
          "mode": "bypass",
          "intercept_system_keys": false,
          "single_key_map": {},
          "combo_rewrites": []
        }
      ]
    })json");
}

}  // namespace

// ---------------------------------------------------------------------------
// Built-in defaults
// ---------------------------------------------------------------------------

TEST_CASE("built-in defaults match the PRD 6.2 three-mode contract") {
    const auto config = km::BuildDefaultConfig();
    REQUIRE(config.activeProfile == "uu_office");
    REQUIRE(config.profiles.size() == 3);
    REQUIRE(config.FindProfile("uu_office") != nullptr);
    REQUIRE(config.FindProfile("mac_physical") != nullptr);
    REQUIRE(config.FindProfile("bypass") != nullptr);

    // Hotkeys: RCtrl + RShift + M / P.
    REQUIRE(config.switchHotkey.has_value());
    REQUIRE(*config.switchHotkey ==
            std::vector<std::uint16_t>{km::kVkRcontrol, km::kVkRshift, km::kVkM});
    REQUIRE(config.pauseHotkey.has_value());
    REQUIRE(*config.pauseHotkey ==
            std::vector<std::uint16_t>{km::kVkRcontrol, km::kVkRshift, km::kVkP});

    // uu_office single-key map + 3 combo rules.
    const auto* uu = config.FindProfile("uu_office");
    REQUIRE(uu->interceptSystemKeys);
    REQUIRE(uu->singleKeyMap.at(km::kVkLwin) == km::kVkLwin);
    REQUIRE(uu->singleKeyMap.at(km::kVkLmenu) == km::kVkLmenu);
    REQUIRE(uu->singleKeyMap.at(km::kVkLcontrol) == km::kVkLcontrol);
    REQUIRE(uu->singleKeyMap.at(km::kVkDelete) == km::kVkDelete);
    REQUIRE(uu->singleKeyMap.at(km::kVkBack) == km::kVkBack);
    REQUIRE(uu->comboRewrites.size() == 3);

    // mac_physical swaps LAlt <-> LWin, no combos.
    const auto* mac = config.FindProfile("mac_physical");
    REQUIRE(mac->singleKeyMap.at(km::kVkLmenu) == km::kVkLwin);
    REQUIRE(mac->singleKeyMap.at(km::kVkLwin) == km::kVkLmenu);
    REQUIRE(mac->comboRewrites.empty());

    // bypass intercepts nothing.
    const auto* bypass = config.FindProfile("bypass");
    REQUIRE_FALSE(bypass->interceptSystemKeys);
    REQUIRE(bypass->singleKeyMap.empty());
    REQUIRE(bypass->comboRewrites.empty());
}

TEST_CASE("built-in defaults survive a full JSON schema validation") {
    // The token round-trip must produce only schema-accepted tokens.
    const auto json = km::ConfigToJson(km::BuildDefaultConfig());
    const auto reparsed = km::ConfigFromJson(json);  // throws on any violation
    REQUIRE(reparsed.activeProfile == "uu_office");
    REQUIRE(reparsed.profiles.size() == 3);
}

// ---------------------------------------------------------------------------
// Schema validation & rejections
// ---------------------------------------------------------------------------

TEST_CASE("a fully valid document decodes") {
    const auto config = km::ConfigFromJson(ValidDocument());
    REQUIRE(config.activeProfile == "uu_office");
    REQUIRE(config.profiles.size() == 3);
    REQUIRE(config.switchHotkey.has_value());
}

TEST_CASE("unknown top-level fields are rejected (additionalProperties:false)") {
    auto doc = ValidDocument();
    doc["surprise"] = true;
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc), km::KeymapConfigError);
}

TEST_CASE("missing required top-level fields are rejected") {
    auto doc = ValidDocument();
    doc.erase("active_profile");
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc), km::KeymapConfigError);
    auto doc2 = ValidDocument();
    doc2.erase("profiles");
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc2), km::KeymapConfigError);
}

TEST_CASE("active_profile must reference an existing profile") {
    auto doc = ValidDocument();
    doc["active_profile"] = "ghost";
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc), km::KeymapConfigError);
}

TEST_CASE("profile id must match ^[a-z0-9_-]{1,64}$") {
    auto doc = ValidDocument();
    doc["profiles"][0]["id"] = "Invalid-ID!";
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc), km::KeymapConfigError);
}

TEST_CASE("profile name length is enforced (1..128)") {
    auto doc = ValidDocument();
    doc["profiles"][0]["name"] = "";
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc), km::KeymapConfigError);
}

TEST_CASE("unknown profile fields are rejected") {
    auto doc = ValidDocument();
    doc["profiles"][0]["extra_field"] = 1;
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc), km::KeymapConfigError);
}

TEST_CASE("mode enum is enforced") {
    auto doc = ValidDocument();
    doc["profiles"][0]["mode"] = "game_mode";
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc), km::KeymapConfigError);
}

TEST_CASE("invalid VirtualKeyTokens are rejected") {
    auto doc = ValidDocument();
    doc["profiles"][0]["single_key_map"]["ctrl"] = "VK_LWIN";  // lowercase -> invalid
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc), km::KeymapConfigError);
}

TEST_CASE("syntactically valid but unknown VK names are rejected") {
    auto doc = ValidDocument();
    doc["profiles"][0]["single_key_map"]["VK_TOTALY_NOT_A_KEY"] = "VK_LWIN";
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc), km::KeymapConfigError);
}

TEST_CASE("combo rules require non-empty modifier/trigger arrays") {
    auto doc = ValidDocument();
    doc["profiles"][0]["combo_rewrites"][0]["trigger_modifiers"] = nlohmann::json::array();
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc), km::KeymapConfigError);
}

TEST_CASE("combo rules with unknown fields are rejected") {
    auto doc = ValidDocument();
    doc["profiles"][0]["combo_rewrites"][0]["latch"] = true;  // schema has no latch
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc), km::KeymapConfigError);
}

TEST_CASE("empty profiles array is rejected") {
    nlohmann::json doc;
    doc["active_profile"] = "x";
    doc["profiles"] = nlohmann::json::array();
    REQUIRE_THROWS_AS(km::ConfigFromJson(doc), km::KeymapConfigError);
}

// ---------------------------------------------------------------------------
// Token parsing
// ---------------------------------------------------------------------------

TEST_CASE("ParseVkToken accepts every schema token form") {
    REQUIRE(km::ParseVkToken("C") == km::kVkC);
    REQUIRE(km::ParseVkToken("0") == km::kVk0);
    REQUIRE(km::ParseVkToken("Tab") == km::kVkTab);
    REQUIRE(km::ParseVkToken("Space") == km::kVkSpace);
    REQUIRE(km::ParseVkToken("Return") == km::kVkReturn);
    REQUIRE(km::ParseVkToken("Escape") == km::kVkEscape);
    REQUIRE(km::ParseVkToken("Backspace") == km::kVkBack);
    REQUIRE(km::ParseVkToken("VK_LWIN") == km::kVkLwin);
    REQUIRE(km::ParseVkToken("VK_RCONTROL") == km::kVkRcontrol);
}

TEST_CASE("ParseVkToken rejects invalid tokens") {
    REQUIRE_FALSE(km::ParseVkToken("ctrl").has_value());
    REQUIRE_FALSE(km::ParseVkToken("WIN").has_value());
    REQUIRE_FALSE(km::ParseVkToken("vk_lwin").has_value());
    REQUIRE_FALSE(km::ParseVkToken("").has_value());
    REQUIRE_FALSE(km::ParseVkToken("VK_").has_value());
    REQUIRE_FALSE(km::ParseVkToken("VK_LWIN_L").has_value());  // known-style, unknown key
    REQUIRE_FALSE(km::ParseVkToken("TabX").has_value());
}

TEST_CASE("VkTokenFor is the inverse of ParseVkToken on supported keys") {
    const std::uint16_t keys[] = {
        km::kVkC, km::kVk0, km::kVkTab, km::kVkSpace, km::kVkReturn,
        km::kVkEscape, km::kVkBack, km::kVkLwin, km::kVkRwin, km::kVkLmenu,
        km::kVkRmenu, km::kVkLcontrol, km::kVkRcontrol, km::kVkLshift,
        km::kVkRshift, km::kVkDelete, km::kVkF12,
    };
    for (const auto vk : keys) {
        const auto token = km::VkTokenFor(vk);
        REQUIRE(token.has_value());
        REQUIRE(km::ParseVkToken(*token) == vk);
    }
}

// ---------------------------------------------------------------------------
// JSON round-trip & persistence
// ---------------------------------------------------------------------------

TEST_CASE("config JSON round-trip preserves all content") {
    const auto original = km::BuildDefaultConfig();
    const auto json = km::ConfigToJson(original);
    const auto parsed = km::ConfigFromJson(json);
    REQUIRE(parsed.activeProfile == original.activeProfile);
    REQUIRE(parsed.profiles.size() == original.profiles.size());
    for (std::size_t i = 0; i < original.profiles.size(); ++i) {
        REQUIRE(parsed.profiles[i].id == original.profiles[i].id);
        REQUIRE(parsed.profiles[i].name == original.profiles[i].name);
        REQUIRE(parsed.profiles[i].mode == original.profiles[i].mode);
        REQUIRE(parsed.profiles[i].interceptSystemKeys ==
                original.profiles[i].interceptSystemKeys);
        REQUIRE(parsed.profiles[i].singleKeyMap == original.profiles[i].singleKeyMap);
        REQUIRE(parsed.profiles[i].comboRewrites.size() ==
                original.profiles[i].comboRewrites.size());
    }
    REQUIRE(km::ConfigToJson(parsed) == json);  // fully stable
}

TEST_CASE("SaveConfigTo/LoadConfigTo round-trip through the filesystem") {
    const auto dir = std::filesystem::temp_directory_path() /
                     ("sundeck-test-" + UniqueStamp());
    std::filesystem::create_directories(dir);
    const auto file = dir / "keymap_profiles.json";
    std::filesystem::remove(file);

    SECTION("saving then loading returns the same config") {
        auto config = km::BuildDefaultConfig();
        config.activeProfile = "mac_physical";
        km::SaveConfigTo(file, config);
        const auto loaded = km::LoadConfigFrom(file);
        REQUIRE(loaded.activeProfile == "mac_physical");
        REQUIRE(loaded.profiles.size() == 3);
    }

    SECTION("loading a missing file falls back to defaults (fail-open)") {
        std::string reason;
        const auto loaded = km::LoadConfigFrom(file, &reason);
        REQUIRE_FALSE(reason.empty());
        REQUIRE(loaded.activeProfile == "uu_office");
    }

    SECTION("loading a corrupt file falls back to defaults") {
        std::ofstream out(file, std::ios::trunc);
        out << "{ this is not json";
        out.close();
        std::string reason;
        const auto loaded = km::LoadConfigFrom(file, &reason);
        REQUIRE_FALSE(reason.empty());
        REQUIRE(loaded.profiles.size() == 3);
    }

    SECTION("loading a schema-violating file falls back to defaults") {
        {
            nlohmann::json bad = ValidDocument();
            bad["profiles"][0]["id"] = "BAD ID";
            std::ofstream out(file, std::ios::trunc);
            out << bad.dump();
        }
        std::string reason;
        const auto loaded = km::LoadConfigFrom(file, &reason);
        REQUIRE_FALSE(reason.empty());
        REQUIRE(loaded.activeProfile == "uu_office");
    }

    std::filesystem::remove_all(dir);
}

TEST_CASE("SaveConfigTo overwrites atomically (temp file does not remain)") {
    const auto dir = std::filesystem::temp_directory_path() /
                     ("sundeck-test-atomic-" + UniqueStamp());
    std::filesystem::create_directories(dir);
    const auto file = dir / "keymap_profiles.json";
    km::SaveConfigTo(file, km::BuildDefaultConfig());
    km::SaveConfigTo(file, km::BuildDefaultConfig());  // second save replaces
    REQUIRE(std::filesystem::exists(file));
    std::size_t tmpCount = 0;
    for (const auto& entry : std::filesystem::directory_iterator(dir)) {
        if (entry.path().extension() == ".tmp") {
            ++tmpCount;
        }
    }
    REQUIRE(tmpCount == 0);
    std::filesystem::remove_all(dir);
}
