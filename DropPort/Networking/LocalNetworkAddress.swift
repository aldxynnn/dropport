import Darwin
import Foundation

nonisolated struct NetworkInterfaceSummary: Equatable, Sendable {
    let primaryIPv4: String?
    let interfaceName: String?
    let isSimulator: Bool
    let allAddresses: [String]

    var effectiveHost: String? {
        if let primaryIPv4 {
            return primaryIPv4
        }
        return isSimulator ? "127.0.0.1" : nil
    }

    var simulatorLocalhostHint: String? {
        isSimulator ? "127.0.0.1" : nil
    }
}

nonisolated enum LocalNetworkAddress {
    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    /// Discovers the best local LAN IPv4 address (preferring Wi-Fi `en0`, then hotspot `bridge100`,
    /// then other private LAN interfaces) without making any outbound network calls.
    static func currentSummary() -> NetworkInterfaceSummary {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return NetworkInterfaceSummary(
                primaryIPv4: nil,
                interfaceName: nil,
                isSimulator: isSimulator,
                allAddresses: []
            )
        }
        defer { freeifaddrs(ifaddrPointer) }

        struct Candidate {
            let interface: String
            let ip: String
            let priority: Int
        }

        var candidates: [Candidate] = []
        var pointer: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let current = pointer {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET),
               let namePtr = interface.ifa_name {
                let name = String(cString: namePtr)
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if result == 0 {
                    let ipBytes = hostBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                    let ip = String(decoding: ipBytes, as: UTF8.self)
                    if let priority = interfacePriority(name: name, ip: ip) {
                        candidates.append(Candidate(interface: name, ip: ip, priority: priority))
                    }
                }
            }
            pointer = interface.ifa_next
        }

        candidates.sort { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority < rhs.priority
            }
            return lhs.interface < rhs.interface
        }

        var uniqueAddresses: [String] = []
        for candidate in candidates where !uniqueAddresses.contains(candidate.ip) {
            uniqueAddresses.append(candidate.ip)
        }

        let best = candidates.first
        return NetworkInterfaceSummary(
            primaryIPv4: best?.ip,
            interfaceName: best?.interface,
            isSimulator: isSimulator,
            allAddresses: uniqueAddresses
        )
    }

    static func isPrivateLANIPv4(_ ip: String) -> Bool {
        let octets = ip.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }
        if octets[0] == 10 { return true }
        if octets[0] == 192 && octets[1] == 168 { return true }
        if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
        return false
    }

    private static func interfacePriority(name: String, ip: String) -> Int? {
        // Ignore link-local autoconfig (169.254.x.x) and cellular (pdp_ip*) interfaces.
        if ip.hasPrefix("169.254.") || name.hasPrefix("pdp_ip") || name.hasPrefix("lo") {
            return nil
        }
        // Ignore VPN/tunnel interfaces for local LAN sharing unless nothing else is available.
        if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("awdl") || name.hasPrefix("llw") {
            return nil
        }

        let privateBonus = isPrivateLANIPv4(ip) ? 0 : 10
        if name == "en0" { return 0 + privateBonus }
        if name == "bridge100" { return 1 + privateBonus }
        if name.hasPrefix("en") { return 2 + privateBonus }
        if name.hasPrefix("bridge") { return 3 + privateBonus }
        return 20 + privateBonus
    }
}
