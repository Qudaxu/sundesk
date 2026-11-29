// AsyncLogger.cpp — spdlog async rotating file logger with redaction filter.

#include "logging/AsyncLogger.hpp"

#include <filesystem>
#include <memory>
#include <system_error>

#include <spdlog/async.h>
#include <spdlog/async_logger.h>
#include <spdlog/details/thread_pool.h>
#include <spdlog/formatter.h>
#include <spdlog/pattern_formatter.h>
#include <spdlog/sinks/rotating_file_sink.h>
#include <spdlog/sinks/stdout_color_sinks.h>
#include <spdlog/spdlog.h>

#include "logging/Redactor.hpp"

namespace sundeck::log {

namespace {

constexpr std::size_t kQueueSlots = 4096;      // ring queue depth
constexpr std::size_t kMaxLogBytes = 5 * 1024 * 1024;  // 5 MiB
constexpr std::size_t kMaxLogFiles = 3;
constexpr char kLoggerName[] = "sundeck";

// Wraps the standard pattern formatter and runs Redact() over each finished
// line, so no Bearer token / PIN / license key can ever reach disk.
class RedactingFormatter final : public spdlog::formatter {
public:
    RedactingFormatter()
        : inner_(spdlog::details::make_unique<spdlog::pattern_formatter>(
              "%Y-%m-%d %H:%M:%S.%e [%l] %v")) {}

    void format(const spdlog::details::log_msg& msg,
                spdlog::memory_buf_t& dest) override {
        const std::size_t start = dest.size();
        inner_->format(msg, dest);
        const std::string_view written(reinterpret_cast<const char*>(dest.data()) + start,
                                        dest.size() - start);
        const std::string redacted = Redact(written);
        if (redacted.size() != written.size()) {
            dest.resize(start);
            dest.append(redacted.data(), redacted.data() + redacted.size());
        }
    }

    std::unique_ptr<spdlog::formatter> clone() const override {
        return std::make_unique<RedactingFormatter>();
    }

private:
    std::unique_ptr<spdlog::formatter> inner_;
};

}  // namespace

bool Initialize(const std::wstring& logDir) {
    if (spdlog::get(kLoggerName) != nullptr) {
        return true;  // idempotent
    }
    namespace fs = std::filesystem;
    std::error_code ec;
    fs::create_directories(fs::path(logDir), ec);
    if (ec) {
        return false;
    }
    const fs::path file = fs::path(logDir) / L"win-companion.log";
    // spdlog's vcpkg build uses narrow filename_t (no SPDLOG_WCHAR_FILENAMES);
    // path::string() yields the native narrow encoding, matching the CRT's
    // fopen expectations on Windows.
    auto fileSink = std::make_shared<spdlog::sinks::rotating_file_sink_mt>(
        file.string(), kMaxLogBytes, kMaxLogFiles);

    // One dedicated background worker via the global registry pool;
    // overrun_oldest drops the OLDEST queued entry under pressure instead of
    // blocking UI or clipboard message handling.
    spdlog::init_thread_pool(kQueueSlots, 1);
    auto logger = std::make_shared<spdlog::async_logger>(
        kLoggerName, std::move(fileSink), spdlog::thread_pool(),
        spdlog::async_overflow_policy::overrun_oldest);
    logger->set_formatter(std::make_unique<RedactingFormatter>());
    logger->set_level(spdlog::level::info);
    // Low-frequency lifecycle logging — flush every entry immediately so
    // the log file is observable while the app is running (default behavior
    // buffers until shutdown otherwise).
    logger->flush_on(spdlog::level::info);
    spdlog::register_logger(logger);
    spdlog::set_default_logger(logger);
    return true;
}

spdlog::logger* Log() {
    auto logger = spdlog::get(kLoggerName);
    return logger != nullptr ? logger.get() : spdlog::default_logger().get();
}

void Shutdown() {
    auto logger = spdlog::get(kLoggerName);
    if (logger != nullptr) {
        logger->flush();
    }
    spdlog::shutdown();
}

}  // namespace sundeck::log
