import Foundation
import AVFoundation
import VideoToolbox
import ImageIO
import CoreImage

private final class MediaBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func set(_ value: Value) { lock.lock(); self.value = value; lock.unlock() }
    func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
}
// The standalone media test compiles the output without the iPhone receiver settings.
struct ConfigurationError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private struct MediaSmokeError: Error { let message: String }
private func require(_ value: Bool, _ message: String) throws {
    if !value { throw MediaSmokeError(message: message) }
}

func verifyCarbitPreviewSample() throws {
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(nil, 1904, 672, kCVPixelFormatType_32BGRA,
                                     [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixelBuffer)
    guard status == kCVReturnSuccess, let buffer = pixelBuffer else { throw MediaSmokeError(message: "无法创建预览测试帧") }
    CVPixelBufferLockBaseAddress(buffer, [])
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    for y in 0..<672 {
        for x in 0..<1904 {
            let p = base + y * stride + x * 4
            p[0] = x >= 952 ? 255 : 0
            p[1] = x < 952 && y >= 336 ? 255 : 0
            p[2] = x < 952 && y < 336 ? 255 : 0
            p[3] = 255
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    guard let sample = PXCH264Output.previewSample(buffer),
          let image = CMSampleBufferGetImageBuffer(sample) else { throw MediaSmokeError(message: "未生成预览帧") }
    try require(CMSampleBufferIsValid(sample) && CMSampleBufferGetNumSamples(sample) == 1, "预览帧样本无效")
    try require(CVPixelBufferGetWidth(image) == 1904 && CVPixelBufferGetHeight(image) == 672,
                "预览帧应保持 CarPlay 解码尺寸，交给显示层缩放")
    try require(CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(sample), .zero) != 0,
                "预览帧需要实时时间戳")
    let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [NSDictionary]
    try require(attachments?.first?[kCMSampleAttachmentKey_DisplayImmediately] as? Bool == true,
                "预览帧需要立即显示")
    CVPixelBufferLockBaseAddress(image, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    let bytes = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
    let rowStride = CVPixelBufferGetBytesPerRow(image)
    func channel(_ x: Int, _ y: Int, _ c: Int) -> UInt8 { bytes[y * rowStride + x * 4 + c] }
    // Full-size frame: left top red, left bottom green (checks vertical direction), right blue.
    try require(channel(80, 40, 2) == 255 && channel(80, 500, 1) == 255 && channel(1500, 300, 0) == 255,
                "预览帧必须保留 BGRA 色彩和上下方向")
    print("PASS: Carbit preview hands the decoded 1904×672 frame to the display layer unchanged")
}

func verifyCarbitDeliveryStatistics() throws {
    var stats = CarbitDeliveryStatistics()
    func reply(_ source: UInt64, at sent: TimeInterval) -> CarbitDeliveryStatistics.Window? {
        stats.record(source: source, bytes: 10_000, pullStarted: sent - 0.010, received: sent - 0.007,
                     writeStarted: sent - 0.002, sent: sent)
    }
    try require(reply(1, at: 1) == nil, "首帧建立测量基线")
    for i in 1...266 {
        try require(reply(UInt64(i / 2 * 2 + 1), at: 1 + Double(i) * 4.8 / 266) == nil, "提前结束了统计窗口")
    }
    guard let window = reply(267, at: 6) else { throw MediaSmokeError(message: "缺少传输统计") }
    try require(window.sentFrames == 267 && window.freshFrames == 133 && window.decodedFrames == 266 &&
                window.bytes == 2_670_000 && window.duration == 5, "重复或跳过的源帧应分别计数")
    try require(abs(window.longestGap - 0.2) < 0.000001 && abs(window.longestPull - 0.003) < 0.000001 &&
                abs(window.longestPreparation - 0.005) < 0.000001 && abs(window.longestWrite - 0.002) < 0.000001,
                "发送间隔和各阶段耗时应独立测量")
    guard let paused = reply(267, at: 11) else { throw MediaSmokeError(message: "没有记录跨窗口停顿") }
    try require(paused.freshFrames == 0 && paused.sentFrames == 1 && paused.longestGap == 5,
                "跨窗口发送旧画面应保留停顿和上一帧编号")
    print("PASS: simulated Carbit timing window · \(window.logLine)")
}

func makeH264TestBars(_ size: InstrumentFrameSize, swapped: Bool = false) throws -> Data {
    let encoded = MediaBox<Result<H264EncodedFrame, Error>?>(nil)
    let encoder = try H264Encoder(width: size.width, height: size.height, fps: 25, bitrate: 4_000_000) {
        encoded.set($0)
    }
    defer { encoder.invalidate() }
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixelBuffer)
    guard status == kCVReturnSuccess, let buffer = pixelBuffer else { throw MediaSmokeError(message: "创建测试画面失败") }
    CVPixelBufferLockBaseAddress(buffer, [])
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<size.height {
        for x in 0..<size.width {
            let offset = y * stride + x * 4
            let red = (x < size.width / 2) != swapped
            base[offset] = red ? 0 : 255
            base[offset + 1] = 0
            base[offset + 2] = red ? 255 : 0
            base[offset + 3] = 255
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    try encoder.encode(buffer, presentationTime: .zero, forceKeyframe: true)
    encoder.complete()
    guard let result = encoded.get() else { throw MediaSmokeError(message: "未生成 H.264 首帧") }
    return try result.get().data
}

// Read the coded dimensions, before the SPS cropping rectangle. The 7.0.1 iOS receiver
// checks these before handing the picture to MediaCodec. A normal decoder applies the crop.
private func baselineMacroblockSize(_ sps: Data) -> InstrumentFrameSize? {
    var rbsp: [UInt8] = []
    var zeros = 0
    for byte in sps {
        if zeros == 2 && byte == 3 { zeros = 0; continue }
        rbsp.append(byte)
        zeros = byte == 0 ? zeros + 1 : 0
    }
    guard rbsp.count >= 4, rbsp[1] == 66 else { return nil }
    var bits = BitReader(rbsp, byteOffset: 4)
    // seq_parameter_set_id, log2_max_frame_num_minus4, pic_order_cnt_type
    guard bits.ue() != nil, bits.ue() != nil, let order = bits.ue(), order <= 2 else { return nil }
    if order == 0 {
        guard bits.ue() != nil else { return nil }
    } else if order == 1 {
        // Signed and unsigned Exp-Golomb fields have the same length when skipping offsets.
        guard bits.bit() != nil, bits.ue() != nil, bits.ue() != nil, let cycle = bits.ue(), cycle <= 255 else { return nil }
        for _ in 0..<cycle where bits.ue() == nil { return nil }
    }
    guard bits.ue() != nil, bits.bit() != nil, let widthMinusOne = bits.ue(),
          let heightMinusOne = bits.ue(), bits.bit() == 1 else { return nil }
    return InstrumentFrameSize(width: (widthMinusOne + 1) * 16, height: (heightMinusOne + 1) * 16)
}

func verifyCarbitCroppedSPS() throws {
    let previousSize = InstrumentFrameSize(width: 486, height: 1080)
    let frame = try makeH264TestBars(previousSize)
    let sps = try AnnexB.units(in: frame).first { VideoCodec.h264.nalType($0) == 7 }
    try require(sps.flatMap(baselineMacroblockSize) == InstrumentFrameSize(width: 496, height: 1088),
                "旧协商尺寸应能复现亿连首帧 SPS 的宏块尺寸差异")
    print("PASS: Carbit 7.0.1 dimension check reproduces 486×1080 vs 496×1088 in the VideoToolbox SPS")
}

func verifyH264TestBars(_ data: Data, size: InstrumentFrameSize, greenCenter: Bool = false, contentHeight: Int? = nil, swapped: Bool = false) throws {
    var parameters = VideoParameterSets(codec: .h264)
    var picture: [Data] = []
    for unit in try AnnexB.units(in: data) {
        if VideoCodec.h264.parameterSet(unit) != nil { _ = parameters.absorb(unit) }
        else { picture.append(unit) }
    }
    try require(parameters.isComplete && picture.contains { VideoCodec.h264.nalType($0) == 5 },
                "亿连首帧需包含 SPS、PPS 和 IDR")
    try require(parameters.sps.flatMap(baselineMacroblockSize) == size, "H.264 SPS 宏块宽高必须匹配车机收到的协商值")
    let image = MediaBox<CVPixelBuffer?>(nil)
    let failure = MediaBox<Error?>(nil)
    let decoder = try TailingH264Decoder(configuration: parameters.decoderConfigurationRecord(),
        output: { image.set($0) }, failure: { failure.set($0) })
    try decoder.decode(AnnexB.lengthPrefixed(picture), presentationTimeMicroseconds: 0, isKeyframe: true)
    decoder.waitForFrames()
    if let error = failure.get() { throw error }
    guard let buffer = image.get() else { throw MediaSmokeError(message: "亿连首帧没有解出画面") }
    try require(CVPixelBufferGetWidth(buffer) == size.width && CVPixelBufferGetHeight(buffer) == size.height,
                "解码首帧应匹配协商的尺寸")
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    let row = size.height / 2 * CVPixelBufferGetBytesPerRow(buffer)
    let left = row + (size.width / 4) * 4
    let right = row + (size.width * 3 / 4) * 4
    let middle = row + (size.width / 2) * 4
    let red = swapped ? right : left, blue = swapped ? left : right
    try require(bytes[red + 2] > 200 && bytes[red] < 50 && bytes[blue] > 200 && bytes[blue + 2] < 50,
                "亿连接收的 H.264 应解出当前源帧的红蓝色条")
    try require(greenCenter ? bytes[middle + 1] > 200 : bytes[middle + 1] < 50, "H.264 画面来源与当前模式应一致")
    if let contentHeight {
        let top = (size.height - contentHeight) / 2, bottom = top + contentHeight
        func red(at y: Int) -> UInt8 { bytes[y * CVPixelBufferGetBytesPerRow(buffer) + size.width / 4 * 4 + 2] }
        try require(red(at: top - 4) < 40 && red(at: top + 4) > 200 &&
                    red(at: bottom - 4) > 200 && red(at: bottom + 4) < 40,
                    "竖屏中应保留居中、等比例的横屏图像")
    }
}

func verifyJPEGTestBars(_ data: Data, size: InstrumentFrameSize, greenCenter: Bool = false, swapped: Bool = false) throws {
    guard data.starts(with: [0xff, 0xd8]), let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw MediaSmokeError(message: "JPEG 不可解码")
    }
    try require(image.width == size.width && image.height == size.height, "JPEG 应匹配协商的尺寸")
    var pixels = [UInt8](repeating: 0, count: size.width * size.height * 4)
    try pixels.withUnsafeMutableBytes { bytes in
        guard let context = CGContext(data: bytes.baseAddress, width: size.width, height: size.height,
            bitsPerComponent: 8, bytesPerRow: size.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw MediaSmokeError(message: "无法读取 JPEG 像素")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
    }
    let left = (size.height / 2 * size.width + size.width / 4) * 4
    let right = (size.height / 2 * size.width + size.width * 3 / 4) * 4
    let middle = (size.height / 2 * size.width + size.width / 2) * 4
    let red = swapped ? right : left, blue = swapped ? left : right
    try require(pixels[red] > 220 && pixels[red + 2] < 35 && pixels[blue + 2] > 220 && pixels[blue] < 35,
                "JPEG 应解出当前源帧的红蓝色条")
    try require(greenCenter ? pixels[middle + 1] > 200 : pixels[middle + 1] < 50, "JPEG 画面来源与当前模式应一致")
}

func verifyCarbitLiveUpdates(_ video: TailingSocket, size: InstrumentFrameSize, initial: Data,
                            changeSource: (Bool) -> Void) throws {
    func pull() throws -> Data {
        try video.write(TailingProtocol.auxiliary(0x72))
        let length = Int(try video.readExactly(4).uint32LE(0))
        try require((1...8 * 1024 * 1024).contains(length), "每个拉帧请求都应得到一个有效视频帧")
        return try video.readExactly(length)
    }
    var previous = initial
    for swapped in [true, false] {
        let repeated = try pull()
        try require(repeated == previous, "静止画面应复用已生成的 JPEG")
        changeSource(swapped)
        let deadline = Date().addingTimeInterval(2)
        var next = try pull()
        while next == previous && Date() < deadline { next = try pull() }
        try verifyJPEGTestBars(next, size: size, swapped: swapped)
        previous = next
    }
    print("PASS: repeated Carbit pulls reused the static frame and displayed both live source changes")
}

private func answerAnnouncement(_ server: TailingSocket, accepted: Bool) throws {
    let timeout = DispatchWorkItem { server.close() }
    DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timeout)
    defer { timeout.cancel() }
    let socket = try server.accept(remoteIP: "127.0.0.1")
    defer { socket.close() }
    let request = try TailingProtocol.readControl { try socket.readExactly($0) }
    try require(request.command == 0x70000010, "模拟车机应收到新的连接声明")
    try socket.write(TailingProtocol.control(0x70000011, payload: TailingProtocol.json(["status": accepted])))
}

private struct SimulatedMediaReceiver {
    let control: TailingSocket, reverse: TailingSocket, auxiliary: TailingSocket, video: TailingSocket

    init(ports: TailingPorts, profile: TailingDisplayProfile, panel: InstrumentFrameSize) throws {
        func connect(_ port: UInt16) throws -> TailingSocket {
            let socket = try TailingSocket.create()
            try socket.connect(localIP: "127.0.0.1", remoteIP: "127.0.0.1", port: port)
            return socket
        }
        let primary = try connect(ports.control)
        let name = profile == .carbit ? "CARBIT-TEST" : "TL-DASH-V2"
        try primary.write(TailingProtocol.control(0x10010, payload: TailingProtocol.json(["HUName": name, "HUID": "MEDIA-SMOKE"])))
        let info = try TailingProtocol.object(TailingProtocol.readControl { try primary.readExactly($0) }.payload)
        guard let signature = info["encryptedHUID"] as? String else { throw MediaSmokeError(message: "未收到媒体身份") }
        let reverse = try connect(ports.control)
        try reverse.write(TailingProtocol.control(0x20000))
        _ = try TailingProtocol.readControl { try reverse.readExactly($0) }
        for _ in 0..<(profile.usesH264 ? 6 : 5) {
            let m = try TailingProtocol.readControl { try reverse.readExactly($0) }
            try reverse.write(TailingProtocol.control(m.command == 0x205a0 ? 0x80000010 : m.command + 1, identifier: m.identifier))
        }
        let aux = try connect(ports.auxiliary)
        var config = Data()
        config.appendLE(UInt16(panel.width)); config.appendLE(UInt16(panel.height))
        config.appendLE(UInt32(0))
        let codec: UInt32 = profile.usesH264 ? TailingVideoFormat.h264.rawValue : 0
        config.appendLE(codec); config.appendLE(codec)
        config.append(Data(count: 16)); config.append(Data(signature.utf8))
        try aux.write(TailingProtocol.auxiliary(0x10, payload: config))
        _ = try TailingProtocol.readAuxiliary { try aux.readExactly($0) }
        try aux.write(TailingProtocol.auxiliary(0x70))
        _ = try TailingProtocol.readAuxiliary { try aux.readExactly($0) }
        self.control = primary; self.reverse = reverse; self.auxiliary = aux
        video = try connect(ports.video)
    }

    func pull() throws -> Data {
        try video.write(TailingProtocol.auxiliary(0x72))
        let length = Int(try video.readExactly(4, timeout: 5).uint32LE(0))
        try require((1...8 * 1024 * 1024).contains(length), "模拟车机应收到完整视频帧")
        return try video.readExactly(length, timeout: 5)
    }

    func close() { [video, auxiliary, reverse, control].forEach { $0.close() } }
}

func verifyCarbitReconnect() throws {
    try require(TailingError.system("bind", 49).needsWiFiAddress, "Darwin 错误 49 应等待本机 Wi-Fi 地址恢复")
    let announcement = try TailingSocket.listening(localIP: "127.0.0.1", port: 0)
    defer { announcement.close() }
    let reserved = try (0..<3).map { _ in try TailingSocket.listening(localIP: "127.0.0.1", port: 0) }
    let ports = try TailingPorts(control: reserved[0].localPort, auxiliary: reserved[1].localPort,
                                 video: reserved[2].localPort, announcement: announcement.localPort)
    reserved.forEach { $0.close() }
    let panel = InstrumentFrameSize(width: 1908, height: 672), source = InstrumentFrameSize(width: 1904, height: 672)
    let bars = try makeH264TestBars(source), swapped = try makeH264TestBars(source, swapped: true)
    let identity = try TailingIdentity.generate()
    let attempts = MediaBox(0)
    let wifiIP = MediaBox<String?>("127.0.0.1")
    let connection = TailingConnection(localIP: "192.0.2.42", targetIP: "127.0.0.1", profile: .carbit,
        phone: .init(package: "test.carwithin", versionCode: 1, model: "iPhone", systemVersion: "17.0", width: 1170, height: 2532, rotation: 0),
        ports: ports, identityProvider: { attempts.set(attempts.get() + 1); return identity }, sourceSize: source,
        carbitWiFiAddress: { wifiIP.get() }, log: { print($0) })

    // These two callbacks run on the main queue, just as they do on the phone.
    var status = "", previews = 0
    func waitFor(_ message: String, seconds: TimeInterval = 4, until ready: () -> Bool) throws {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !ready(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        try require(ready(), message + " / " + status)
    }
    let sending = CWL("正在发送 · {1} · {2}", [source.description, "H.264"])
    let paused = CWL("车机已暂停拉帧，等待亿连恢复…")
    let retrying = CWL("等待车机上的亿连，正在自动重连…")
    let waiting = CWL("亿连已协商 {1}，等待车机拉帧", [source.description])
    let output = PXCH264Output()
    output.start(connection: connection, frameRate: .fps60, sourceSize: source,
                 onPreview: { _ in previews += 1 }, onState: { status = $0 }, requestKeyframe: {})
    defer { output.stop() }
    output.append(bars, codec: .h264, keyframe: true)
    try answerAnnouncement(announcement, accepted: true)
    let first = try SimulatedMediaReceiver(ports: ports, profile: .carbit, panel: panel)
    defer { first.close() }
    try waitFor("本机预览就绪") { previews > 0 }
    try verifyH264TestBars(first.pull(), size: source)
    try waitFor("首帧发送状态") { status == sending }
    try waitFor("短暂暂停应显示等待拉帧", seconds: 6) { status == paused }
    try verifyH264TestBars(first.pull(), size: source)
    try waitFor("原连接恢复后应能继续投屏") { status == sending }

    first.video.close() // The head unit closes video while the iPhone's CarPlay source stays up.
    try waitFor("视频 EOF 应立即退出发送状态") { status == retrying }
    let before = previews
    output.append(swapped, codec: .h264, keyframe: true)
    try waitFor("重连期间本机仍应显示新的 CarPlay 画面") { previews > before }
    for _ in 0..<3 { try answerAnnouncement(announcement, accepted: false) } // Receiver still on the desktop.
    let readyAt = ProcessInfo.processInfo.systemUptime
    try answerAnnouncement(announcement, accepted: true)
    let second = try SimulatedMediaReceiver(ports: ports, profile: .carbit, panel: panel)
    defer { second.close() }
    try waitFor("重新协商后应先等待拉帧") { status == waiting }
    let firstFrame = try second.pull()
    let resumeTime = ProcessInfo.processInfo.systemUptime - readyAt
    try require(resumeTime < 3.5, "车机重新可用后不应等待整网扫描或八秒退避")
    try verifyH264TestBars(firstFrame, size: source, swapped: true)
    print(String(format: "PASS: Carbit ready to first recovery IDR after three refusals in %.2f s", resumeTime))
    try waitFor("重连首帧写入后应显示发送中") { status == sending }

    // A fresh video callback can arrive before the old peer sends FIN.
    let duplicate = try TailingSocket.create()
    defer { duplicate.close() }
    try duplicate.connect(localIP: "127.0.0.1", remoteIP: "127.0.0.1", port: ports.video)
    try waitFor("旧连接仍打开时也应能重新协商") { status == retrying }
    try answerAnnouncement(announcement, accepted: true)
    let third = try SimulatedMediaReceiver(ports: ports, profile: .carbit, panel: panel)
    defer { third.close() }
    try verifyH264TestBars(third.pull(), size: source, swapped: true)
    try waitFor("长期无拉帧先显示暂停", seconds: 6) { status == paused }
    try waitFor("完全静默的半开连接应退出并重试", seconds: 8) { status == retrying }
    try answerAnnouncement(announcement, accepted: true)
    let fourth = try SimulatedMediaReceiver(ports: ports, profile: .carbit, panel: panel)
    defer { fourth.close() }
    try verifyH264TestBars(fourth.pull(), size: source, swapped: true)

    let awaitingWiFi = CWL("正在等待 iPhone 的 Wi-Fi 地址以重连亿连…")
    wifiIP.set(nil)
    try waitFor("暂停拉帧时应及时发现 Wi-Fi 地址消失", seconds: 5) { status == awaitingWiFi }
    let offlineAttempts = attempts.get()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.2))
    try require(attempts.get() == offlineAttempts, "无 Wi-Fi 地址时不应创建身份或绑定旧端口")
    // Simulate DHCP briefly reporting an address the host can no longer bind (Darwin errno 49).
    wifiIP.set("192.0.2.42")
    try waitFor("应尝试使用更新的本机地址") { attempts.get() > offlineAttempts }
    wifiIP.set("127.0.0.1")
    try answerAnnouncement(announcement, accepted: true)
    let rebound = try SimulatedMediaReceiver(ports: ports, profile: .carbit, panel: panel)
    defer { rebound.close() }
    try verifyH264TestBars(rebound.pull(), size: source, swapped: true)
    print("PASS: Carbit waited through Wi-Fi loss, recovered from an unavailable bind address, and delivered a fresh IDR")
    wifiIP.set(nil)
    rebound.video.close()
    try waitFor("停止前应正在等待 Wi-Fi") { status == awaitingWiFi }
    let started = attempts.get()
    output.stop()
    wifiIP.set("127.0.0.1")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))
    try require(attempts.get() == started, "手动停止后不应再发起连接")
    for port in [ports.control, ports.auxiliary, ports.video] {
        let socket = try TailingSocket.listening(localIP: "127.0.0.1", port: port)
        socket.close()
    }
    print("PASS: Carbit pause, video EOF, rejected retry, fresh and half-open sessions, decoded recovery IDR, live preview and cancelled backoff")
}

/// Real VT H.264 → decoder → Core Image JPEG → pull-frame socket round trip on loopback.
func tailingMediaSmoke() throws {
    let accessUnit = try makeH264TestBars(.init(width: 960, height: 544))
    let failure = MediaBox<Error?>(nil)

    let announcement = try TailingSocket.listening(localIP: "127.0.0.1", port: 0)
    defer { announcement.close() }
    let reserved = try (0..<3).map { _ in try TailingSocket.listening(localIP: "127.0.0.1", port: 0) }
    let ports = try TailingPorts(control: reserved[0].localPort, auxiliary: reserved[1].localPort,
        video: reserved[2].localPort, announcement: announcement.localPort)
    reserved.forEach { $0.close() }
    let identity = try TailingIdentity.generate()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        defer { done.signal() }
        do {
            try answerAnnouncement(announcement, accepted: true)
            let receiver = try SimulatedMediaReceiver(ports: ports, profile: .tailing43, panel: .init(width: 480, height: 272))
            defer { receiver.close() }
            var previous: Data?
            for _ in 0..<3 {
                let jpeg = try receiver.pull()
                if let previous { try require(jpeg == previous, "静态画面复用最新 JPEG") }
                previous = jpeg
                try verifyJPEGTestBars(jpeg, size: .init(width: 480, height: 272))
            }
        } catch { failure.set(error) }
    }
    let output = TailingOutputSession(localAddress: "127.0.0.1", targetAddress: "127.0.0.1",
        phone: TailingPhoneInfo(package: "test.carwithin", versionCode: 12, model: "iPhone", systemVersion: "16.0",
            width: 1320, height: 2868, rotation: 0), log: { print($0) }, ports: ports, identityProvider: { identity })
    defer { output.close() }
    output.start()
    output.append(accessUnit)
    try require(done.wait(timeout: .now() + 25) == .success, "转码输出超时")
    if let error = failure.get() { throw error }
    print("PASS: 真实 H.264 → JPEG → 模拟仪表，480×272、颜色方向、静态画面三次拉取")
}


func tailingJPEGSizeSmoke() throws {
    var buffer: CVPixelBuffer?
    try require(CVPixelBufferCreate(nil, 480, 272, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer) == kCVReturnSuccess, "创建复杂画面")
    guard let buffer else { return }
    CVPixelBufferLockBaseAddress(buffer, [])
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    var random: UInt32 = 1234567
    for y in 0..<272 {
        for x in 0..<480 {
            for channel in 0..<3 {
                random = random &* 1664525 &+ 1013904223
                base[y * stride + x * 4 + channel] = UInt8(truncatingIfNeeded: random >> 24)
            }
            base[y * stride + x * 4 + 3] = 255
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    let context = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let image = CIImage(cvPixelBuffer: buffer)
    guard let original = context.jpegRepresentation(of: image, colorSpace: colorSpace,
        options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.8]) else {
        throw MediaSmokeError(message: "复杂画面原始 JPEG 编码")
    }
    try require(original.count > TailingJPEGEncoder.byteLimit, "复杂画面须触发限幅")
    for quality in [80, 100, 0] {
        let bounded = try TailingJPEGEncoder.encode(image, context: context, colorSpace: colorSpace, quality: quality)
        try require(bounded.data.count <= TailingJPEGEncoder.byteLimit, "每帧不超过 24 KiB")
        if quality == 80 { try require(bounded.reduced, "默认质量复杂帧记录限幅") }
        guard let source = CGImageSourceCreateWithData(bounded.data as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw MediaSmokeError(message: "限幅 JPEG 无法解码")
        }
        try require(decoded.width == 480 && decoded.height == 272, "限幅保持协商尺寸")
    }
    let simple = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 480, height: 272))
    let unchanged = try TailingJPEGEncoder.encode(simple, context: context, colorSpace: colorSpace)
    let baseline = context.jpegRepresentation(of: simple, colorSpace: colorSpace,
        options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.8])
    try require(!unchanged.reduced && unchanged.data == baseline, "小帧保留原质量")
    print("PASS: 复杂 JPEG 单帧 ≤24 KiB、480×272，最低质量兜底；简单画面保留原质量")
}
