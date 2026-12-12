#include "license/LicenseStore.hpp"

#include <fstream>
#include <memory>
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

namespace {

using FileHandle = std::unique_ptr<void, decltype(&::CloseHandle)>;

FileHandle OpenStore(const std::filesystem::path& path, DWORD access) {
    const HANDLE file = ::CreateFileW(path.c_str(), access, FILE_SHARE_READ,
                                     nullptr, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (file != INVALID_HANDLE_VALUE) return FileHandle(file, ::CloseHandle);
    const DWORD error = ::GetLastError();
    if (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND)
        return FileHandle(nullptr, ::CloseHandle);
    throw std::runtime_error("failed to open legacy license");
}

std::string ReadEncrypted(HANDLE file) {
    LARGE_INTEGER size{};
    if (!::GetFileSizeEx(file, &size) || size.QuadPart <= 0 || size.QuadPart > 65536)
        throw std::runtime_error("invalid legacy license size");
    std::string encrypted(static_cast<std::size_t>(size.QuadPart), '\0');
    DWORD read = 0;
    const auto length = static_cast<DWORD>(encrypted.size());
    if (!::ReadFile(file, encrypted.data(), length, &read, nullptr) || read != length)
        throw std::runtime_error("failed to read legacy license");
    return encrypted;
}

}  // namespace

std::optional<std::string> LicenseStore::Revision() const {
    const auto file = OpenStore(filePath_, GENERIC_READ);
    if (!file) return std::nullopt;
    return sync::Sha256::Hex(ReadEncrypted(file.get()));
}

std::optional<StoredLicenseRecord> LicenseStore::Load(std::string_view expectedRevision) const {
    const auto file = OpenStore(filePath_, GENERIC_READ);
    if (!file) return std::nullopt;
    auto encrypted = ReadEncrypted(file.get());
    if (!expectedRevision.empty() && sync::Sha256::Hex(encrypted) != expectedRevision)
        return std::nullopt;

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
    const auto source = json.find("source");
    record.source = source != json.end() && source->is_string() ? source->get<std::string>() : "manual";
    if (record.license_key.empty()) return std::nullopt;
    return record;
}

bool LicenseStore::ClearIfRevision(std::string_view expectedRevision) const {
    if (expectedRevision.empty()) return false;
    // Prevent replacement between reading the encrypted bytes and marking this handle for deletion.
    const auto file = OpenStore(filePath_, GENERIC_READ | DELETE);
    if (!file || sync::Sha256::Hex(ReadEncrypted(file.get())) != expectedRevision) return false;
    FILE_DISPOSITION_INFO disposition{TRUE};
    if (!::SetFileInformationByHandle(file.get(), FileDispositionInfo, &disposition, sizeof(disposition)))
        throw std::runtime_error("failed to remove verified legacy license");
    return true;
}

#ifdef SUNDECK_LEGACY_LICENSE_FIXTURES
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

#endif

}  // namespace sundeck::license
