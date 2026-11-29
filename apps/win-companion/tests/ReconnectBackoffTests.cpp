#include <catch2/catch_test_macros.hpp>

#include "sync/ReconnectBackoff.hpp"

using sundeck::sync::ReconnectBackoff;

TEST_CASE("backoff doubles from one second and caps at thirty seconds") {
    ReconnectBackoff backoff;
    REQUIRE(backoff.NextDelay().count() == 1000);
    REQUIRE(backoff.NextDelay().count() == 2000);
    REQUIRE(backoff.NextDelay().count() == 4000);
    REQUIRE(backoff.NextDelay().count() == 8000);
    REQUIRE(backoff.NextDelay().count() == 16000);
    REQUIRE(backoff.NextDelay().count() == 30000);
    REQUIRE(backoff.NextDelay().count() == 30000);
    backoff.Reset();
    REQUIRE(backoff.failures() == 0);
    REQUIRE(backoff.NextDelay().count() == 1000);
}

TEST_CASE("jitter stays within twenty percent") {
    ReconnectBackoff low([] { return 0.0; });
    ReconnectBackoff high([] { return 1.0; });
    REQUIRE(low.NextDelay().count() == 800);
    REQUIRE(high.NextDelay().count() == 1200);
    for (int i = 0; i < 6; ++i) (void)high.NextDelay();
    REQUIRE(high.NextDelay().count() == 30000);
}
