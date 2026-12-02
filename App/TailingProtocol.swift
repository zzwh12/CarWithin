// Adapted from xmz28/ninebot_pro: NinebotPro/Networking/TailingProtocol.swift
import Foundation

enum TailingVideoFormat: UInt32 {
    case jpeg = 1, h264 = 2

    var name: String { self == .jpeg ? "JPEG" : "H.264" }

    static func carbit(preferred: UInt32, supported: UInt32) -> Self {
        switch supported & 3 {
        case Self.jpeg.rawValue: return .jpeg
        case Self.h264.rawValue: return .h264
        default: return Self(rawValue: preferred) ?? .h264
        }
    }
}

/// 台铃 PXC 控制、ReqBase 配套通道和逐帧 JPEG；与九号 RTP 分开。
enum TailingProtocol {
    struct Control: Equatable {
        let command: UInt32
        let identifier: UInt32
        let payload: Data
    }

    struct Auxiliary: Equatable {
        let command: UInt16
        let token: UInt32
        let payload: Data
    }

    static func control(_ command: UInt32, identifier: UInt32 = 0, payload: Data = Data()) throws -> Data {
        guard payload.count <= 65_536 - 16 else { throw TailingError.protocolFailure(CWL("控制帧过长")) }
        let size = UInt32(16 + payload.count)
        var data = Data()
        for value in [command, size, command ^ size, identifier] { data.appendLE(value) }
        data.append(payload)
        return data
    }

    static func readControl(_ read: (Int) throws -> Data) throws -> Control {
        let head = try read(16)
        guard head.count == 16 else { throw TailingError.protocolFailure(CWL("控制头截断")) }
        let command = head.uint32LE(0), length = Int(head.uint32LE(4))
        guard (16...65_536).contains(length), head.uint32LE(8) == command ^ UInt32(length) else {
            throw TailingError.protocolFailure(CWL("控制帧长度或异或校验错误"))
        }
        // iOS 样本第 4 字段存在非零值；保存并在回复时回显，不将其强制视为零。
        let payload = try read(length - 16)
        guard payload.count == length - 16 else { throw TailingError.protocolFailure(CWL("控制载荷截断")) }
        return Control(command: command, identifier: head.uint32LE(12), payload: payload)
    }

    /// Acknowledge the notifications observed for each receiver with an empty body and the same identifier.
    static func notificationReceipt(to request: Control, profile: TailingDisplayProfile) throws -> Data? {
        switch (profile, request.command) {
        case (.carbit, 0x10020), (.zeehoSEPlus, 0x10020), // Media feature configuration
             (.carbit, 0x103a0), (.zeehoSEPlus, 0x103a0), // FTP info notification
             (.carbit, 0x10430), // Mondeo extended feature notification, body semantics unknown
             (.zeehoSEPlus, 0x103b0), (.zeehoSEPlus, 0x10470),
             (.zeehoSEPlus, 0x104a0):
            return try control(request.command + 1, identifier: request.identifier)
        default:
            return nil
        }
    }

    static func auxiliary(_ command: UInt16, token: UInt32 = 0, payload: Data = Data()) throws -> Data {
        guard payload.count <= 8_192 else { throw TailingError.protocolFailure(CWL("媒体控制帧过长")) }
        var data = Data()
        data.appendLE(command); data.appendLE(UInt16(payload.count)); data.appendLE(token)
        data.append(payload)
        return data
    }

    static func readAuxiliary(_ read: (Int) throws -> Data) throws -> Auxiliary {
        let head = try read(8)
        guard head.count == 8 else { throw TailingError.protocolFailure(CWL("媒体控制头截断")) }
        let length = Int(head.uint16LE(2))
        guard length <= 8_192 else { throw TailingError.protocolFailure(CWL("媒体控制载荷过长")) }
        let payload = try read(length)
        guard payload.count == length else { throw TailingError.protocolFailure(CWL("媒体控制载荷截断")) }
        return Auxiliary(command: head.uint16LE(0), token: head.uint32LE(4), payload: payload)
    }

    static func mediaConfiguration(size: InstrumentFrameSize, h264: Bool) -> Data {
        var payload = Data()
        payload.appendLE(UInt32(h264 ? 2 : 1))
        payload.appendLE(UInt16(size.width))
        payload.appendLE(UInt16(size.height))
        return payload
    }

    static func jpeg(_ jpeg: Data) throws -> Data {
        guard jpeg.count >= 4, jpeg.count <= 8 * 1_024 * 1_024,
              jpeg.starts(with: [0xff, 0xd8]), jpeg.suffix(2) == Data([0xff, 0xd9]) else {
            throw TailingError.protocolFailure(CWL("JPEG 不完整或过长"))
        }
        var data = Data()
        data.appendLE(UInt32(jpeg.count)); data.append(jpeg)
        return data
    }

    static func h264(_ accessUnit: Data, includePrefix: Bool) throws -> Data {
        guard accessUnit.count > 4, accessUnit.count <= 8 * 1_024 * 1_024,
              accessUnit.starts(with: [0, 0, 0, 1]) else {
            throw TailingError.protocolFailure(CWL("H.264 Annex B 帧无效或过长"))
        }
        var data = Data(count: includePrefix ? 8 : 0)
        data.appendLE(UInt32(accessUnit.count))
        data.append(accessUnit)
        return data
    }

    static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func object(_ data: Data) throws -> [String: Any] {
        // 官方 iOS 的部分 JSON 以 NUL 结尾。
        var payload = data
        while payload.last == 0 { payload.removeLast() }
        guard let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            throw TailingError.protocolFailure(CWL("控制 JSON 无效"))
        }
        return object
    }
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }

    func uint16LE(_ offset: Int) -> UInt16 {
        UInt16(self[startIndex + offset]) | UInt16(self[startIndex + offset + 1]) << 8
    }

    func uint32LE(_ offset: Int) -> UInt32 {
        UInt32(uint16LE(offset)) | UInt32(uint16LE(offset + 2)) << 16
    }
}

enum TailingError: LocalizedError {
    case protocolFailure(String)
    case timeout(String)
    case closed
    case receiverUnavailable
    case carbitNotFound
    case carbitWiFiUnavailable
    case system(String, Int32)
    case channel(String, Error)

    var allowsReconnect: Bool {
        switch self {
        case .closed, .timeout, .system, .receiverUnavailable, .carbitNotFound, .carbitWiFiUnavailable: return true
        case .channel(_, let cause): return (cause as? TailingError)?.allowsReconnect == true
        case .protocolFailure: return false
        }
    }

    var needsWiFiAddress: Bool {
        switch self {
        case .carbitWiFiUnavailable: return true
        case .system(_, let code): return code == POSIXErrorCode.EADDRNOTAVAIL.rawValue
        case .channel(_, let cause): return (cause as? TailingError)?.needsWiFiAddress == true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .protocolFailure(let text): return CWL("PXC 协议：{1}", [text])
        case .timeout(let text): return CWL("PXC 等待超时：{1}", [text])
        case .closed: return CWL("PXC 会话已关闭")
        case .receiverUnavailable: return CWL("目标设备未接受 iOS 投屏请求")
        case .carbitNotFound: return CWL("未找到可连接的亿连车机，将自动重试。请确认车机投屏已打开，或停止后到连接设置查找车机或填写 IP。")
        case .carbitWiFiUnavailable: return CWL("正在等待 iPhone 的 Wi-Fi 地址以重连亿连…")
        case .channel(let name, let error): return "\(name)：\(error.localizedDescription)"
        case .system(let text, let code): return "\(text)失败（\(code)）"
        }
    }
}
