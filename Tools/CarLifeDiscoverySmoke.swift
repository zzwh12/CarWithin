import Foundation
import Darwin

@main
struct CarLifeDiscoverySmoke {
    static func main() throws {
        verifyVideoPacing()
        verifyDeliveryWindows()
        let output = CarLifeOutput()
        output.onLog = { print($0); fflush(stdout) }
        if CommandLine.arguments.count > 1 {
            output.start(targetAddress: CommandLine.arguments[1], width: 1280, height: 720, fps: 30)
            Thread.sleep(forTimeInterval: 40)
            output.stop()
            Thread.sleep(forTimeInterval: 0.3)
            return
        }
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        precondition(fd >= 0)
        defer { close(fd) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(8999).bigEndian
        inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        func query(_ text: String) -> String? {
            let data = Data(text.utf8)
            let sent = data.withUnsafeBytes { bytes in
                withUnsafePointer(to: &address) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            precondition(sent == data.count)
            var bytes = [UInt8](repeating: 0, count: 2048)
            let count = recv(fd, &bytes, bytes.count, 0)
            return count >= 0 ? String(decoding: bytes.prefix(count), as: UTF8.self) : nil
        }
        output.start(targetAddress: "127.0.0.1", width: 1280, height: 720, fps: 30)
        Thread.sleep(forTimeInterval: 0.4)
        precondition(query("not a discovery") == nil)
        precondition(query("{\"carlifehost\":\"carlife\",\"status\":\"ready\"}") == nil)
        let reply = try JSONSerialization.jsonObject(with: Data(query("{\"carlifehost\":\"query\"}")!.utf8)) as! [String: String]
        precondition(reply["status"] == "ready" && reply["carlifehost"] == "carlife")
        output.stop()
        Thread.sleep(forTimeInterval: 0.3)
        output.start(targetAddress: "127.0.0.2", width: 1280, height: 720, fps: 30)
        Thread.sleep(forTimeInterval: 0.3)
        precondition(query("carlifehost") == nil, "Must reject a different explicitly selected peer")
        output.stop()
        Thread.sleep(forTimeInterval: 0.3)
        output.start(targetAddress: "127.0.0.1", width: 1280, height: 720, fps: 30)
        Thread.sleep(forTimeInterval: 0.3)
        precondition(query("carlifehost") != nil, "Restart must rebind the discovery port")
        output.stop()
        Thread.sleep(forTimeInterval: 0.3)
        print("PASS: discovery response, source filtering, unrelated packets, echo prevention and restart")
        try verifyLoopbackVideoLog()
    }

    private static func verifyDeliveryWindows() {
        let stats = CarLifeDeliveryStatistics(at: 10)
        stats.received()
        stats.discarded(congested: true)
        stats.received()
        stats.submitted(pendingWrites: 1, pendingBytes: 125_000)
        precondition(stats.report(at: 14.9, pendingWrites: 1, pendingBytes: 125_000) == nil)
        let pending = stats.report(at: 15, pendingWrites: 1, pendingBytes: 125_000)!
        precondition(pending.input == 2 && pending.submitted == 1 && pending.sent == 0 && pending.bytes == 0)
        precondition(pending.dropped == 1 && pending.congestionEvents == 1 && pending.longestGap == 5)
        stats.completed(bytes: 125_000, queuedAt: 14.5, at: 15.25)
        let sent = stats.report(at: 20, pendingWrites: 0, pendingBytes: 0)!
        precondition(sent.duration == 5 && sent.input == 0 && sent.submitted == 0 && sent.sent == 1)
        precondition(sent.bytes == 125_000 && sent.longestGap == 5.25 && sent.longestWrite == 0.75)
        precondition(sent.peakWrites == 1 && sent.peakBytes == 125_000 && sent.dropped == 0 && sent.congestionEvents == 0)
        let idle = stats.report(at: 25, pendingWrites: 0, pendingBytes: 0)!
        precondition(idle.sent == 0 && idle.bytes == 0 && idle.peakWrites == 0 && idle.longestGap == 9.75)
        print("PASS: CarLife distinguishes input, submissions and completions across reporting windows and stalls")
    }

    private static func verifyLoopbackVideoLog() throws {
        let output = CarLifeOutput()
        let attached = DispatchSemaphore(value: 0), requested = DispatchSemaphore(value: 0)
        let reported = DispatchSemaphore(value: 0), closed = DispatchSemaphore(value: 0)
        let summary = "CarLife " + CWL("会话结束：{1}（已发送 {2} 帧）", [CWL("CarPlay 已停止"), "2"])
        output.onLog = { line in
            if line.hasPrefix("CarLife TCP channel 2 connected") { attached.signal() }
            if line == CWL("CarLife：车机已请求画面，正在等待关键帧") { requested.signal() }
            if line.hasPrefix("CarLife "), line.contains("Mbit/s") { print(line); reported.signal() }
            if line == summary { closed.signal() }
        }
        output.start(targetAddress: "127.0.0.1", width: 1280, height: 720, fps: 30)
        func connectChannel(_ port: UInt16) throws -> Int32 {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
            for _ in 0..<50 {
                let fd = socket(AF_INET, SOCK_STREAM, 0)
                guard fd >= 0 else { throw POSIXError(.EMFILE) }
                let result = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
                if result == 0 { return fd }
                close(fd)
                Thread.sleep(forTimeInterval: 0.05)
            }
            throw POSIXError(.ETIMEDOUT)
        }
        let command = try connectChannel(CarLifeOutput.ports[0])
        defer { close(command) }
        let video = try connectChannel(CarLifeOutput.ports[1])
        defer { close(video) }
        precondition(attached.wait(timeout: .now() + 3) == .success)
        let display = CarLifeProtoWriter().number(1, 1280).number(2, 720).number(3, 30).data
        for (id, payload) in [(98305, CarLifeProtoWriter().number(1, 1).data), (98311, display), (98313, Data())] {
            let packet = try CarLifeFraming.encode(CarLifeMessage(channel: 1, id: id, payload: payload))
            precondition(packet.withUnsafeBytes { send(command, $0.baseAddress, $0.count, 0) } == packet.count)
        }
        precondition(requested.wait(timeout: .now() + 3) == .success)
        let p = Data([0x41, 1]), idr = Data([0x65, 2])
        output.append([Data([0x67, 3]), Data([0x68, 4]), p], codec: .h264, keyframe: false)
        output.append([idr], codec: .h264, keyframe: true)
        output.append([p], codec: .h264, keyframe: false)
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(video, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var buffer = Data(), pictures: [Data] = []
        var bytes = [UInt8](repeating: 0, count: 4096)
        while pictures.count < 2 {
            let count = recv(video, &bytes, bytes.count, 0)
            precondition(count > 0, "Timed out reading CarLife video")
            buffer.append(contentsOf: bytes.prefix(count))
            while let packet = try CarLifeFraming.take(from: &buffer, channel: 2) {
                if packet.id == 131073 { pictures.append(packet.payload) }
            }
        }
        let first = try AnnexB.units(in: pictures[0]), second = try AnnexB.units(in: pictures[1])
        precondition(first.last == idr && second == [p])
        precondition(reported.wait(timeout: .now() + 8) == .success, "Missing periodic CarLife video log")
        output.stop()
        precondition(closed.wait(timeout: .now() + 3) == .success, "Only the two completed pictures count as sent")
        print("PASS: loopback CarLife receiver got two video frames, a periodic send report and an accurate session total")
    }

    private static func verifyVideoPacing() {
        var pacing = CarLifeVideoPacing()
        func frame(_ keyframe: Bool, pending: Int = 0, bytes: Int = 0) -> CarLifeVideoPacing.Decision {
            pacing.admit(keyframe: keyframe, pendingWrites: pending, pendingBytes: bytes, fps: 30)
        }
        precondition(frame(false) == .skip && frame(true) == .send)
        pacing.sentKeyframe(at: 0)
        for pending in 0..<4 { precondition(frame(false, pending: pending) == .send) }
        precondition(frame(false, pending: 4) == .startDraining)
        for pending in [4, 3, 2, 1] {
            precondition(frame(true, pending: pending) == .skip && frame(false, pending: pending) == .skip)
            precondition(!pacing.needsRefresh(at: 20, pendingWrites: pending, legacy: false))
        }
        precondition(pacing.drained() && !pacing.drained(), "Exactly one recovery request per drain")
        pacing.requestedKeyframe(at: 20)
        precondition(frame(false) == .skip && frame(true) == .send)
        pacing.sentKeyframe(at: 21)
        precondition(!pacing.needsRefresh(at: 24, pendingWrites: 0, legacy: false))
        precondition(!pacing.needsRefresh(at: 26, pendingWrites: 1, legacy: false))
        precondition(pacing.needsRefresh(at: 26, pendingWrites: 0, legacy: false))
        precondition(pacing.needsRefresh(at: 23, pendingWrites: 0, legacy: true))
        precondition(frame(false, pending: 1, bytes: 600 * 1024) == .send, "A large IDR can be followed by a P-frame")
        precondition(frame(true, pending: 2, bytes: 600 * 1024) == .startDraining)
        precondition(frame(true, pending: 1) == .skip)
        print("PASS: CarLife bounds pending writes at 30 FPS, requests one IDR after drain, and resumes with a complete reference chain")
    }
}
