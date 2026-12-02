#pragma once

#include <stdexcept>
#include <string>
#include <utility>

namespace sundeck::sync {

class SyncError : public std::runtime_error {
public:
    SyncError(std::string errorCode, std::string message, unsigned int httpStatus = 0,
              bool canRetry = false)
        : std::runtime_error(std::move(message)),
          code(std::move(errorCode)),
          status(httpStatus),
          retryable(canRetry) {}

    std::string code;
    unsigned int status;
    bool retryable;
};

}  // namespace sundeck::sync
