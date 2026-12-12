#include <catch2/catch_test_macros.hpp>

#include "sync/FileBrowseProtocol.hpp"

using namespace sundeck::sync;

namespace {
constexpr auto kRootId = "b45ec129-300b-4335-a479-b7175c6aadd4";
}

TEST_CASE("File browse roots decode only the granted root and its display name") {
    REQUIRE(ParseFsRoots(R"({"roots":[]})").empty());
    const auto roots = ParseFsRoots(
        R"({"roots":[{"root_id":"b45ec129-300b-4335-a479-b7175c6aadd4","name":"文档"}]})");
    REQUIRE(roots.size() == 1);
    CHECK(roots.front().id == kRootId);
    CHECK(roots.front().name == "文档");
    CHECK_THROWS(ParseFsRoots(
        R"({"roots":[{"root_id":"not-a-uuid","name":"Projects"}]})"));
    CHECK_THROWS(ParseFsRoots(R"({"roots":[],"roots":[]})"));
    CHECK_THROWS(ParseFsRoots(R"({"roots":[],"absolute_path":"/Users/Owner"})"));
}

TEST_CASE("File browse list accepts over-limit items but requires immediate unique children") {
    const auto response = R"({"entries":[{"path":"Docs/文稿.mov","kind":"file","size_bytes":4294967297,"modified_at":0,"revision":"rev-1"}]})";
    const auto entries = ParseFsList(response, "Docs");
    REQUIRE(entries.size() == 1);
    CHECK(entries.front().path == "Docs/文稿.mov");
    CHECK(entries.front().sizeBytes == 4294967297ULL);
    CHECK_THROWS(ParseFsList(response, ""));
    CHECK_THROWS(ParseFsList(R"({"entries":[{"path":"../document","kind":"file","size_bytes":0,"modified_at":0,"revision":"rev-1"}]})", ""));
    CHECK_THROWS(ParseFsList(R"({"entries":[{"path":"Document","kind":"file","size_bytes":9223372036854775808,"modified_at":0,"revision":"rev-1"}]})", ""));
    CHECK_THROWS(ParseFsList(R"({"entries":[{"path":"A","kind":"file","size_bytes":0,"modified_at":0,"revision":"1"},{"path":"A","kind":"directory","size_bytes":0,"modified_at":0,"revision":"2"}]})", ""));
}

TEST_CASE("File browse mutations require relative non-root paths and exact response identity") {
    CHECK_NOTHROW(MakeFsListRequest(kRootId, "", false));
    CHECK_NOTHROW(MakeFsMkdirRequest(kRootId, "Docs/文稿"));
    for (const std::string path : {"", ".", "..", "Root/../Escape", "/absolute", "back\\slash",
                                   "double//slash", "trailing/", "new\nline"}) {
        CAPTURE(path);
        CHECK_THROWS(MakeFsMkdirRequest(kRootId, path));
    }
    CHECK_THROWS(MakeFsMkdirRequest(kRootId, std::string("embedded\0nul", 12)));
    CHECK_THROWS(MakeFsMkdirRequest(kRootId, std::string("invalid-\xff")));
    CHECK_THROWS(MakeFsStatBatchRequest(kRootId, {"A", "A"}));
    CHECK_THROWS(MakeFsStatBatchRequest(kRootId, {}));
    CHECK_THROWS(MakeFsStatBatchRequest(kRootId, std::vector<std::string>(129, "A")));

    const auto response = R"({"path":"New","kind":"directory","size_bytes":0,"modified_at":123,"revision":"rev-2"})";
    CHECK(ParseFsMkdir(response, "New").kind == FsKind::Directory);
    CHECK_THROWS(ParseFsMkdir(response, "Other"));
}

TEST_CASE("File preflight response must match request count and order") {
    const auto response = R"({"entries":[{"path":"A","kind":"file","size_bytes":1,"modified_at":0,"revision":"1"},{"path":"B","kind":"directory","size_bytes":0,"modified_at":0,"revision":"2"}]})";
    CHECK(ParseFsStatBatch(response, {"A", "B"}).at(1).kind == FsKind::Directory);
    CHECK_THROWS(ParseFsStatBatch(response, {"B", "A"}));
    CHECK_THROWS(ParseFsStatBatch(response, {"A"}));
}
