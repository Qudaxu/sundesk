#include "license/LicenseStore.hpp"

#include <fstream>
#include <stdexcept>
#include <vector>

#include <windows.h>
#include <wincrypt.h>

#include <nlohmann/json.hpp>
#include "sync/Sha256.hpp"

namespace sundeck::license {
namespace {

std::filesystem::path LocalAppData() {
    wchar_t buffer[MAX_PATH]{};
    if (::GetEnvironmentVariableW(L"LOCALAPPDATA", buffer, MAX_PATH) == 0) {
        throw std::runtime_error("LOCALAPPDATA is unavailable");
    }
    return std::filesystem::path(buffer) / L"SunDeck";
}

}  // namespace

LicenseStore::LicenseStore(std::filesystem::path filePath) : filePath_(std::move(filePath)) {}

LicenseStore LicenseStore::Default() {
    return LicenseStore(LocalAppData() / L"license.dat");
}

LicenseStore LicenseStore::ForDevice(std::string_view serverId) const {
    return LicenseStore(filePath_.parent_path() / "device-licenses" /
                        (sync::Sha256::Hex(serverId) + ".dat"));
}

std::optional<StoredLicenseRecord> LicenseStore::Load() const {
    std::ifstream input(filePath_, std::ios::binary | std::ios::ate);
    if (!input) return std::nullopt;
    const auto end = input.tellg();
    if (end <= 0) return std::nullopt;
    std::vector<char> encrypted(static_cast<std::size_t>(end));
    input.seekg(0);
    input.read(encrypted.data(), end);
    if (!input) throw std::runtime_error("failed to read license store");

    DATA_BLOB encryptedBlob{static_cast<DWORD>(encrypted.size()),
                            reinterpret_cast<BYTE*>(encrypted.data())};
    DATA_BLOB plainBlob{};
    if (!::CryptUnprotectData(&encryptedBlob, nullptr, nullptr, nullptr, nullptr,
                              CRYPTPROTECT_UI_FORBIDDEN, &plainBlob)) {
        throw std::runtime_error("DPAPI license decryption failed");
    }

    std::string plain(reinterpret_cast<char*>(plainBlob.pbData), plainBlob.cbData);
    ::SecureZeroMemory(plainBlob.pbData, plainBlob.cbData);
    ::LocalFree(plainBlob.pbData);

    const auto json = nlohmann::json::parse(plain, nullptr, false);
    ::SecureZeroMemory(plain.data(), plain.size());
    if (json.is_discarded() || !json.is_object() || !json.contains("license_key") ||
        !json.at("license_key").is_string()) {
        return std::nullopt;
    }

    StoredLicenseRecord record;
    record.license_key = json.at("license_key").get<std::string>();
    record.source = json.value("source", "manual");
    if (record.license_key.empty()) return std::nullopt;
    return record;
}

void LicenseStore::Save(const StoredLicenseRecord& record) const {
    if (record.license_key.empty()) {
        throw std::invalid_argument("cannot persist empty license key");
    }

    const nlohmann::json json = {
        {"license_key", record.license_key},
        {"source", record.source.empty() ? "manual" : record.source}
    };
    auto plain = json.dump();
    DATA_BLOB plainBlob{static_cast<DWORD>(plain.size()),
                        reinterpret_cast<BYTE*>(plain.data())};
    DATA_BLOB encryptedBlob{};
    const BOOL ok = ::CryptProtectData(&plainBlob, nullptr, nullptr, nullptr, nullptr,
                                       CRYPTPROTECT_UI_FORBIDDEN, &encryptedBlob);
    ::SecureZeroMemory(plain.data(), plain.size());
    if (!ok) {
        throw std::runtime_error("DPAPI license encryption failed");
    }

    std::error_code ec;
    std::filesystem::create_directories(filePath_.parent_path(), ec);
    if (ec) {
        ::LocalFree(encryptedBlob.pbData);
        throw std::runtime_error("failed to create license directory");
    }

    auto temporary = filePath_;
    temporary += L".tmp";
    {
        std::ofstream output(temporary, std::ios::binary | std::ios::trunc);
        output.write(reinterpret_cast<char*>(encryptedBlob.pbData), encryptedBlob.cbData);
        output.flush();
        if (!output) {
            ::LocalFree(encryptedBlob.pbData);
            throw std::runtime_error("failed to write encrypted license");
        }
    }
    ::LocalFree(encryptedBlob.pbData);
    if (!::MoveFileExW(temporary.c_str(), filePath_.c_str(),
                       MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        std::filesystem::remove(temporary, ec);
        throw std::runtime_error("failed to atomically replace encrypted license");
    }
}

void LicenseStore::Clear() const {
    std::error_code ec;
    std::filesystem::remove(filePath_, ec);
    if (ec) {
        throw std::runtime_error("failed to remove encrypted license");
    }
}

}  // namespace sundeck::license
