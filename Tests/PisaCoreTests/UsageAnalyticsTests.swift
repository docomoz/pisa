import XCTest
@testable import PisaCore

final class UsageAnalyticsTests: XCTestCase {
    func testQueueRoundTripPreservesPendingEventsAndAcknowledgesOnlySentItems() throws {
        var queue = UsageEventQueue(limit: 3)
        queue.append(.appLaunched)
        queue.append(.recordingSaved(duration: 120, automatic: true))
        let sent = queue.pending
        let data = try JSONEncoder().encode(queue)
        var restored = try JSONDecoder().decode(UsageEventQueue.self, from: data)
        XCTAssertEqual(restored.pending, sent)

        restored.append(.appActivated)
        restored.acknowledge(sent)
        XCTAssertEqual(restored.pending.map(\.event), [.appActivated])
    }

    func testQueueIsBoundedAndDiscardsOldestItems() throws {
        var queue = UsageEventQueue(limit: 2)
        queue.append(.appLaunched)
        queue.append(.appActivated)
        queue.append(.audioImported(duration: 60))
        let restored = try JSONDecoder().decode(UsageEventQueue.self, from: JSONEncoder().encode(queue))
        XCTAssertEqual(restored.pending.map(\.event), [.appActivated, .audioImported(duration: 60)])
    }

    func testDiscardOlderRetainsEventAtCutoff() throws {
        struct StoredQueue: Encodable {
            let pending: [UsageEventQueue.Item]
            let limit: Int
        }
        let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
        let items = [-1.0, 0.0, 1.0].map {
            UsageEventQueue.Item(id: UUID(), date: cutoff.addingTimeInterval($0), event: .appLaunched)
        }
        let data = try JSONEncoder().encode(StoredQueue(pending: items, limit: 10))
        var restored = try JSONDecoder().decode(UsageEventQueue.self, from: data)
        restored.discardOlder(than: cutoff)
        XCTAssertEqual(restored.pending, Array(items.dropFirst()))
    }

    func testRemoveAllClearsPendingEvents() throws {
        var queue = UsageEventQueue(limit: 5)
        queue.append(.appLaunched)
        queue.append(.appActivated)
        XCTAssertEqual(queue.pending.count, 2)

        queue.removeAll()
        XCTAssertTrue(queue.pending.isEmpty)

        let restored = try JSONDecoder().decode(UsageEventQueue.self, from: JSONEncoder().encode(queue))
        XCTAssertTrue(restored.pending.isEmpty)
    }

    func testEventsSanitizePrivateValuesAndRestrictParametersToAllowedKeys() {
        let sensitive = "Секретное название встречи /Users/test/meeting.caf"
        var events: [UsageEvent] = [
            .appLaunched, .appActivated,
            .recordingStarted(automatic: false), .recordingStarted(automatic: true),
            .recordingSaved(duration: 60, automatic: true), .audioImported(duration: 60),
            .transcriptionStarted(mode: "live", reprocess: false),
            .transcriptionStarted(mode: "resume", reprocess: true),
            .transcriptionCompleted(mode: "batch", reprocess: false, duration: 60),
            .transcriptionFailed(mode: sensitive, cancelled: false, reprocess: true),
            .transcriptionFailed(mode: "live", cancelled: true, reprocess: false),
            .recordingIssue(.start), .recordingIssue(.interrupted),
            .recordingIssue(.stop), .recordingIssue(.partial),
            .modelInstallStarted, .modelInstallCompleted,
            .modelInstallFailed, .modelInstallCancelled,
        ]
        events.append(contentsOf: PlaybackSpeed.allCases.map(UsageEvent.playbackSpeedChanged))
        events.append(contentsOf: TrackedFeature.allCases.map(UsageEvent.feature))
        events.append(contentsOf: TrackedSetting.allCases.flatMap {
            [UsageEvent.setting($0, enabled: true), UsageEvent.setting($0, enabled: false)]
        })
        events.append(.voiceAssigned(remembered: true, allMatching: false))

        let allowedKeys: Set<String> = ["start", "mode", "reprocess", "stage", "speed", "setting", "enabled", "remembered", "all_matching"]
        for event in events {
            XCTAssertFalse(event.type.isEmpty)
            XCTAssertTrue(Set(event.parameters.keys).isSubset(of: allowedKeys), "Unexpected key in \(event.type): \(event.parameters)")
            for value in event.parameters.values {
                XCTAssertFalse(value.contains(sensitive))
                XCTAssertFalse(value.contains("/Users/"))
            }
        }
        XCTAssertEqual(UsageEvent.transcriptionFailed(mode: sensitive, cancelled: false, reprocess: true).parameters["mode"], "other")
        XCTAssertEqual(UsageEvent.recordingIssue(.start).minutes, nil)
        XCTAssertNil(UsageEvent.modelInstallStarted.minutes)
        XCTAssertTrue(UsageEvent.modelInstallCompleted.parameters.isEmpty)
        XCTAssertTrue(TrackedFeature.allCases.map(UsageEvent.feature).allSatisfy { $0.parameters.isEmpty && $0.minutes == nil })
        XCTAssertEqual(UsageEvent.voiceAssigned(remembered: true, allMatching: false).parameters,
                       ["remembered": "yes", "all_matching": "no"])
    }

    func testDurationsAreFiniteNonnegativeRoundedMinutesAndCapped() {
        let event = { (seconds: Double) in UsageEvent.audioImported(duration: seconds).minutes }
        XCTAssertNil(event(.nan))
        XCTAssertNil(event(.infinity))
        XCTAssertNil(event(-1))
        XCTAssertEqual(event(0), 0)
        XCTAssertEqual(event(3), 0.1)
        XCTAssertEqual(event(60), 1)
        XCTAssertEqual(event(86_400), 1_440)
        XCTAssertEqual(event(100_000), 1_440)
        XCTAssertNil(UsageEvent.transcriptionCompleted(mode: "batch", reprocess: false, duration: -.infinity).minutes)
        XCTAssertEqual(UsageEvent.recordingSaved(duration: 120, automatic: false).minutes, 2)
    }
}
