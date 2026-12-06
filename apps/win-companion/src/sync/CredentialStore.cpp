#include "sync/CredentialStore.hpp"

#include <array>
#include <fstream>
#include <stdexcept>

#include <windows.h>
#include <bcrypt.h>
#include <wincrypt.h>

#include <nlohmann/json.hpp>

#include "sync/PairingUri.hpp"
#include "sync/Sha256.hpp"

namespace sundeck::sync {
namespace {

std::filesystem::path LocalAppData() {
    wchar_t buffer[MAX_PATH]{};
    if (::GetEnvironmentVariableW(L"LOCALAPPDATA", buffer, MAX_PATH) == 0) {
        throw std::runtime_error("LOCALAPPDATA is unavailable");
    }
    return std::filesystem::path(buffer) / L"SunDeck";
}

void Require(bool condition, const char* message) {
    if (!condition) throw std::runtime_error(message);
}

SyncCredentials DecodeDevice(const nlohmann::json& value) {
    SyncCredentials result;
    result.token = value.at("token").get<std::string>();
    result.server_id = value.at("server_id").get<std::string>();
    result.server_name = value.at("server_name").get<std::string>();
    result.host = value.at("host").get<std::string>();
    result.port = value.at("port").get<std::uint16_t>();
    result.cert_sha256 = value.at("cert_sha256").get<std::string>();
    result.client_id = value.at("client_id").get<std::string>();
    if (const auto profile = value.find("network_profile"); profile != value.end() && !profile->is_null()) {
        result.network_profile = NetworkProfileFromJson(*profile);
    }
    Require(result.token.size() >= 43 && result.token.size() <= 128, "invalid stored token");
    Require(Sha256::IsLowerHexDigest(result.cert_sha256), "invalid stored certificate fingerprint");
    Require(!result.server_id.empty() && !result.client_id.empty(), "invalid stored device identifiers");
    (void)ParsePairingTarget(result.host);
    return result;
}

nlohmann::json EncodeDevice(const SyncCredentials& credentials) {
    nlohmann::json value = {{"token", credentials.token}, {"server_id", credentials.server_id},
                            {"server_name", credentials.server_name}, {"host", credentials.host},
                            {"port", credentials.port}, {"cert_sha256", credentials.cert_sha256},
                            {"client_id", credentials.client_id}};
    if (credentials.network_profile) value["network_profile"] = ToJson(*credentials.network_profile);
    return value;
}

}  // namespace

PairingTarget SyncCredentials::Target() const { return {host, port}; }

CredentialStore::CredentialStore(std::filesystem::path filePath) : filePath_(std::move(filePath)) {}

CredentialStore CredentialStore::Default() {
    return CredentialStore(LocalAppData() / L"sync_credentials.dat");
}

SavedDevices CredentialStore::Load() const {
    std::ifstream input(filePath_, std::ios::binary | std::ios::ate);
    if (!input) {
        if (std::filesystem::exists(filePath_)) throw std::runtime_error("failed to open sync credentials");
        return {};
    }
    const auto end = input.tellg();
    Require(end > 0 && end <= 4 * 1024 * 1024, "invalid credential store size");
    std::vector<char> encrypted(static_cast<std::size_t>(end));
    input.seekg(0);
    input.read(encrypted.data(), end);
    if (!input) throw std::runtime_error("failed to read sync credentials");

    DATA_BLOB encryptedBlob{static_cast<DWORD>(encrypted.size()),
                            reinterpret_cast<BYTE*>(encrypted.data())};
    DATA_BLOB plainBlob{};
    if (!::CryptUnprotectData(&encryptedBlob, nullptr, nullptr, nullptr, nullptr,
                              CRYPTPROTECT_UI_FORBIDDEN, &plainBlob)) {
        throw std::runtime_error("DPAPI credential decryption failed");
    }
    std::string plain(reinterpret_cast<char*>(plainBlob.pbData), plainBlob.cbData);
    ::SecureZeroMemory(plainBlob.pbData, plainBlob.cbData);
    ::LocalFree(plainBlob.pbData);

    const auto value = nlohmann::json::parse(plain, nullptr, false);
    ::SecureZeroMemory(plain.data(), plain.size());
    Require(value.is_object(), "invalid credential store");
    SavedDevices result;
    if (!value.contains("version")) {
        auto device = DecodeDevice(value);
        result.activeId = device.server_id;
        result.devices.emplace(result.activeId, std::move(device));
        result.legacy = true;
        return result;
    }
    Require(value.at("version") == 2 && value.at("devices").is_array(), "unsupported credential store");
    result.activeId = value.at("active_id").get<std::string>();
    result.legacyLicenseTarget = value.value("legacy_license_target", "");
    for (const auto& entry : value.at("devices")) {
        auto device = DecodeDevice(entry);
        const auto serverId = device.server_id;
        Require(result.devices.emplace(serverId, std::move(device)).second, "duplicate stored device");
    }
    Require(result.activeId.empty() || result.devices.contains(result.activeId), "unknown active device");
    return result;
}

void CredentialStore::Save(const SavedDevices& devices) const {
    Require(devices.activeId.empty() || devices.devices.contains(devices.activeId), "unknown active device");
    auto entries = nlohmann::json::array();
    for (const auto& [id, device] : devices.devices) {
        Require(id == device.server_id, "invalid device identifier");
        entries.push_back(EncodeDevice(device));
    }
    auto plain = nlohmann::json{{"version", 2}, {"active_id", devices.activeId},
                                {"legacy_license_target", devices.legacyLicenseTarget},
                                {"devices", std::move(entries)}}.dump();
    DATA_BLOB plainBlob{static_cast<DWORD>(plain.size()),
                        reinterpret_cast<BYTE*>(plain.data())};
    DATA_BLOB encryptedBlob{};
    const BOOL protectedOk = ::CryptProtectData(&plainBlob, nullptr, nullptr, nullptr, nullptr,
                                                CRYPTPROTECT_UI_FORBIDDEN, &encryptedBlob);
    ::SecureZeroMemory(plain.data(), plain.size());
    if (!protectedOk) throw std::runtime_error("DPAPI credential encryption failed");

    std::error_code ec;
    std::filesystem::create_directories(filePath_.parent_path(), ec);
    if (ec) {
        ::LocalFree(encryptedBlob.pbData);
        throw std::runtime_error("failed to create credential directory");
    }
    auto temporary = filePath_;
    temporary += L".tmp";
    {
        std::ofstream output(temporary, std::ios::binary | std::ios::trunc);
        output.write(reinterpret_cast<char*>(encryptedBlob.pbData), encryptedBlob.cbData);
        output.flush();
        if (!output) {
            ::LocalFree(encryptedBlob.pbData);
            throw std::runtime_error("failed to write encrypted credentials");
        }
    }
    ::LocalFree(encryptedBlob.pbData);
    if (!::MoveFileExW(temporary.c_str(), filePath_.c_str(),
                       MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        std::filesystem::remove(temporary, ec);
        throw std::runtime_error("failed to atomically replace encrypted credentials");
    }
}

std::string CredentialStore::NewUuid() {
    std::array<unsigned char, 16> bytes{};
    const auto status = ::BCryptGenRandom(nullptr, bytes.data(), static_cast<ULONG>(bytes.size()),
                                          BCRYPT_USE_SYSTEM_PREFERRED_RNG);
    if (status < 0) throw std::runtime_error("failed to generate UUID");
    bytes[6] = static_cast<unsigned char>((bytes[6] & 0x0F) | 0x40);
    bytes[8] = static_cast<unsigned char>((bytes[8] & 0x3F) | 0x80);
    constexpr char digits[] = "0123456789abcdef";
    std::string result;
    result.reserve(36);
    for (std::size_t i = 0; i < bytes.size(); ++i) {
        if (i == 4 || i == 6 || i == 8 || i == 10) result.push_back('-');
        result.push_back(digits[bytes[i] >> 4]);
        result.push_back(digits[bytes[i] & 0x0F]);
    }
    return result;
}

}  // namespace sundeck::sync
