#include <catch2/catch_test_macros.hpp>

#include <array>
#include <cstddef>
#include <filesystem>
#include <fstream>
#include <optional>
#include <span>
#include <string>
#include <vector>

#include "sync/FileDownloadReceiver.hpp"
#include "sync/Sha256.hpp"
#include "sync/SyncError.hpp"

using namespace sundeck::sync;

namespace {

struct ScopedTempDir {
    explicit ScopedTempDir(const std::string& name)
        : path(std::filesystem::temp_directory_path() / ("sundeck-test-" + name)) {
        std::error_code ec;
        std::filesystem::remove_all(path, ec);
        std::filesystem::create_directories(path, ec);
    }
    ~ScopedTempDir() {
        std::error_code ec;
        std::filesystem::remove_all(path, ec);
    }
    std::filesystem::path path;
};

}  // namespace

TEST_CASE("SanitizeWindowsFilename handles UTF-8, illegal chars, trailing dots, and reserved DOS names") {
    REQUIRE(SanitizeWindowsFilename("设计稿 v2.pdf") == "设计稿 v2.pdf");
    REQUIRE(SanitizeWindowsFilename("a<b>c:d\"e|f?g*h.txt") == "a_b_c_d_e_f_g_h.txt");
    REQUIRE(SanitizeWindowsFilename("  report.txt. . ") == "report.txt");
    REQUIRE(SanitizeWindowsFilename("CON") == "_CON");
    REQUIRE(SanitizeWindowsFilename("con.txt") == "_con.txt");
    REQUIRE(SanitizeWindowsFilename("nul.tar.gz") == "_nul.tar.gz");
    REQUIRE(SanitizeWindowsFilename("COM1.log") == "_COM1.log");
    REQUIRE(SanitizeWindowsFilename("lpt9") == "_lpt9");
}

TEST_CASE("SanitizeWindowsFilename rejects traversal, separators, control chars, and >255 byte names") {
    const std::vector<std::string> badNames = {
        "",
        ".",
        "..",
        "../secret.txt",
        "dir/file.txt",
        "dir\\file.txt",
        "bad..name.txt",
        "a\tb.txt",
        "line\nbreak.txt",
        std::string("a\0b.txt", 7),
        std::string(256, 'a'),
        "   . .   "
    };
    for (const auto& name : badNames) {
        try {
            (void)SanitizeWindowsFilename(name);
            FAIL("Expected rejection for bad filename");
        } catch (const SyncError& err) {
            REQUIRE(err.code == "FILE_INVALID_FILENAME");
        }
    }
}

TEST_CASE("IsPathStrictlyInsideDirectory and ResolveUniqueFilePath enforce inbox isolation without overwrite") {
    ScopedTempDir dir("inbox-isolation");
    REQUIRE(IsPathStrictlyInsideDirectory(dir.path, dir.path / "photo.png"));
    REQUIRE_FALSE(IsPathStrictlyInsideDirectory(dir.path, dir.path));
    REQUIRE_FALSE(IsPathStrictlyInsideDirectory(dir.path, dir.path / ".." / "outside.png"));

    const auto p0 = ResolveUniqueFilePath(dir.path, "report.pdf");
    REQUIRE(p0.filename() == "report.pdf");
    {
        std::ofstream f(p0, std::ios::binary);
        f << "first";
    }

    const auto p1 = ResolveUniqueFilePath(dir.path, "report.pdf");
    REQUIRE(p1.filename() == "report (1).pdf");
    {
        std::ofstream f(p1, std::ios::binary);
        f << "second";
    }

    const auto p2 = ResolveUniqueFilePath(dir.path, "report.pdf");
    REQUIRE(p2.filename() == "report (2).pdf");
}

TEST_CASE("EnsureSufficientDiskSpace throws FILE_INSUFFICIENT_SPACE when probe reports low disk") {
    ScopedTempDir dir("disk-space");
    auto plentyProbe = [](const std::filesystem::path&) -> std::optional<std::uint64_t> {
        return 1024ULL * 1024ULL;
    };
    REQUIRE_NOTHROW(EnsureSufficientDiskSpace(dir.path, 512ULL * 1024ULL, plentyProbe));

    try {
        EnsureSufficientDiskSpace(dir.path, 2ULL * 1024ULL * 1024ULL, plentyProbe);
        FAIL("Expected FILE_INSUFFICIENT_SPACE");
    } catch (const SyncError& err) {
        REQUIRE(err.code == "FILE_INSUFFICIENT_SPACE");
    }
}

TEST_CASE("StreamingFileDownloadWriter commits valid SHA-256 streams and cleans up .tmp on error or abort") {
    ScopedTempDir dir("stream-writer");
    const std::string partA = "SunDeck-Phase2-";
    const std::string partB(65536, 'Z');
    const std::string full = partA + partB;
    const std::string expectedSha = Sha256::Hex(full);

    {
        std::ofstream existing(dir.path / "hello.txt", std::ios::binary);
        existing << "keep-existing";
    }

    StreamingFileDownloadWriter writer(dir.path, "550e8400-e29b-41d4-a716-446655440000", "hello.txt");
    const auto tmpPath = writer.tempPath();
    REQUIRE(std::filesystem::exists(tmpPath));

    writer.WriteChunk(std::as_bytes(std::span(partA.data(), partA.size())));
    writer.WriteChunk(std::as_bytes(std::span(partB.data(), partB.size())));
    const auto result = writer.Commit(full.size(), expectedSha);

    REQUIRE(result.saved_name == "hello (1).txt");
    REQUIRE(result.size_bytes == full.size());
    REQUIRE(result.sha256 == expectedSha);
    REQUIRE(std::filesystem::exists(result.saved_path));
    REQUIRE_FALSE(std::filesystem::exists(tmpPath));

    StreamingFileDownloadWriter mismatchWriter(dir.path, "550e8400-e29b-41d4-a716-446655440001", "bad.bin");
    const auto badTmp = mismatchWriter.tempPath();
    mismatchWriter.WriteChunk(std::as_bytes(std::span(partA.data(), partA.size())));
    try {
        (void)mismatchWriter.Commit(partA.size(), std::string(64, '0'));
        FAIL("Expected FILE_HASH_MISMATCH");
    } catch (const SyncError& err) {
        REQUIRE(err.code == "FILE_HASH_MISMATCH");
    }
    REQUIRE_FALSE(std::filesystem::exists(badTmp));
    REQUIRE_FALSE(std::filesystem::exists(dir.path / "bad.bin"));

    StreamingFileDownloadWriter abortWriter(dir.path, "550e8400-e29b-41d4-a716-446655440002", "cancel.bin");
    const auto abortTmp = abortWriter.tempPath();
    abortWriter.WriteChunk(std::as_bytes(std::span(partA.data(), partA.size())));
    abortWriter.Abort();
    REQUIRE_FALSE(std::filesystem::exists(abortTmp));
}
