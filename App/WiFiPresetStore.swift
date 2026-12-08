import Foundation
import Security

struct WiFiPreset: Codable, Equatable {
    let ssid: String
    var channel: UInt8
    var isOpen: Bool
}

enum WiFiPresetStore {
    private static let presetsKey = "wifiPresets.v1"
    private static let selectedKey = "selectedWiFiPreset"

    static func presets() -> [WiFiPreset] {
        var values: [WiFiPreset] = []
        if let data = UserDefaults.standard.data(forKey: presetsKey),
           let decoded = try? JSONDecoder().decode([WiFiPreset].self, from: data) {
            values = decoded
        }
        if UserDefaults.standard.data(forKey: presetsKey) == nil, let legacy = UserDefaults.standard.string(forKey: "wifiSSID"), !legacy.isEmpty {
            let savedChannel = UserDefaults.standard.integer(forKey: "wifiChannel")
            let channel = (1...196).contains(savedChannel) ? UInt8(savedChannel) : 36
            var preset = WiFiPreset(ssid: legacy, channel: channel, isOpen: false)
            // Older versions recorded open networks as an empty Keychain password.
            // If the phone is locked, leave migration for the next successful read.
            do { preset.isOpen = try WiFiCredentials.password(for: legacy) == "" }
            catch { return [preset] }
            values = [preset]
            persist(values)
            rememberSelection(preset)
        }
        return values.sorted { $0.ssid.localizedStandardCompare($1.ssid) == .orderedAscending }
    }

    static func selected() -> WiFiPreset? {
        let values = presets()
        guard !values.isEmpty else { return nil }
        let selected = UserDefaults.standard.string(forKey: selectedKey)
        let legacy = UserDefaults.standard.string(forKey: "wifiSSID")
        return values.first { $0.ssid == selected } ?? values.first { $0.ssid == legacy } ?? values.first
    }

    /// Resolve the checked preset and its matching credential without consulting the Wi-Fi editor.
    static func selectedConnection() throws -> AccessoryMessages.WiFi {
        guard let preset = selected() else { throw LookupError.noPreset }
        var password = ""
        if !preset.isOpen {
            let saved: String?
            do { saved = try WiFiCredentials.password(for: preset.ssid, allowWhileLocked: true) }
            catch let error as NSError {
                switch (error.domain, error.code) {
                case (NSOSStatusErrorDomain, Int(errSecInteractionNotAllowed)):
                    throw LookupError.locked(preset.ssid)
                case (NSOSStatusErrorDomain, Int(errSecMissingEntitlement)):
                    throw LookupError.keychainUnavailable(preset.ssid)
                default: throw LookupError.readFailed(preset.ssid, error.localizedDescription)
                }
            }
            guard let saved else { throw LookupError.missingPassword(preset.ssid) }
            // Build 28 could migrate a legacy open network with isOpen=false.
            // An explicitly saved empty password identifies it; a missing Keychain item does not.
            if saved.isEmpty {
                var values = presets()
                if let index = values.firstIndex(where: { $0.ssid == preset.ssid }) {
                    values[index].isOpen = true
                    persist(values)
                }
            }
            password = saved
        }
        return try AccessoryMessages.WiFi(ssid: preset.ssid, password: password, channel: preset.channel)
    }

    enum LookupError: LocalizedError, Equatable {
        case noPreset, missingPassword(String), locked(String), keychainUnavailable(String), readFailed(String, String)

        var errorDescription: String? {
            switch self {
            case .noPreset:
                return CWL("请先在 CarWithin 的「Wi-Fi 预设」中添加并选用车载网络。")
            case .missingPassword(let ssid):
                return CWL("已选用 Wi-Fi 预设“{1}”，请在 CarWithin 中编辑该预设并保存密码。", [ssid])
            case .locked(let ssid):
                return CWL("已选用 Wi-Fi 预设“{1}”。请解锁设备，打开 CarWithin 读取该预设的密码后重试。", [ssid])
            case .keychainUnavailable(let ssid):
                return CWL("已选用 Wi-Fi 预设“{1}”，当前签名无法读取钥匙串。请在 App 内重新输入密码，或使用支持钥匙串的签名。", [ssid])
            case .readFailed(let ssid, let reason):
                return CWL("读取 Wi-Fi 预设“{1}”的密码失败：{2}", [ssid, reason])
            }
        }
    }

    static func upsert(ssid: String, channel: UInt8, isOpen: Bool) {
        let preset = WiFiPreset(ssid: ssid, channel: channel, isOpen: isOpen)
        var values = presets()
        if let index = values.firstIndex(where: { $0.ssid == ssid }) {
            values[index] = preset
        } else {
            values.append(preset)
        }
        persist(values)
        rememberSelection(preset)
    }

    static func select(_ ssid: String) {
        guard let preset = presets().first(where: { $0.ssid == ssid }) else { return }
        rememberSelection(preset)
    }

    static func remove(_ ssid: String) {
        let values = presets().filter { $0.ssid != ssid }
        persist(values)
        let selected = UserDefaults.standard.string(forKey: selectedKey)
        guard selected == ssid || UserDefaults.standard.string(forKey: "wifiSSID") == ssid else { return }
        rememberSelection(values.first { $0.ssid == selected } ?? values.first)
    }

    private static func rememberSelection(_ preset: WiFiPreset?) {
        let defaults = UserDefaults.standard
        defaults.set(preset?.ssid, forKey: selectedKey)
        defaults.set(preset?.ssid, forKey: "wifiSSID")
        defaults.set(preset.map { Int($0.channel) }, forKey: "wifiChannel")
    }

    private static func persist(_ values: [WiFiPreset]) {
        if let data = try? JSONEncoder().encode(values) {
            UserDefaults.standard.set(data, forKey: presetsKey)
        }
    }
}
