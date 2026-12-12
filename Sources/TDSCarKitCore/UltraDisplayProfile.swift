// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

struct UltraDisplayProfile {
    static let id = "b7e6c5a0-2222-4000-8000-000000000002"
    static let map = "maps:/car/instrumentcluster/map"
    static let width = 1280, height = 480, fps = 30
    let cluster: Bool
    let climate: Bool
    init(enabled: Bool, proposed: [String]) {
        cluster = enabled && proposed.contains("altScreen")
        climate = enabled && proposed.contains("vehicleStateProtocol")
    }
    var features: [String] {
        (cluster ? ["altScreen"] : []) + (climate ? ["vehicleStateProtocol"] : [])
    }
    static var display: [String: Any] {
        let area: [String: Any] = ["widthPixels": width, "heightPixels": height, "originXPixels": 0, "originYPixels": 0]
        var safe = area, view = area
        safe["drawUIOutsideSafeArea"] = true; view["safeArea"] = safe
        return ["uuid": id, "type": 111, "maxFPS": fps, "widthPixels": width, "heightPixels": height,
                "widthPhysical": 292, "heightPhysical": 110, "features": 0, "primaryInputDevice": 0,
                "viewAreas": [view], "initialViewArea": 0, "initialURL": map]
    }
    static func panels(_ displays: [[String: Any]]) -> [[String: Any]] {
        func panel(_ display: [String: Any], uid: String, streams: [String], instruments: Bool) -> [String: Any] {
            var result = display.filter { ["widthPixels", "heightPixels", "widthPhysical", "heightPhysical"].contains($0.key) }
            result["uid"] = uid + "-panel"; result["properties"] = instruments ? ["showsInstruments"] : []
            result["initialVideoStreams"] = streams.map { ["uuid": $0, "originXPixels": 0, "originYPixels": 0, "zIndex": 0] as [String: Any] }
            return result
        }
        var panels = displays.compactMap { d -> [String: Any]? in
            guard let uuid = d["uuid"] as? String else { return nil }
            return panel(d, uid: uuid, streams: [uuid], instruments: uuid == id)
        }
        if let size = displays.last {
            let uid = "b7e6c5a0-3333-4000-8000-000000000003"
            var local = panel(size, uid: uid, streams: [], instruments: true)
            local["displayPlugins"] = [["uid": uid + "-plugin", "videoStreams": [String]()] as [String: Any]]
            panels.append(local)
        }
        return panels
    }
}
