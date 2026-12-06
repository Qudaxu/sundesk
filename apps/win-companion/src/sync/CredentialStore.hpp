#pragma once

#include <cstdint>
#include <filesystem>
#include <map>
#include <optional>
#include <string>

#include "sync/PairingUri.hpp"
#include "sync/ProtocolMessages.hpp"

namespace sundeck::sync {

struct SyncCredentials {
    std::string token;
    std::string server_id;
    std::string server_name;
    std::string host;
    std::uint16_t port = 48100;
    std::string cert_sha256;
    std::string client_id;
    std::optional<NetworkProfile> network_profile;

    [[nodiscard]] PairingTarget Target() const;
};

struct SavedDevices {
    std::map<std::string, SyncCredentials> devices;
    std::string activeId;
    std::string legacyLicenseTarget;
    bool legacy = false;
};

class CredentialStore {
public:
    explicit CredentialStore(std::filesystem::path filePath);

    [[nodiscard]] static CredentialStore Default();
    [[nodiscard]] SavedDevices Load() const;
    void Save(const SavedDevices& devices) const;

    [[nodiscard]] static std::string NewUuid();

private:
    std::filesystem::path filePath_;
};

}  // namespace sundeck::sync
