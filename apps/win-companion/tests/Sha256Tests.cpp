#include <catch2/catch_test_macros.hpp>

#include "sync/Sha256.hpp"

using sundeck::sync::Sha256;

TEST_CASE("incremental SHA-256 matches the standard digest") {
    Sha256 hash;
    hash.Update("a");
    hash.Update("bc");
    REQUIRE(hash.FinalHex() == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
}

TEST_CASE("text normalization only replaces CRLF pairs") {
    REQUIRE(Sha256::NormalizeText("a\r\nb\rc\n") == "a\nb\rc\n");
    REQUIRE(Sha256::HashNormalizedText("a\r\nb") == Sha256::HashNormalizedText("a\nb"));
}
