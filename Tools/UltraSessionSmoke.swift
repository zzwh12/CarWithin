// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit
import Darwin

/// Exercises both vehicle-state lanes and a separate altScreen over real loopback sockets.
@main
enum UltraSessionSmoke {
    static func expect(_ good: Bool, _ message: String) throws {
        if !good { throw ProtocolError.malformed(message) }
    }
    static func connect(_ port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_port = port.bigEndian; address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let rc = withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0 else { close(fd); throw POSIXError(.ECONNREFUSED) }
        return fd
    }
    static func writeAll(_ fd: Int32, _ bytes: Data) throws {
        try bytes.withUnsafeBytes { b in
            var p = 0
            while p < bytes.count {
                let n = Darwin.write(fd, b.baseAddress!.advanced(by: p), bytes.count - p)
                guard n > 0 else { throw POSIXError(.EIO) }; p += n
            }
        }
    }
    final class Peer {
        let fd: Int32, cipher: ControlCipher
        var parser = VehicleDataStream(), pending: [VehicleDataStream.Packet] = []
        init(_ port: UInt16, _ secret: SymmetricKey, _ seed: UInt64) throws {
            fd = try connect(port)
            let salt = "DataStream-Salt\(seed)"
            cipher = ControlCipher(readKey: PairVerify.derive(secret, salt: salt, info: "DataStream-Input-Encryption-Key"),
                                   writeKey: PairVerify.derive(secret, salt: salt, info: "DataStream-Output-Encryption-Key"))
        }
        func send(_ request: VehicleOPACK.Object) throws {
            let body = try UltraVehicleState.wrap(request)
            let p = try VehicleDataStream.Packet(kind: .sync, token: 19, body: body).encoded()
            let bytes = try cipher.encrypt(p)
            try writeAll(fd, Data(bytes.prefix(7))); try writeAll(fd, Data(bytes.dropFirst(7)))
        }
        func next() throws -> VehicleDataStream.Packet {
            while pending.isEmpty {
                var data = [UInt8](repeating: 0, count: 2048)
                let n = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
                guard n > 0 else { throw POSIXError(.ETIMEDOUT) }
                pending += try parser.append(cipher.receive(Data(data.prefix(n))))
            }
            return pending.removeFirst()
        }
        func request(_ name: String, _ values: Any) throws -> VehicleOPACK.Object {
            try send(["command": name, "values": values, "transactionID": 9])
            let ack = try next()
            try expect(ack.kind == .reply && ack.token == 19 && ack.body.isEmpty, "sync acknowledgement")
            let response = try next()
            guard let dictionary = try UltraVehicleState.unwrap(response.body) else { throw ProtocolError.malformed("reply") }
            return dictionary
        }
        deinit { close(fd) }
    }
    static func main() throws {
        let secret = SymmetricKey(data: Data(repeating: 27, count: 32)), queue = DispatchQueue(label: "test.ultra")
        let session = UltraMediaSession(profile: .init(enabled: true, proposed: ["altScreen","vehicleStateProtocol"]),
                                        queue: queue, secret: secret, peer: "127.0.0.1")
        defer { queue.sync { session.stop() } }
        let frame = DispatchSemaphore(value: 0), bothLanes = DispatchSemaphore(value: 0)
        var commands = [[String: Any]](), received = Data()
        var links = 0
        queue.sync {
            session.command = { commands.append($0); return true }
            session.onVideo = { bytes, _ in received = bytes; frame.signal() }
            session.onStatus = { status in
                if status?.climate == .connected { links += 1; if links == 2 { bothLanes.signal() } }
            }
        }
        func lane(_ kind: VehicleDataStream.Lane, seed: UInt64) throws -> (Peer, UInt64) {
            let reply = try queue.sync { try session.setupLane(["clientTypeUUID": kind.rawValue, "seed": NSNumber(value: seed)]) }
            let peer = try Peer(reply["dataPort"] as! UInt16, secret, seed)
            return (peer, reply["streamID"] as! UInt64)
        }
        let (normal, normalID) = try lane(.normal, seed: 1), (high, highID) = try lane(.high, seed: UInt64.max - 1)
        try expect(normalID != highID && bothLanes.wait(timeout: .now() + 5) == .success, "independent vehicle lanes")
        let config = try normal.request("configRequest", [])
        try expect(config["command"] as? String == "configResponse" && config["transactionID"] as? Int64 == 9, "climate configuration")
        _ = try normal.request("registerRequest", [520])
        let screenID: UInt64 = 1234
        let reply = try queue.sync { try session.setupScreen(["streamConnectionID": NSNumber(value: screenID)]) }
        let screen = try connect(reply["dataPort"] as! UInt16)
        defer { close(screen) }
        let nal = Data([0,0,0,1,0x65,0x01])
        var header = Data(repeating: 0, count: 128); header[0] = UInt8(nal.count + 16)
        let key = PairVerify.derive(secret, salt: "DataStream-Salt\(screenID)", info: "DataStream-Output-Encryption-Key")
        let box = try ChaChaPoly.seal(nal, using: key, nonce: .init(data: Data(count: 12)), authenticating: header)
        try writeAll(screen, header + box.ciphertext + box.tag)
        try expect(frame.wait(timeout: .now() + 5) == .success, "received cluster picture")
        try queue.sync {
            try expect(received == nal && commands.map { $0["type"] as? String } == ["showUI","forceKeyFrame"], "cluster activation")
            try expect(commands.allSatisfy { ($0["params"] as? [String:String])?["uuid"] == UltraDisplayProfile.id }, "cluster UUID")
            session.teardown(["streamConnectionID": screenID], type: 111)
        }
        _ = try normal.request("writeRequest", [520:23.5])
        let first = try UltraVehicleState.unwrap(high.next().body)
        try expect(first?["command"] as? String == "updateNotify", "high-priority subscription update")
        queue.sync { session.teardown(["streamID": highID], type: 130); session.setClimate(.temperature, value: 24.0) }
        let second = try UltraVehicleState.unwrap(normal.next().body)
        try expect((second?["values"] as? VehicleOPACK.Object)?[520] as? Double == 24.0, "local edit notified on surviving lane")
        let read = try normal.request("readRequest", [520])
        try expect((read["values"] as? VehicleOPACK.Object)?[520] as? Double == 24.0, "phone readback")
        print("Ultra loopback passed: encrypted altScreen, normal and high data streams, bidirectional simulated climate, selective teardown")
    }
}
