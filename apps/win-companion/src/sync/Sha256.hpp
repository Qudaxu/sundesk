#pragma once

#include <cstddef>
#include <memory>
#include <span>
#include <string>
#include <string_view>

#include <openssl/evp.h>

namespace sundeck::sync {

class Sha256 {
public:
    Sha256();
    ~Sha256();
    Sha256(Sha256&&) noexcept;
    Sha256& operator=(Sha256&&) noexcept;
    Sha256(const Sha256&) = delete;
    Sha256& operator=(const Sha256&) = delete;

    void Update(std::span<const std::byte> bytes);
    void Update(std::string_view bytes);
    [[nodiscard]] std::string FinalHex();

    [[nodiscard]] static std::string Hex(std::span<const std::byte> bytes);
    [[nodiscard]] static std::string Hex(std::string_view bytes);
    [[nodiscard]] static std::string NormalizeText(std::string_view text);
    [[nodiscard]] static std::string HashNormalizedText(std::string_view text);
    [[nodiscard]] static bool IsLowerHexDigest(std::string_view digest) noexcept;

private:
    struct ContextDeleter {
        void operator()(EVP_MD_CTX* context) const noexcept;
    };
    std::unique_ptr<EVP_MD_CTX, ContextDeleter> context_;
    bool finalized_ = false;
};

}  // namespace sundeck::sync
