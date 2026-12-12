// SPDX-License-Identifier: GPL-3.0-or-later
// DiPlay cluster display and LIVI vehicle-state interoperability for the experimental receiver.
import Foundation
import CryptoKit

struct UltraDashboardStatus {
    enum Cluster { case unavailable, offered, listening, connected, playing }
    enum Climate { case unavailable, offered, connected }
    var cluster: Cluster
    var climate: Climate
    var snapshot = UltraVehicleState.Snapshot()
    var lastCommand: String?
    var writes = 0, notifications = 0
}

/// Created only for the opt-in profile, after authentication and initial SETUP.
final class UltraMediaSession {
    let profile: UltraDisplayProfile
    var onLog: ((String) -> Void)?
    var onStatus: ((UltraDashboardStatus?) -> Void)?
    var onResetVideo: (() -> Void)?
    var onVideo: ((Data, VideoCodec) -> Void)?
    var command: (([String: Any]) -> Bool)?
    private let queue: DispatchQueue, secret: SymmetricKey, peer: String
    private var status: UltraDashboardStatus
    private var screenListener: MediaTCPListener?, screenSocket: MediaTCPConnection?
    private var screenID: UInt64?
    private var lanes: [VehicleDataStream.Lane: UltraVehicleChannel] = [:]
    private var laneID: UInt64 = 0
    private let vehicle: UltraVehicleState?
    private var shown = false
    private var lastKeyframe: TimeInterval = -.infinity
    private var stopped = false

    init(profile: UltraDisplayProfile, queue: DispatchQueue, secret: SymmetricKey, peer: String) {
        self.profile = profile; self.queue = queue; self.secret = secret; self.peer = peer
        status = .init(cluster: profile.cluster ? .offered : .unavailable, climate: profile.climate ? .offered : .unavailable)
        vehicle = profile.climate ? UltraVehicleState() : nil
        vehicle?.onChange = { [weak self] state in self?.status.snapshot = state; self?.publish() }
        vehicle?.onCommand = { [weak self] name in
            guard let self else { return }
            if self.status.lastCommand != name { self.onLog?(CWL("模拟空调收到 iPhone 请求：{1}", [name])) }
            if name == "writeRequest" { self.status.writes += 1 }
            self.status.lastCommand = name; self.publish()
        }
    }
    func publish() { if !stopped { onStatus?(status) } }

    func setupScreen(_ stream: [String: Any]) throws -> [String: Any] {
        guard profile.cluster, let id = stream["streamConnectionID"] as? NSNumber else { throw ProtocolError.malformed("altScreen SETUP") }
        let listener = try MediaTCPListener(queue: queue, peerAddress: peer)
        let screen = ScreenStream(secret: secret, connectionID: id.uint64Value)
        closeScreen(); screenID = id.uint64Value; screenListener = listener
        status.cluster = .listening; publish()
        listener.onConnection = { [weak self, weak listener] socket in
            guard let self, let listener, self.screenListener === listener, self.screenSocket == nil else { socket.stop(); return }
            self.screenSocket = socket; listener.stop()
            self.status.cluster = .connected; self.publish()
            socket.onBytes = { [weak self, weak socket] bytes in
                guard let self, let socket, self.screenSocket === socket else { return }
                do {
                    for unit in try screen.append(bytes) {
                        if self.status.cluster != .playing, let nals = try? AnnexB.units(in: unit),
                           nals.contains(where: { screen.codec.isRandomAccess($0) }) {
                            self.status.cluster = .playing; self.publish()
                            self.onLog?(CWL("仪表副屏收到首个关键帧（{1}）", [screen.codec.displayName]))
                        }
                        self.onVideo?(unit, screen.codec)
                    }
                } catch { self.onLog?(CWL("仪表视频读取失败：{1}", [error.localizedDescription])); throw error }
            }
            socket.onClose = { [weak self, weak socket] in
                guard let self, let socket, self.screenSocket === socket else { return }
                self.closeScreen(); self.publish()
            }
            socket.start(); self.showCluster()
            self.retryFirstFrame(socket, remaining: 3)
        }
        onLog?(CWL("仪表副屏 111 已分配端口 {1}", [String(listener.port)]))
        return ["type": 111, "dataPort": listener.port]
    }
    func showCluster() {
        guard screenSocket != nil, !shown else { return }
        shown = command?(["type": "showUI", "params": ["uuid": UltraDisplayProfile.id, "url": UltraDisplayProfile.map]]) == true
        if shown { requestKeyframe() }
    }
    func eventClosed() { shown = false }
    func requestKeyframe() {
        let now = ProcessInfo.processInfo.systemUptime
        guard screenSocket != nil, now - lastKeyframe >= 0.5 else { return }
        if command?(["type": "forceKeyFrame", "params": ["uuid": UltraDisplayProfile.id]]) == true { lastKeyframe = now }
    }
    private func retryFirstFrame(_ socket: MediaTCPConnection, remaining: Int) {
        queue.asyncAfter(deadline: .now() + 3) { [weak self, weak socket] in
            guard let self, let socket, self.screenSocket === socket, self.status.cluster != .playing else { return }
            self.showCluster(); self.requestKeyframe()
            if remaining > 1 { self.retryFirstFrame(socket, remaining: remaining - 1) }
        }
    }
    private func closeScreen() {
        screenListener?.stop(); screenListener = nil
        screenSocket?.onClose = nil; screenSocket?.stop(); screenSocket = nil
        if screenID != nil { onResetVideo?() }
        screenID = nil; lastKeyframe = -.infinity; shown = false
        status.cluster = profile.cluster ? .offered : .unavailable
    }

    func setupLane(_ stream: [String: Any]) throws -> [String: Any] {
        guard let vehicle, let lane = VehicleDataStream.Lane(client: stream["clientTypeUUID"]),
              let seed = stream["seed"] as? NSNumber, laneID < UInt64.max else { throw ProtocolError.malformed("vehicle DataStream SETUP") }
        laneID += 1
        let channel = try UltraVehicleChannel(id: laneID, seed: seed.uint64Value, secret: secret, queue: queue, peer: peer)
        lanes.removeValue(forKey: lane)?.stop()
        lanes[lane] = channel
        channel.onConnectionChanged = { [weak self] in self?.updateLanes() }
        channel.onError = { [weak self] error in self?.onLog?(CWL("车辆状态通道读取失败：{1}", [error.localizedDescription])) }
        channel.onBody = { [weak self, weak channel] data in
            guard let self, let channel, self.lanes[lane] === channel else { return }
            let result = try vehicle.handle(data)
            if let reply = result.reply { try channel.sendBody(reply) }
            if let notification = result.notification { self.notify(notification) }
        }
        onLog?(CWL("已分配模拟空调数据通道 {1}", [String(channel.id)]))
        var reply: [String: Any] = ["type": 130, "streamID": channel.id, "dataPort": channel.listener.port]
        reply["streamConnectionID"] = stream["streamConnectionID"]
        return reply
    }
    private func updateLanes() {
        let connected = lanes.values.contains(where: { $0.connected })
        if !connected { vehicle?.clearSubscriptions() }
        status.climate = connected ? .connected : .offered
        publish()
    }
    private func notify(_ body: Data) {
        guard let channel = [lanes[.high], lanes[.normal]].compactMap({ $0 }).first(where: { $0.connected }) else { return }
        do { try channel.sendBody(body); status.notifications += 1; publish() }
        catch { onLog?(CWL("车辆状态通知失败：{1}", [error.localizedDescription])) }
    }
    func setClimate(_ control: UltraVehicleState.Control, value: Any) {
        guard let vehicle else { return }
        do { if let update = try vehicle.setLocal(control, value: value) { notify(update) } }
        catch { onLog?(CWL("车辆状态通知失败：{1}", [error.localizedDescription])) }
    }
    func teardown(_ stream: [String: Any], type: Int) {
        if type == 111 {
            if let id = stream["streamConnectionID"] as? NSNumber, id.uint64Value != screenID { return }
            closeScreen(); publish()
        } else if type == 130, let id = stream["streamID"] as? NSNumber,
                  let lane = lanes.first(where: { $0.value.id == id.uint64Value })?.key {
            lanes.removeValue(forKey: lane)?.stop(); updateLanes()
        }
    }
    func stop() {
        guard !stopped else { return }
        stopped = true; closeScreen()
        let previous = lanes; lanes.removeAll()
        for channel in previous.values { channel.onConnectionChanged = nil; channel.stop() }
        vehicle?.clearSubscriptions(); onStatus?(nil)
    }
}
