#include <catch2/catch_test_macros.hpp>

#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>

#include <windows.h>
#include <wincrypt.h>
#include <nlohmann/json.hpp>
#include <wil/resource.h>

#include "license/LicenseStore.hpp"
#include "sync/CredentialStore.hpp"

namespace {

using sundeck::sync::CredentialStore;
using sundeck::sync::SyncCredentials;

struct TempStore {
    const std::filesystem::path directory = std::filesystem::temp_directory_path() /
        ("sundeck-devices-" + CredentialStore::NewUuid());

    TempStore() { std::filesystem::create_directory(directory); }
    ~TempStore() {
        std::error_code ignored;
        std::filesystem::remove_all(directory, ignored);
    }
};

const std::string kFixtureToken(48, 'x');
const std::string kFixtureCertificate(64, 'b');

void WriteLegacyCredentials(const std::filesystem::path& path) {
    auto plain = nlohmann::json{{"token", kFixtureToken}, {"server_id", "mac-a"},
        {"server_name", "Mac A"}, {"host", "127.0.0.1"}, {"port", 48100},
        {"cert_sha256", kFixtureCertificate}, {"client_id", "windows-1"}}.dump();
    DATA_BLOB input{static_cast<DWORD>(plain.size()), reinterpret_cast<BYTE*>(plain.data())};
    DATA_BLOB ciphertext{};
    REQUIRE(::CryptProtectData(&input, nullptr, nullptr, nullptr, nullptr,
                               CRYPTPROTECT_UI_FORBIDDEN, &ciphertext));
    wil::unique_hlocal_ptr<BYTE> encrypted(ciphertext.pbData);
    std::ofstream output(path, std::ios::binary);
    output.write(reinterpret_cast<const char*>(encrypted.get()), ciphertext.cbData);
    REQUIRE(output.good());
}

}  // namespace

TEST_CASE("DPAPI device migration keeps pairings and current selection across restarts", "[devices][dpapi]") {
    const TempStore temp;
    const auto path = temp.directory / "sync_credentials.dat";
    WriteLegacyCredentials(path);
    const CredentialStore store(path);

    auto saved = store.Load();
    REQUIRE(saved.legacy);
    REQUIRE(saved.activeId == "mac-a");
    REQUIRE(saved.devices.size() == 1);
    CHECK(saved.devices.at("mac-a").cert_sha256 == kFixtureCertificate);

    saved.devices.emplace("mac-b", SyncCredentials{kFixtureToken, "mac-b", "Mac B",
        "127.0.0.2", 48100, kFixtureCertificate, "windows-1", std::nullopt});
    saved.legacyLicenseTarget = "mac-a";
    store.Save(saved);
    const auto added = store.Load();
    CHECK_FALSE(added.legacy);
    CHECK(added.activeId == "mac-a");
    CHECK(added.legacyLicenseTarget == "mac-a");
    REQUIRE(added.devices.size() == 2);

    auto switched = added;
    switched.activeId = "mac-b";
    switched.devices.at("mac-b").host = "127.0.0.3";
    store.Save(switched);
    const auto restarted = CredentialStore(path).Load();
    CHECK(restarted.activeId == "mac-b");
    CHECK(restarted.devices.at("mac-b").host == "127.0.0.3");
    CHECK(restarted.devices.at("mac-a").token == kFixtureToken);
    std::ifstream file(path, std::ios::binary);
    const std::string bytes{std::istreambuf_iterator<char>(file), {}};
    CHECK(bytes.find(kFixtureToken) == std::string::npos);
    file.close();

    switched.devices.erase("mac-b");
    CHECK_THROWS(store.Save(switched));
    CHECK(store.Load().activeId == "mac-b");
    switched.activeId.clear();
    store.Save(switched);
    const auto removed = store.Load();
    CHECK(removed.activeId.empty());
    REQUIRE(removed.devices.size() == 1);
    CHECK(removed.devices.contains("mac-a"));
}

TEST_CASE("Device license caches are isolated from other Macs and the legacy cache", "[devices][license][dpapi]") {
    const TempStore temp;
    const sundeck::license::LicenseStore legacy(temp.directory / "license.dat");
    const auto first = legacy.ForDevice("mac-a");
    const auto second = legacy.ForDevice("mac-b");
    first.Save({"fixture-a", "mac_sync"});
    CHECK_FALSE(second.Load().has_value());
    CHECK_FALSE(legacy.Load().has_value());
    second.Save({"fixture-b", "manual"});
    first.Clear();
    CHECK_FALSE(first.Load().has_value());
    REQUIRE(second.Load().has_value());
    CHECK(second.Load()->license_key == "fixture-b");
}

TEST_CASE("Cleaning up a legacy DPAPI copy requires its exact encrypted revision", "[license][dpapi]") {
    const TempStore temp;
    const auto path = temp.directory / "license.dat";
    const sundeck::license::LicenseStore store(path);
    REQUIRE_FALSE(store.Revision());
    store.Save({"synthetic-old-key", "manual"});
    const auto reviewed = store.Revision();
    REQUIRE(reviewed);
    {
        std::ifstream file(path, std::ios::binary);
        const std::string encrypted{std::istreambuf_iterator<char>(file), {}};
        CHECK(encrypted.find("synthetic-old-key") == std::string::npos);
    }
    REQUIRE(store.Load(*reviewed));
    store.Save({"synthetic-replacement", "manual"});
    CHECK_FALSE(store.Load(*reviewed));
    CHECK_FALSE(store.ClearIfRevision(*reviewed));
    REQUIRE(store.Load());
    CHECK(store.Load()->license_key == "synthetic-replacement");
    const auto replacement = store.Revision();
    REQUIRE(replacement);
    CHECK(store.ClearIfRevision(*replacement));
    CHECK_FALSE(std::filesystem::exists(path));
}
