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
        events.append(contentsOf: ExportFormat.allCases.map(UsageEvent.transcriptExported))
        events.append(contentsOf: DictionaryTermSource.allCases.map(UsageEvent.dictionaryTermAdded))
        events.append(contentsOf: VoiceManagementAction.allCases.map(UsageEvent.voiceManaged))
        events.append(contentsOf: TrashAction.allCases.map(UsageEvent.trashAction))
        events.append(contentsOf: [true, false].map(UsageEvent.turboModeChanged))
        events.append(contentsOf: [true, false].map(UsageEvent.liveTranscriptionPaused))
        events.append(.modelInstallDeferred())
        events.append(contentsOf: AppAppearance.allCases.map(UsageEvent.appearanceChanged))
        events.append(contentsOf: TrackedTextSize.allCases.map(UsageEvent.textSizeChanged))
        events.append(contentsOf: MeetingLanguage.allCases.map(UsageEvent.meetingLanguageChanged))
        events.append(contentsOf: AppInterfaceLanguage.allCases.map(UsageEvent.interfaceLanguageChanged))
        events.append(contentsOf: MCPTrackedTool.allCases.flatMap {
            [UsageEvent.mcpToolCall(.init(tool: $0, succeeded: true)),
             UsageEvent.mcpToolCall(.init(tool: $0, succeeded: false))]
        })

        let allowedKeys: Set<String> = [
            "start", "mode", "reprocess", "stage", "speed", "setting", "enabled",
            "remembered", "all_matching", "format", "source", "action", "value",
            "tool", "outcome",
        ]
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
        XCTAssertTrue(UsageEvent.modelInstallDeferred().parameters.isEmpty)
        XCTAssertEqual(UsageEvent.modelInstallDeferred().type, "ModelInstall.deferred")
        XCTAssertTrue(TrackedFeature.allCases.map(UsageEvent.feature).allSatisfy { $0.parameters.isEmpty && $0.minutes == nil })
        XCTAssertEqual(UsageEvent.voiceAssigned(remembered: true, allMatching: false).parameters,
                       ["remembered": "yes", "all_matching": "no"])
        XCTAssertEqual(UsageEvent.transcriptExported(format: .markdown),
                       UsageEvent(type: "Export.transcript", parameters: ["format": "markdown"], minutes: nil))
        XCTAssertEqual(UsageEvent.transcriptExported(format: .pdf),
                       UsageEvent(type: "Export.transcript", parameters: ["format": "pdf"], minutes: nil))
        XCTAssertEqual(UsageEvent.dictionaryTermAdded(source: .termReview),
                       UsageEvent(type: "Dictionary.termAdded", parameters: ["source": "term_review"], minutes: nil))
        XCTAssertEqual(UsageEvent.dictionaryTermAdded(source: .settings),
                       UsageEvent(type: "Dictionary.termAdded", parameters: ["source": "settings"], minutes: nil))
        XCTAssertEqual(UsageEvent.voiceManaged(.moveSample),
                       UsageEvent(type: "Voice.managed", parameters: ["action": "move_sample"], minutes: nil))
        XCTAssertEqual(UsageEvent.trashAction(.deletePermanently),
                       UsageEvent(type: "Library.trashAction", parameters: ["action": "delete_permanently"], minutes: nil))
        XCTAssertEqual(UsageEvent.turboModeChanged(enabled: true),
                       UsageEvent(type: "Transcription.turboToggled", parameters: ["enabled": "yes"], minutes: nil))
        XCTAssertEqual(UsageEvent.liveTranscriptionPaused(false),
                       UsageEvent(type: "Transcription.livePaused", parameters: ["enabled": "no"], minutes: nil))
        XCTAssertEqual(UsageEvent.appearanceChanged(.dark),
                       UsageEvent(type: "Setting.changed", parameters: ["setting": "appearance", "value": "dark"], minutes: nil))
        XCTAssertEqual(UsageEvent.textSizeChanged(.percent110),
                       UsageEvent(type: "Setting.changed", parameters: ["setting": "text_size", "value": "110%"], minutes: nil))
    }

    func testTrackedTextSizeInitializerAcceptsOnlySupportedPercentages() {
        XCTAssertEqual(TrackedTextSize(percent: 80), .percent80)
        XCTAssertEqual(TrackedTextSize(percent: 90), .percent90)
        XCTAssertEqual(TrackedTextSize(percent: 100), .percent100)
        XCTAssertEqual(TrackedTextSize(percent: 110), .percent110)
        XCTAssertEqual(TrackedTextSize(percent: 120), .percent120)
        XCTAssertEqual(TrackedTextSize.allCases.map(\.rawValue), ["80%", "90%", "100%", "110%", "120%"])
        for invalid in [-100, 0, 70, 85, 95, 130, 200] {
            XCTAssertNil(TrackedTextSize(percent: invalid))
        }
    }

    func testAllTrackedEventTypesAreDocumentedInAnalyticsMarkdown() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let docsURL = root.appendingPathComponent("docs/analytics.md")
        let markdown = try String(contentsOf: docsURL, encoding: .utf8)

        var eventTypes = Set(TrackedFeature.allCases.map(\.rawValue))
        let factoryEvents: [UsageEvent] = [
            .appLaunched,
            .appActivated,
            .recordingStarted(automatic: false),
            .recordingSaved(duration: 60, automatic: false),
            .recordingIssue(.start),
            .modelInstallStarted,
            .modelInstallCompleted,
            .modelInstallFailed,
            .modelInstallCancelled,
            .modelInstallDeferred(),
            .audioImported(duration: 60),
            .transcriptionStarted(mode: "live", reprocess: false),
            .transcriptionCompleted(mode: "live", reprocess: false, duration: 60),
            .transcriptionFailed(mode: "live", cancelled: false, reprocess: false),
            .transcriptionFailed(mode: "live", cancelled: true, reprocess: false),
            .turboModeChanged(enabled: true),
            .liveTranscriptionPaused(true),
            .playbackSpeedChanged(.normal),
            .setting(.automaticRecording, enabled: true),
            .appearanceChanged(.system),
            .textSizeChanged(.percent100),
            .voiceAssigned(remembered: true, allMatching: false),
            .voiceManaged(.rename),
            .transcriptExported(format: .markdown),
            .dictionaryTermAdded(source: .settings),
            .trashAction(.trash),
        ]
        eventTypes.formUnion(factoryEvents.map(\.type))
        eventTypes.formUnion(MCPTrackedTool.allCases.map {
            UsageEvent.mcpToolCall(.init(tool: $0, succeeded: true)).type
        })

        let analyticsSources = [
            root.appendingPathComponent("Sources/PisaCore/UsageAnalytics.swift"),
            root.appendingPathComponent("Sources/PisaCore/MCPAnalytics.swift"),
        ]
        let typePattern = try NSRegularExpression(pattern: #""([A-Z][A-Za-z]+\.[A-Za-z]+)""#)
        for sourceURL in analyticsSources {
            let source = try String(contentsOf: sourceURL, encoding: .utf8)
            let range = NSRange(source.startIndex..<source.endIndex, in: source)
            for match in typePattern.matches(in: source, range: range) {
                if let literalRange = Range(match.range(at: 1), in: source) {
                    eventTypes.insert(String(source[literalRange]))
                }
            }
        }

        XCTAssertFalse(eventTypes.isEmpty)
        for eventType in eventTypes.sorted() {
            XCTAssertTrue(
                markdown.contains("`\(eventType)`"),
                "Event type \(eventType) is missing from docs/analytics.md"
            )
        }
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
