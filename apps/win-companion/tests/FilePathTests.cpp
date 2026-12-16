#include <catch2/catch_test_macros.hpp>

#include <string>
#include <vector>

#include "sync/FilePath.hpp"
#include "sync/SyncError.hpp"

using namespace sundeck::sync;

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
