import Foundation
import Security

// Substitute the Security calls in this smoke-test executable only. This exercises
// entitlement errors deterministically without changing the developer's real Keychain.
private var items: [String: Data] = [:]
private var accessibility: [String: String] = [:]
private var forcedStatus: OSStatus?
private var forcedAddStatus: OSStatus?
private var locked = false

func SecItemCopyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    if let forcedStatus { return forcedStatus }
    let account = (query as NSDictionary)[kSecAttrAccount] as! String
    guard let data = items[account] else { return errSecItemNotFound }
    if locked, accessibility[account] == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String {
        return errSecInteractionNotAllowed
    }
    if (query as NSDictionary)[kSecReturnAttributes] as? Bool == true {
        var attributes: [String: Any] = [kSecValueData as String: data]
        attributes[kSecAttrAccessible as String] = accessibility[account]
        result?.pointee = attributes as CFDictionary
    } else {
        result?.pointee = data as CFData
    }
    return errSecSuccess
}

func SecItemUpdate(_ query: CFDictionary, _ attributes: CFDictionary) -> OSStatus {
    if let forcedStatus { return forcedStatus }
    let account = (query as NSDictionary)[kSecAttrAccount] as! String
    guard items[account] != nil else { return errSecItemNotFound }
    if let data = (attributes as NSDictionary)[kSecValueData] as? Data { items[account] = data }
    if let value = (attributes as NSDictionary)[kSecAttrAccessible] as? String { accessibility[account] = value }
    return errSecSuccess
}

func SecItemAdd(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    if let forcedStatus { return forcedStatus }
    if let forcedAddStatus { return forcedAddStatus }
    let values = attributes as NSDictionary
    let account = values[kSecAttrAccount] as! String
    items[account] = values[kSecValueData] as? Data
    accessibility[account] = values[kSecAttrAccessible] as? String
    return errSecSuccess
}

func SecItemDelete(_ query: CFDictionary) -> OSStatus {
    if let forcedStatus { return forcedStatus }
    let account = (query as NSDictionary)[kSecAttrAccount] as! String
    accessibility.removeValue(forKey: account)
    return items.removeValue(forKey: account) == nil ? errSecItemNotFound : errSecSuccess
}

@main
enum WiFiCredentialsSmoke {
    static func main() throws {
        func expect(_ condition: Bool, _ message: String) {
            precondition(condition, message)
        }
        try WiFiCredentials.save("test-password", for: "normal")
        expect(!WiFiCredentials.isTemporary(for: "normal"), "Normal saves must use Keychain")
        expect(try WiFiCredentials.password(for: "normal") == "test-password", "Keychain read")
        expect(accessibility["normal"] == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String, "Foreground-only preset")
        try WiFiCredentials.save("test-password", for: "normal", allowWhileLocked: true)
        expect(accessibility["normal"] == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String, "Upgrade existing preset for locked starts")
        try WiFiCredentials.save("test-password", for: "normal", allowWhileLocked: false)
        expect(accessibility["normal"] == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String, "Restore unlocked-only protection")

        forcedAddStatus = errSecMissingEntitlement
        try WiFiCredentials.save("add-fallback-password", for: "restricted-add")
        expect(WiFiCredentials.isTemporary(for: "restricted-add"), "Entitlement error while adding a new item")
        expect(items["restricted-add"] == nil, "Failed add must not persist a password")
        forcedAddStatus = nil

        forcedStatus = errSecMissingEntitlement
        try WiFiCredentials.save("temporary-password", for: "restricted")
        expect(WiFiCredentials.isTemporary(for: "restricted"), "Entitlement fallback")
        expect(items["restricted"] == nil, "Fallback must not persist a password")
        expect(try WiFiCredentials.password(for: "restricted") == "temporary-password", "Read temporary password")
        try WiFiCredentials.save("", for: "open")
        expect(try WiFiCredentials.password(for: "open") == "", "Open networks must retain an empty password")
        expect(WiFiCredentials.isTemporary(for: "open"), "Empty password is still temporary")

        forcedStatus = errSecInteractionNotAllowed
        do {
            try WiFiCredentials.save("replacement", for: "restricted")
            preconditionFailure("Unrelated Keychain errors must propagate")
        } catch let error as NSError {
            expect(error.code == Int(errSecInteractionNotAllowed), "Preserve error code")
        }
        expect(try WiFiCredentials.password(for: "restricted") == "temporary-password", "Failed save must preserve the active password")

        forcedStatus = nil
        try WiFiCredentials.save("persistent-password", for: "restricted")
        expect(!WiFiCredentials.isTemporary(for: "restricted"), "Successful save must clear temporary override")
        expect(try WiFiCredentials.password(for: "restricted") == "persistent-password", "Read migrated password")
        try WiFiCredentials.forget("restricted")
        expect(try WiFiCredentials.password(for: "restricted") == nil, "Delete persisted password")
        try WiFiCredentials.forget("open")
        expect(!WiFiCredentials.isTemporary(for: "open"), "Delete temporary password")
        try testShortcutPresets()
        print("Wi-Fi credentials and Shortcuts preset tests passed")
    }

    static func testShortcutPresets() throws {
        // The command-line test host has its own defaults domain, separate from the app.
        let defaults = UserDefaults.standard
        let keys = ["wifiPresets.v1", "selectedWiFiPreset", "wifiSSID", "wifiChannel"]
        let original = keys.map { defaults.object(forKey: $0) }
        func clear() { keys.forEach { defaults.removeObject(forKey: $0) } }
        clear()
        defer {
            clear()
            for (key, value) in zip(keys, original) { if let value { defaults.set(value, forKey: key) } }
        }
        func expectError(_ expected: WiFiPresetStore.LookupError) throws {
            do {
                _ = try WiFiPresetStore.selectedConnection()
                preconditionFailure("Expected preset lookup to fail")
            } catch let error as WiFiPresetStore.LookupError {
                precondition(error == expected)
            }
        }
        try expectError(.noPreset)
        WiFiPresetStore.upsert(ssid: "Z-Car", channel: 149, isOpen: false)
        try WiFiCredentials.save("car-password", for: "Z-Car")
        WiFiPresetStore.upsert(ssid: "A-Home", channel: 6, isOpen: true)
        WiFiPresetStore.select("Z-Car")
        precondition(defaults.string(forKey: "wifiSSID") == "Z-Car" && defaults.integer(forKey: "wifiChannel") == 149)
        // Build 28 could leave the legacy value pointing at the last network edited.
        defaults.set("A-Home", forKey: "wifiSSID")
        locked = true
        try expectError(.locked("Z-Car"))
        locked = false
        let first = try WiFiPresetStore.selectedConnection()
        precondition(first.ssid == "Z-Car" && first.password == "car-password" && first.channel == 149)
        locked = true
        let retry = try WiFiPresetStore.selectedConnection()
        precondition(retry.ssid == first.ssid && retry.password == first.password && retry.channel == first.channel)
        WiFiPresetStore.select("A-Home")
        forcedStatus = errSecInteractionNotAllowed
        let open = try WiFiPresetStore.selectedConnection()
        precondition(open.ssid == "A-Home" && open.password.isEmpty && open.channel == 6)
        precondition(first.ssid == "Z-Car" && first.channel == 149, "In-flight requests retain their original preset")
        WiFiPresetStore.select("Z-Car")
        forcedStatus = errSecMissingEntitlement
        try expectError(.keychainUnavailable("Z-Car"))
        forcedStatus = nil
        locked = false
        try WiFiCredentials.forget("Z-Car")
        try expectError(.missingPassword("Z-Car"))
        WiFiPresetStore.upsert(ssid: "Old-Open", channel: 36, isOpen: false)
        try WiFiCredentials.save("", for: "Old-Open")
        let repaired = try WiFiPresetStore.selectedConnection()
        precondition(repaired.password.isEmpty && WiFiPresetStore.selected()?.isOpen == true)
        WiFiPresetStore.remove("Old-Open")
        precondition(WiFiPresetStore.selected()?.ssid == "A-Home" && defaults.string(forKey: "wifiSSID") == "A-Home")
        clear()
        defaults.set("Legacy", forKey: "wifiSSID")
        defaults.set(11, forKey: "wifiChannel")
        try WiFiCredentials.save("", for: "Legacy")
        locked = true
        try expectError(.locked("Legacy"))
        precondition(defaults.data(forKey: "wifiPresets.v1") == nil, "Defer migration until the credential is readable")
        locked = false
        let legacy = try WiFiPresetStore.selectedConnection()
        precondition(legacy.ssid == "Legacy" && legacy.channel == 11 && legacy.password.isEmpty)
    }
}
