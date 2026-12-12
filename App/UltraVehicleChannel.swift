// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit

/// A bidirectional type-130 lane. All callbacks run on the owning media session queue.
final class UltraVehicleChannel {
    let id: UInt64
    let listener: MediaTCPListener
    private var connection: MediaTCPConnection?
    private let cipher: ControlCipher
    private var parser = VehicleDataStream()
    var onBody: ((Data) throws -> Void)?
    var onConnectionChanged: (() -> Void)?
    var onError: ((Error) -> Void)?
    var connected: Bool { connection != nil }
    init(id: UInt64, seed: UInt64, secret: SymmetricKey, queue: DispatchQueue, peer: String) throws {
        self.id = id
        listener = try MediaTCPListener(queue: queue, peerAddress: peer)
        let salt = "DataStream-Salt\(seed)"
        cipher = ControlCipher(readKey: PairVerify.derive(secret, salt: salt, info: "DataStream-Output-Encryption-Key"),
                               writeKey: PairVerify.derive(secret, salt: salt, info: "DataStream-Input-Encryption-Key"))
        listener.onConnection = { [weak self] socket in self?.accept(socket) }
    }
    private func accept(_ socket: MediaTCPConnection) {
        guard connection == nil else { socket.stop(); return }
        listener.stop()
        connection = socket
        socket.onBytes = { [weak self] bytes in
            guard let self else { return }
            do {
                for p in try self.parser.append(self.cipher.receive(bytes)) {
                    if p.kind == .sync { try self.send(.init(kind: .reply, token: p.token, body: Data())) }
                    if p.kind != .reply, !p.body.isEmpty { try self.onBody?(p.body) }
                }
            } catch { self.onError?(error); throw error }
        }
        socket.onClose = { [weak self] in self?.stop() }
        socket.start()
        onConnectionChanged?()
    }
    func sendBody(_ body: Data) throws { try send(.init(kind: .async, token: 0, body: body)) }
    private func send(_ p: VehicleDataStream.Packet) throws {
        guard let connection else { throw ProtocolError.malformed("vehicle lane closed") }
        let plain = try p.encoded()
        var encrypted = Data()
        for offset in stride(from: 0, to: plain.count, by: 1024) {
            encrypted.append(try cipher.encrypt(Data(plain.dropFirst(offset).prefix(1024))))
        }
        do { try connection.send(encrypted) } catch { stop(); throw error }
    }
    func stop() {
        listener.stop()
        guard let socket = connection else { return }
        connection = nil; socket.onClose = nil; socket.stop()
        onConnectionChanged?()
    }
    deinit { listener.stop(); connection?.stop() }
}
