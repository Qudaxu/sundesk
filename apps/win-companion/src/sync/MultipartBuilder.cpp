#include "sync/MultipartBuilder.hpp"

#include <algorithm>
#include <array>
#include <cstring>
#include <stdexcept>

namespace sundeck::sync {

MultipartBuilder::MultipartBuilder(std::string fileNameUtf8, std::uint64_t fileSize,
                                   std::string boundary)
    : boundary_(std::move(boundary)), fileSize_(fileSize) {
    if (fileNameUtf8.empty() || fileNameUtf8.find_first_of("\r\n/\\") != std::string::npos) {
        throw std::invalid_argument("invalid upload file name");
    }
    if (boundary_.size() < 8 || boundary_.size() > 70 ||
        boundary_.find_first_of("\r\n\" ") != std::string::npos) {
        throw std::invalid_argument("invalid multipart boundary");
    }
    const auto encoded = PercentEncodeFilename(fileNameUtf8);
    header_ = "--" + boundary_ + "\r\n" +
              "Content-Disposition: form-data; name=\"file\"; filename=\"" + encoded + "\"\r\n" +
              "Content-Type: application/octet-stream\r\n\r\n";
    trailer_ = "\r\n--" + boundary_ + "--\r\n";
}

const std::string& MultipartBuilder::boundary() const noexcept { return boundary_; }
const std::string& MultipartBuilder::header() const noexcept { return header_; }
const std::string& MultipartBuilder::trailer() const noexcept { return trailer_; }

std::uint64_t MultipartBuilder::contentLength() const noexcept {
    return static_cast<std::uint64_t>(header_.size()) + fileSize_ +
           static_cast<std::uint64_t>(trailer_.size());
}

std::string MultipartBuilder::contentType() const {
    return "multipart/form-data; boundary=" + boundary_;
}

std::string MultipartBuilder::PercentEncodeFilename(std::string_view fileNameUtf8) {
    constexpr char digits[] = "0123456789ABCDEF";
    std::string encoded;
    encoded.reserve(fileNameUtf8.size() * 3);
    for (const unsigned char c : fileNameUtf8) {
        const bool unreserved = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                                (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~';
        if (unreserved) {
            encoded.push_back(static_cast<char>(c));
        } else {
            encoded.push_back('%');
            encoded.push_back(digits[c >> 4]);
            encoded.push_back(digits[c & 0x0F]);
        }
    }
    return encoded;
}

MultipartStream::MultipartStream(const MultipartBuilder& multipart, std::istream& file)
    : multipart_(multipart), file_(file), remaining_(multipart.contentLength() - multipart.header().size() - multipart.trailer().size()) {}

std::size_t MultipartStream::CopyString(std::string_view value, std::size_t& offset,
                                        std::span<char> destination) {
    const auto count = std::min(destination.size(), value.size() - offset);
    if (count > 0) {
        std::memcpy(destination.data(), value.data() + offset, count);
        offset += count;
    }
    return count;
}

std::size_t MultipartStream::ReadSome(std::span<char> destination) {
    if (destination.empty() || phase_ == Phase::kDone) return 0;
    std::size_t written = 0;
    while (written < destination.size() && phase_ != Phase::kDone) {
        if (phase_ == Phase::kHeader) {
            written += CopyString(multipart_.header(), headerOffset_, destination.subspan(written));
            if (headerOffset_ == multipart_.header().size()) {
                phase_ = remaining_ == 0 ? Phase::kTrailer : Phase::kFile;
            }
            continue;
        }
        if (phase_ == Phase::kFile) {
            const auto available = destination.size() - written;
            const auto wanted = static_cast<std::streamsize>(
                std::min<std::uint64_t>(available, remaining_));
            file_.read(destination.data() + written, wanted);
            const auto count = file_.gcount();
            if (count < 0 || (count == 0 && remaining_ != 0)) {
                throw std::runtime_error("unexpected end of upload file");
            }
            written += static_cast<std::size_t>(count);
            remaining_ -= static_cast<std::uint64_t>(count);
            if (remaining_ == 0) phase_ = Phase::kTrailer;
            if (count < wanted && remaining_ != 0) {
                throw std::runtime_error("upload file changed while streaming");
            }
            continue;
        }
        if (phase_ == Phase::kTrailer) {
            written += CopyString(multipart_.trailer(), trailerOffset_, destination.subspan(written));
            if (trailerOffset_ == multipart_.trailer().size()) phase_ = Phase::kDone;
        }
    }
    return written;
}

bool MultipartStream::done() const noexcept { return phase_ == Phase::kDone; }

}  // namespace sundeck::sync
