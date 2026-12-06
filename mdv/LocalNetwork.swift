import Darwin
import Foundation
import SystemConfiguration

struct IPv4Interface: Equatable {
    let name: String
    let address: UInt32
    let netmask: UInt32
}

enum LocalNetwork {
    static func parseIPv4(_ string: String) -> UInt32? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: UInt32 = 0
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let octet = UInt32(part), octet <= 255 else { return nil }
            result = result << 8 | octet
        }
        return result
    }

    static func format(_ address: UInt32) -> String {
        [24, 16, 8, 0].map { String((address >> UInt32($0)) & 0xFF) }.joined(separator: ".")
    }

    static func isPrivate(_ address: UInt32) -> Bool {
        address & 0xFF00_0000 == 0x0A00_0000
            || address & 0xFFF0_0000 == 0xAC10_0000
            || address & 0xFFFF_0000 == 0xC0A8_0000
    }

    static func usableInterfaces(_ interfaces: [IPv4Interface]) -> [IPv4Interface] {
        interfaces.filter { $0.name.hasPrefix("en") && isPrivate($0.address) && $0.netmask != 0 }
    }

    static func isAllowedSource(_ address: UInt32, interfaces: [IPv4Interface]) -> Bool {
        if address & 0xFF00_0000 == 0x7F00_0000 { return true }
        return usableInterfaces(interfaces).contains { $0.address & $0.netmask == address & $0.netmask }
    }

    static func shareHost(
        localHostName: String?,
        primaryInterfaceName: String?,
        interfaces: [IPv4Interface]
    ) -> String? {
        let usable = usableInterfaces(interfaces)
        guard let first = usable.first else { return nil }
        if let localHostName, !localHostName.isEmpty { return "\(localHostName).local" }
        let chosen = usable.first { $0.name == primaryInterfaceName } ?? first
        return format(chosen.address)
    }

    static func interfaces() -> [IPv4Interface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var result: [IPv4Interface] = []
        var cursor = head
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            let flags = Int32(entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let addr = entry.ifa_addr, let mask = entry.ifa_netmask,
                  addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let address = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            result.append(IPv4Interface(name: String(cString: entry.ifa_name), address: address, netmask: netmask))
        }
        return result
    }

    static func currentShareHost() -> String? {
        let localHostName = SCDynamicStoreCopyLocalHostName(nil) as String?
        let global = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        return shareHost(
            localHostName: localHostName,
            primaryInterfaceName: global?["PrimaryInterface"] as? String,
            interfaces: interfaces())
    }
}
