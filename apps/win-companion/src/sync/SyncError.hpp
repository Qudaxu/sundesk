#pragma once

#include <stdexcept>
#include <string>
#include <string_view>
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
    // Optional non-sensitive local diagnostics, never sent over the wire.
    std::string diagnosticStage;
    unsigned long diagnosticNativeCode = 0;
};

inline void ClearRecoveredRemoteControlError(std::string_view status, std::string& errorCode,
                                             std::string& errorMessage) {
    if (status != "sync" && status != "applied") return;
    const bool isRemoteControlError = errorCode.starts_with("CONTROL_") ||
        (errorCode == "PROTO_BAD_REQUEST" &&
         (errorMessage.find("remote_control_request") != std::string::npos ||
          errorMessage.find("remote_state_sync") != std::string::npos));
    if (!isRemoteControlError) return;
    errorCode.clear();
    errorMessage.clear();
}

}  // namespace sundeck::sync
