#include "sync/Sha256.hpp"

#include <array>
#include <iomanip>
#include <sstream>
#include <stdexcept>

namespace sundeck::sync {

void Sha256::ContextDeleter::operator()(EVP_MD_CTX* context) const noexcept {
    EVP_MD_CTX_free(context);
}

Sha256::Sha256() : context_(EVP_MD_CTX_new()) {
    if (!context_ || EVP_DigestInit_ex(context_.get(), EVP_sha256(), nullptr) != 1) {
        throw std::runtime_error("failed to initialize SHA-256");
    }
}

Sha256::~Sha256() = default;
Sha256::Sha256(Sha256&&) noexcept = default;
Sha256& Sha256::operator=(Sha256&&) noexcept = default;

void Sha256::Update(std::span<const std::byte> bytes) {
    if (finalized_) throw std::logic_error("SHA-256 context already finalized");
    if (!bytes.empty() && EVP_DigestUpdate(context_.get(), bytes.data(), bytes.size()) != 1) {
        throw std::runtime_error("failed to update SHA-256");
    }
}

void Sha256::Update(std::string_view bytes) {
    Update(std::as_bytes(std::span(bytes.data(), bytes.size())));
}

std::string Sha256::FinalHex() {
    if (finalized_) throw std::logic_error("SHA-256 context already finalized");
    std::array<unsigned char, EVP_MAX_MD_SIZE> digest{};
    unsigned int length = 0;
    if (EVP_DigestFinal_ex(context_.get(), digest.data(), &length) != 1 || length != 32) {
        throw std::runtime_error("failed to finalize SHA-256");
    }
    finalized_ = true;
    std::ostringstream output;
    output << std::hex << std::setfill('0');
    for (unsigned int i = 0; i < length; ++i) {
        output << std::setw(2) << static_cast<unsigned int>(digest[i]);
    }
    return output.str();
}

std::string Sha256::Hex(std::span<const std::byte> bytes) {
    Sha256 hash;
    hash.Update(bytes);
    return hash.FinalHex();
}

std::string Sha256::Hex(std::string_view bytes) {
    Sha256 hash;
    hash.Update(bytes);
    return hash.FinalHex();
}

std::string Sha256::NormalizeText(std::string_view text) {
    std::string normalized;
    normalized.reserve(text.size());
    for (std::size_t i = 0; i < text.size(); ++i) {
        if (text[i] == '\r' && i + 1 < text.size() && text[i + 1] == '\n') {
            normalized.push_back('\n');
            ++i;
        } else {
            normalized.push_back(text[i]);
        }
    }
    return normalized;
}

std::string Sha256::HashNormalizedText(std::string_view text) {
    return Hex(NormalizeText(text));
}

bool Sha256::IsLowerHexDigest(std::string_view digest) noexcept {
    if (digest.size() != 64) return false;
    for (const char c : digest) {
        if ((c < '0' || c > '9') && (c < 'a' || c > 'f')) return false;
    }
    return true;
}

}  // namespace sundeck::sync
