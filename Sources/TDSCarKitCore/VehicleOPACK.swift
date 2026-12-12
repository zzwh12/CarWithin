// SPDX-License-Identifier: GPL-3.0-or-later
// CarPlay vehicle-state OPACK. Based on LIVI by Lasse Heitgres (https://github.com/f-io/LIVI).
import Foundation
import CoreFoundation

/// Vehicle-state messages use integer dictionary keys, signed errors, and object references.
enum VehicleOPACK {
    typealias Object = [AnyHashable: Any]
    private static let limit = 512 * 1024

    static func decode(_ data: Data) throws -> Any {
        guard data.count <= limit else { throw ProtocolError.limitExceeded("vehicle OPACK") }
        var reader = Reader(bytes: [UInt8](data))
        let result = try reader.value(depth: 0)
        guard reader.index == reader.bytes.count else { throw ProtocolError.malformed("vehicle OPACK trailing bytes") }
        return result
    }

    static func encode(_ value: Any) throws -> Data {
        var data = Data()
        try write(value, to: &data, depth: 0)
        return data
    }

    private static func little(_ n: UInt64, width: Int, into data: inout Data) {
        for i in 0..<width { data.append(UInt8(truncatingIfNeeded: n >> (i * 8))) }
    }
    private static func blob(_ bytes: Data, tag: UInt8, to data: inout Data) throws {
        guard bytes.count <= limit else { throw ProtocolError.limitExceeded("vehicle OPACK blob") }
        if bytes.count <= 32 { data.append(tag + UInt8(bytes.count)) }
        else {
            let width = bytes.count <= 255 ? 1 : bytes.count <= 65535 ? 2 : 3
            data.append(tag + 32 + UInt8(width))
            little(UInt64(bytes.count), width: width, into: &data)
        }
        data.append(bytes)
    }
    private static func write(_ value: Any, to data: inout Data, depth: Int) throws {
        guard depth <= 32, data.count <= limit else { throw ProtocolError.limitExceeded("vehicle OPACK output") }
        switch value {
        case is NSNull: data.append(4)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { data.append(n.boolValue ? 1 : 2) }
            else if ["d", "f"].contains(String(cString: n.objCType)) {
                data.append(0x36)
                little(n.doubleValue.bitPattern, width: 8, into: &data)
            } else {
                let v = n.int64Value
                if (0...39).contains(v) { data.append(8 + UInt8(v)); break }
                let width: Int
                if Int8(exactly: v) != nil { width = 1 }
                else if Int16(exactly: v) != nil { width = 2 }
                else if Int32(exactly: v) != nil { width = 4 }
                else { width = 8 }
                data.append(0x30 + UInt8(width.trailingZeroBitCount))
                little(UInt64(bitPattern: v), width: width, into: &data)
            }
        case let s as String: try blob(Data(s.utf8), tag: 0x40, to: &data)
        case let b as Data: try blob(b, tag: 0x70, to: &data)
        case let u as UUID:
            data.append(5)
            var uuid = u.uuid
            withUnsafeBytes(of: &uuid) { data.append(contentsOf: $0) }
        case let a as [Any]:
            guard a.count <= 4096 else { throw ProtocolError.limitExceeded("vehicle array") }
            data.append(0xd0 + UInt8(min(15, a.count)))
            for item in a { try write(item, to: &data, depth: depth + 1) }
            if a.count >= 15 { data.append(3) }
        case let m as Object:
            guard m.count <= 4096 else { throw ProtocolError.limitExceeded("vehicle dictionary") }
            data.append(0xe0 + UInt8(min(15, m.count)))
            for (k, v) in m {
                try write(k.base, to: &data, depth: depth + 1)
                try write(v, to: &data, depth: depth + 1)
            }
            if m.count >= 15 { data.append(3) }
        default: throw ProtocolError.malformed("vehicle OPACK value")
        }
        guard data.count <= limit else { throw ProtocolError.limitExceeded("vehicle OPACK output") }
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0
        var objects = [Any]()
        var items = 0

        mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
            guard n >= 0, n <= bytes.count - index else { throw ProtocolError.malformed("short vehicle OPACK") }
            let start = index
            index += n
            return bytes[start..<index]
        }
        mutating func number(_ width: Int) throws -> UInt64 {
            try take(width).reversed().reduce(0) { ($0 << 8) | UInt64($1) }
        }
        mutating func remember(_ x: Any) -> Any { objects.append(x); return x }

        mutating func value(depth: Int) throws -> Any {
            items += 1
            guard depth <= 32, items <= 16384 else { throw ProtocolError.limitExceeded("vehicle OPACK items") }
            let tag = Int(try number(1))
            switch tag {
            case 1, 2: return tag == 1
            case 4: return NSNull()
            case 5:
                let b = Array(try take(16))
                return remember(UUID(uuid: (b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15])))
            case 8...0x2f: return Int64(tag - 8)
            case 0x30...0x33:
                let width = 1 << (tag - 0x30), shift = (8 - width) * 8
                let bits = try number(width)
                return remember(Int64(bitPattern: bits << shift) >> shift)
            case 0x35:
                let bits = try number(4)
                return remember(Double(Float(bitPattern: UInt32(bits))))
            case 6, 0x36:
                let bits = try number(8)
                return remember(Double(bitPattern: bits))
            case 0x40...0x64, 0x70...0x94:
                let isString = tag < 0x70, code = tag - (isString ? 0x40 : 0x70)
                let length = code <= 32 ? code : Int(try number(code - 32))
                let slice = try take(length)
                if !isString { return remember(Data(slice)) }
                guard let text = String(bytes: slice, encoding: .utf8) else { throw ProtocolError.malformed("vehicle OPACK UTF-8") }
                return remember(text)
            case 0xa0...0xc4:
                let n = tag <= 0xc0 ? tag - 0xa0 : Int(try number(tag - 0xc0))
                guard objects.indices.contains(n) else { throw ProtocolError.malformed("vehicle OPACK reference") }
                return objects[n]
            case 0xd0...0xdf, 0xe0...0xef:
                let dict = tag >= 0xe0, count = tag & 15
                var list = [Any](), map = Object(), read = 0
                while read < count || count == 15 {
                    if count == 15, index < bytes.count, bytes[index] == 3 { index += 1; break }
                    guard read < 4096 else { throw ProtocolError.limitExceeded("vehicle OPACK collection") }
                    let item = try value(depth: depth + 1)
                    if dict {
                        let key: AnyHashable
                        if let text = item as? String { key = text }
                        else if let integer = item as? Int64 { key = integer }
                        else { throw ProtocolError.malformed("vehicle OPACK key") }
                        guard map[key] == nil else { throw ProtocolError.malformed("duplicate vehicle OPACK key") }
                        map[key] = try value(depth: depth + 1)
                    } else { list.append(item) }
                    read += 1
                }
                if dict { return map }
                return list
            default: throw ProtocolError.malformed("vehicle OPACK tag")
            }
        }
    }
}
