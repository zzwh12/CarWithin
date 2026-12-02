import Foundation

enum CarbitDiscovery {
    static let serviceType = "_EasyConn._tcp."
    static let lastConnectedKey = "carbitLastConnectedAddress"
    typealias Browse = (_ check: () throws -> Void) throws -> [String]

    static func isLocalAddress(_ text: String) -> Bool {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 4 else { return false }
        let octets = fields.compactMap { UInt8($0) }
        guard octets.count == 4, octets.map({ String($0) }).joined(separator: ".") == text else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) ||
               (octets[0] == 192 && octets[1] == 168)
    }

    /// An explicit address may be routed. Only reuse a cached address on its own subnet.
    static func select<T>(localIP: String, preferred: String?, lastConnected: String?, subnet: [String],
                          advertised: () throws -> [String],
                          connect: ([String], TimeInterval) throws -> T?) throws -> T? {
        var tried: Set<String> = [localIP]
        func attempt(_ addresses: [String], timeout: TimeInterval) throws -> T? {
            let candidates = addresses.filter { isLocalAddress($0) && tried.insert($0).inserted }
            return candidates.isEmpty ? nil : try connect(candidates, timeout)
        }

        let cached = lastConnected.flatMap { subnet.contains($0) ? $0 : nil }
        if let selected = try attempt([preferred, cached].compactMap { $0 }, timeout: 2) { return selected }
        if let selected = try attempt(advertised(), timeout: 2) { return selected }
        return try attempt(subnet, timeout: 0.4)
    }
}
