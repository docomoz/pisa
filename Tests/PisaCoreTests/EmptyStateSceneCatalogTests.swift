import XCTest
@testable import PisaCore

final class EmptyStateSceneCatalogTests: XCTestCase {
    func testRandomOtherUsesEverySceneExceptTheCurrentOne() {
        for current in EmptyStateScene.allCases {
            let alternatives = EmptyStateScene.allCases.filter { $0 != current }
            let next = EmptyStateSceneCatalog.randomOther(excluding: current) { candidates in
                XCTAssertEqual(candidates, alternatives)
                return candidates.last
            }
            XCTAssertEqual(next, alternatives.last)
            XCTAssertNotEqual(next, current)
        }
    }

    func testRandomOtherStillChangesSceneWhenChooserReturnsInvalidSelection() {
        XCTAssertNotEqual(EmptyStateSceneCatalog.randomOther(excluding: .cafeRain) { _ in .cafeRain }, .cafeRain)
        XCTAssertNotEqual(EmptyStateSceneCatalog.randomOther(excluding: .cafeRain) { _ in nil }, .cafeRain)
    }

    func testTimeSlotsCoverAllHours() {
        XCTAssertEqual(EmptyStateTimeSlot.local(hour: 7), .morning)
        XCTAssertEqual(EmptyStateTimeSlot.local(hour: 11), .morning)
        XCTAssertEqual(EmptyStateTimeSlot.local(hour: 12), .day)
        XCTAssertEqual(EmptyStateTimeSlot.local(hour: 17), .day)
        XCTAssertEqual(EmptyStateTimeSlot.local(hour: 18), .evening)
        XCTAssertEqual(EmptyStateTimeSlot.local(hour: 21), .evening)
        XCTAssertEqual(EmptyStateTimeSlot.local(hour: 22), .night)
        XCTAssertEqual(EmptyStateTimeSlot.local(hour: 3), .night)
    }

    func testSelectionAvoidsImmediateRepeatWhenMultipleCandidatesExist() {
        let first = EmptyStateSceneCatalog.scene(for: .recordingDraft, hour: 19, excluding: nil) { $0.first }
        let second = EmptyStateSceneCatalog.scene(for: .recordingDraft, hour: 19, excluding: first) { $0.first }
        XCTAssertNotEqual(first, second)
    }

    func testPausedScreenAlwaysUsesCafeRainEvenIfExcluded() {
        let scene = EmptyStateSceneCatalog.scene(for: .paused, hour: 14, excluding: .cafeRain) { $0.first }
        XCTAssertEqual(scene, .cafeRain)
    }

    func testEverySceneHasUniqueResourceNameAndCanBeSelected() {
        let names = Set(EmptyStateScene.allCases.map(\.resourceName))
        XCTAssertEqual(names.count, 10)
        let recordingScenes = (0..<24).flatMap {
            EmptyStateSceneCatalog.candidates(for: .recordingDraft, hour: $0)
        }
        XCTAssertEqual(Set(recordingScenes), Set(EmptyStateScene.allCases))
    }

    func testEmptyFoldersAlternateBetweenCabinAndLake() {
        let chooseFirst: ([EmptyStateScene]) -> EmptyStateScene? = { $0.first }
        let first = EmptyStateSceneCatalog.scene(for: .emptyFolder, hour: 21, choose: chooseFirst)
        XCTAssertEqual(first, .cabinPines)
        XCTAssertEqual(EmptyStateSceneCatalog.scene(for: .emptyFolder, hour: 8, excluding: first, choose: chooseFirst), .lakeBoatCat)
    }
}
