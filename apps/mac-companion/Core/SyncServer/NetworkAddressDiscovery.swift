import Darwin
import Foundation

public enum NetworkAddressDiscovery {
    public static func discoverCandidates() -> [CandidateNetworkAddress] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return []
        }
        defer { freeifaddrs(ifaddrPtr) }

        var results: [CandidateNetworkAddress] = []
        var seenAddresses = Set<String>()

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }

            let flags = Int32(entry.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let sockaddr = entry.pointee.ifa_addr else {
                continue
            }

            let family = Int32(sockaddr.pointee.sa_family)
            let ifName = entry.pointee.ifa_name.map { String(cString: $0) } ?? "unknown"

            if family == AF_INET {
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let rc = getnameinfo(
                    sockaddr,
                    socklen_t(MemoryLayout<sockaddr_in>.size),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                guard rc == 0 else { continue }
                let ip = String(cString: hostBuffer)
                guard !ip.hasPrefix("127."), !ip.hasPrefix("169.254.") else { continue }
                let isPointToPoint = (flags & IFF_POINTOPOINT) != 0
                guard let kind = advertisedIPv4Kind(ip, isPointToPoint: isPointToPoint) else { continue }
                guard seenAddresses.insert(ip).inserted else { continue }
                results.append(CandidateNetworkAddress(
                    address: ip,
                    interfaceName: ifName,
                    kind: kind,
                    isIPv6: false
                ))
            } else if family == AF_INET6 {
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let rc = getnameinfo(
                    sockaddr,
                    socklen_t(MemoryLayout<sockaddr_in6>.size),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                guard rc == 0 else { continue }
                var ip = String(cString: hostBuffer)
                if let zoneIndex = ip.firstIndex(of: "%") {
                    ip = String(ip[..<zoneIndex])
                }
                let lower = ip.lowercased()
                guard lower != "::1",
                      !lower.hasPrefix("fe80:") else {
                    continue
                }
                guard seenAddresses.insert(lower).inserted else { continue }

                let kind = classifyIPv6(lower)
                results.append(CandidateNetworkAddress(
                    address: lower,
                    interfaceName: ifName,
                    kind: kind,
                    isIPv6: true
                ))
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.kind != rhs.kind {
                return lhs.kind < rhs.kind
            }
            return lhs.address < rhs.address
        }
    }

    static func advertisedIPv4Kind(_ ip: String, isPointToPoint: Bool) -> NetworkAddressKind? {
        let kind = classifyIPv4(ip)
        // Private tunnel addresses cannot serve as LAN endpoints for pairing.
        if isPointToPoint && kind == .lanIPv4 { return nil }
        return kind
    }

    public static func classifyIPv4(_ ip: String) -> NetworkAddressKind {
        var addr = in_addr()
        guard inet_pton(AF_INET, ip, &addr) == 1 else {
            return .other
        }
        let hostOrder = UInt32(bigEndian: addr.s_addr)
        // Tailscale CGNAT 100.64.0.0/10
        if (hostOrder & 0xFFC0_0000) == 0x6440_0000 {
            return .tailscaleIPv4
        }
        // RFC1918: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
        if (hostOrder & 0xFF00_0000) == 0x0A00_0000 ||
           (hostOrder & 0xFFF0_0000) == 0xAC10_0000 ||
           (hostOrder & 0xFFFF_0000) == 0xC0A8_0000 {
            return .lanIPv4
        }
        return .other
    }

    public static func classifyIPv6(_ ip: String) -> NetworkAddressKind {
        var addr = in6_addr()
        guard inet_pton(AF_INET6, ip, &addr) == 1 else {
            return .other
        }
        let bytes = withUnsafeBytes(of: addr) { Array($0) }
        guard bytes.count == 16 else { return .other }

        // Tailscale IPv6: fd7a:115c:a1e0::/48
        if bytes[0] == 0xFD && bytes[1] == 0x7A &&
           bytes[2] == 0x11 && bytes[3] == 0x5C &&
           bytes[4] == 0xA1 && bytes[5] == 0xE0 {
            return .tailscaleIPv6
        }
        // Global Unicast 2000::/3
        if (bytes[0] & 0xE0) == 0x20 {
            return .publicIPv6
        }
        return .other
    }

    public static func buildPairingURI(
        host: String,
        port: UInt16,
        pin: String,
        certSHA256: String
    ) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedHost: String
        if trimmed.contains(":") && !trimmed.hasPrefix("[") {
            formattedHost = "[\(trimmed)]"
        } else {
            formattedHost = trimmed
        }
        return "sundeck://pair?host=\(formattedHost)&port=\(port)&pin=\(pin)&fp=\(certSHA256.lowercased())"
    }

    public static func buildNetworkProfile(
        from candidates: [CandidateNetworkAddress] = discoverCandidates(),
        remoteAccessIntent: Bool? = nil
    ) -> NetworkProfile {
        let lanHosts = candidates.filter { $0.kind == .lanIPv4 }.map(\.address)
        if remoteAccessIntent == false {
            return NetworkProfile(
                remoteAccessEnabled: false,
                tailscaleHost: nil,
                lanHosts: lanHosts,
                publicIPv6Hosts: []
            )
        }
        let tailscale = candidates.first(where: { $0.kind == .tailscaleIPv4 || $0.kind == .tailscaleIPv6 })?.address
        let publicIPv6 = candidates.filter { $0.kind == .publicIPv6 }.map(\.address)
        let remoteEnabled = remoteAccessIntent ?? ((tailscale != nil) || !publicIPv6.isEmpty)
        return NetworkProfile(
            remoteAccessEnabled: remoteEnabled,
            tailscaleHost: tailscale,
            lanHosts: lanHosts,
            publicIPv6Hosts: publicIPv6
        )
    }
}
