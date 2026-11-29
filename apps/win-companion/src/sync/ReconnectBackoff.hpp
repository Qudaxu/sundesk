#pragma once

#include <chrono>
#include <functional>

namespace sundeck::sync {

class ReconnectBackoff {
public:
    using JitterSource = std::function<double()>;

    explicit ReconnectBackoff(JitterSource jitter = [] { return 0.5; });

    [[nodiscard]] std::chrono::milliseconds NextDelay();
    void Reset() noexcept;
    [[nodiscard]] unsigned int failures() const noexcept;

private:
    JitterSource jitter_;
    unsigned int failures_ = 0;
};

}  // namespace sundeck::sync
