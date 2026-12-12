// SPDX-License-Identifier: GPL-3.0-or-later
// Based on LIVI by Lasse Heitgres (https://github.com/f-io/LIVI).
import Foundation

struct VehicleDataStream {
    enum Lane: String, CaseIterable {
        case normal = "3E2F3C61-AAD0-42CB-A8AA-BF22186DA62E"
        case high = "FF4A6720-F2BE-4F56-A3E1-DB3B4E37D634"
        init?(client: Any?) {
            if let text = client as? String { self.init(rawValue: text.uppercased()); return }
            guard let data = client as? Data, data.count == 16 else { return nil }
            let b = [UInt8](data)
            self.init(rawValue: UUID(uuid: (b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15])).uuidString)
        }
    }
    enum Kind: UInt32 { case sync = 0x73796e63, async = 0x6173796e, reply = 0x72706c79 }
    struct Packet {
        let kind: Kind
        let token: UInt64
        let body: Data
        func encoded() throws -> Data {
            guard body.count <= VehicleDataStream.maxBody else { throw ProtocolError.limitExceeded("vehicle packet") }
            var d = Data()
            func put<T: FixedWidthInteger>(_ value: T) {
                var be = value.bigEndian
                withUnsafeBytes(of: &be) { d.append(contentsOf: $0) }
            }
            put(UInt32(32 + body.count)); put(kind.rawValue); put(UInt64(0))
            put(UInt32(kind == .reply ? 0 : 0x636d6e64)); put(token); put(UInt32(0))
            d.append(body)
            return d
        }
    }
    static let maxBody = 512 * 1024
    private var buffer = Data()
    mutating func append(_ bytes: Data) throws -> [Packet] {
        guard bytes.count + buffer.count <= Self.maxBody * 2 + 64 else { throw ProtocolError.limitExceeded("vehicle stream buffer") }
        buffer.append(bytes)
        var result: [Packet] = [], offset = 0
        func number(_ index: Int, _ count: Int) -> UInt64 {
            buffer.dropFirst(index).prefix(count).reduce(0) { ($0 << 8) | UInt64($1) }
        }
        while buffer.count - offset >= 32 {
            let size = Int(number(offset, 4))
            guard (32...Self.maxBody + 32).contains(size) else { throw ProtocolError.malformed("vehicle packet length") }
            guard buffer.count - offset >= size else { break }
            if let kind = Kind(rawValue: UInt32(number(offset + 4, 4))) {
                result.append(Packet(kind: kind, token: number(offset + 20, 8),
                    body: Data(buffer.dropFirst(offset + 32).prefix(size - 32))))
            }
            offset += size
        }
        if offset > 0 { buffer.removeFirst(offset) }
        return result
    }
}
