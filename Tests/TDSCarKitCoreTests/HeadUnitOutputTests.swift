import Foundation
import XCTest
@testable import TDSCarKitCore

final class HeadUnitOutputTests: XCTestCase {
    func testMenuAndPersistedIDs() {
        XCTAssertEqual(HeadUnitOutput.allCases, [.browser, .carLife, .airPlay, .carbit])
        XCTAssertEqual(HeadUnitOutput.allCases.map(\.rawValue), [0, 1, 2, 12])
    }

    func testRestoresAndMigratesSavedSelections() throws {
        let suite = "HeadUnitOutputTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func check(_ values: [String: Any], _ expected: HeadUnitOutput,
                   file: StaticString = #filePath, line: UInt = #line) {
            defaults.setPersistentDomain(values, forName: suite)
            XCTAssertEqual(HeadUnitOutput.restore(from: defaults), expected, file: file, line: line)
            XCTAssertEqual(defaults.object(forKey: HeadUnitOutput.preferenceKey) as? Int, expected.rawValue, file: file, line: line)
            XCTAssertEqual(HeadUnitOutput.restore(from: defaults), expected, file: file, line: line)
        }

        let key = HeadUnitOutput.preferenceKey
        for output in HeadUnitOutput.allCases { check([key: output.rawValue], output) }
        for id in 3...11 { check([key: id, "headUnitOutput": 1], .browser) }
        check([key: 99, "carLifeEnabled": true], .browser)
        check([key: 6, "carbitAddress": "192.168.1.7"], .carbit)
        XCTAssertEqual(defaults.string(forKey: "carbitAddress"), "192.168.1.7")
        check([key: 6, "carbitAddress": "", "ninebot43Address": "192.168.169.1"], .browser)
        check(["headUnitOutput": 1], .carLife)
        check(["headUnitOutput": 0, "carLifeEnabled": true], .browser)
        check(["carLifeEnabled": true], .carLife)
        check([:], .browser)
    }
}
