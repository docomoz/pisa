import Foundation

enum PlaybackSpeed: String, CaseIterable {
    case normal = "1x", oneQuarter = "1.25x", oneHalf = "1.5x", double = "2x"

    var rate: Float {
        switch self {
        case .normal: return 1
        case .oneQuarter: return 1.25
        case .oneHalf: return 1.5
        case .double: return 2
        }
    }
}

public enum ExportFormat: String, CaseIterable {
    case markdown = "markdown", pdf = "pdf"
}

public enum DictionaryTermSource: String, CaseIterable {
    case termReview = "term_review", settings = "settings"
}

public enum VoiceManagementAction: String, CaseIterable {
    case rename = "rename"
    case merge = "merge"
    case forget = "forget"
    case moveSample = "move_sample"
    case removeSample = "remove_sample"
}

public enum TrashAction: String, CaseIterable {
    case trash = "trash"
    case restore = "restore"
    case deletePermanently = "delete_permanently"
    case empty = "empty"
}

public enum TrackedTextSize: String, CaseIterable {
    case percent80 = "80%"
    case percent90 = "90%"
    case percent100 = "100%"
    case percent110 = "110%"
    case percent120 = "120%"

    public init?(percent: Int) {
        switch percent {
        case 80: self = .percent80
        case 90: self = .percent90
        case 100: self = .percent100
        case 110: self = .percent110
        case 120: self = .percent120
        default: return nil
        }
    }
}

enum TrackedFeature: String, CaseIterable {
    case meetingMoved = "Library.meetingMoved"
    case folderCreated = "Library.folderCreated"
    case termsReplaced = "Transcript.termsReplaced"
    case dictionaryUpdated = "Dictionary.updated"
    case audioCleanedUp = "Audio.cleanedUp"
    case audioDeleted = "Audio.deleted"
    case transcriptCopied = "Export.copied"
    case autoExported = "Export.autoExported"
    case audioExported = "Export.audio"
    case librarySearched = "Library.searched"
    case transcriptSearched = "Transcript.searched"
    case speakerFiltered = "Transcript.speakerFiltered"
    case segmentPlayed = "Playback.segmentStarted"
    case recordingPlayed = "Playback.recordingStarted"
    case transcriptEdited = "Transcript.edited"
    case deepLinkOpened = "App.deepLinkOpened"
    case meetingRenamed = "Library.meetingRenamed"
}

enum TrackedSetting: String, CaseIterable {
    case automaticRecording = "automatic_recording"
    case backgroundTranscription = "background_transcription"
    case automaticExport = "automatic_export"
    case mcp = "mcp"
    case quietProcessing = "quiet_processing"
    case launchAtLogin = "launch_at_login"
    case autoUpdates = "auto_updates"
    case betaUpdates = "beta_updates"
}

struct UsageEvent: Codable, Equatable {
    let type: String
    let parameters: [String: String]
    let minutes: Double?

    static func playbackSpeedChanged(_ speed: PlaybackSpeed) -> Self {
        .init(type: "Playback.speedChanged", parameters: ["speed": speed.rawValue], minutes: nil)
    }

    static func feature(_ feature: TrackedFeature) -> Self {
        .init(type: feature.rawValue, parameters: [:], minutes: nil)
    }
    static func setting(_ setting: TrackedSetting, enabled: Bool) -> Self {
        .init(type: "Setting.changed", parameters: ["setting": setting.rawValue, "enabled": flag(enabled)], minutes: nil)
    }
    static func voiceAssigned(remembered: Bool, allMatching: Bool) -> Self {
        .init(type: "Voice.assigned", parameters: ["remembered": flag(remembered), "all_matching": flag(allMatching)], minutes: nil)
    }
    static func transcriptExported(format: ExportFormat) -> UsageEvent {
        UsageEvent(type: "Export.transcript", parameters: ["format": format.rawValue], minutes: nil)
    }
    static func dictionaryTermAdded(source: DictionaryTermSource) -> UsageEvent {
        UsageEvent(type: "Dictionary.termAdded", parameters: ["source": source.rawValue], minutes: nil)
    }
    static func voiceManaged(_ action: VoiceManagementAction) -> UsageEvent {
        UsageEvent(type: "Voice.managed", parameters: ["action": action.rawValue], minutes: nil)
    }
    static func trashAction(_ action: TrashAction) -> UsageEvent {
        UsageEvent(type: "Library.trashAction", parameters: ["action": action.rawValue], minutes: nil)
    }
    static func turboModeChanged(enabled: Bool) -> UsageEvent {
        UsageEvent(type: "Transcription.turboToggled", parameters: ["enabled": flag(enabled)], minutes: nil)
    }
    static func liveTranscriptionPaused(_ paused: Bool) -> UsageEvent {
        UsageEvent(type: "Transcription.livePaused", parameters: ["enabled": flag(paused)], minutes: nil)
    }
    static func modelInstallDeferred() -> UsageEvent {
        UsageEvent(type: "ModelInstall.deferred", parameters: [:], minutes: nil)
    }
    static func appearanceChanged(_ appearance: AppAppearance) -> UsageEvent {
        UsageEvent(type: "Setting.changed", parameters: ["setting": "appearance", "value": appearance.rawValue], minutes: nil)
    }
    static func textSizeChanged(_ size: TrackedTextSize) -> UsageEvent {
        UsageEvent(type: "Setting.changed", parameters: ["setting": "text_size", "value": size.rawValue], minutes: nil)
    }
    static func meetingLanguageChanged(_ language: MeetingLanguage) -> UsageEvent {
        UsageEvent(type: "Setting.changed", parameters: ["setting": "meeting_language", "value": language.rawValue], minutes: nil)
    }
    static func interfaceLanguageChanged(_ language: AppInterfaceLanguage) -> UsageEvent {
        UsageEvent(type: "Setting.changed", parameters: ["setting": "interface_language", "value": language.rawValue], minutes: nil)
    }

    static func mcpToolCall(_ call: MCPToolCall) -> Self {
        .init(type: "MCP.toolCalled", parameters: ["tool": call.tool.rawValue, "outcome": call.succeeded ? "success" : "failure"], minutes: nil)
    }

    private static func duration(_ seconds: Double) -> Double? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return (min(seconds, 86_400) / 6).rounded() / 10
    }
    private static func mode(_ value: String) -> String {
        ["live", "resume", "batch"].contains(value) ? value : "other"
    }
    private static func flag(_ value: Bool) -> String { value ? "yes" : "no" }
    static let appLaunched = UsageEvent(type: "App.launched", parameters: [:], minutes: nil)
    static let appActivated = UsageEvent(type: "App.activated", parameters: [:], minutes: nil)
    static func recordingStarted(automatic: Bool) -> Self {
        .init(type: "Recording.started", parameters: ["start": automatic ? "automatic" : "manual"], minutes: nil)
    }
    static func recordingSaved(duration: Double, automatic: Bool) -> Self {
        .init(type: "Recording.saved", parameters: ["start": automatic ? "automatic" : "manual"], minutes: self.duration(duration))
    }
    enum RecordingIssue: String { case start, interrupted, stop, partial }
    static func recordingIssue(_ issue: RecordingIssue) -> Self {
        .init(type: "Recording.issue", parameters: ["stage": issue.rawValue], minutes: nil)
    }
    static let modelInstallStarted = UsageEvent(type: "ModelInstall.started", parameters: [:], minutes: nil)
    static let modelInstallCompleted = UsageEvent(type: "ModelInstall.completed", parameters: [:], minutes: nil)
    static let modelInstallFailed = UsageEvent(type: "ModelInstall.failed", parameters: [:], minutes: nil)
    static let modelInstallCancelled = UsageEvent(type: "ModelInstall.cancelled", parameters: [:], minutes: nil)
    static func audioImported(duration: Double) -> Self {
        .init(type: "Audio.imported", parameters: [:], minutes: self.duration(duration))
    }
    static func transcriptionStarted(mode: String, reprocess: Bool) -> Self {
        .init(type: "Transcription.started", parameters: ["mode": self.mode(mode), "reprocess": flag(reprocess)], minutes: nil)
    }
    static func transcriptionCompleted(mode: String, reprocess: Bool, duration: Double) -> Self {
        .init(type: "Transcription.completed", parameters: ["mode": self.mode(mode), "reprocess": flag(reprocess)], minutes: self.duration(duration))
    }
    static func transcriptionFailed(mode: String, cancelled: Bool, reprocess: Bool) -> Self {
        .init(type: cancelled ? "Transcription.cancelled" : "Transcription.failed", parameters: ["mode": self.mode(mode), "reprocess": flag(reprocess)], minutes: nil)
    }
}

struct UsageEventQueue: Codable {
    struct Item: Codable, Equatable {
        let id: UUID
        let date: Date
        let event: UsageEvent
    }
    private(set) var pending: [Item] = []
    private let limit: Int
    init(limit: Int = 200) { self.limit = max(1, limit) }
    mutating func append(_ event: UsageEvent, id: UUID = UUID(), date: Date = Date()) {
        guard !pending.contains(where: { $0.id == id }) else { return }
        pending.append(Item(id: id, date: date, event: event))
        if pending.count > limit { pending.removeFirst(pending.count - limit) }
    }
    mutating func acknowledge(_ sent: [Item]) {
        let ids = Set(sent.map(\.id))
        pending.removeAll { ids.contains($0.id) }
    }
    mutating func discardOlder(than cutoff: Date) { pending.removeAll { $0.date < cutoff } }
    mutating func removeAll() { pending.removeAll() }
}
