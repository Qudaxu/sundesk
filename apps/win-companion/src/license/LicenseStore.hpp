#pragma once

#include <filesystem>
#include <optional>
#include <string>
#include <string_view>

namespace sundeck::license {

struct StoredLicenseRecord {
    std::string license_key;
    std::string source;  // "mac_sync" | "manual"
};

class LicenseStore {
public:
    explicit LicenseStore(std::filesystem::path filePath);

    [[nodiscard]] static LicenseStore Default();
    [[nodiscard]] LicenseStore ForDevice(std::string_view serverId) const;
    [[nodiscard]] std::optional<std::string> Revision() const;
    [[nodiscard]] std::optional<StoredLicenseRecord> Load(std::string_view expectedRevision = {}) const;
    [[nodiscard]] bool ClearIfRevision(std::string_view expectedRevision) const;
#ifdef SUNDECK_LEGACY_LICENSE_FIXTURES
    void Save(const StoredLicenseRecord& record) const;
    void Clear() const;
#endif

private:
    std::filesystem::path filePath_;
};

}  // namespace sundeck::license
