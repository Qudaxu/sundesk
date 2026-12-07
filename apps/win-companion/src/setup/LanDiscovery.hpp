#pragma once

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace sundeck::setup {

struct DiscoveredMacHost {
    std::string instance_name;
    std::string server_name;
    std::string host;
    std::uint16_t port = 48100;
    std::string fp_prefix;
};

class LanDiscovery {
public:
    LanDiscovery();
    ~LanDiscovery();
    LanDiscovery(const LanDiscovery&) = delete;
    LanDiscovery& operator=(const LanDiscovery&) = delete;

    void Start();
    void Stop();
    [[nodiscard]] std::vector<DiscoveredMacHost> Snapshot() const;

    [[nodiscard]] static bool HasDirectIPv4Route(const std::string& host);
    [[nodiscard]] static bool IsLocalAddress(const std::string& host);
    [[nodiscard]] static bool ProbeHostPort(const std::string& host,
                                            std::uint16_t port,
                                            int timeoutMs = 800);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace sundeck::setup
