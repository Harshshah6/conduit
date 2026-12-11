import Darwin
import Foundation

public enum NetworkAddressHelper {
    /// Returns active non-loopback, non-link-local IPv4 LAN addresses sorted by interface priority (en0/Wi-Fi first).
    public static func localIPv4Addresses() -> [String] {
        var addresses: [(iface: String, ip: String)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return []
        }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, !isLoopback, let addr = interface.ifa_addr else { continue }

            if addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let res = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let ip = String(cString: hostname)
                    if !ip.hasPrefix("169.254.") {
                        let name = String(cString: interface.ifa_name)
                        addresses.append((name, ip))
                    }
                }
            }
        }

        // Prefer en0, en1, bridge/usb interfaces deterministically.
        return addresses
            .sorted { lhs, rhs in
                if lhs.iface == "en0" && rhs.iface != "en0" { return true }
                if rhs.iface == "en0" && lhs.iface != "en0" { return false }
                return lhs.iface < rhs.iface
            }
            .map(\.ip)
    }
}
