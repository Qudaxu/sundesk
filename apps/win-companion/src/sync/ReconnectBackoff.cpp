#include "sync/ReconnectBackoff.hpp"

#include <algorithm>
#include <stdexcept>

namespace sundeck::sync {

ReconnectBackoff::ReconnectBackoff(JitterSource jitter) : jitter_(std::move(jitter)) {
    if (!jitter_) throw std::invalid_argument("missing reconnect jitter source");
}

std::chrono::milliseconds ReconnectBackoff::NextDelay() {
    const unsigned int exponent = std::min(failures_, 5u);
    const auto base = std::min<std::int64_t>(1000LL << exponent, 30000);
    const double sample = std::clamp(jitter_(), 0.0, 1.0);
    const double multiplier = 0.8 + sample * 0.4;
    ++failures_;
    const auto delayed = static_cast<std::int64_t>(base * multiplier);
    return std::chrono::milliseconds(std::min<std::int64_t>(delayed, 30000));
}

void ReconnectBackoff::Reset() noexcept {
    failures_ = 0;
}

unsigned int ReconnectBackoff::failures() const noexcept {
    return failures_;
}

}  // namespace sundeck::sync
