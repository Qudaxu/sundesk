#include <catch2/catch_test_macros.hpp>

#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <filesystem>
#include <mutex>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

#include "license/LicenseStore.hpp"
#include "sync/CredentialStore.hpp"
#include "sync/SyncClientService.hpp"

namespace {

using sundeck::license::LicenseStore;
using sundeck::sync::CredentialStore;
using sundeck::sync::SavedDevices;
using sundeck::sync::SyncClientService;
using sundeck::sync::SyncCredentials;

struct TempSyncDir {
    const std::filesystem::path root = std::filesystem::temp_directory_path() /
        ("sundeck-sync-service-test-" + CredentialStore::NewUuid());

    TempSyncDir() { std::filesystem::create_directories(root); }
    ~TempSyncDir() {
        std::error_code ignored;
        std::filesystem::remove_all(root, ignored);
    }
};

std::uint16_t AllocateUnusedLoopbackPort() {
    WSADATA wsa{};
    if (::WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
        return 48999;
    }
    SOCKET sock = ::socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (sock == INVALID_SOCKET) {
        ::WSACleanup();
        return 48999;
    }
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = ::htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    std::uint16_t port = 48999;
    if (::bind(sock, reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) == 0) {
        int len = sizeof(addr);
        if (::getsockname(sock, reinterpret_cast<sockaddr*>(&addr), &len) == 0) {
            port = ::ntohs(addr.sin_port);
        }
    }
    ::closesocket(sock);
    ::WSACleanup();
    return port == 0 ? 48999 : port;
}

class EventWaiter {
public:
    void Push(nlohmann::json event) {
        {
            std::lock_guard lock(mutex_);
            events_.push_back(std::move(event));
        }
        cv_.notify_all();
    }

    bool WaitFor(const std::string& type, std::size_t minCount, std::chrono::milliseconds timeout) {
        std::unique_lock lock(mutex_);
        return cv_.wait_for(lock, timeout, [&] {
            std::size_t count = 0;
            for (const auto& ev : events_) {
                if (ev.value("type", "") == type) ++count;
            }
            return count >= minCount;
        });
    }

    std::vector<nlohmann::json> Snapshot() {
        std::lock_guard lock(mutex_);
        return events_;
    }

private:
    std::mutex mutex_;
    std::condition_variable cv_;
    std::vector<nlohmann::json> events_;
};

}  // namespace

TEST_CASE("Pairing URI pointing to Windows explains the local address conflict", "[sync][pairing]") {
    const TempSyncDir temp;
    const CredentialStore credStore(temp.root / "sync_credentials.dat");
    const LicenseStore licenseStore(temp.root / "license.dat");
    EventWaiter waiter;
    SyncClientService::Callbacks callbacks;
    callbacks.onEvent = [&waiter](const nlohmann::json& event) { waiter.Push(event); };
    SyncClientService service(credStore, std::move(callbacks), licenseStore);
    service.Start();

    service.PairWithUri("sundeck://pair?host=127.0.0.1&port=48100&pin=123456&fp=" + std::string(64, 'a'));
    REQUIRE(waiter.WaitFor("pairing_result", 1, std::chrono::seconds(3)));
    const auto events = waiter.Snapshot();
    REQUIRE(events.size() >= 2);
    const auto& error = events[events.size() - 2];
    CHECK(error.value("type", "") == "error");
    CHECK(error.value("code", "") == "PROTO_BAD_REQUEST");
    CHECK(error.value("message", "").find("口令指向本机地址") != std::string::npos);
    CHECK(events.back().value("status", "") == "failed");
    CHECK(credStore.Load().devices.empty());
}

TEST_CASE("RemoveDevice succeeds cleanly when Mac is offline without crashing or sticking DEVICE_BUSY",
          "[sync][devices][regression]") {
    const TempSyncDir temp;
    const auto offlinePort = AllocateUnusedLoopbackPort();
    const CredentialStore credStore(temp.root / "sync_credentials.dat");
    const LicenseStore licenseStore(temp.root / "license.dat");

    const std::string token(48, 't');
    const std::string cert(64, 'c');

    SavedDevices initial;
    initial.activeId = "mac-offline-1";
    initial.devices.emplace("mac-offline-1", SyncCredentials{
        token, "mac-offline-1", "Offline Mac 1", "127.0.0.1", offlinePort, cert, "win-client-1", std::nullopt
    });
    initial.devices.emplace("mac-offline-2", SyncCredentials{
        token, "mac-offline-2", "Offline Mac 2", "127.0.0.1", offlinePort, cert, "win-client-1", std::nullopt
    });
    credStore.Save(initial);
    licenseStore.ForDevice("mac-offline-1").Save({"fixture-key-1", "manual"});
    licenseStore.ForDevice("mac-offline-2").Save({"fixture-key-2", "manual"});

    EventWaiter waiter;
    {
        SyncClientService::Callbacks callbacks;
        callbacks.onEvent = [&waiter](const nlohmann::json& ev) { waiter.Push(ev); };

        SyncClientService service(credStore, std::move(callbacks), licenseStore);
        service.Start();

        // Remove active offline device, repeat remove of missing ID, and immediately remove second offline device.
        service.RemoveDevice("mac-offline-1");
        REQUIRE(waiter.WaitFor("device_action_done", 1, std::chrono::seconds(3)));

        service.RemoveDevice("mac-offline-1");
        REQUIRE(waiter.WaitFor("device_action_done", 2, std::chrono::seconds(3)));

        service.RemoveDevice("mac-offline-2");
        REQUIRE(waiter.WaitFor("device_action_done", 3, std::chrono::seconds(3)));
    }

    const auto persisted = credStore.Load();
    CHECK(persisted.devices.empty());
    CHECK(persisted.activeId.empty());
    REQUIRE(licenseStore.ForDevice("mac-offline-1").Load());
    CHECK(licenseStore.ForDevice("mac-offline-1").Load()->license_key == "fixture-key-1");
    REQUIRE(licenseStore.ForDevice("mac-offline-2").Load());
    CHECK(licenseStore.ForDevice("mac-offline-2").Load()->license_key == "fixture-key-2");

    bool sawDeviceBusy = false;
    for (const auto& ev : waiter.Snapshot()) {
        if (ev.value("type", "") == "error" && ev.value("code", "") == "DEVICE_BUSY") {
            sawDeviceBusy = true;
        }
    }
    CHECK_FALSE(sawDeviceBusy);
}

TEST_CASE("SyncClientService survives throwing callbacks and immediate destruction during offline RemoveDevice",
          "[sync][devices][regression]") {
    const TempSyncDir temp;
    const auto offlinePort = AllocateUnusedLoopbackPort();
    const CredentialStore credStore(temp.root / "sync_credentials.dat");
    const LicenseStore licenseStore(temp.root / "license.dat");

    SavedDevices initial;
    initial.activeId = "mac-offline-throw";
    initial.devices.emplace("mac-offline-throw", SyncCredentials{
        std::string(48, 'y'), "mac-offline-throw", "Offline Mac",
        "127.0.0.1", offlinePort, std::string(64, 'd'), "win-client-2", std::nullopt
    });
    credStore.Save(initial);

    std::atomic<int> eventCount = 0;
    {
        SyncClientService::Callbacks callbacks;
        callbacks.onEvent = [&eventCount](const nlohmann::json&) {
            ++eventCount;
            throw std::runtime_error("simulated UI callback failure");
        };

        SyncClientService service(credStore, std::move(callbacks), licenseStore);
        service.Start();
        service.RemoveDevice("mac-offline-throw");
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
        // Destructor runs immediately while offline Unpair may still be queued/running.
    }

    CHECK(eventCount.load() >= 1);
}
