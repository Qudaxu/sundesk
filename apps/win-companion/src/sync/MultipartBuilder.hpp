#pragma once

#include <cstddef>
#include <cstdint>
#include <istream>
#include <span>
#include <string>
#include <string_view>

namespace sundeck::sync {

class MultipartBuilder {
public:
    MultipartBuilder(std::string fileNameUtf8, std::uint64_t fileSize,
                     std::string boundary = "----SunDeckBoundary7MA4YWxkTrZu0gW");

    [[nodiscard]] const std::string& boundary() const noexcept;
    [[nodiscard]] const std::string& header() const noexcept;
    [[nodiscard]] const std::string& trailer() const noexcept;
    [[nodiscard]] std::uint64_t contentLength() const noexcept;
    [[nodiscard]] std::string contentType() const;

    [[nodiscard]] static std::string PercentEncodeFilename(std::string_view fileNameUtf8);

private:
    std::string boundary_;
    std::string header_;
    std::string trailer_;
    std::uint64_t fileSize_;
};

class MultipartStream {
public:
    MultipartStream(const MultipartBuilder& multipart, std::istream& file);

    std::size_t ReadSome(std::span<char> destination);
    [[nodiscard]] bool done() const noexcept;

private:
    enum class Phase { kHeader, kFile, kTrailer, kDone };

    std::size_t CopyString(std::string_view value, std::size_t& offset,
                           std::span<char> destination);

    const MultipartBuilder& multipart_;
    std::istream& file_;
    Phase phase_ = Phase::kHeader;
    std::size_t headerOffset_ = 0;
    std::size_t trailerOffset_ = 0;
    std::uint64_t remaining_;
};

}  // namespace sundeck::sync
