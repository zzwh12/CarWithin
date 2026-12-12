import XCTest
@testable import TDSCarKitCore

final class UltraProtocolTests: XCTestCase {
    typealias Object = VehicleOPACK.Object
    func testProfilesRequireBothOptInAndPeerSupport() throws {
        let names = ["altScreen", "vehicleStateProtocol", "uiSync", "fileTransfer"]
        XCTAssertEqual(UltraDisplayProfile(enabled: false, proposed: names).features, [])
        XCTAssertEqual(UltraDisplayProfile(enabled: true, proposed: ["hevc"]).features, [])
        XCTAssertEqual(UltraDisplayProfile(enabled: true, proposed: ["altScreen"]).features, ["altScreen"])
        XCTAssertEqual(UltraDisplayProfile(enabled: true, proposed: names).features, Array(names.prefix(2)))
        let main: [String: Any] = ["uuid": "main", "type": 110, "widthPixels": 1920, "heightPixels": 1080]
        let display = UltraDisplayProfile.display
        XCTAssertEqual(display["type"] as? Int, 111)
        XCTAssertEqual(display["primaryInputDevice"] as? Int, 0)
        let panels = UltraDisplayProfile.panels([main, display])
        XCTAssertEqual(panels.count, 3)
        XCTAssertEqual(panels[1]["properties"] as? [String], ["showsInstruments"])
        XCTAssertEqual((panels[1]["initialVideoStreams"] as? [[String: Any]])?.first?["uuid"] as? String, UltraDisplayProfile.id)
        XCTAssertTrue(PropertyListSerialization.propertyList(UltraVehicleState.info, isValidFor: .binary))
    }
    func testWireFixtureResolvesBackreferencesAndRejectsTruncatedValues() throws {
        // Three elements: string "hvac", a reference to it, and the signed error -6727.
        let fixture = Data([0xd3,0x44,0x68,0x76,0x61,0x63,0xa0,0x31,0xb9,0xe5])
        let array = try XCTUnwrap(VehicleOPACK.decode(fixture) as? [Any])
        XCTAssertEqual(array[0] as? String, "hvac"); XCTAssertEqual(array[1] as? String, "hvac")
        XCTAssertEqual(array[2] as? Int64, -6727)
        XCTAssertThrowsError(try VehicleOPACK.decode(Data(fixture.dropLast())))
        XCTAssertThrowsError(try VehicleOPACK.decode(Data([0xc1,0xff])))
        XCTAssertThrowsError(try VehicleOPACK.decode(Data([0xdf,8])))
    }
    func testTransportReassemblesSyncAndIndependentRecords() throws {
        let body = Data([1,2,3])
        let sync = try VehicleDataStream.Packet(kind: .sync, token: 0x1122334455667788, body: body).encoded()
        XCTAssertEqual(Array(sync.prefix(8)), [0,0,0,35,0x73,0x79,0x6e,0x63])
        XCTAssertEqual(Array(sync[16..<28]), [0x63,0x6d,0x6e,0x64,0x11,0x22,0x33,0x44,0x55,0x66,0x77,0x88])
        let reply = try VehicleDataStream.Packet(kind: .reply, token: 7, body: Data()).encoded()
        var parser = VehicleDataStream()
        XCTAssertTrue(try parser.append(Data(sync.prefix(19))).isEmpty)
        let out = try parser.append(Data(sync.dropFirst(19)) + reply)
        XCTAssertEqual(out.map(\.body), [body, Data()]); XCTAssertEqual(out.map(\.token), [0x1122334455667788,7])
        XCTAssertThrowsError(try parser.append(Data(repeating: 0xff, count: 32)))
    }
    func testSimulatedClimateReadsWritesAndSubscriptions() throws {
        let state = UltraVehicleState()
        func request(_ name: String, _ values: Any) throws -> (Object, Object?) {
            let m = try state.handle(UltraVehicleState.wrap(["command":name, "transactionID":93, "values":values]))
            let reply = try XCTUnwrap(UltraVehicleState.unwrap(XCTUnwrap(m.reply)))
            XCTAssertEqual(reply["transactionID"] as? Int64, 93)
            return (reply, try m.notification.flatMap { try UltraVehicleState.unwrap($0) })
        }
        let desc = try request("configRequest", []).0["values"] as? Object
        XCTAssertEqual((desc?["accessories"] as? [Object])?.count, 2)
        let registered = try request("registerRequest", [514,520,525,999])
        XCTAssertEqual(registered.0["command"] as? String, "registerResponse")
        XCTAssertEqual((registered.0["errors"] as? Object)?[999] as? Int64, -6727)
        let writes: Object = [520:22.5, 525:5, 522:"other", 514:false]
        let change = try request("writeRequest", writes)
        XCTAssertEqual(state.snapshot.temperature, 22.5); XCTAssertEqual(state.snapshot.fan, 5); XCTAssertFalse(state.snapshot.power)
        XCTAssertEqual((change.0["errors"] as? Object)?[522] as? Int64, -6727)
        XCTAssertEqual((change.1?["values"] as? Object)?[520] as? Double, 22.5)
        XCTAssertNil(try request("writeRequest", writes).1)
        let invalid: Object = [520:99.0, 525:2.5, 514:"on"]
        let errors = try request("writeRequest", invalid).0["errors"] as? Object
        XCTAssertEqual(errors?[520] as? Int64, -6727); XCTAssertEqual(errors?[525] as? Int64, -6727)
        XCTAssertEqual(errors?[514] as? Int64, -6727)
        let local = try XCTUnwrap(state.setLocal(.temperature, value: 24.0))
        XCTAssertEqual(try UltraVehicleState.unwrap(local)?["command"] as? String, "updateNotify")
        let read = try request("readRequest", [520]).0["values"] as? Object
        XCTAssertEqual(read?[520] as? Double, 24.0)
        _ = try request("unregisterRequest", [520])
        XCTAssertNil(try state.setLocal(.temperature, value: 23.5))
        XCTAssertEqual(UltraVehicleState().snapshot.temperature, 21.0)
    }
}
