#include <catch2/catch_test_macros.hpp>

#include <array>
#include <sstream>

#include "sync/MultipartBuilder.hpp"

using sundeck::sync::MultipartBuilder;
using sundeck::sync::MultipartStream;

TEST_CASE("file names are UTF-8 percent encoded") {
    REQUIRE(MultipartBuilder::PercentEncodeFilename("设计稿 v2.pdf") ==
            "%E8%AE%BE%E8%AE%A1%E7%A8%BF%20v2.pdf");
    REQUIRE(MultipartBuilder::PercentEncodeFilename("a-b_c.d~e") == "a-b_c.d~e");
}

TEST_CASE("multipart streaming is bounded and byte exact across tiny buffers") {
    const std::string payload = "abcdefghijklmnopqrstuvwxyz";
    MultipartBuilder builder("测试 file.bin", payload.size(), "----SunDeckTestBoundary");
    std::istringstream input(payload);
    MultipartStream stream(builder, input);
    std::string reconstructed;
    std::array<char, 7> buffer{};
    while (!stream.done()) {
        const auto count = stream.ReadSome(buffer);
        reconstructed.append(buffer.data(), count);
    }
    REQUIRE(reconstructed.size() == builder.contentLength());
    REQUIRE(reconstructed.find("name=\"file\"") != std::string::npos);
    REQUIRE(reconstructed.find("%E6%B5%8B%E8%AF%95%20file.bin") != std::string::npos);
    REQUIRE(reconstructed.find(payload) != std::string::npos);
    REQUIRE(reconstructed.ends_with(builder.trailer()));
}

TEST_CASE("empty files and premature EOF are handled") {
    MultipartBuilder emptyBuilder("empty.bin", 0);
    std::istringstream emptyInput;
    MultipartStream emptyStream(emptyBuilder, emptyInput);
    std::array<char, 1024> buffer{};
    REQUIRE(emptyStream.ReadSome(buffer) == emptyBuilder.contentLength());
    REQUIRE(emptyStream.done());

    MultipartBuilder shortBuilder("short.bin", 10);
    std::istringstream shortInput("abc");
    MultipartStream shortStream(shortBuilder, shortInput);
    REQUIRE_THROWS(shortStream.ReadSome(buffer));
}
