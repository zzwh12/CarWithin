// SPDX-License-Identifier: GPL-3.0-or-later
// Based on LIVI by Lasse Heitgres (https://github.com/f-io/LIVI).
import Foundation
import CoreFoundation

/// The only writable backend is a simulator owned by one verified CarPlay session.
final class UltraVehicleState {
    enum Control: Int, CaseIterable {
        case power = 514, compressor = 515, zone = 519, temperature = 520, fanPower = 524, fan = 525
    }
    struct Snapshot: Equatable {
        var power = true, compressor = true, zone = true, fanPower = true
        var temperature = 21.0
        var fan = 3
    }
    private(set) var snapshot = Snapshot()
    private var subscriptions = Set<Int>()
    var onChange: ((Snapshot) -> Void)?
    var onCommand: ((String) -> Void)?

    private struct Field {
        let iid: Int, type: Int, format: Int, initial: Any
        var range: [Any] = []
        var writable = true
        var descriptor: [String: Any] {
            var d: [String: Any] = ["iid": iid, "type": type, "format": format, "mutable": writable,
                "writable": writable, "oemWritable": true, "priority": 1, "initialValue": initial]
            if range.count == 3 {
                d["minimumValue"] = range[0]; d["maximumValue"] = range[1]; d["stepValue"] = range[2]
            }
            if iid == Control.temperature.rawValue { d["units"] = 1082 }
            if format == 10 { d["maximumLength"] = 65535 }
            return d
        }
    }
    private static let groups: [(iid: Int, type: Int, fields: [Field])] = [
        (513, 0x11000001, [Field(iid: 514, type: 0x31000002, format: 0, initial: true),
                           Field(iid: 515, type: 0x31000003, format: 0, initial: true)]),
        (518, 0x11000002, [Field(iid: 519, type: 0x30000002, format: 0, initial: true),
                           Field(iid: 520, type: 0x31000017, format: 9, initial: 21.0, range: [16.0,28.0,0.5]),
                           Field(iid: 522, type: 0x36000065, format: 10, initial: "seat_front_left", writable: false)]),
        (523, 0x11000007, [Field(iid: 524, type: 0x30000002, format: 0, initial: true),
                           Field(iid: 525, type: 0x31000012, format: 1, initial: 3, range: [0,7,1]),
                           Field(iid: 531, type: 0x36000065, format: 10, initial: "seat_front", writable: false)]),
        (769, 0x20000001, [Field(iid: 770, type: 0x48000004, format: 10, initial: "5Seater", writable: false)])
    ]
    private static let accessories: [[String: Any]] = {
        let services = groups.map { ["iid": $0.iid, "type": $0.type, "characteristics": $0.fields.map(\.descriptor)] as [String: Any] }
        return [["iid": 512, "type": 0x01000001, "version": "1.0", "services": Array(services.dropLast())],
                ["iid": 768, "type": 0x01200002, "version": "1.0", "services": Array(services.suffix(1))]]
    }()
    static var info: [String: Any] {
        ["protocolVersion": "1.0", "pluginCount": 1, "pluginMapping": ["CarWithin": 0],
         "pluginConfigs": [["name": "CarWithin", "pluginID": 0, "accessories": accessories] as [String: Any]]]
    }
    private var values = Dictionary(uniqueKeysWithValues: UltraVehicleState.groups.flatMap { $0.fields }.map { ($0.iid, $0.initial) })
    struct Messages {
        var reply: Data?
        var notification: Data?
    }
    typealias Object = VehicleOPACK.Object
    static func wrap(_ command: Object) throws -> Data {
        try VehicleOPACK.encode(["pluginID": 0, "pluginData": try VehicleOPACK.encode(command)] as Object)
    }
    static func unwrap(_ data: Data) throws -> Object? {
        guard let outer = try VehicleOPACK.decode(data) as? Object, outer["pluginID"] as? Int64 == 0,
              let body = outer["pluginData"] as? Data else { return nil }
        return try VehicleOPACK.decode(body) as? Object
    }
    private func set(_ id: Int, _ value: Any, changed: inout [Int: Any]) -> Bool {
        guard let control = Control(rawValue: id), let n = value as? NSNumber else { return false }
        let previous = snapshot
        let normalized: Any
        switch control {
        case .power, .compressor, .zone, .fanPower:
            guard CFGetTypeID(n) == CFBooleanGetTypeID() || [0.0, 1.0].contains(n.doubleValue) else { return false }
            normalized = n.boolValue
            switch control {
            case .power: snapshot.power = n.boolValue
            case .compressor: snapshot.compressor = n.boolValue
            case .zone: snapshot.zone = n.boolValue
            default: snapshot.fanPower = n.boolValue
            }
        case .temperature:
            let t = n.doubleValue
            guard CFGetTypeID(n) != CFBooleanGetTypeID(), (16...28).contains(t), (t * 2).rounded() == t * 2 else { return false }
            normalized = t; snapshot.temperature = t
        case .fan:
            let f = n.doubleValue
            guard CFGetTypeID(n) != CFBooleanGetTypeID(), (0...7).contains(f), f.rounded() == f else { return false }
            normalized = Int(f); snapshot.fan = Int(f)
        }
        values[id] = normalized
        if previous != snapshot, subscriptions.contains(id) { changed[id] = normalized }
        return true
    }
    private func notify(_ changed: [Int: Any]) throws -> Data? {
        changed.isEmpty ? nil : try Self.wrap(["command": "updateNotify", "values": changed])
    }
    func setLocal(_ control: Control, value: Any) throws -> Data? {
        var changed: [Int: Any] = [:]
        let previous = snapshot
        guard set(control.rawValue, value, changed: &changed) else { return nil }
        if previous != snapshot { onChange?(snapshot) }
        return try notify(changed)
    }
    func clearSubscriptions() { subscriptions.removeAll() }

    func handle(_ data: Data) throws -> Messages {
        guard let message = try Self.unwrap(data), let command = message["command"] as? String,
              let tx = message["transactionID"] else { return Messages() }
        var answer: Object = ["transactionID": tx], changed: [Int: Any] = [:]
        switch command {
        case "configRequest":
            answer["command"] = "configResponse"
            answer["values"] = ["accessories": Self.accessories]
        case "registerRequest", "unregisterRequest", "readRequest":
            guard let ids = message["values"] as? [Int64] else { return Messages() }
            var found: [Int: Any] = [:], errors: [Int: Int] = [:]
            for id in ids.compactMap(Int.init(exactly:)) {
                guard let value = values[id] else { errors[id] = -6727; continue }
                if command == "registerRequest" { subscriptions.insert(id) }
                if command == "unregisterRequest" { subscriptions.remove(id) }
                found[id] = value
            }
            answer["command"] = String(command.dropLast(7)) + "Response"
            answer["values"] = found
            if !errors.isEmpty { answer["errors"] = errors }
        case "writeRequest":
            guard let requested = message["values"] as? Object else { return Messages() }
            let previous = snapshot
            var errors: [Int: Int] = [:]
            for (key, value) in requested {
                guard let wireID = key.base as? Int64, let id = Int(exactly: wireID) else { continue }
                errors[id] = set(id, value, changed: &changed) ? 0 : -6727
            }
            if snapshot != previous { onChange?(snapshot) }
            answer["command"] = "writeResponse"; answer["errors"] = errors
        case "controlRequest":
            let ids = (message["values"] as? Object)?.keys.compactMap { $0.base as? Int64 } ?? []
            answer["command"] = "controlResponse"; answer["values"] = Object()
            answer["errors"] = Dictionary(uniqueKeysWithValues: ids.map { ($0, -6735) })
        default: return Messages()
        }
        onCommand?(command)
        return Messages(reply: try Self.wrap(answer), notification: try notify(changed))
    }
}
