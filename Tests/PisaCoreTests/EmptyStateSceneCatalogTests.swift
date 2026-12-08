import XCTest
@testable import PisaCore

final class EmptyStateSceneCatalogTests: XCTestCase {
    func testMeetingKeepsFirstSceneAcrossStatusesAndHours() {
        var assignments = EmptyStateSceneAssignments()
        let meeting = EmptyStateSceneAssignments.Key.meeting(UUID())
        let first = assignments.select(meeting, for: .recordingDraft, hour: 8) { $0.first }
        XCTAssertEqual(first, .balconyPisa)

        for (screen, hour) in [(EmptyStateScreenKind.paused, 14), (.transcriptionPending, 20), (.recordingDraft, 23)] {
            let current = assignments.select(meeting, for: screen, hour: hour) { _ in
                XCTFail("An assigned meeting must not pick again")
                return nil
            }
            XCTAssertEqual(current, first)
        }
    }

    func testMeetingsKeepIndependentScenesAndClicksSurviveSwitchingAndRestore() {
        var assignments = EmptyStateSceneAssignments()
        let meetingA = EmptyStateSceneAssignments.Key.meeting(UUID())
        let meetingB = EmptyStateSceneAssignments.Key.meeting(UUID())
        let chooseFirst: ([EmptyStateScene]) -> EmptyStateScene? = { $0.first }

        let first = assignments.select(meetingA, for: .recordingDraft, hour: 8, choose: chooseFirst)
        let second = assignments.select(meetingB, for: .recordingDraft, hour: 8, choose: chooseFirst)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(assignments.select(meetingA, for: .paused, hour: 21, choose: chooseFirst), first)

        let clicked = assignments.changeScene(for: meetingA) { $0.first { $0 == .cabinPines } }
        XCTAssertEqual(clicked, .cabinPines)
        XCTAssertEqual(assignments.select(meetingB, for: .transcriptionPending, hour: 21, choose: chooseFirst), second)
        XCTAssertEqual(assignments.select(meetingA, for: .transcriptionPending, hour: 21, choose: chooseFirst), clicked)

        var restored = EmptyStateSceneAssignments(snapshot: assignments.snapshot)
        XCTAssertEqual(restored.scene(for: meetingA), clicked)
        XCTAssertEqual(restored.scene(for: meetingB), second)
        let folder = EmptyStateSceneAssignments.Key.folder(UUID())
        XCTAssertEqual(restored.select(folder, for: .emptyFolder, hour: 8, choose: chooseFirst), .lakeBoatCat)
    }

    func testEmptyFoldersHaveTheirOwnKeysAndRetainClickAfterRestore() {
        var assignments = EmptyStateSceneAssignments()
        let id = UUID()
        let meeting = EmptyStateSceneAssignments.Key.meeting(id)
        let folder = EmptyStateSceneAssignments.Key.folder(id)
        let otherFolder = EmptyStateSceneAssignments.Key.folder(UUID())
        let chooseFirst: ([EmptyStateScene]) -> EmptyStateScene? = { $0.first }

        XCTAssertEqual(assignments.select(meeting, for: .paused, hour: 8, choose: chooseFirst), .cafeRain)
        XCTAssertEqual(assignments.select(folder, for: .emptyFolder, hour: 8, choose: chooseFirst), .cabinPines)
        XCTAssertEqual(assignments.select(otherFolder, for: .emptyFolder, hour: 8, choose: chooseFirst), .lakeBoatCat)
        XCTAssertEqual(assignments.changeScene(for: folder, choose: chooseFirst), .balconyPisa)

        let restored = EmptyStateSceneAssignments(snapshot: assignments.snapshot)
        XCTAssertEqual(restored.scene(for: meeting), .cafeRain)
        XCTAssertEqual(restored.scene(for: folder), .balconyPisa)
        XCTAssertEqual(restored.scene(for: otherFolder), .lakeBoatCat)
    }

    func testAssignmentsEvictTheLeastRecentlyDisplayedKey() {
        var assignments = EmptyStateSceneAssignments(capacity: 2)
        let oldest = EmptyStateSceneAssignments.Key.meeting(UUID())
        let revisited = EmptyStateSceneAssignments.Key.meeting(UUID())
        let new = EmptyStateSceneAssignments.Key.meeting(UUID())

        assignments.select(revisited, for: .paused, hour: 8)
        assignments.select(oldest, for: .paused, hour: 8)
        assignments.select(revisited, for: .recordingDraft, hour: 12)
        assignments.select(new, for: .paused, hour: 8)

        XCTAssertNil(assignments.scene(for: oldest))
        XCTAssertEqual(assignments.scene(for: revisited), .cafeRain)
        XCTAssertEqual(assignments.scene(for: new), .cafeRain)
        XCTAssertEqual(assignments.snapshot.count, 2)
    }

    func testRestoreSkipsMalformedAndDuplicateRecordsWithinCapacity() {
        let id = UUID()
        let folderID = UUID()
        let snapshot: [Any] = [
            ["meeting:\(UUID())", EmptyStateScene.cafeRain.rawValue],
            ["meeting:\(id)", EmptyStateScene.catLaptop.rawValue],
            ["folder:\(folderID)", EmptyStateScene.dogMountains.rawValue],
            ["meeting:\(id)", EmptyStateScene.trainSea.rawValue],
            [":meeting:\(id)", EmptyStateScene.balconyPisa.rawValue],
            ["meeting:\(id)", "removed_scene"],
            ["meeting:invalid-id", EmptyStateScene.cafeRain.rawValue],
            7
        ]
        let restored = EmptyStateSceneAssignments(snapshot: snapshot, capacity: 2)
        XCTAssertEqual(restored.scene(for: .meeting(id)), .trainSea)
        XCTAssertEqual(restored.scene(for: .folder(folderID)), .dogMountains)
        XCTAssertEqual(restored.snapshot.count, 2)
    }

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

    func testEverySceneHasUniqueResourceNameAndCanBeSelectedForMeetings() {
        let names = Set(EmptyStateScene.allCases.map(\.resourceName))
        XCTAssertEqual(names.count, 20)
        for screen in [EmptyStateScreenKind.recordingDraft, .transcriptionPending] {
            let scenes = (0..<24).flatMap { EmptyStateSceneCatalog.candidates(for: screen, hour: $0) }
            XCTAssertEqual(Set(scenes), Set(EmptyStateScene.allCases))
        }
    }

    func testEmptyFoldersHaveFiveCandidatesAndAvoidImmediateRepeat() {
        let expected: [EmptyStateScene] = [.cabinPines, .lakeBoatCat, .parkBenchLeaves, .hammockPines, .lighthouseSailboat]
        for hour in 0..<24 {
            XCTAssertEqual(EmptyStateSceneCatalog.candidates(for: .emptyFolder, hour: hour), expected)
        }
        let chooseFirst: ([EmptyStateScene]) -> EmptyStateScene? = { $0.first }
        let first = EmptyStateSceneCatalog.scene(for: .emptyFolder, hour: 21, choose: chooseFirst)
        XCTAssertEqual(first, .cabinPines)
        XCTAssertEqual(EmptyStateSceneCatalog.scene(for: .emptyFolder, hour: 8, excluding: first, choose: chooseFirst), .lakeBoatCat)
    }
}
