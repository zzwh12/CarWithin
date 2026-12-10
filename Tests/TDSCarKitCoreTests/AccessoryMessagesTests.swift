import XCTest
@testable import TDSCarKitCore

final class AccessoryMessagesTests: XCTestCase {
    func testWirelessSessionFieldsPreserveSSID() throws {
        let wifi = try AccessoryMessages.WiFi(ssid: "Test Network", password: "test-passphrase", channel: 44)
        let message = try AccessoryMessages.startSession(address: "10.0.2.126", port: 7000, deviceID: "02:03:04:05:06:07", wifi: wifi)
        let decoded = try IAP2Message.parse(message.encoded())
        let wireless = try IAP2Parameter.parse(XCTUnwrap(decoded.parameters.first { $0.id == 1 }).value)
        XCTAssertEqual(wireless, [
            .init(id: 0, value: Data("Test Network\0".utf8)),
            .init(id: 1, value: Data("test-passphrase\0".utf8)),
            .init(id: 2, value: Data([44])),
            .init(id: 3, value: Data("10.0.2.126\0".utf8)),
            .init(id: 4, value: Data([2]))])
    }
    func testOpenNetworkAndInvalidCredentials() throws {
        let message = try AccessoryMessages.startSession(address: "10.0.2.126", port: 7000, deviceID: "02:03:04:05:06:07",
            wifi: .init(ssid: "Open", password: ""))
        let wireless = try IAP2Parameter.parse(XCTUnwrap(message.parameters.first { $0.id == 1 }).value)
        XCTAssertEqual(wireless.first { $0.id == 4 }?.value, Data([0]))
        XCTAssertThrowsError(try AccessoryMessages.WiFi(ssid: "", password: ""))
        XCTAssertThrowsError(try AccessoryMessages.WiFi(ssid: "Test", password: "short"))
        XCTAssertThrowsError(try AccessoryMessages.WiFi(ssid: String(repeating: "é", count: 17), password: ""))
        XCTAssertThrowsError(try AccessoryMessages.WiFi(ssid: "Test\0bad", password: ""))
        XCTAssertThrowsError(try AccessoryMessages.WiFi(ssid: "Test", password: "", channel: 0))
    }
    func testChineseSSIDPreservesUTF8AtTheByteLimit() throws {
        let name = "蒙迪欧-" + String(repeating: "车", count: 7) + "A"
        XCTAssertEqual(name.utf8.count, 32)
        let wifi = try AccessoryMessages.WiFi(ssid: name, password: "")
        let message = try AccessoryMessages.startSession(address: "192.168.1.2", port: 7000,
            deviceID: "02:03:04:05:06:07", wifi: wifi)
        let decoded = try IAP2Message.parse(message.encoded())
        let wireless = try IAP2Parameter.parse(XCTUnwrap(decoded.parameters.first { $0.id == 1 }).value)
        XCTAssertEqual(wireless.first { $0.id == 0 }?.value, Data(name.utf8) + Data([0]))
        XCTAssertEqual(try OPACK.encode(.string(name)), Data([0x60]) + Data(name.utf8))
        XCTAssertThrowsError(try AccessoryMessages.WiFi(ssid: name + "B", password: ""))
    }
    func testSessionPortUsesUInt32EncodingAndNestedAddress() throws {
        let message = try AccessoryMessages.startSession(address: "127.0.0.1", port: 51962, deviceID: "02:03:04:05:06:07")
        let decoded = try IAP2Message.parse(message.encoded())
        XCTAssertEqual(decoded.id, 0x4301)
        let port = try XCTUnwrap(decoded.parameters.first { $0.id == 2 })
        XCTAssertEqual(port.value, Data([0, 0, 0xca, 0xfa]))
        let group = try XCTUnwrap(decoded.parameters.first { $0.id == 0 })
        let address = try IAP2Parameter.parse(group.value)
        XCTAssertEqual(address, [.init(id: 0, value: Data("127.0.0.1\0".utf8))])
        XCTAssertNil(decoded.parameters.first { $0.id == 1 }, "Local mode must not supply invented Wi-Fi credentials")
    }
    func testIdentificationTransportIDsAndBluetoothAddress() throws {
        let message = try AccessoryMessages.identification(name: "Test", deviceID: "02:03:04:05:06:07")
        for (groupID, transportID) in [(UInt16(16), UInt8(1)), (17, 2), (24, 3)] {
            let group = try XCTUnwrap(message.parameters.first { $0.id == groupID })
            let values = try IAP2Parameter.parse(group.value)
            XCTAssertEqual(values.first { $0.id == 0 }?.value, Data([0, transportID]))
            if groupID == 17 { XCTAssertEqual(values.first { $0.id == 3 }?.value, Data([2, 3, 4, 5, 6, 7])) }
        }
        XCTAssertThrowsError(try AccessoryMessages.identification(name: "Test", deviceID: "bad"))
    }

    func testUltraPairingAddsOnlyTheWirelessThemeAssetsFlag() throws {
        let deviceID = "02:03:04:05:06:07"
        let standard = try AccessoryMessages.identification(name: "Test", deviceID: deviceID)
        let disabled = try AccessoryMessages.identification(name: "Test", deviceID: deviceID, ultraPairing: false)
        XCTAssertEqual(try disabled.encoded(), try standard.encoded())
        let experiment = try AccessoryMessages.identification(name: "Test", deviceID: deviceID, ultraPairing: true)
        let decoded = try IAP2Message.parse(experiment.encoded())
        XCTAssertEqual(decoded.id, 0x1d01)
        XCTAssertEqual(decoded.parameters.map(\.id), standard.parameters.map(\.id))
        XCTAssertEqual(decoded.parameters.filter { $0.id != 24 }, standard.parameters.filter { $0.id != 24 })
        let original = try XCTUnwrap(standard.parameters.first { $0.id == 24 })
        let wireless = try XCTUnwrap(decoded.parameters.first { $0.id == 24 })
        XCTAssertEqual(try IAP2Parameter.parse(original.value).map(\.id), [0, 1, 2, 4])
        XCTAssertEqual(wireless.value, original.value + Data([0, 4, 0, 5]))
    }

    func testPhoneThemeAssetsAvailability() throws {
        func availability(_ value: [UInt8]) throws -> IAP2Message {
            let flag = try IAP2Parameter(id: 0, value: Data(value)).encoded()
            return try IAP2Message.parse(IAP2Message(id: 0x4300, parameters: [.init(id: 2, value: flag)]).encoded())
        }
        XCTAssertEqual(AccessoryMessages.themeAssetsAvailable(in: try availability([1])), true)
        XCTAssertEqual(AccessoryMessages.themeAssetsAvailable(in: try availability([0])), false)
        let invalidFlags: [[UInt8]] = [[], [2], [1, 0]]
        for invalid in invalidFlags {
            XCTAssertNil(AccessoryMessages.themeAssetsAvailable(in: try availability(invalid)))
        }
        let wirelessOnly = IAP2Message(id: 0x4300, parameters: [.init(id: 1, value: Data([0, 5, 0, 0, 1]))])
        XCTAssertNil(AccessoryMessages.themeAssetsAvailable(in: wirelessOnly))
        let truncated = IAP2Message(id: 0x4300, parameters: [.init(id: 2, value: Data([0, 5]))])
        XCTAssertNil(AccessoryMessages.themeAssetsAvailable(in: truncated))
    }

    func testBluetoothUltraPairingChangesOnlyTheTwoCapabilityBooleans() throws {
        let deviceID = "02:03:04:05:06:07"
        var standard = AccessoryMessages.bluetoothIdentification(name: "Test", deviceID: deviceID)
        var experiment = AccessoryMessages.bluetoothIdentification(name: "Test", deviceID: deviceID, ultraPairing: true)
        for key in ["supportsEnhancedIntegration", "supportsThemeAssets"] {
            guard case .bool(false)? = standard.removeValue(forKey: key),
                  case .bool(true)? = experiment.removeValue(forKey: key) else {
                return XCTFail("Incorrect capability value for \(key)")
            }
        }
        XCTAssertEqual(try OPACK.encode(.dictionary(standard)), try OPACK.encode(.dictionary(experiment)))
    }
}
