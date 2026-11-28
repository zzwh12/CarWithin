import Foundation
import CoreImage
import ImageIO
#if DEBUG
import Darwin
#endif

/// Adapted from Ninebot Pro FrameCompositor.tailingJPEG. Keep the negotiated canvas size.
enum TailingJPEGEncoder {
    static let byteLimit = 24 * 1024

    static func representation(of image: CIImage, context: CIContext, colorSpace: CGColorSpace,
                               quality: Int = 80) throws -> Data {
        guard let data = context.jpegRepresentation(of: image, colorSpace: colorSpace,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: CGFloat(quality) / 100]) else {
            throw EncodingError.unavailable
        }
        return data
    }

    static func encode(_ image: CIImage, context: CIContext, colorSpace: CGColorSpace,
                       quality: Int = 80) throws -> (data: Data, reduced: Bool) {
        func jpeg(_ source: CIImage, _ quality: Int) throws -> Data {
            try representation(of: source, context: context, colorSpace: colorSpace, quality: quality)
        }
        let quality = min(100, max(0, quality))
        let original = try jpeg(image, quality)
        guard original.count > byteLimit else { return (original, false) }
        let reducedQuality = max(0, Int(Double(quality) * Double(byteLimit) / Double(original.count)) - 5)
        var attemptedQuality = quality
        for candidate in [reducedQuality, reducedQuality / 2, 0] where candidate < attemptedQuality {
            let reduced = try jpeg(image, candidate)
            if reduced.count <= byteLimit { return (reduced, true) }
            attemptedQuality = candidate
        }
        for radius in [2.0, 5.0] {
            let softened = image.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: image.extent)
            let reduced = try jpeg(softened, 10)
            if reduced.count <= byteLimit { return (reduced, true) }
        }
        throw EncodingError.tooLarge
    }

    private enum EncodingError: LocalizedError {
        case unavailable, tooLarge
        var errorDescription: String? {
            switch self {
            case .unavailable: return CWL("JPEG 编码失败")
            case .tooLarge: return CWL("JPEG 无法压缩到单帧 24 KiB 以下")
            }
        }
    }
}

#if DEBUG
/// Low-frequency diagnostics; does not change the shipping pipeline or add per-frame logging.
final class TailingPerformanceDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private var decodeCount = 0, encodeCount = 0
    private var decodeTime = 0.0, decodeMaximum = 0.0, queueMaximum = 0.0
    private var encodeTime = 0.0, encodeMaximum = 0.0
    private var lastTime = ProcessInfo.processInfo.systemUptime
    private var lastCPU = cpuTime()

    func decoded(duration: Double, queueWait: Double) {
        lock.lock(); defer { lock.unlock() }
        decodeCount += 1; decodeTime += duration
        decodeMaximum = max(decodeMaximum, duration); queueMaximum = max(queueMaximum, queueWait)
    }
    func encoded(duration: Double) {
        lock.lock(); defer { lock.unlock() }
        encodeCount += 1; encodeTime += duration; encodeMaximum = max(encodeMaximum, duration)
    }
    func report() -> String {
        lock.lock(); defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime, cpu = Self.cpuTime()
        let elapsed = max(0.001, now - lastTime)
        let text = String(format: CWL("台铃性能：进程 CPU %.0f%%（单核100%%），解码 %d 帧 平均/最大 %.1f/%.1f ms，解码排队最大 %.1f ms，JPEG %d 帧 平均/最大 %.1f/%.1f ms，热状态 %d"),
            (cpu - lastCPU) / elapsed * 100, decodeCount, decodeTime / Double(max(1, decodeCount)) * 1000,
            decodeMaximum * 1000, queueMaximum * 1000, encodeCount,
            encodeTime / Double(max(1, encodeCount)) * 1000, encodeMaximum * 1000,
            ProcessInfo.processInfo.thermalState.rawValue)
        lastTime = now; lastCPU = cpu
        decodeCount = 0; encodeCount = 0
        decodeTime = 0; decodeMaximum = 0; queueMaximum = 0; encodeTime = 0; encodeMaximum = 0
        return text
    }
    static func cpuTime() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
    }
}
#endif
