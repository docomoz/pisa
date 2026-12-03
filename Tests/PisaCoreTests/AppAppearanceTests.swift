import Foundation
import XCTest
@testable import PisaCore

final class AppAppearanceTests: XCTestCase {
    func testStoredAppearanceValuesAreStable() {
        XCTAssertEqual(AppAppearance.allCases.map(\.rawValue), ["system", "light", "dark"])
        XCTAssertEqual(AppAppearance.preferenceKey, "appAppearance")
    }

    func testMissingOrUnknownPreferenceUsesSystemAppearance() {
        XCTAssertEqual(AppAppearance(storedValue: nil), .system)
        XCTAssertEqual(AppAppearance(storedValue: "unsupported"), .system)
    }

    func testExplicitChoiceRoundTripsThroughDefaults() throws {
        let suiteName = "PisaTests.AppAppearance." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        for appearance in AppAppearance.allCases {
            defaults.set(appearance.rawValue, forKey: AppAppearance.preferenceKey)
            let storedValue = defaults.string(forKey: AppAppearance.preferenceKey)
            XCTAssertEqual(AppAppearance(storedValue: storedValue), appearance)
        }
    }
}
