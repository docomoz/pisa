import AppKit
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import Combine
import OSLog

@MainActor
final class AppState: ObservableObject {
    @Published var meetings: [Meeting] = [] {
        didSet { meetingsGeneration &+= 1 }
    }
    @Published var selection: UUID?
    @Published var folders: [MeetingFolder] = []
    @Published var folderFilter: UUID?
    @Published var showingTrash = false
    @Published var unfiledOnly = false
    @Published var renameTarget: Meeting?
    @Published var newFolderMeeting: Meeting?
    @Published var voiceMeeting: VoiceMeetingRequest?
    let voiceMeetingEvents = PassthroughSubject<VoiceMeetingEvent, Never>()
    @Published var reprocessTarget: Meeting?
    @Published var interfaceLanguage: AppInterfaceLanguage =
        AppInterfaceLanguage(rawValue: UserDefaults.standard.string(forKey: AppInterfaceLanguage.preferenceKey) ?? "") ?? .system
    @Published var permanentDeleteTarget: Meeting?
    @Published private var emptySceneAssignments: EmptyStateSceneAssignments
    private let emptySceneDefaults: UserDefaults?
    private static let emptySceneDefaultsKey = "emptyStateSceneAssignments"
    private var termReplacementUndo: [UUID: (before: [UUID: String], after: [UUID: String], previousHints: [String: [String]]?)] = [:]
    private let searchIndex = LibrarySearchIndex()
    private var searchGeneration = 0
    private var searchAnalyticsTask: Task<Void, Never>?
    private var searchReported = false
    private var searchMatches: Set<UUID> = []
    private(set) var searchSnippets: [UUID: TranscriptSearchNavigation.Snippet] = [:]
    private var selectAfterSearch = false
    @Published private(set) var searchInProgress = false
    @Published var preferences = Preferences() {
        didSet {
            if preferences.usesQuietProcessing != oldValue.usesQuietProcessing {
                setTurboEnabled(false)
                for index in pending.indices where pending[index].turbo {
                    pending[index].turbo = false
                }
            }
        }
    }
    @Published var search = "" {
        didSet {
            if search != oldValue {
                refreshSearch()
                scheduleSearchAnalytics()
            }
        }
    }
    @Published var recording = false {
        didSet {
            if recording != oldValue { clearStaleQuitBlocker() }
        }
    }
    @Published var starting = false {
        didSet {
            if starting != oldValue { clearStaleQuitBlocker() }
        }
    }
    @Published private var manualRecordingCooldown = false
    var canToggleManualRecording: Bool { !starting && !demo && !manualRecordingCooldown }
    @Published var recordingStarted: Date?
    @Published var processingID: UUID? {
        didSet {
            if processingID != oldValue {
                if isStoppingProcessing { isStoppingProcessing = false }
                setTurboEnabled(false)
                clearStaleQuitBlocker()
            }
        }
    }
    @Published private(set) var isStoppingProcessing = false
    @Published private(set) var turboTranscriptionEnabled = false
    @Published var progress: Double = 0
    @Published var phase = ""
    enum SystemAudioPermissionStatus: Equatable {
        case unknown
        case granted
        case denied
    }

    @Published var permissionIssue: CapturePermission?
    @Published var systemAudioPermission: SystemAudioPermissionStatus = .unknown
    @Published private(set) var checkingSystemAudioPermission = false
    @Published var message: String?
    @Published var quitBlocker: QuitBlocker?
    @Published private(set) var revealMeetingID: UUID?
    @Published private(set) var revealMeetingToken = UUID()
    private var allowForceTerminate = false
    private var stopAndQuitTask: Task<Void, Never>?
    @Published var showingSettings = false
    @Published var settingsSection: SettingsSection = .general
    var onOpenSettings: ((SettingsSection?) -> Void)?
    var onCloseSettings: (() -> Void)?
    var onFocusMainWindow: (() -> Void)?
    var onOpenAbout: (() -> Void)?
    let launchAtLogin: LaunchAtLogin
    @Published private(set) var exportFolderUnavailable = false
    @Published var callActive = false
    @Published var livePaused = false
    @Published var liveStatus = ""
    @Published private(set) var liveAudioDuration: Double?
    @Published private(set) var liveWindowCommitted: Double?
    @Published private(set) var isReprocessing = false
    private var progressPacer = TranscriptionProgressPacer()
    private var progressPacerTask: Task<Void, Never>?
    private var liveProgressPacer = TranscriptionProgressPacer()
    private var liveProgressPacerTask: Task<Void, Never>?
    private static let progressTickInterval: Duration = .milliseconds(80)
    private static let progressPublishDelta = 1.5e-4
    private var liveProgressTotalDuration: Double = 0
    let source = "Системный звук"
    @Published var demo = false
    @Published var voiceProfiles: [VoiceProfile] = [] {
        didSet { voiceProfilesGeneration &+= 1 }
    }
    private var voiceAssignmentRequests: [UUID: UUID] = [:]
    let library: MeetingLibrary
    @Published var mcpAgentStatus: MCPAgentStatus = .disabled
    @Published var mcpHTTPStatus: MCPHTTPServerStatus = .stopped
    private var preferencesLoaded = false
    private var lastSavedMCPEnabled = false
    private static let audioDiagnosticsLog = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.docomoz.pisa",
        category: "AudioDiagnostics"
    )
    private var lastCallProbeDiagnostic: String?
    private let mcpSync: MCPSnapshotSyncController?
    private let mcpBackgroundService = MCPBackgroundService()
    private let mcpHTTPServer: MCPHTTPServer?
    private var effectiveMCPEnabled: Bool {
        preferencesLoaded && preferences.mcpEnabled && preferences.mcpAccessVersion >= Preferences.currentMCPAccessVersion
    }
    struct SourceReveal: Equatable {
        let meetingID: UUID
        let segmentID: UUID
        let requestID = UUID()
    }
    private var sourceRequestID = UUID()
    @Published var sourceReveal: SourceReveal?
    @Published var focusLibrarySearchTrigger = 0
    @Published var focusTranscriptSearchTrigger = 0
    struct TranscriptSearchRequest: Equatable {
        let meetingID: UUID
        let query: String
        let id = UUID()
    }
    @Published private(set) var transcriptSearchRequest: TranscriptSearchRequest?
    @Published var transcriptCopyFeedbackID = 0
    @Published var savedAudioPlaybackTrigger = 0
    @Published var playingSegmentID: UUID?
    let savedAudioPlayer = AVPlayer()
    private var player: AVAudioPlayer?
    private var playbackEnd: Double = 0
    private var playbackTimer: Timer?
    private var audioExports: Set<UUID> = []
    private var audioImportTask: Task<Void, Never>?
    private var segmentAudioPreviews: [UUID: Int] = [:]
    private var audioArchiveTask: Task<Void, Never>?
    private var audioArchiveToken = UUID()
    private var audioArchiveRetryAfter: [UUID: Date] = [:]
    @Published private(set) var audioCleanupProgress: AudioCleanupProgress?
    @Published private(set) var lastAudioCleanupResult: AudioCleanupResult?
    @Published private(set) var audioCleanupRevision: UInt64 = 0
    @Published private(set) var deletingAudioMeetingIDs: Set<UUID> = []
    private var audioCleanupTask: Task<AudioCleanupResult, Never>?
    @Published private(set) var trashPurgeProgress: TrashPurgeProgress?
    @Published private(set) var purgingMeetingIDs: Set<UUID> = []
    private var emptyTrashTask: Task<Void, Never>?
    private(set) var meetingsGeneration: UInt64 = 0
    private(set) var voiceProfilesGeneration: UInt64 = 0
    private var cachedAudioStatus: [UUID: MeetingAudioStatus] = [:]
    private var cachedWaveforms: [UUID: CachedWaveform] = [:]
    private var cachedWaveformOrder: [UUID] = []
    private static let cachedWaveformLimit = 64
    private var audioGenerations: [UUID: UInt64] = [:]
    private var globalAudioGeneration: UInt64 = 0
    private var audioPrewarmTask: Task<Void, Never>?
    private static let audioArchiveLog = Logger(subsystem: "com.docomoz.pisa", category: "audio-archive")
    private let capture = AudioCapture()
    let recordingMonitor = RecordingMonitor()
    private var meterTask: Task<Void, Never>?
    private var offsetTask: Task<Void, Never>?
    private let transcriber = Transcriber()
    private static let transcriptionLog = Logger(subsystem: "com.docomoz.pisa", category: "transcription")
    let memoryPolicy: SystemMemoryPolicy
    private let transcriptionPerformance: TranscriptionPerformance
    var thermalStateProvider: () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }
    private var turboActivity: NSObjectProtocol?
    private let titleModel = MeetingTitleModel()
    private var pendingTitleIDs: [UUID] = []
    private var titleGenerationTask: Task<Void, Never>?
    private var titleGenerationToken = UUID()
    @Published private(set) var titleGenerationMeetingID: UUID?
    private var processingTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var liveStopped = false
    private var liveWakeContinuation: CheckedContinuation<Void, Never>?
    private var liveWakeToken: UUID?
    private var timer: Timer?
    private var detector = CallDetector()
    private var activeMeeting: Meeting?
    private var recordingTitleDraft: String?
    var recordingMeetingID: UUID? { recording ? activeMeeting?.id : nil }
    var savingMeetingID: UUID? { recording ? nil : activeMeeting?.id }
    var canStartLiveTranscription: Bool { !demo && memoryPolicy.allowsBackgroundTranscription && recordingMeetingID != nil && processingID == nil && modelReady }
    private var automaticallyStarted = false
    private var recordingStartedAutomatically = false
    private struct QueuedTranscription {
        let id: UUID
        let reprocess: Bool
        var turbo = false
    }
    @Published private var pending: [QueuedTranscription] = []
    var hasQueuedTranscriptions: Bool { !pending.isEmpty }
    var selected: Meeting? { meetings.first { $0.id == selection } }
    var isScopedFolderSearch: Bool {
        !showingTrash && (folderFilter != nil || unfiledOnly) && !search.isEmpty
    }
    var filtered: [Meeting] {
        meetings.filter { m in
            (showingTrash ? m.deletedAt != nil : m.deletedAt == nil) &&
            (showingTrash || matchesCurrentFolderScope(m)) &&
            (search.isEmpty || searchMatches.contains(m.id))
        }
    }
    var otherFolderMatches: [Meeting] {
        guard isScopedFolderSearch else { return [] }
        return meetings.filter { m in
            m.deletedAt == nil &&
            searchMatches.contains(m.id) &&
            !matchesCurrentFolderScope(m)
        }
    }
    var visibleMeetings: [Meeting] {
        filtered + otherFolderMatches
    }
    private func matchesCurrentFolderScope(_ meeting: Meeting) -> Bool {
        (folderFilter == nil || meeting.folderID == folderFilter) && (!unfiledOnly || meeting.folderID == nil)
    }
    private func scheduleSearchAnalytics() {
        searchAnalyticsTask?.cancel()
        guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            searchReported = false
            return
        }
        guard !searchReported, !demo else { return }
        searchAnalyticsTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            guard let self, !self.searchReported, !self.demo else { return }
            self.searchReported = true
            Analytics.feature(.librarySearched)
        }
    }
    private func refreshSearch() {
        searchGeneration += 1
        let generation = searchGeneration
        let query = search
        guard !query.isEmpty else {
            searchIndex.cancelSearch()
            searchMatches = []
            searchSnippets = [:]
            searchInProgress = false
            if selectAfterSearch {
                selectAfterSearch = false
                select(filtered.first?.id)
            }
            return
        }
        searchInProgress = true
        searchIndex.searchWithSnippets(query) { [weak self] results in
            guard let self, self.searchGeneration == generation, self.search == query else { return }
            self.searchMatches = results.meetingIDs
            self.searchSnippets = results.snippets
            self.searchInProgress = false
            if self.selectAfterSearch {
                self.selectAfterSearch = false
                self.select(self.visibleMeetings.first?.id)
            }
        }
    }
    private func replaceSearchIndex() {
        searchIndex.replace(meetings)
        if !search.isEmpty { refreshSearch() }
    }
    private func selectFirstMatching() {
        select(visibleMeetings.first?.id)
        if searchInProgress { selectAfterSearch = true }
    }
    func openSettings(_ section: SettingsSection? = nil) {
        if let section { settingsSection = section }
        if !showingSettings { showingSettings = true }
        onOpenSettings?(section)
    }

    func closeSettings() {
        if showingSettings { showingSettings = false }
        onCloseSettings?()
    }

    func focusMainWindow() {
        onFocusMainWindow?()
    }

    func openAbout() {
        onOpenAbout?()
    }

    func checkSystemAudioPermission() {
        guard !recording, !starting, !checkingSystemAudioPermission else { return }
        checkingSystemAudioPermission = true
        Task { @MainActor [weak self] in
            let status = await Task.detached(priority: .userInitiated) { () -> SystemAudioPermissionStatus in
                let tap = SystemAudioTap()
                let probeQueue = DispatchQueue(label: "com.docomoz.pisa.system-audio-probe", qos: .userInitiated)
                defer { tap.stop() }
                do {
                    try tap.start(queue: probeQueue) { _, _ in }
                    return .granted
                } catch CapturePermission.systemAudio {
                    return .denied
                } catch {
                    return .unknown
                }
            }.value
            guard let self else { return }
            Self.audioDiagnosticsLog.notice("system_audio_permission_probe status=\(String(describing: status), privacy: .public)")
            self.checkingSystemAudioPermission = false
            guard !self.recording, !self.starting else { return }
            self.systemAudioPermission = status
        }
    }

    func openSource(_ url: URL) {
        sourceRequestID = UUID()
        message = nil
        func notice(_ text: String) {
            message = text
        }
        guard let link = TranscriptLink(url: url) else { stopPlayback(); notice(L("Некорректная ссылка на фрагмент")); return }
        guard let meeting = try? library.read(link.meetingID), meeting.id == link.meetingID, meeting.deletedAt == nil else {
            stopPlayback(); notice(L("Встреча недоступна или находится в корзине")); return
        }
        guard let result = link.resolve(in: meeting) else { stopPlayback(); notice(L("Фрагмент больше недоступен")); return }
        if demo {
            guard let actualMeetings = try? library.all(includeDeleted: true) else {
                notice(L("Не удалось открыть библиотеку встреч")); return
            }
            demo = false; meetings = actualMeetings
            invalidateAllAudioStatuses()
            replaceSearchIndex()
        }
        Analytics.feature(.deepLinkOpened)
        upsert(meeting)
        showingTrash = false; folderFilter = nil; unfiledOnly = false; search = ""
        if selection != meeting.id { select(meeting.id) }
        sourceReveal = SourceReveal(meetingID: meeting.id, segmentID: result.segment.id)
        var notices: [String] = []
        if result.isApproximate {
            stopPlayback()
            notices.append(L("Исходная реплика изменилась или удалена. Показан ближайший фрагмент по времени."))
        }
        if recording || savingMeetingID == meeting.id {
            stopPlayback()
            notices.append(L("Аудио сейчас недоступно во время записи или сохранения"))
        } else if !result.isApproximate && !startPlayback(result.segment, in: meeting, toggle: false) {
            notices.append(L("Аудио этого фрагмента недоступно, но текст сохранён"))
        }
        if !notices.isEmpty { notice(notices.joined(separator: "\n\n")) }
    }
    func emptyScene(for key: EmptyStateSceneAssignments.Key) -> EmptyStateScene? {
        emptySceneAssignments.scene(for: key)
    }

    func selectEmptyScene(for key: EmptyStateSceneAssignments.Key, screen: EmptyStateScreenKind, hour: Int) {
        guard emptySceneAssignments.mostRecentKey != key else { return }
        emptySceneAssignments.select(key, for: screen, hour: hour)
        saveEmptySceneAssignments()
    }

    func changeEmptyScene(for key: EmptyStateSceneAssignments.Key,
                          choose: ([EmptyStateScene]) -> EmptyStateScene? = { $0.randomElement() }) {
        guard emptySceneAssignments.scene(for: key) != nil else { return }
        emptySceneAssignments.changeScene(for: key, choose: choose)
        saveEmptySceneAssignments()
    }

    private func saveEmptySceneAssignments() {
        emptySceneDefaults?.set(emptySceneAssignments.snapshot, forKey: Self.emptySceneDefaultsKey)
    }

    func select(_ id: UUID?) {
        let opensMeeting = id != nil && id != selection
        if id != selection { transcriptSearchRequest = nil }
        selectAfterSearch = false
        stopPlayback()
        selection = id
        if opensMeeting {
            AppUpdates.shared.checkAutomatically()
            prewarmAudioStatus(for: selected)
        } else if id == nil {
            audioPrewarmTask?.cancel()
            audioPrewarmTask = nil
        }
    }
    func selectLibraryResult(_ id: UUID) {
        select(id)
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        sourceReveal = nil
        transcriptSearchRequest = TranscriptSearchRequest(meetingID: id, query: query)
    }
    func openFolder(_ id: UUID? = nil, trash: Bool = false, unfiled: Bool = false) {
        folderFilter = id; showingTrash = trash; unfiledOnly = unfiled
        selectFirstMatching()
    }
    func canModify(_ m: Meeting, allowQueued: Bool = false, allowActiveVoiceAssignment: Bool = false) -> Bool {
        !demo
            && activeMeeting?.id != m.id
            && processingID != m.id
            && !deletingAudioMeetingIDs.contains(m.id)
            && !purgingMeetingIDs.contains(m.id)
            && !audioExports.contains(m.id)
            && (allowActiveVoiceAssignment || voiceAssignmentRequests[m.id] == nil)
            && (allowQueued || !isQueued(m.id))
    }
    func canTrash(_ m: Meeting) -> Bool {
        canModify(m, allowQueued: m.deletedAt == nil && m.status != .ready)
    }
    func canRename(_ m: Meeting) -> Bool { !demo && !deletingAudioMeetingIDs.contains(m.id) && !purgingMeetingIDs.contains(m.id) }
    func canMove(_ m: Meeting) -> Bool {
        !demo && m.deletedAt == nil && savingMeetingID != m.id && !deletingAudioMeetingIDs.contains(m.id) && !purgingMeetingIDs.contains(m.id)
    }
    func isQueued(_ id: UUID) -> Bool { pending.contains { $0.id == id } }
    func stageRecordingTitle(_ title: String, for meeting: Meeting) {
        guard recordingMeetingID == meeting.id else { return }
        recordingTitleDraft = title == meeting.headingTitle ? nil : title
    }
    func rename(_ m: Meeting, to title: String, resetIfEmpty: Bool = false) {
        guard canRename(m), var latest = meetings.first(where: { $0.id == m.id }) else { return }
        let isRecording = recordingMeetingID == m.id
        if isRecording { recordingTitleDraft = nil }
        let previousTitle = latest.title
        let previousOrigin = latest.titleOrigin
        guard latest.rename(to: title, resetIfEmpty: isRecording && resetIfEmpty) else { return }
        if latest.titleOrigin == .custom {
            cancelTitleGeneration(for: latest.id)
        }
        let changed = latest.title != previousTitle || latest.titleOrigin != previousOrigin
        if isRecording {
            do {
                try library.save(latest)
                upsert(latest)
                if changed { Analytics.feature(.meetingRenamed) }
            } catch { message = error.localizedDescription }
        } else {
            if update(latest), changed {
                Analytics.feature(.meetingRenamed)
            }
        }
    }
    func move(_ m: Meeting, to folder: UUID?) {
        guard var latest = meetings.first(where: { $0.id == m.id }), canMove(latest) else { return }
        let changed = latest.folderID != folder
        latest.folderID = folder
        do {
            try library.save(latest)
            upsert(latest)
            if changed { Analytics.feature(.meetingMoved) }
            if !visibleMeetings.contains(where: { $0.id == selection }) { selectFirstMatching() }
        } catch { message = error.localizedDescription }
    }
    func trash(_ m: Meeting, restore: Bool = false) {
        guard var latest = meetings.first(where: { $0.id == m.id }), canTrash(latest),
              restore == (latest.deletedAt != nil) else { return }
        stopPlayback(); latest.deletedAt = restore ? nil : Date()
        do {
            try library.save(latest)
            Analytics.trashAction(restore ? .restore : .trash)
            if !restore {
                cancelQueued(latest.id)
                cancelTitleGeneration(for: latest.id)
            }
            upsert(latest)
            selectFirstMatching()
        } catch {
            message = error.localizedDescription
            return
        }
        if !restore {
            do {
                try withConfiguredExportFolder { folder in
                    _ = try MarkdownExporter.trashExport(for: latest, in: folder)
                }
            } catch {
                message = Lfmt("Запись в корзине Pisa. Не удалось переместить Markdown в корзину: %@", error.localizedDescription)
            }
        }
    }
    var canEmptyTrash: Bool {
        !demo && emptyTrashTask == nil && trashPurgeProgress == nil &&
        meetings.contains { $0.deletedAt != nil } &&
        meetings.filter { $0.deletedAt != nil }.allSatisfy { canModify($0) }
    }
    func startDeletingPermanently(_ meeting: Meeting) {
        Task { @MainActor [weak self] in
            await self?.deletePermanently(meeting)
        }
    }
    func deletePermanently(_ meeting: Meeting) async {
        guard let latest = meetings.first(where: { $0.id == meeting.id }),
              latest.deletedAt != nil, canModify(latest) else { return }
        cancelTitleGeneration(for: latest.id)
        purgingMeetingIDs.insert(latest.id)
        defer { purgingMeetingIDs.remove(latest.id) }
        stopPlaybackIfNeeded(for: latest)
        let library = self.library
        let id = latest.id
        do {
            try await Task.detached(priority: .userInitiated) {
                try library.purgeTrashed(id)
            }.value
            Analytics.trashAction(.deletePermanently)
            termReplacementUndo[id] = nil
            invalidateAudioStatus(for: id)
            audioGenerations[id] = nil
            meetings.removeAll { $0.id == id }
            replaceSearchIndex()
            audioCleanupRevision &+= 1
            if selection == id { selectFirstMatching() }
        } catch {
            message = error.localizedDescription
        }
    }
    @discardableResult
    func startEmptyTrash() -> Task<Void, Never>? {
        guard canEmptyTrash else { return nil }
        let targetIDs = meetings.filter { $0.deletedAt != nil }.map(\.id)
        guard !targetIDs.isEmpty else { return nil }
        let targetSet = Set(targetIDs)
        purgingMeetingIDs.formUnion(targetSet)
        trashPurgeProgress = TrashPurgeProgress(completedMeetings: 0, totalMeetings: targetIDs.count)
        for target in meetings where targetSet.contains(target.id) {
            stopPlaybackIfNeeded(for: target)
        }
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.purgingMeetingIDs.subtract(targetSet)
                self.trashPurgeProgress = nil
                self.emptyTrashTask = nil
            }
            await self.performEmptyTrash(targetIDs: targetIDs)
        }
        emptyTrashTask = task
        return task
    }
    func emptyTrash() async {
        if let existing = emptyTrashTask {
            await existing.value
            return
        }
        if let task = startEmptyTrash() {
            await task.value
        }
    }
    private func performEmptyTrash(targetIDs: [UUID]) async {
        for id in targetIDs {
            cancelTitleGeneration(for: id)
        }
        let library = self.library
        var snapshot: AudioFileReferenceSnapshot
        do {
            snapshot = try await Task.detached(priority: .userInitiated) {
                try library.audioFileReferenceSnapshot()
            }.value
        } catch {
            message = error.localizedDescription
            return
        }

        var purgedCount = 0
        var firstError: Error?
        for (index, id) in targetIDs.enumerated() {
            guard let current = meetings.first(where: { $0.id == id }),
                  current.deletedAt != nil else {
                purgingMeetingIDs.remove(id)
                trashPurgeProgress = TrashPurgeProgress(completedMeetings: index + 1, totalMeetings: targetIDs.count)
                continue
            }
            stopPlaybackIfNeeded(for: current)
            do {
                let currentSnapshot = snapshot
                try await Task.detached(priority: .userInitiated) {
                    try library.purgeTrashed(id, referenceSnapshot: currentSnapshot)
                }.value
                snapshot.removeOwner(id)
                termReplacementUndo[id] = nil
                invalidateAudioStatus(for: id)
                audioGenerations[id] = nil
                meetings.removeAll { $0.id == id }
                purgedCount += 1
                if selection == id { selectFirstMatching() }
            } catch {
                if firstError == nil { firstError = error }
            }
            purgingMeetingIDs.remove(id)
            trashPurgeProgress = TrashPurgeProgress(completedMeetings: index + 1, totalMeetings: targetIDs.count)
        }
        if purgedCount > 0 {
            Analytics.trashAction(.empty)
            replaceSearchIndex()
            audioCleanupRevision &+= 1
            if showingTrash || (selection != nil && !meetings.contains(where: { $0.id == selection })) {
                selectFirstMatching()
            }
        }
        if let firstError {
            message = firstError.localizedDescription
        }
    }
    @discardableResult
    func saveFolder(_ name: String, id: UUID? = nil, symbol: String? = nil) -> UUID? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !demo else { return nil }
        var updated = folders
        let savedID: UUID
        let createsFolder = !updated.contains { $0.id == id }
        if let index = updated.firstIndex(where: { $0.id == id }) {
            updated[index].name = name
            if let symbol { updated[index].symbol = symbol }
            savedID = updated[index].id
        } else {
            let folder = MeetingFolder(name: name, symbol: symbol)
            updated.append(folder)
            savedID = folder.id
        }
        do {
            try library.saveFolders(updated)
            folders = updated
            if createsFolder { Analytics.feature(.folderCreated) }
            return savedID
        } catch {
            message = error.localizedDescription
            return nil
        }
    }
    func moveToNewFolder(_ meeting: Meeting, name: String, symbol: String) {
        guard let latest = meetings.first(where: { $0.id == meeting.id }), canMove(latest) else { return }
        if let folderID = saveFolder(name, symbol: symbol) {
            move(latest, to: folderID)
        }
    }
    func reorderFolder(_ id: UUID, relativeTo targetID: UUID, after: Bool) {
        guard !demo, id != targetID,
              let source = folders.firstIndex(where: { $0.id == id }) else { return }
        var updated = folders
        let folder = updated.remove(at: source)
        guard let target = updated.firstIndex(where: { $0.id == targetID }) else { return }
        updated.insert(folder, at: after ? target + 1 : target)
        guard updated != folders else { return }
        do {
            try library.saveFolders(updated)
            folders = updated
        } catch {
            message = error.localizedDescription
        }
    }
    func removeFolder(_ folder: MeetingFolder) {
        guard !demo else { return }
        do {
            var candidateIDs = meetings
                .filter { $0.folderID == folder.id && !purgingMeetingIDs.contains($0.id) }
                .map(\.id)
            if let active = activeMeeting, active.folderID == folder.id,
               !purgingMeetingIDs.contains(active.id),
               !candidateIDs.contains(active.id) {
                candidateIDs.append(active.id)
            }
            _ = try library.clearFolder(folder.id, for: candidateIDs)
            let candidateSet = Set(candidateIDs)
            var needsSearchRefresh = false
            for index in meetings.indices where candidateSet.contains(meetings[index].id) && meetings[index].folderID == folder.id {
                meetings[index].folderID = nil
                searchIndex.upsert(meetings[index])
                needsSearchRefresh = true
            }
            if needsSearchRefresh, !search.isEmpty {
                refreshSearch()
            }
            if activeMeeting?.folderID == folder.id {
                activeMeeting?.folderID = nil
            }
            let updated = folders.filter { $0.id != folder.id }; try library.saveFolders(updated); folders = updated
            if folderFilter == folder.id { openFolder() }
        } catch { message = error.localizedDescription }
    }
    lazy var modelSetup = ModelSetup(root: library.root.appendingPathComponent("Models"),
        memoryPolicy: memoryPolicy,
        customModel: { [weak self] in self?.modelURL() },
        usesCustomModel: { [weak self] in self?.preferences.parakeetModelBookmark != nil },
        customVerifier: { [weak self] in self?.verifierModelURL() },
        usesCustomVerifier: { [weak self] in self?.preferences.modelBookmark != nil })
    private var modelSetupObservation: AnyCancellable?
    private var startupCaptureFailure: String?
    private var startingCapture = false
    var modelReady: Bool { modelSetup.ready }
    func modelInstallationCompleted() {
        if !modelSetup.installedUsingCustom { preferences.parakeetModelBookmark = nil; preferences.parakeetModelDisplayPath = nil }
        if !modelSetup.installedUsingCustomVerifier { preferences.modelBookmark = nil; preferences.modelDisplayPath = nil }
        savePreferences()
    }
#if PISA_TESTS
    var mcpPathOverride: String?
    var mcpPath: String { mcpPathOverride ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/pisa-mcp").path }
    var openMCPLoginItemsCountForTest: Int { mcpBackgroundService.openLoginItemsCountForTest }
    func setMCPAgentStatusForTest(_ status: MCPAgentStatus?) {
        mcpBackgroundService.statusOverrideForTest = status
        mcpBackgroundService.sync(enabled: effectiveMCPEnabled)
    }
    var captureForTest: AudioCapture { capture }
    var startupCaptureFailureForTest: String? { startupCaptureFailure }
    var titleGeneratorOverride: ((UUID, [TranscriptSegment]) async throws -> String?)?
    var batchTranscribeOverrideForTest: ((UUID) async throws -> [TranscriptSegment])?
    var pendingTitleIDsForTest: [UUID] { pendingTitleIDs }
    var isTitleGenerationActiveForTest: Bool { titleGenerationTask != nil }
    var isAudioArchiveActiveForTest: Bool { audioArchiveTask != nil }
    var isStopAndQuitActiveForTest: Bool { stopAndQuitTask != nil }
    func triggerAudioArchiveForTest() {
        runAudioArchive()
    }
    func enqueueTitleGenerationForTest(_ id: UUID) {
        enqueueTitleGeneration(id)
        runNextTitleGeneration()
    }
    func cancelTitleGenerationAndWaitForTest(requeue: Bool) async {
        await cancelTitleGenerationAndWait(requeue: requeue)
    }
    func setAudioExportingForTest(_ id: UUID, active: Bool) {
        if active { audioExports.insert(id) } else { audioExports.remove(id) }
    }
    func setVoiceAssignmentRequestForTest(_ id: UUID, active: Bool) {
        voiceAssignmentRequests[id] = active ? UUID() : nil
    }
#else
    var mcpPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/pisa-mcp").path }
#endif
    init(rootURL: URL? = nil, launchAtLogin: LaunchAtLogin? = nil, memoryPolicy: SystemMemoryPolicy = .current,
         emptySceneDefaults: UserDefaults? = nil) {
        let sceneDefaults = emptySceneDefaults ?? (rootURL == nil ? .standard : nil)
        self.emptySceneDefaults = sceneDefaults
        emptySceneAssignments = EmptyStateSceneAssignments(snapshot: sceneDefaults?.array(forKey: Self.emptySceneDefaultsKey) ?? [])
        self.memoryPolicy = memoryPolicy
        self.transcriptionPerformance = TranscriptionPerformance(mode: .quiet, memoryPolicy: memoryPolicy)
        self.launchAtLogin = launchAtLogin ?? LaunchAtLogin()
        let root = rootURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Pisa", isDirectory: true)
        do { library = try MeetingLibrary(root: root) } catch { fatalError(Lfmt("Не удалось открыть библиотеку: %@", error.localizedDescription)) }
#if PISA_APP_STORE
        let mcpRoot = root.appendingPathComponent("MCPSnapshot", isDirectory: true)
        try? FileManager.default.createDirectory(at: mcpRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        ModelInstaller.excludeFromBackup(mcpRoot)
        let mcpStore = MCPSnapshotStore(root: mcpRoot)
        mcpSync = MCPSnapshotSyncController(library: library, store: mcpStore)
        mcpHTTPServer = MCPHTTPServer(snapshotStore: mcpStore)
#elseif !PISA_TESTS
        if let mcpRoot = MCPServiceConstants.defaultAppGroupMCPRoot() {
            mcpSync = MCPSnapshotSyncController(library: library, store: MCPSnapshotStore(root: mcpRoot))
        } else {
            mcpSync = nil
        }
        mcpHTTPServer = nil
#else
        mcpSync = nil
        mcpHTTPServer = nil
#endif
        var loadPermissionError: String?
        var loadFallbackError: String?
        func recordInitError(_ error: Error, text overrideText: String? = nil) {
            let text = overrideText ?? error.localizedDescription
            if MeetingLibrary.isPermissionDenied(error) {
                if loadPermissionError == nil { loadPermissionError = text }
            } else if loadFallbackError == nil {
                loadFallbackError = text
            }
        }

        do {
            let hadPreferencesFile = FileManager.default.fileExists(atPath: root.appendingPathComponent("preferences.json").path)
            preferences = try library.preferences()
            #if !PISA_TESTS
            if !hadPreferencesFile {
                preferences.meetingLanguage = AppInterfaceLanguage.system.resolved().defaultMeetingLanguage
            }
            #endif
            preferencesLoaded = true
            lastSavedMCPEnabled = preferences.mcpEnabled
            refreshExportFolderAccess()
        } catch {
            preferencesLoaded = false
            recordInitError(error)
        }

        do {
            voiceProfiles = try library.voices()
        } catch {
            recordInitError(error)
        }

        do {
            meetings = try library.all(includeDeleted: true)
            for index in meetings.indices {
                if meetings[index].refreshAutomaticTitle() {
                    do { try library.save(meetings[index]) }
                    catch { recordInitError(error, text: Lfmt("Не удалось сохранить новое название: %@", error.localizedDescription)) }
                }
            }
        } catch {
            recordInitError(error)
        }

        do {
            folders = try library.folders()
        } catch {
            recordInitError(error)
        }

        for index in meetings.indices where meetings[index].status == .processing {
            meetings[index].interruptedBatchProgress = savedBatchProgress(meetings[index].id)
            meetings[index].status = .failed
            meetings[index].error = TranscriptionStatus.interruptedMessage
            do { try library.save(meetings[index]) }
            catch { recordInitError(error) }
        }
#if !PISA_TESTS
        Analytics.onAnalyticsEnabledChanged = { [weak self] enabled in
            self?.mcpSync?.setAnalyticsEnabled(enabled)
        }
#endif
        mcpBackgroundService.onStatusChange = { [weak self] status in
            self?.mcpAgentStatus = status
        }
        mcpHTTPServer?.onStatusChange = { [weak self] status in
            Task { @MainActor [weak self] in
                self?.mcpHTTPStatus = status
            }
        }
        let initialMCPEnabled = effectiveMCPEnabled
        mcpSync?.reconcile(library: library, mcpEnabled: initialMCPEnabled, analyticsEnabled: Analytics.isAllowed)
        syncMCPBackgroundService(enabled: initialMCPEnabled)
        if initialMCPEnabled {
            mcpHTTPServer?.start()
        } else {
            mcpHTTPServer?.stop()
        }
        replaceSearchIndex()
        selection = filtered.first?.id
        prewarmAudioStatus(for: selected)
        if let initError = loadPermissionError ?? loadFallbackError {
            message = initError
        }
        for meeting in meetings where meeting.status == .ready && meeting.deletedAt == nil && meeting.hasAutomaticTitle && meeting.needsGeneratedTitle {
            enqueueTitleGeneration(meeting.id)
        }
        if !demo {
            scheduleNextTitleGeneration()
        }
        modelSetupObservation = modelSetup.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        capture.onFailure = { [weak self] error in Task { @MainActor in
            guard let self else { return }
            if self.recording {
                self.message = error
                Analytics.recordingIssue(.interrupted)
                await self.stopRecording()
            } else if self.startingCapture {
                self.startupCaptureFailure = error
            } else {
                self.message = error
            }
        } }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in Task { @MainActor in self?.pollCall() } }
        runAudioArchive()
    }
    func audioGeneration(for id: UUID) -> UInt64 {
        globalAudioGeneration &+ (audioGenerations[id] ?? 0)
    }

    private func audioStatusKey(for meeting: Meeting) -> MeetingAudioStatus.Key {
        MeetingAudioStatus.Key(
            audioFiles: meeting.audioFiles,
            audioOffsets: meeting.audioOffsets,
            audioArchive: meeting.audioArchive,
            globalGeneration: globalAudioGeneration,
            meetingGeneration: audioGenerations[meeting.id] ?? 0
        )
    }

    private func cachedOrComputeAudioStatus(for meeting: Meeting) -> MeetingAudioStatus {
        let key = audioStatusKey(for: meeting)
        if let cached = cachedAudioStatus[meeting.id], cached.key == key {
            return cached
        }
        let computed = MeetingAudioExport.audioStatus(for: meeting, in: library, key: key)
        if activeMeeting?.id != meeting.id {
            cachedAudioStatus[meeting.id] = computed
        }
        return computed
    }

    private func invalidateAudioStatus(for id: UUID) {
        audioGenerations[id, default: 0] &+= 1
        cachedAudioStatus[id] = nil
        cachedWaveforms[id] = nil
        cachedWaveformOrder.removeAll { $0 == id }
    }

    private func invalidateAllAudioStatuses() {
        audioPrewarmTask?.cancel()
        audioPrewarmTask = nil
        globalAudioGeneration &+= 1
        cachedAudioStatus.removeAll()
        cachedWaveforms.removeAll()
        cachedWaveformOrder.removeAll()
    }

    func cachedWaveform(for meetingID: UUID, sources: [RecordingAudioSource]) -> CachedWaveform? {
        guard let cached = cachedWaveforms[meetingID],
              let fingerprints = AudioFileWaveform.cachedFingerprints(for: sources),
              cached.matches(sources: fingerprints) else { return nil }
        return cached
    }

    func storeCachedWaveform(_ waveform: CachedWaveform, for meetingID: UUID) {
        guard waveform.isValid else { return }
        cachedWaveforms[meetingID] = waveform
        cachedWaveformOrder.removeAll { $0 == meetingID }
        cachedWaveformOrder.append(meetingID)
        while cachedWaveformOrder.count > Self.cachedWaveformLimit {
            let evicted = cachedWaveformOrder.removeFirst()
            cachedWaveforms.removeValue(forKey: evicted)
        }
    }

    private func prewarmAudioStatus(for meeting: Meeting?) {
        audioPrewarmTask?.cancel()
        audioPrewarmTask = nil
        guard let meeting, !demo, !meeting.audioFiles.isEmpty, activeMeeting?.id != meeting.id else { return }
        let key = audioStatusKey(for: meeting)
        let cachedStatus = cachedAudioStatus[meeting.id]?.key == key ? cachedAudioStatus[meeting.id] : nil
        if let cachedStatus,
           cachedStatus.playbackSources.isEmpty || cachedWaveform(for: meeting.id, sources: cachedStatus.playbackSources) != nil {
            return
        }
        let library = self.library
        audioPrewarmTask = Task { @MainActor [weak self] in
            let prewarmed = await Task.detached(priority: .utility) { () -> (MeetingAudioStatus, CachedWaveform?) in
                let status = cachedStatus ?? MeetingAudioExport.audioStatus(for: meeting, in: library, key: key)
                let waveform = status.playbackSources.isEmpty
                    ? nil
                    : AudioFileWaveform.loadCached(meetingID: meeting.id, sources: status.playbackSources, in: library)
                return (status, waveform)
            }.value
            guard !Task.isCancelled, let self,
                  let current = self.meetings.first(where: { $0.id == meeting.id }),
                  self.activeMeeting?.id != meeting.id,
                  self.audioStatusKey(for: current) == prewarmed.0.key else { return }
            self.cachedAudioStatus[meeting.id] = prewarmed.0
            if let waveform = prewarmed.1 {
                self.storeCachedWaveform(waveform, for: meeting.id)
            }
        }
    }

    func hasAudio(_ meeting: Meeting) -> Bool {
        guard !meeting.audioFiles.isEmpty else { return false }
        if activeMeeting?.id == meeting.id {
            return MeetingAudioExport.hasAudio(for: meeting, in: library)
        }
        return cachedOrComputeAudioStatus(for: meeting).hasAudio
    }

    func playbackSources(for meeting: Meeting) -> [RecordingAudioSource] {
        guard !meeting.audioFiles.isEmpty else { return [] }
        if activeMeeting?.id == meeting.id {
            return MeetingAudioExport.playbackSources(for: meeting, in: library)
        }
        return cachedOrComputeAudioStatus(for: meeting).playbackSources
    }
    func savePreferences() { do { try library.savePreferences(preferences) } catch { message = error.localizedDescription } }
    func setAutomatic(_ enabled: Bool) {
        let changed = preferences.automaticRecording != enabled
        preferences.automaticRecording = enabled; detector.reset()
        do { try library.savePreferences(preferences); if changed { Analytics.setting(.automaticRecording, enabled: enabled) } }
        catch { message = error.localizedDescription }
    }
    func setBackgroundTranscription(_ enabled: Bool) {
        let effective = memoryPolicy.allowsBackgroundTranscription && enabled
        let changed = preferences.usesBackgroundTranscription(memoryPolicy: memoryPolicy) != effective
        preferences.backgroundTranscription = effective
        do { try library.savePreferences(preferences); if changed { Analytics.setting(.backgroundTranscription, enabled: effective) } }
        catch { message = error.localizedDescription }
    }
    func setQuietProcessing(_ enabled: Bool) {
        let changed = preferences.usesQuietProcessing != enabled
        preferences.quietProcessing = enabled
        do { try library.savePreferences(preferences); if changed { Analytics.setting(.quietProcessing, enabled: enabled) } }
        catch { message = error.localizedDescription }
    }
    func setMeetingLanguage(_ language: MeetingLanguage) {
        let changed = preferences.meetingLanguage != language
        preferences.meetingLanguage = language
        do { try library.savePreferences(preferences); if changed { Analytics.meetingLanguageChanged(language) } }
        catch { message = error.localizedDescription }
    }
    func setInterfaceLanguage(_ language: AppInterfaceLanguage) {
        guard interfaceLanguage != language else { return }
        UserDefaults.standard.set(language.rawValue, forKey: AppInterfaceLanguage.preferenceKey)
        interfaceLanguage = language
        Analytics.interfaceLanguageChanged(language)
    }
    func setMeetingLanguage(_ language: MeetingLanguage, for id: UUID) {
        if activeMeeting?.id == id {
            activeMeeting?.language = language
        }
        guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        guard meetings[index].language != language else { return }
        meetings[index].language = language
        do {
            try library.save(meetings[index])
            replaceSearchIndex()
        } catch {
            message = error.localizedDescription
        }
    }
    func reprocessMeeting(_ id: UUID, language: MeetingLanguage? = nil) {
        let existingLanguage = meetings.first(where: { $0.id == id })?.language
        let targetLanguage = language ?? existingLanguage ?? preferences.meetingLanguage
        setMeetingLanguage(targetLanguage, for: id)
        enqueue(id, reprocess: true)
    }
    func saveMCPSetting() {
        preferences.mcpAccessVersion = Preferences.currentMCPAccessVersion
        let enabled = preferences.mcpEnabled
        if !enabled {
            mcpHTTPServer?.stop()
            mcpSync?.setEnabled(false)
            do {
                try library.savePreferences(preferences)
                preferencesLoaded = true
                if lastSavedMCPEnabled != false {
                    Analytics.setting(.mcp, enabled: false)
                }
                lastSavedMCPEnabled = false
            } catch {
                message = error.localizedDescription
            }
            syncMCPBackgroundService(enabled: false)
        } else {
            do {
                try library.savePreferences(preferences)
                preferencesLoaded = true
                if lastSavedMCPEnabled != true {
                    Analytics.setting(.mcp, enabled: true)
                }
                lastSavedMCPEnabled = true
                mcpSync?.setEnabled(true, analyticsEnabled: Analytics.isAllowed)
                syncMCPBackgroundService(enabled: true)
                mcpHTTPServer?.start()
            } catch {
                message = error.localizedDescription
            }
        }
    }

    var mcpHTTPPort: UInt16? { mcpHTTPServer?.currentPort }
    var mcpHTTPToken: String? { mcpHTTPServer?.currentToken }

    @discardableResult
    func rotateMCPHTTPToken() -> Bool {
        guard let server = mcpHTTPServer else { return false }
        do {
            _ = try server.rotateToken()
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func restartMCPHTTPOnNewPort() {
        guard effectiveMCPEnabled else { return }
        mcpHTTPServer?.start(chooseNewPort: true)
    }

    func stopMCPHTTPServer() {
        mcpHTTPServer?.stop()
    }

    func refreshMCPAgentStatus() {
        mcpBackgroundService.refreshStatus(enabled: effectiveMCPEnabled)
    }

    func openMCPLoginItemsSettings() {
        mcpBackgroundService.openLoginItemsSettings()
    }

    func flushMCPSnapshot() {
        mcpSync?.flush()
    }

    private func syncMCPBackgroundService(enabled: Bool) {
        mcpBackgroundService.sync(enabled: enabled)
    }
    func canUseTurboTranscription(_ id: UUID) -> Bool {
        guard !demo, memoryPolicy.allowsTurboTranscription, !preferences.usesQuietProcessing, activeMeeting?.id != id else { return false }
        return isQueued(id) || (processingID == id && meetings.contains { $0.id == id && $0.status == .processing })
    }
    func isTurboTranscriptionEnabled(for id: UUID) -> Bool {
        if processingID == id { return turboTranscriptionEnabled }
        return pending.first(where: { $0.id == id })?.turbo ?? false
    }
    func setTurboTranscription(_ enabled: Bool, for id: UUID, userInitiated: Bool = true) {
        guard canUseTurboTranscription(id) else { return }
        let wasEnabled = isTurboTranscriptionEnabled(for: id)
        if let index = pending.firstIndex(where: { $0.id == id }) {
            pending[index].turbo = enabled
        } else {
            setTurboEnabled(enabled)
        }
        if userInitiated, wasEnabled != isTurboTranscriptionEnabled(for: id) {
            Analytics.turboModeChanged(enabled: enabled)
        }
    }
    private func setTurboEnabled(_ enabled: Bool) {
        let enabled = enabled && memoryPolicy.allowsTurboTranscription
        if enabled != turboTranscriptionEnabled {
            turboTranscriptionEnabled = enabled
            if enabled {
                turboActivity = ProcessInfo.processInfo.beginActivity(options: .userInitiated,
                    reason: "Turbo transcription")
            } else if let activity = turboActivity {
                ProcessInfo.processInfo.endActivity(activity)
                turboActivity = nil
            }
        }
        let liveCapture = processingID != nil && processingID == activeMeeting?.id
        transcriptionPerformance.mode = liveCapture || preferences.usesQuietProcessing
            ? .quiet : enabled ? .turbo : .normal
    }
    func toggleLivePause() {
        guard let id = recordingMeetingID else { return }
        let wasPaused = livePaused
        defer {
            if livePaused != wasPaused {
                Analytics.liveTranscriptionPaused(livePaused)
            }
        }
        if livePaused {
            if liveTask != nil && processingID == id {
                livePaused = false
                liveStatus = L("Готовлю черновик")
                return
            }
            livePaused = false
            enqueue(id)
            if processingID != id && !isQueued(id) {
                livePaused = true
            }
        } else {
            livePaused = true
            if processingID == id {
                liveStatus = L("Расшифровка на паузе")
                wakeLiveLoop()
            }
        }
    }
    private func pollCall() {
        if let player, player.isPlaying, player.currentTime >= playbackEnd { player.stop(); playingSegmentID = nil }
        if let player, !player.isPlaying { playingSegmentID = nil }
        runAudioArchive()
        guard preferences.automaticRecording, !demo, !modelSetup.presented, !modelSetup.busy else { return }
        Task {
            let probeResult = await Task.detached(priority: .utility) { CallAudioProbe.probe() }.value
            guard preferences.automaticRecording else { return }
            switch probeResult {
            case .active(let inspected):
                let summary = "active(\(inspected))"
                if lastCallProbeDiagnostic != summary {
                    lastCallProbeDiagnostic = summary
                    Self.audioDiagnosticsLog.notice("call_probe state=\(summary, privacy: .public)")
                }
                if !callActive { callActive = true }
                handleCallActivity(true)
            case .inactive(let inspected):
                let summary = "inactive(\(inspected))"
                if lastCallProbeDiagnostic != summary {
                    lastCallProbeDiagnostic = summary
                    Self.audioDiagnosticsLog.notice("call_probe state=\(summary, privacy: .public)")
                }
                if callActive { callActive = false }
                handleCallActivity(false)
            case .unavailable(let status, let stage):
                let summary = "unavailable(\(stage):\(status))"
                if lastCallProbeDiagnostic != summary {
                    lastCallProbeDiagnostic = summary
                    Self.audioDiagnosticsLog.error("call_probe state=\(summary, privacy: .public)")
                }
                // Do not treat Core Audio enumeration failures as call-ended while recording.
            }
        }
    }
    private func handleCallActivity(_ active: Bool) {
        let canStart = recording || !starting
        switch detector.update(active: active, now: Date(), canStart: canStart) {
        case .start:
            if recording { automaticallyStarted = true } // Arm stop only after a call actually appears.
            else if !starting { Task { await startRecording(automatic: true) } }
        case .stop: if automaticallyStarted && recording { Task { await stopRecording() } }
        case .none: break
        }
    }
    func toggleManualRecording() {
        guard canToggleManualRecording else { return }
        let deadline = ContinuousClock.now + .seconds(1)
        manualRecordingCooldown = true
        Task { [weak self] in
            try await Task.sleep(until: deadline, clock: .continuous)
            self?.manualRecordingCooldown = false
        }
        Task {
            if recording {
                await stopRecording(manual: true)
            } else {
                await startRecording()
            }
        }
    }
    func startRecording(automatic: Bool = false) async {
        guard !recording, !starting, !demo else {
            if automatic, !recording { detector.cancelPendingStart() }
            return
        }
        guard !modelSetup.busy, !modelSetup.presented else {
            if automatic { detector.cancelPendingStart() }
            modelSetup.presented = true
            return
        }
        stopPlayback()
        starting = true; defer { starting = false; scheduleNextTitleGeneration() }
        requeueAndCancelActiveTitleGeneration()
        cancelAudioArchive()
        dismissQuitBlocker()
        AppUpdates.shared.checkAutomatically()
        let selectedSource = source
        var m = Meeting(title: "", source: selectedSource)
        m.title = m.defaultTitle; m.automaticTitle = m.title
        m.language = preferences.meetingLanguage
        // Journal expected paths before capture, so interrupted sessions remain discoverable.
        m.audioArchive = .waitingForTranscription
        m.audioFiles = ["\(m.id.uuidString)-mic.caf", "\(m.id.uuidString)-remote.caf"]
        do {
            try await capture.prepare()
            try library.save(m)
            startupCaptureFailure = nil
            startingCapture = true
            defer { startingCapture = false; startupCaptureFailure = nil }
            try await capture.start(folder: library.audioDirectory, id: m.id)
            var failure = startupCaptureFailure
            if failure == nil {
                let writeFailure = await capture.currentWriteFailureMessage()
                failure = startupCaptureFailure ?? writeFailure
            }
            if let failure {
                let result = try? await capture.stop()
                for name in Set(m.audioFiles + (result?.files ?? [])) {
                    if let url = try? library.audioURL(name) {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                invalidateAudioStatus(for: m.id)
                try? library.discardEmptyDraft(m)
                Analytics.recordingIssue(.interrupted)
                message = failure
                detector.manuallyStopped()
                return
            }
            systemAudioPermission = .granted
            beginRecordingSession(m, automatic: automatic)
            Analytics.recordingStarted(automatic: automatic)
            meterTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    let sample = await self.capture.meterSnapshot()
                    guard !Task.isCancelled else { return }
                    self.recordingMonitor.update(microphone: sample.microphone, system: sample.system, microphoneName: sample.microphoneName)
                    do { try await Task.sleep(nanoseconds: 33_333_333) } catch { return }
                }
            }
            let recordingID = m.id
            offsetTask = Task(priority: .utility) { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    let tracks = await self.capture.transcriptionBoundary(requireBoth: false)
                    guard !Task.isCancelled, self.recording, self.activeMeeting?.id == recordingID else { return }
                    if let tracks {
                        let offsets = Dictionary(uniqueKeysWithValues: tracks.map { ($0.url.lastPathComponent, $0.offset) })
                        if var latest = try? self.library.read(recordingID), latest.audioOffsets != offsets {
                            latest.audioOffsets = offsets
                            do { try self.library.save(latest); self.upsert(latest) }
                            catch { self.message = error.localizedDescription }
                        }
                    }
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                }
            }
            if preferences.usesBackgroundTranscription(memoryPolicy: memoryPolicy) && canStartLiveTranscription { enqueue(m.id) }
        } catch {
            Analytics.recordingIssue(.start)
            m.status = .failed; m.error = error.localizedDescription
            invalidateAudioStatus(for: m.id)
            if hasAudio(m) { try? library.save(m); upsert(m) }
            else { try? library.discardEmptyDraft(m) }
            if let permission = error as? CapturePermission {
                if permission == .systemAudio { systemAudioPermission = .denied }
                permissionIssue = permission
            }
            else { message = error.localizedDescription }
            detector.manuallyStopped()
        }
    }
    func beginRecordingSession(_ meeting: Meeting, automatic: Bool) {
        audioPrewarmTask?.cancel()
        audioPrewarmTask = nil
        invalidateAudioStatus(for: meeting.id)
        activeMeeting = meeting; recording = true; recordingStarted = Date()
        automaticallyStarted = automatic; recordingStartedAutomatically = automatic
        livePaused = false
        recordingMonitor.reset()
        showingTrash = false; folderFilter = nil; unfiledOnly = false
        upsert(meeting); selectAfterSearch = false; selection = meeting.id
    }
    func stopRecording(manual: Bool = false) async {
        guard recording, var m = activeMeeting else { return }
        let id = m.id
        // Stopping from the menu bar or call detector can leave the title field focused.
        if let title = recordingTitleDraft { rename(m, to: title) }
        meterTask?.cancel(); meterTask = nil
        offsetTask?.cancel(); offsetTask = nil
        recording = false; starting = true; defer { starting = false; scheduleNextTitleGeneration() }
        if manual { detector.manuallyStopped() }
        automaticallyStarted = false
        do {
            let result = try await capture.stop()
            m = (try? library.read(id)) ?? meetings.first(where: { $0.id == id }) ?? m
            m.audioFiles = result.files; m.audioOffsets = result.offsets; m.duration = result.duration
            guard !result.files.isEmpty else { throw PisaError.message(L("Звук не получен. Проверьте разрешения и выбранное приложение")) }
            try library.save(m); upsert(m)
            Analytics.recordingSaved(duration: m.duration, automatic: recordingStartedAutomatically)
            if let warning = result.warning { Analytics.recordingIssue(.partial); message = warning }
            if liveTask != nil && processingID == m.id {
                liveStopped = true
                livePaused = false
                liveStatus = L("Завершаю расшифровку")
                wakeLiveLoop()
            } else {
                livePaused = false
                if result.warning == nil && modelReady {
                    enqueue(m.id)
                } else {
                    cancelQueued(id)
                    if m.status == .processing {
                        if m.segments.isEmpty {
                            m.status = .recorded
                        } else {
                            m.status = .failed
                            m.error = TranscriptionStatus.stoppedMessage
                        }
                        try? library.save(m)
                        upsert(m)
                    }
                    if !modelReady {
                        message = L("Запись сохранена. Загрузите модели в настройках, чтобы расшифровать её")
                    }
                }
            }
        } catch {
            Analytics.recordingIssue(.stop)
            livePaused = false
            cancelQueued(id)
            if processingID == m.id {
                liveStopped = true
                wakeLiveLoop()
                liveTask?.cancel()
            }
            m = (try? library.read(id)) ?? meetings.first(where: { $0.id == id }) ?? m
            m.status = .failed; m.error = error.localizedDescription
            try? library.save(m); upsert(m); message = error.localizedDescription
        }
        activeMeeting = nil; recordingStarted = nil
        invalidateAudioStatus(for: id)
        if selection == id, let current = meetings.first(where: { $0.id == id }) {
            prewarmAudioStatus(for: current)
        }
        if processingID == m.id { setTurboEnabled(false) }
    }
    func importAudio() {
        guard !demo else { return }
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = true
        panel.allowedContentTypes = AudioImportFilter.panelContentTypes
        panel.message = L("Записи iPhone, M4A, WAV, MP3 и другие аудиофайлы")
        guard panel.runModal() == .OK else { return }
        importAudioURLs(panel.urls)
    }

    func importAudioURLs(_ urls: [URL]) {
        guard !demo else { return }
        let previous = audioImportTask
        audioImportTask = Task { [weak self] in
            await previous?.value
            await self?.importAudioBatch(urls)
        }
    }

    private func importAudioBatch(_ urls: [URL]) async {
        var foundMedia = false
        var hadError = false
        for url in urls {
            guard !demo else { return }
            do {
                guard let meeting = try await Self.storeImportedAudio(url, in: library) else { continue }
                guard !demo else { return }
                foundMedia = true
                upsert(meeting)
                selectAfterSearch = false
                selection = meeting.id
                invalidateAudioStatus(for: meeting.id)
                prewarmAudioStatus(for: meeting)
                Analytics.audioImported(duration: meeting.duration)
                if modelReady { enqueue(meeting.id) }
            } catch {
                guard !demo else { return }
                hadError = true
                message = Lfmt("Не удалось импортировать «%@». %@", url.lastPathComponent, error.localizedDescription)
            }
        }
        if !demo && !foundMedia && !hadError {
            message = L("Не найдено поддерживаемых записей. Выберите аудиофайл или видео со звуком.")
        }
    }

    private nonisolated static func storeImportedAudio(_ url: URL, in library: MeetingLibrary) async throws -> Meeting? {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard AudioImportFilter.isSupported(url) else { return nil }

        var meeting = Meeting.importedAudio(from: url)
        let readableAudio = try? AVAudioFile(forReading: url)
        let fileExtension = readableAudio == nil ? "m4a" : url.pathExtension
        let baseName = "\(meeting.id.uuidString)-import"
        let name = fileExtension.isEmpty ? baseName : "\(baseName).\(fileExtension)"
        let destination = try library.audioURL(name)
        do {
            let audio: AVAudioFile
            if let readableAudio {
                try FileManager.default.copyItem(at: url.resolvingSymlinksInPath(), to: destination)
                audio = readableAudio
            } else {
                let asset = AVURLAsset(url: url)
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                guard !tracks.isEmpty,
                      let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                    throw PisaError.message(L("Не удалось прочитать аудиодорожку"))
                }
                try await exporter.export(to: destination, as: .m4a)
                audio = try AVAudioFile(forReading: destination)
            }
            let duration = Double(audio.length) / audio.processingFormat.sampleRate
            guard duration.isFinite, duration > 0 else {
                throw PisaError.message(L("Аудиодорожка пуста"))
            }
            meeting.duration = duration
            meeting.audioFiles = [name]
            try library.save(meeting)
            return meeting
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
    private func wakeLiveLoop() {
        liveWakeToken = nil
        liveWakeContinuation?.resume()
        liveWakeContinuation = nil
    }

    private func wakeLiveLoop(token: UUID) {
        guard liveWakeToken == token else { return }
        wakeLiveLoop()
    }

    private func waitForLiveLoop(seconds: Double, wakeOnPause: Bool = true) async throws {
        try Task.checkCancellation()
        if liveStopped || (wakeOnPause && livePaused) { return }
        wakeLiveLoop()
        let token = UUID()
        liveWakeToken = token
        let sleeper = Task { @MainActor [weak self] in
            try await Task.sleep(for: .seconds(seconds))
            try Task.checkCancellation()
            self?.wakeLiveLoop(token: token)
        }
        defer {
            sleeper.cancel()
            wakeLiveLoop(token: token)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled || self.liveStopped || (wakeOnPause && self.livePaused) {
                    self.liveWakeToken = nil
                    continuation.resume()
                } else {
                    self.liveWakeContinuation = continuation
                }
            }
        } onCancel: {
            sleeper.cancel()
            Task { @MainActor [weak self] in
                self?.wakeLiveLoop(token: token)
            }
        }
        try Task.checkCancellation()
    }

    private func runLiveTranscription(id: UUID, model: URL, committed: Double, mode: String, reprocess: Bool) async {
        Analytics.transcriptionStarted(mode: mode, reprocess: reprocess)
        let granted = model.startAccessingSecurityScopedResource()
        defer {
            wakeLiveLoop()
            if granted { model.stopAccessingSecurityScopedResource() }
            stopLiveProgressPacer()
            liveTask = nil
            liveStatus = ""
            liveAudioDuration = nil
            if processingID == id { processingID = nil }
            phase = ""
            runNext()
            runNextTitleGeneration()
            runAudioArchive()
        }
        var schedule = LiveTranscriptionSchedule(committed: committed)
        var failedDuringCapture = false
        var boundaryExhausted = false
        do {
            await cancelTitleGenerationAndWait(requeue: true)
            try Task.checkCancellation()
            while true {
                try Task.checkCancellation()
                let stopped = liveStopped
                let thermal = thermalStateProvider()
                if !stopped && transcriptionPerformance.mode.pausesForHeat(thermal, isConstrainedMemory: memoryPolicy.isConstrained) {
                    pauseLiveProgressPacer()
                    if liveStatus != L("Обработка отложена до охлаждения") {
                        liveStatus = L("Обработка отложена до охлаждения")
                    }
                    try await waitForLiveLoop(seconds: 5)
                    continue
                }
                if !stopped && livePaused {
                    pauseLiveProgressPacer()
                    liveStatus = L("Расшифровка на паузе")
                    await transcriber.finishLive()
                    if !liveStopped && livePaused {
                        break
                    }
                    continue
                }
                if !stopped && (failedDuringCapture || boundaryExhausted) {
                    pauseLiveProgressPacer()
                    liveStatus = L("Черновик продолжится после записи")
                    try await waitForLiveLoop(seconds: 1)
                    continue
                }
                let tracks: [CaptureTrackBoundary]
                if stopped {
                    let meeting = try await withLiveMeetingAccess { try library.read(id) }
                    tracks = try meeting.audioFiles.filter { !$0.contains(".clean.") }.compactMap { name in
                        let url = try library.audioURL(name)
                        guard FileManager.default.fileExists(atPath: url.path) else {
                            if meeting.audioOffsets[name] != nil { throw PisaError.message(L("Аудиодорожка встречи недоступна")) }
                            return nil // The expected second stream never started.
                        }
                        let file = try AVAudioFile(forReading: url)
                        guard file.processingFormat.sampleRate.isFinite, file.processingFormat.sampleRate > 0 else { throw PisaError.message(L("Некорректный формат аудиодорожки")) }
                        return CaptureTrackBoundary(url: url, offset: meeting.audioOffsets[name] ?? 0, frames: file.length, sampleRate: file.processingFormat.sampleRate)
                    }
                    guard !tracks.isEmpty else { throw PisaError.message(L("Аудио этой встречи недоступно")) }
                } else {
                    guard let boundary = await capture.transcriptionBoundary() else {
                        try await waitForLiveLoop(seconds: 1)
                        continue
                    }
                    tracks = boundary
                }
                let ends = tracks.map { $0.offset + Double($0.frames) / $0.sampleRate }
                let available = stopped ? (ends.max() ?? 0) : (ends.min() ?? 0)
                guard available.isFinite else { throw PisaError.message(L("Некорректная длительность аудиодорожки")) }
                if stopped && available + 0.05 < schedule.committed { throw PisaError.message(L("Сохранённый черновик выходит за доступную длину аудио")) }
                if stopped && liveAudioDuration != available { liveAudioDuration = available }
                // The two seconds after the proposed cut are uncommitted
                // lookahead, so a turn crossing the cut can move wholly to the
                // next window without ever rereading the committed prefix.
                let schedulable = stopped ? available : max(0, available - 2)
                guard let window = schedule.next(available: schedulable, stopped: stopped) else {
                    if stopped {
                        liveStatus = L("Собираю расшифровку")
                        let preMeeting = try await withLiveMeetingAccess { try library.read(id) }
                        let preSnapshot = preMeeting.segments
                        let liveLanguage = preMeeting.language ?? preferences.meetingLanguage
                        if preSnapshot.contains(where: { $0.audioFile?.contains("-mic.") == true && $0.embedding == nil }) {
                            let currentContext = preferences.vocabulary
                            let speakerDirectory = library.root.appendingPathComponent("Models/Speakers")
                            let verifierDirectory = verifierModelURL()
                            let finalizedMic = await transcriber.finalizeLiveMicrophone(
                                segments: preSnapshot,
                                files: tracks.map { ($0.url, $0.offset) },
                                modelDirectory: model,
                                context: currentContext,
                                learnedHints: preferences.learnedTermHints,
                                speakerDirectory: speakerDirectory,
                                verifierDirectory: verifierDirectory,
                                language: liveLanguage,
                                performance: transcriptionPerformance
                            )
                            try Task.checkCancellation()
                            if finalizedMic != preSnapshot {
                                _ = try await saveLiveMeeting(id) { meeting in
                                    if meeting.segments == preSnapshot {
                                        meeting.segments = finalizedMic
                                    }
                                }
                            }
                        }
                        await transcriber.finishLive()
                        await refreshSavedVoiceEmbeddings()
                        try Task.checkCancellation()
                        let availableNames = Set(tracks.map { $0.url.lastPathComponent })
                        struct StaleSnapshotError: Error {}
                        let latest: Meeting
                        var attempt = 0
                        while true {
                            let snapshotMeeting = try await withLiveMeetingAccess { try library.read(id) }
                            let snapshotSegments = snapshotMeeting.segments
                            let finalLanguage = snapshotMeeting.language ?? preferences.meetingLanguage
                            guard snapshotSegments.allSatisfy({ $0.audioFile.map(availableNames.contains) ?? true }) else {
                                throw PisaError.message(L("Аудио черновика недоступно"))
                            }
                            let sortedSnapshot = snapshotSegments.sorted { $0.start < $1.start }
                            let currentProfiles = voiceProfiles
                            let finalVocabulary = preferences.vocabulary
                            let clusteredSnapshot = await Task.detached(executorPreference: transcriptionPerformance, priority: transcriptionPerformance.mode.taskPriority(isConstrainedMemory: memoryPolicy.isConstrained)) {
                                let clustered = SpeakerClustering.assign(sortedSnapshot, profiles: currentProfiles)
                                return finalLanguage == .russian
                                    ? TranscriptOrthography.unifyAlphanumericCodes(in: clustered, vocabulary: finalVocabulary)
                                    : clustered
                            }.value
                            try Task.checkCancellation()
                            do {
                                latest = try await saveLiveMeeting(id) { meeting in
                                    guard meeting.segments.allSatisfy({ $0.audioFile.map(availableNames.contains) ?? true }) else {
                                        throw PisaError.message(L("Аудио черновика недоступно"))
                                    }
                                    if meeting.segments == snapshotSegments && voiceProfiles == currentProfiles {
                                        meeting.segments = clusteredSnapshot
                                    } else if attempt == 0 {
                                        throw StaleSnapshotError()
                                    } else {
                                        let clustered = SpeakerClustering.assign(meeting.segments.sorted { $0.start < $1.start }, profiles: voiceProfiles)
                                        let meetingLanguage = meeting.language ?? finalLanguage
                                        meeting.segments = meetingLanguage == .russian
                                            ? TranscriptOrthography.unifyAlphanumericCodes(in: clustered, vocabulary: finalVocabulary)
                                            : clustered
                                    }
                                    meeting.duration = max(meeting.duration, available)
                                    meeting.finishTranscription()
                                }
                                break
                            } catch is StaleSnapshotError {
                                attempt += 1
                            }
                        }
                        if processingID == id { processingID = nil }
                        setTurboEnabled(false)
                        Analytics.transcriptionCompleted(mode: mode, reprocess: reprocess, duration: latest.duration)
                        exportIfConfigured(latest, trackAnalytics: true)
                        enqueueTitleGeneration(id)
                        break
                    }
                    liveStatus = L("Готовлю черновик")
                    try await waitForLiveLoop(seconds: 1)
                    continue
                }
                if stopped && transcriptionPerformance.mode.pausesForHeat(thermal, isConstrainedMemory: false) {
                    schedule.fail(window)
                    pauseLiveProgressPacer()
                    if liveStatus != L("Обработка отложена до охлаждения") {
                        liveStatus = L("Обработка отложена до охлаждения")
                    }
                    let delay: Duration = !preferences.usesQuietProcessing ? .milliseconds(200) : .seconds(5)
                    try await Task.sleep(for: delay)
                    continue
                }
                let startedAt = Date()
                do {
                    liveStatus = stopped ? L("Завершаю расшифровку") : L("Готовлю черновик")
                    let liveWindowProgress: @Sendable (TranscriptionProgressUpdate) async -> Void = { [weak self] update in
                        guard stopped && available > 0 else { return }
                        await self?.updateLiveWindowProgress(windowStart: window.start, windowEnd: window.end,
                                                             available: available, update: update)
                    }
                    let preceding = try await withLiveMeetingAccess {
                        try library.read(id).segments.filter { $0.end <= window.start && $0.end >= window.start - 300 }
                    }
                    if stopped && available > 0 {
                        beginLiveWindowProgress(windowStart: window.start, windowEnd: window.end, available: available)
                    }
                    let lookaheadEnd = min(available, window.end + 2)
                    let check: Transcriber.WindowBoundaryCheck? = stopped && lookaheadEnd == window.end + 2 ? .lookahead(window) : nil
                    let windowLanguage = (meetings.first(where: { $0.id == id })?.language) ?? preferences.meetingLanguage
                    var pass = try await transcribeWindow(tracks, window: window, end: lookaheadEnd, model: model,
                                                          language: windowLanguage,
                                                          preceding: preceding, boundaryCheck: check,
                                                          progress: liveWindowProgress)
                    var usedNominalCut = false
                    if case .withoutLookahead(let isMic) = pass.retry {
                        do {
                            pass = try await transcribeWindow(tracks, window: window, end: window.end, model: model,
                                                             language: windowLanguage,
                                                             preceding: preceding, boundaryCheck: .nominal(window, isMic: isMic),
                                                             progress: liveWindowProgress)
                        } catch {
                            try Task.checkCancellation()
                            if error is CancellationError { throw error }
                            pass = Transcriber.WindowPass(retry: .withLookahead)
                        }
                        if case .withLookahead = pass.retry {
                            pass = try await transcribeWindow(tracks, window: window, end: lookaheadEnd, model: model,
                                                              language: windowLanguage,
                                                              preceding: preceding, progress: liveWindowProgress)
                        } else { usedNominalCut = true }
                    }
                    var segments = pass.segments
                    var committedEnd = usedNominalCut ? window.end
                        : LiveTranscriptionSchedule.safeBoundary(start: window.start, proposed: window.end, segments: segments)
                    if committedEnd == window.start {
                        if !stopped {
                            boundaryExhausted = !schedule.deferBoundary(window)
                            let delay = min(10.0, max(1.0, Date().timeIntervalSince(startedAt)))
                            try await waitForLiveLoop(seconds: delay)
                            continue
                        }
                        // The safe cut leaves too little progress. Recognize
                        // this uncommitted batch without lookahead after stop.
                        segments = try await transcribeWindow(tracks, window: window, end: window.end, model: model,
                                                              language: windowLanguage,
                                                              preceding: preceding, progress: liveWindowProgress).segments
                        committedEnd = window.end
                    } else if !usedNominalCut { segments.removeAll { $0.end > committedEnd } }
                    let pendingLanguageEvidence = await transcriber.commitLiveWindow(through: committedEnd)
                    try Task.checkCancellation()
                    try await saveLiveMeeting(id) { meeting in
                        meeting.segments.append(contentsOf: segments)
                        meeting.segments.sort { $0.start < $1.start }
                        if let pendingLanguageEvidence {
                            meeting.segments = BackchannelLanguage.reconcileLiveWindow(
                                meeting.segments, evidence: pendingLanguageEvidence, vocabulary: self.preferences.vocabulary)
                        }
                        meeting.liveCommittedUntil = committedEnd
                        for track in tracks { meeting.audioOffsets[track.url.lastPathComponent] = track.offset }
                        meeting.status = .processing; meeting.error = nil
                    }
                    schedule.commit(window, through: committedEnd)
                    if stopped && available > 0 {
                        commitLiveWindowProgress(committedEnd: committedEnd, available: available)
                    }
                    if !stopped {
                        let delay = min(10.0, max(1.0, Date().timeIntervalSince(startedAt)))
                        try await waitForLiveLoop(seconds: delay)
                    } else if committedEnd < available {
                        let thermal = thermalStateProvider()
                        let coolingPause = transcriptionPerformance.mode.pause(
                            after: Date().timeIntervalSince(startedAt),
                            thermal: thermal,
                            isConstrainedMemory: memoryPolicy.isConstrained
                        )
                        if coolingPause > .zero {
                            if transcriptionPerformance.mode.pausesForHeat(thermal, isConstrainedMemory: memoryPolicy.isConstrained) {
                                pauseLiveProgressPacer()
                                liveStatus = L("Обработка отложена до охлаждения")
                            }
                            try await Task.sleep(for: coolingPause)
                        }
                    }
                } catch {
                    schedule.fail(window)
                    if stopped || error is CancellationError { throw error }
                    failedDuringCapture = true
                }
            }
        } catch {
            let cancelled = error is CancellationError || Task.isCancelled
            Analytics.transcriptionFailed(mode: mode, cancelled: cancelled, reprocess: reprocess)
            if !cancelled {
                let failure = error as NSError
                Self.transcriptionLog.error("Transcription interrupted (\(mode, privacy: .public)): \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
            }
            if var latest = (try? library.read(id)) ?? meetings.first(where: { $0.id == id }) {
                latest.status = .failed
                latest.error = cancelled ? TranscriptionStatus.stoppedMessage : error.localizedDescription
                try? library.save(latest)
                upsert(latest)
            }
            await transcriber.finishLive()
        }
    }

    private func withLiveMeetingAccess<Value>(_ access: () throws -> Value) async throws -> Value {
        let previousStatus = liveStatus
        let waitingStatus = L("Жду доступа к записи")
        defer { if liveStatus == waitingStatus { liveStatus = previousStatus } }
        return try await ProtectedFileRead.waitForAccess(read: access, onDenied: {
            pauseLiveProgressPacer()
            if liveStatus != waitingStatus { liveStatus = waitingStatus }
        })
    }

    @discardableResult
    private func saveLiveMeeting(_ id: UUID, update: (inout Meeting) throws -> Void) async throws -> Meeting {
        try await withLiveMeetingAccess {
            var latest = try library.read(id)
            try update(&latest)
            try library.save(latest) // Cursor and text are saved together before the schedule advances.
            upsert(latest)
            return latest
        }
    }

    private func transcribeWindow(_ tracks: [CaptureTrackBoundary], window: LiveTranscriptionSchedule.Window, end: Double, model: URL,
                                  language: MeetingLanguage,
                                  preceding: [TranscriptSegment], boundaryCheck: Transcriber.WindowBoundaryCheck? = nil,
                                  progress: @escaping @Sendable (TranscriptionProgressUpdate) async -> Void) async throws -> Transcriber.WindowPass {
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pisa-window-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let capture = try await Task.detached(executorPreference: transcriptionPerformance, priority: transcriptionPerformance.mode.taskPriority(isConstrainedMemory: memoryPolicy.isConstrained)) {
            try CaptureWindow.live(tracks, start: window.start, end: end, directory: directory)
        }.value
        let files = capture.files
        guard !files.isEmpty else {
            if case .nominal = boundaryCheck { return Transcriber.WindowPass(retry: .withLookahead) }
            return Transcriber.WindowPass()
        }
        var pass = try await transcriber.transcribeWindow(files: files.map { ($0.url, $0.offset) },
            echoHistory: capture.echoHistory, modelDirectory: model,
            context: preferences.vocabulary, learnedHints: preferences.learnedTermHints,
            speakerDirectory: library.root.appendingPathComponent("Models/Speakers"),
            verifierDirectory: verifierModelURL(),
            language: language,
            performance: transcriptionPerformance, preceding: preceding, boundaryCheck: boundaryCheck,
            progressUpdate: progress)
        pass.segments = try pass.segments.map { segment in
            var mapped = segment
            guard let temporaryName = segment.audioFile,
                  let file = files.first(where: { temporaryName.contains("-mic.") ? $0.original.lastPathComponent.contains("-mic.") : $0.original.lastPathComponent.contains("-remote.") }) else {
                throw PisaError.message(L("Не удалось связать расшифровку с исходной записью"))
            }
            mapped.audioFile = file.original.lastPathComponent
            return mapped
        }
        return pass
    }
    private func startLiveTranscription(for saved: Meeting, model: URL? = nil) {
        guard let model = model ?? modelURL() else { return }
        var meeting = saved
        meeting.status = .processing
        meeting.error = nil
        meeting.interruptedBatchProgress = nil
        let committed = meeting.liveCommittedUntil ?? 0
        meeting.liveCommittedUntil = committed
        do { try library.save(meeting) } catch { message = error.localizedDescription; return }
        upsert(meeting); cancelAudioArchive(); processingID = saved.id
        livePaused = false; liveStopped = false; liveStatus = L("Готовлю черновик")
        liveTask = Task(executorPreference: transcriptionPerformance, priority: transcriptionPerformance.mode.taskPriority(isConstrainedMemory: memoryPolicy.isConstrained)) { @MainActor in
            await self.runLiveTranscription(id: saved.id, model: model, committed: committed, mode: "live", reprocess: false)
        }
    }

    func enqueue(_ id: UUID, reprocess: Bool = false) {
        guard !demo, id != processingID, !isQueued(id),
              let saved = meetings.first(where: { $0.id == id }), saved.deletedAt == nil,
              !modelSetup.busy else { return }
        guard modelReady else { modelSetup.presented = true; return }
        if reprocess {
            cancelTitleGeneration(for: id)
        }
        if id == recordingMeetingID {
            // An open recording can only be read through the capture boundaries.
            guard !reprocess, memoryPolicy.allowsBackgroundTranscription else { return }
            if processingID == nil {
                startLiveTranscription(for: saved)
            } else {
                pending.append(QueuedTranscription(id: id, reprocess: false))
            }
            return
        }
        pending.append(QueuedTranscription(id: id, reprocess: reprocess)); runNext()
    }
    func cancelQueued(_ id: UUID) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending.remove(at: index)
        if id == recordingMeetingID,
           meetings.first(where: { $0.id == id })?.liveCommittedUntil != nil {
            livePaused = true
        }
    }
    private func runNext() {
        guard processingID == nil, !pending.isEmpty else { return }
        guard let model = modelURL() else {
            let dropped = pending
            pending.removeAll()
            let errorMessage = L("Модель распознавания недоступна. Загрузите модели в настройках, чтобы расшифровать запись.")
            for request in dropped {
                guard var m = meetings.first(where: { $0.id == request.id }),
                      m.deletedAt == nil, m.status != .ready else { continue }
                m.status = .failed
                m.error = errorMessage
                try? library.save(m)
                upsert(m)
            }
            message = errorMessage
            if modelSetup.phase == .ready { modelSetup.phase = .available }
            modelSetup.presented = true
            return
        }
        let request = pending.removeFirst()
        let id = request.id
        let reprocess = request.reprocess
        guard var m = meetings.first(where: { $0.id == id }) else {
            runNext()
            return
        }
        if id == recordingMeetingID {
            guard !reprocess, memoryPolicy.allowsBackgroundTranscription else {
                runNext()
                return
            }
            startLiveTranscription(for: m, model: model)
            if processingID == nil { runNext() }
            return
        }
        let checkpointURL = library.batchTranscriptionURL(id)
        let hasInterruptedBatch = m.status == .failed && FileManager.default.fileExists(atPath: checkpointURL.path)
        // A manual retry of an interrupted draft must honor its saved checkpoint.
        let needsCleanDraft = m.status != .failed && m.liveCommittedUntil != nil
            && m.segments.contains { MeetingSpeechText.containsForeignLetters($0.text) }
        m.interruptedBatchProgress = nil
        if !hasInterruptedBatch,
           case .resume(let committed) = LiveTranscriptionSchedule.processingMode(committed: m.liveCommittedUntil, reprocess: reprocess || needsCleanDraft) {
            guard committed.isFinite, committed >= 0 else { m.status = .failed; m.error = L("Некорректный курсор черновика"); try? library.save(m); upsert(m); runNext(); return }
            m.status = .processing; m.error = nil
            do { try library.save(m) } catch { message = error.localizedDescription; runNext(); return }
            upsert(m); cancelAudioArchive(); processingID = id; progress = 0
            if request.turbo { setTurboTranscription(true, for: id, userInitiated: false) }
            liveStopped = true; liveStatus = L("Подготавливаю аудио")
            liveTask = Task(executorPreference: transcriptionPerformance, priority: transcriptionPerformance.mode.taskPriority(isConstrainedMemory: memoryPolicy.isConstrained)) { @MainActor in
                await self.runLiveTranscription(id: id, model: model, committed: committed, mode: "resume", reprocess: reprocess)
            }
            return
        }
        do {
            if reprocess || m.status != .failed { try library.discardBatchTranscription(id) }
            if m.language == nil {
                m.language = preferences.meetingLanguage
            }
            m.status = .processing
            m.error = nil
            try library.save(m)
        } catch {
            message = error.localizedDescription
            runNext()
            return
        }
        let granted = model.startAccessingSecurityScopedResource()
        isReprocessing = reprocess
        upsert(m); cancelAudioArchive(); processingID = id; progress = 0
        if request.turbo { setTurboTranscription(true, for: id, userInitiated: false) }
        Analytics.transcriptionStarted(mode: "batch", reprocess: reprocess)
        let vocabulary = preferences.vocabulary
        let learnedHints = preferences.learnedTermHints
        let batchLanguage = m.language ?? preferences.meetingLanguage
        processingTask = Task(executorPreference: transcriptionPerformance, priority: transcriptionPerformance.mode.taskPriority(isConstrainedMemory: memoryPolicy.isConstrained)) { @MainActor [self] in
            defer {
                stopBatchProgressPacer()
                if granted { model.stopAccessingSecurityScopedResource() }
                isReprocessing = false
                if processingID == id { processingID = nil }
                processingTask = nil; phase = ""; runNext()
                runNextTitleGeneration()
                runAudioArchive()
            }
            do {
                await cancelTitleGenerationAndWait(requeue: true)
                try Task.checkCancellation()
                let files = try m.audioFiles.filter { !$0.contains(".clean.") }.map { (try library.audioURL($0), m.audioOffsets[$0] ?? 0) }
                    .filter { FileManager.default.fileExists(atPath: $0.0.path) }
                guard !files.isEmpty else { throw PisaError.message(L("Аудио этой встречи недоступно")) }
                startBatchProgressPacer()
                let result: [TranscriptSegment]
#if PISA_TESTS
                if let batchTranscribeOverrideForTest {
                    result = try await batchTranscribeOverrideForTest(id)
                } else {
                    result = try await transcriber.transcribe(files: files, modelDirectory: model, context: vocabulary,
                        learnedHints: learnedHints,
                        speakerDirectory: library.root.appendingPathComponent("Models/Speakers"), verifierDirectory: verifierModelURL(),
                        language: batchLanguage, performance: transcriptionPerformance,
                        retainProcessedMicrophone: m.audioArchive == nil, checkpointURL: checkpointURL,
                        progressUpdate: { [self] update in
                            await self.updateProcessingProgress(update)
                        }) { _, _ in }
                }
#else
                result = try await transcriber.transcribe(files: files, modelDirectory: model, context: vocabulary,
                    learnedHints: learnedHints,
                    speakerDirectory: library.root.appendingPathComponent("Models/Speakers"), verifierDirectory: verifierModelURL(),
                    language: batchLanguage, performance: transcriptionPerformance,
                    retainProcessedMicrophone: m.audioArchive == nil, checkpointURL: checkpointURL,
                    progressUpdate: { [self] update in
                        await self.updateProcessingProgress(update)
                    }) { _, _ in }
#endif
                let generated = try Set(result.compactMap(\.audioFile)).filter { $0.contains(".clean.") && !m.audioFiles.contains($0) }.map { try library.audioURL($0) }
                var persisted = false
                defer { if !persisted { for url in generated { try? FileManager.default.removeItem(at: url) } } }
                await refreshSavedVoiceEmbeddings()
                try Task.checkCancellation()
                // Use the current profiles even if a name changed during recognition.
                let currentProfiles = voiceProfiles
                let clustered = await Task.detached(executorPreference: transcriptionPerformance, priority: transcriptionPerformance.mode.taskPriority(isConstrainedMemory: memoryPolicy.isConstrained)) {
                    SpeakerClustering.assign(result, profiles: currentProfiles)
                }.value
                try Task.checkCancellation()
                var latest = try await ProtectedFileRead.waitForAccess(read: {
                    try library.read(id)
                }, onDenied: {
                    updateProcessingProgress(1, L("Жду доступа к записи"))
                })
                let finalClustered: [TranscriptSegment]
                if voiceProfiles == currentProfiles {
                    finalClustered = clustered
                } else {
                    let updatedProfiles = voiceProfiles
                    finalClustered = await Task.detached(executorPreference: transcriptionPerformance, priority: transcriptionPerformance.mode.taskPriority(isConstrainedMemory: memoryPolicy.isConstrained)) {
                        SpeakerClustering.assign(result, profiles: updatedProfiles)
                    }.value
                    try Task.checkCancellation()
                    if let refreshed = (try? library.read(id)) ?? meetings.first(where: { $0.id == id }) {
                        latest = refreshed
                    }
                }
                latest.segments = finalClustered
                latest.finishTranscription()
                let referenced = Set(result.compactMap(\.audioFile))
                let obsolete = latest.audioFiles.filter { $0.contains(".clean.") && !referenced.contains($0) }
                latest.audioFiles.removeAll { obsolete.contains($0) }
                for name in obsolete { latest.audioOffsets[name] = nil }
                for segment in result {
                    if let name = segment.audioFile, name.contains(".clean."), !latest.audioFiles.contains(name) {
                        latest.audioFiles.append(name)
                        if let original = latest.audioFiles.first(where: { $0.contains("-mic.") && !$0.contains(".clean.") }) {
                            latest.audioOffsets[name] = latest.audioOffsets[original] ?? 0
                        }
                    }
                }
                try library.save(latest); persisted = true; upsert(latest)
                if processingID == id { processingID = nil }
                invalidateAudioStatus(for: id)
                if selection == id { prewarmAudioStatus(for: latest) }
                try? library.discardBatchTranscription(id)
                setTurboEnabled(false)
                Analytics.transcriptionCompleted(mode: "batch", reprocess: reprocess, duration: latest.duration)
                exportIfConfigured(latest, trackAnalytics: true)
                enqueueTitleGeneration(id)
                let shared = Set(meetings.filter { $0.id != id }.flatMap(\.audioFiles))
                for name in obsolete where !shared.contains(name) {
                    if let url = try? library.audioURL(name) { try? FileManager.default.removeItem(at: url) }
                }
            } catch {
                let cancelled = error is CancellationError || Task.isCancelled
                Analytics.transcriptionFailed(mode: "batch", cancelled: cancelled, reprocess: reprocess)
                var latest = (try? library.read(id)) ?? meetings.first(where: { $0.id == id }) ?? m
                latest.status = .failed
                latest.error = cancelled ? TranscriptionStatus.stoppedMessage : error.localizedDescription
                latest.interruptedBatchProgress = savedBatchProgress(id)
                try? library.save(latest); upsert(latest)
            }
        }
    }
    private func cancelAudioArchive() {
        audioArchiveToken = UUID()
        audioArchiveTask?.cancel()
        audioArchiveTask = nil
    }

    private func runAudioArchive() {
        guard audioArchiveTask == nil, !demo, !recording, !starting, processingID == nil, titleGenerationTask == nil, pending.isEmpty else { return }
        let now = Date()
        guard let meeting = meetings.last(where: {
            $0.audioArchive == .pending && $0.status == .ready && $0.deletedAt == nil &&
            (audioArchiveRetryAfter[$0.id] ?? .distantPast) <= now
        }) else { return }
        let library = self.library
        let token = UUID()
        audioArchiveToken = token
        audioArchiveTask = Task { @MainActor [weak self] in
            defer {
                if self?.audioArchiveToken == token {
                    self?.audioArchiveTask = nil
                }
                if self?.audioArchiveToken == token, !Task.isCancelled {
                    self?.runAudioArchive()
                }
            }
            do {
                let worker = Task.detached(priority: .background) {
                    try await MeetingAudioArchive.prepare(meeting, in: library)
                }
                let replacements = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                defer { for replacement in replacements { replacement.discard() } }
                while let self {
                    try Task.checkCancellation()
                    guard self.audioArchiveToken == token else { return }
                    let id = meeting.id
                    guard let current = self.meetings.first(where: { $0.id == id }), current.deletedAt == nil,
                          current.audioArchive == .pending, current.audioFiles == meeting.audioFiles,
                          current.audioOffsets == meeting.audioOffsets, current.status == .ready else { return }
                    if !replacements.isEmpty && self.audioArchiveIsInUse(current) {
                        try await Task.sleep(for: .seconds(2))
                        continue
                    }
                    var latest = try library.read(id)
                    try MeetingAudioArchive.install(replacements, for: meeting, in: library)
                    latest.audioArchive = .complete
                    try library.save(latest)
                    self.invalidateAudioStatus(for: id)
                    self.audioArchiveRetryAfter[id] = nil
                    self.upsert(latest)
                    if self.selection == id { self.prewarmAudioStatus(for: latest) }
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                if let self, self.audioArchiveToken == token, !Task.isCancelled {
                    self.audioArchiveRetryAfter[meeting.id] = Date().addingTimeInterval(60)
                }
                let failure = error as NSError
                Self.audioArchiveLog.error("Audio archive deferred: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
            }
        }
    }

    func beginSegmentAudioPreview(for meetingID: UUID) {
        segmentAudioPreviews[meetingID, default: 0] += 1
    }

    func endSegmentAudioPreview(for meetingID: UUID) {
        guard let count = segmentAudioPreviews[meetingID] else { return }
        if count <= 1 {
            segmentAudioPreviews.removeValue(forKey: meetingID)
        } else {
            segmentAudioPreviews[meetingID] = count - 1
        }
    }

    private func audioArchiveIsInUse(_ meeting: Meeting) -> Bool {
        purgingMeetingIDs.contains(meeting.id) || deletingAudioMeetingIDs.contains(meeting.id) || audioExports.contains(meeting.id) || (segmentAudioPreviews[meeting.id] ?? 0) > 0 || voiceAssignmentRequests[meeting.id] != nil ||
            (selection == meeting.id && savedAudioPlayer.timeControlStatus != .paused) ||
            meeting.segments.contains { $0.id == playingSegmentID }
    }

    private func savedBatchProgress(_ id: UUID) -> Double? {
        guard let checkpoint = try? BatchTranscriptionCheckpoint.load(from: library.batchTranscriptionURL(id)),
              checkpoint.progress > 0 else { return nil }
        return checkpoint.progress
    }

    var isProgressActivelyAdvancing: Bool {
        guard let processingID, !(processingID == recordingMeetingID && livePaused) else { return false }
        let pausedStatus = liveStatus == L("Расшифровка на паузе")
            || liveStatus == L("Обработка отложена до охлаждения")
            || liveStatus == L("Жду доступа к записи")
            || phase == L("Жду доступа к записи")
            || liveStatus == "Расшифровка на паузе"
            || liveStatus == "Обработка отложена до охлаждения"
            || liveStatus == "Жду доступа к записи"
            || phase == "Жду доступа к записи"
        return !pausedStatus
    }

    func liveAudioProgress(for meeting: Meeting) -> Double? {
        let duration = liveAudioDuration ?? meeting.duration
        if processingID == meeting.id, !liveStatus.isEmpty, let liveWindowCommitted,
           let inFlight = LiveTranscriptionSchedule.audioProgress(committed: liveWindowCommitted, duration: duration) {
            return min(inFlight, 0.99)
        }
        return LiveTranscriptionSchedule.audioProgress(committed: meeting.liveCommittedUntil, duration: duration)
    }

    private func startBatchProgressPacer() {
        progressPacerTask?.cancel()
        progressPacer.reset(initial: 0, at: ProcessInfo.processInfo.systemUptime)
        progressPacerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.progressTickInterval)
                guard !Task.isCancelled, let self, self.processingID != nil else { return }
                let next = self.progressPacer.tick(at: ProcessInfo.processInfo.systemUptime)
                if next > self.progress + Self.progressPublishDelta {
                    self.progress = next
                }
            }
        }
    }

    private func stopBatchProgressPacer() {
        progressPacerTask?.cancel()
        progressPacerTask = nil
        progressPacer.reset()
    }

    private func updateProcessingProgress(_ update: TranscriptionProgressUpdate) {
        let displayed = progressPacer.receive(update, at: ProcessInfo.processInfo.systemUptime)
        if displayed > progress { progress = displayed }
        if phase != update.phase { phase = update.phase }
    }

    private func updateProcessingProgress(_ fraction: Double, _ description: String) {
        updateProcessingProgress(TranscriptionProgressUpdate(fraction: fraction, phase: description, allowsCreep: false))
    }

    private func ensureLiveProgressPacerTask() {
        guard liveProgressPacerTask == nil else { return }
        liveProgressPacerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.progressTickInterval)
                guard !Task.isCancelled, let self, self.processingID != nil, self.liveProgressTotalDuration > 0 else { return }
                let next = self.liveProgressPacer.tick(at: ProcessInfo.processInfo.systemUptime)
                self.publishLiveProgress(next)
            }
        }
    }

    private func beginLiveWindowProgress(windowStart: Double, windowEnd: Double, available: Double) {
        guard available.isFinite, available > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        liveProgressTotalDuration = available
        let baseFraction = min(0.99, max(0, windowStart / available))
        let ceilingFraction = min(0.99, max(baseFraction, windowEnd / available))
        let displayed = liveProgressPacer.receive(fraction: baseFraction, ceiling: ceilingFraction, allowsCreep: true, at: now)
        publishLiveProgress(displayed)
        ensureLiveProgressPacerTask()
    }

    private func updateLiveWindowProgress(windowStart: Double, windowEnd: Double, available: Double, update: TranscriptionProgressUpdate) {
        let windowDuration = windowEnd - windowStart
        let fraction = min(0.99, (windowStart + windowDuration * min(update.fraction, 0.96)) / available)
        // Recognition can finish before the safe audio boundary is saved.
        let ceiling = min(0.99, (windowStart + windowDuration * update.ceiling) / available)
        let displayed = liveProgressPacer.receive(fraction: fraction, ceiling: ceiling,
                                                  allowsCreep: update.allowsCreep || update.fraction >= 0.96,
                                                  at: ProcessInfo.processInfo.systemUptime)
        publishLiveProgress(displayed)
    }

    private func commitLiveWindowProgress(committedEnd: Double, available: Double) {
        let fraction = min(0.99, committedEnd / available)
        let remaining = available - committedEnd
        let hasNextWindow = remaining > 0.5
        let nextHeadroom = min(3, remaining * 0.25) / available
        let ceiling = hasNextWindow ? max(fraction, min(0.99.nextDown, fraction + nextHeadroom)) : fraction
        let displayed = liveProgressPacer.receive(fraction: fraction, ceiling: ceiling, allowsCreep: hasNextWindow,
                                                  at: ProcessInfo.processInfo.systemUptime)
        publishLiveProgress(displayed)
    }

    private func publishLiveProgress(_ fraction: Double) {
        let duration = liveProgressTotalDuration
        let next = fraction * duration
        if liveWindowCommitted == nil || next > (liveWindowCommitted ?? 0) + Self.progressPublishDelta * duration {
            liveWindowCommitted = next
        }
    }

    private func pauseLiveProgressPacer() {
        liveProgressPacer.pause(at: ProcessInfo.processInfo.systemUptime)
    }

    private func stopLiveProgressPacer() {
        liveProgressPacerTask?.cancel()
        liveProgressPacerTask = nil
        liveProgressPacer.reset()
        liveProgressTotalDuration = 0
        liveWindowCommitted = nil
    }
    private func enqueueTitleGeneration(_ id: UUID) {
        guard !pendingTitleIDs.contains(id), titleGenerationMeetingID != id else { return }
        pendingTitleIDs.append(id)
    }

    private func requeueTitleGenerationAfterConcurrentEdit(_ id: UUID) {
        if titleGenerationMeetingID == id {
            if !pendingTitleIDs.contains(id) {
                pendingTitleIDs.append(id)
            }
        } else {
            enqueueTitleGeneration(id)
            scheduleNextTitleGeneration()
        }
    }

    private func cancelTitleGeneration(for id: UUID) {
        pendingTitleIDs.removeAll { $0 == id }
        guard titleGenerationMeetingID == id, let task = titleGenerationTask else { return }
        titleGenerationMeetingID = nil
        task.cancel()
        scheduleNextTitleGeneration()
    }

    private func scheduleNextTitleGeneration() {
        if let active = titleGenerationTask {
            Task { @MainActor [weak self] in
                await active.value
                self?.runNextTitleGeneration()
            }
        } else {
            runNextTitleGeneration()
        }
    }

    private func requeueAndCancelActiveTitleGeneration() {
        guard let task = titleGenerationTask else { return }
        if let id = titleGenerationMeetingID,
           !pendingTitleIDs.contains(id),
           meetings.contains(where: { $0.id == id && $0.deletedAt == nil && $0.needsGeneratedTitle }) {
            pendingTitleIDs.insert(id, at: 0)
        }
        task.cancel()
    }

    private func cancelTitleGenerationAndWait(requeue: Bool) async {
        guard let task = titleGenerationTask else { return }
        if requeue {
            requeueAndCancelActiveTitleGeneration()
        } else {
            task.cancel()
        }
        await task.value
    }

    private func runNextTitleGeneration() {
        guard titleGenerationTask == nil, processingID == nil, pending.isEmpty, !recording, !starting, !demo else { return }
        var nextID: UUID?
        while !pendingTitleIDs.isEmpty {
            let candidate = pendingTitleIDs.removeFirst()
            if let meeting = meetings.first(where: { $0.id == candidate }),
               meeting.deletedAt == nil,
               meeting.needsGeneratedTitle {
                nextID = candidate
                break
            }
        }
        guard let id = nextID else { return }
        cancelAudioArchive()
        let token = UUID()
        titleGenerationToken = token
        titleGenerationMeetingID = id
        titleGenerationTask = Task(priority: .background) { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.titleGenerationToken == token {
                    self.titleGenerationTask = nil
                    self.titleGenerationMeetingID = nil
                }
                if !Task.isCancelled {
                    self.runNextTitleGeneration()
                }
                if self.titleGenerationTask == nil && self.pendingTitleIDs.isEmpty {
                    self.runAudioArchive()
                }
            }
            await self.nameCompletedMeeting(id)
        }
    }

    /// Failure here never changes the successful transcription's status or text.
    func nameCompletedMeeting(_ id: UUID, exportOnCompletion: Bool = false) async {
        var needsExport = exportOnCompletion
        defer {
            if needsExport, !demo, let meeting = try? library.read(id), meeting.status == .ready, meeting.deletedAt == nil {
                exportIfConfigured(meeting)
            }
        }
        do {
            try Task.checkCancellation()
            guard !demo else { return }
            let snapshot = try library.read(id)
            guard snapshot.deletedAt == nil, snapshot.needsGeneratedTitle else { return }
            let title: String?
#if PISA_TESTS
            if let titleGeneratorOverride {
                title = try await titleGeneratorOverride(id, snapshot.segments)
            } else {
                title = try await titleModel.title(for: snapshot.segments, root: library.root.appendingPathComponent("Models"), language: snapshot.language, memoryPolicy: memoryPolicy) { _ in }
            }
#else
            title = try await titleModel.title(for: snapshot.segments, root: library.root.appendingPathComponent("Models"), language: snapshot.language, memoryPolicy: memoryPolicy) { _ in }
#endif
            try Task.checkCancellation()
            guard !demo else { return }
            let expectedSegmentTexts = snapshot.segments.map(\.text)
            if let title,
               let updated = try library.applyGeneratedTitle(
                   title,
                   to: id,
                   expectedSegmentTexts: expectedSegmentTexts
               ) {
                upsert(updated); needsExport = true
            } else if let latest = (try? library.read(id)) ?? meetings.first(where: { $0.id == id }),
                      latest.status == .ready,
                      latest.deletedAt == nil,
                      latest.needsGeneratedTitle,
                      !latest.segments.isEmpty,
                      latest.segments.map(\.text) != expectedSegmentTexts {
                requeueTitleGenerationAfterConcurrentEdit(id)
            }
        } catch {
            if !(error is CancellationError), !Task.isCancelled {
                message = Lfmt("Расшифровка сохранена. Не удалось придумать название: %@", error.localizedDescription)
            }
        }
    }
    func stopPlayback() {
        savedAudioPlayer.pause()
        stopPreviewPlayback()
    }
    private func stopPreviewPlayback() {
        player?.stop(); playingSegmentID = nil; playbackTimer?.invalidate(); playbackTimer = nil
    }
    func play(_ segment: TranscriptSegment, in meeting: Meeting) {
        if !startPlayback(segment, in: meeting, toggle: true) { message = L("Аудио этого фрагмента недоступно") }
        else if playingSegmentID == segment.id { Analytics.feature(.segmentPlayed) }
    }
    @discardableResult
    private func startPlayback(_ segment: TranscriptSegment, in meeting: Meeting, toggle: Bool, normalizePreview: Bool = false) -> Bool {
        guard !demo, !recording else { stopPlayback(); return false }
        if toggle && playingSegmentID == segment.id { stopPlayback(); return true }
        let name = segment.audioFile ?? meeting.audioFiles.first { segment.speaker == "Я" ? $0.contains("-mic.") : $0.contains("-remote.") } ?? meeting.audioFiles.first
        guard let name, meeting.audioFiles.contains(name), let url = try? library.audioURL(name),
              SavedVoiceAudio.isRegularAudio(url, in: library.audioDirectory),
              let candidate = try? AVAudioPlayer(contentsOf: url) else { stopPlayback(); return false }
        let offset = meeting.audioOffsets[name] ?? 0
        let start = segment.start - offset, end = segment.end - offset
        guard offset.isFinite, start.isFinite, end.isFinite, end > start, end > 0,
              start < candidate.duration, candidate.duration > 0 else { stopPlayback(); return false }
        if !toggle && playingSegmentID == segment.id && player?.isPlaying == true { return true }
        stopPlayback()
        let clipStart = max(0, start), clipEnd = min(end, candidate.duration)
        if normalizePreview,
           let data = try? AudioPreview.normalizedData(from: url, start: clipStart, end: clipEnd),
           let preview = try? AVAudioPlayer(data: data, fileTypeHint: AVFileType.caf.rawValue),
           preview.play() {
            player = preview
            playbackEnd = preview.duration
        } else {
            candidate.currentTime = clipStart
            guard candidate.play() else { return false }
            player = candidate
            playbackEnd = clipEnd
        }
        playingSegmentID = segment.id
        schedulePlaybackStop()
        return true
    }
    private func schedulePlaybackStop() {
        playbackTimer?.invalidate()
        playbackTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self, self.playbackTimer === timer else { return }
                if self.player?.isPlaying != true || (self.player?.currentTime ?? 0) >= self.playbackEnd {
                    self.stopPreviewPlayback()
                }
            }
        }
    }
    func preview(_ segment: TranscriptSegment, in meeting: Meeting) {
        var clip = segment
        clip.end = min(clip.end, clip.start + 8)
        if !startPlayback(clip, in: meeting, toggle: true, normalizePreview: true) {
            message = L("Аудио этого фрагмента недоступно")
        }
    }
    func playExample(_ example: VoiceExample) {
        guard !recording else { return }
        if playingSegmentID == example.id { stopPlayback(); return }
        guard example.file == URL(fileURLWithPath: example.file).lastPathComponent else { return }
        do {
            let candidate = try AVAudioPlayer(contentsOf: library.root.appendingPathComponent("VoiceSamples").appendingPathComponent(example.file))
            stopPlayback()
            player = candidate
            playbackEnd = candidate.duration; candidate.play(); playingSegmentID = example.id; schedulePlaybackStop()
        } catch { message = L("Образец голоса недоступен") }
    }
    func voiceSample(for segmentID: UUID, in meeting: Meeting) -> TranscriptSegment? {
        guard let sample = meeting.segments.first(where: { $0.id == segmentID }),
              sample.start.isFinite, sample.end.isFinite, sample.start >= 0, sample.end > sample.start,
              !sample.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let filename = sample.audioFile ?? meeting.audioFiles.first(where: {
                  sample.speaker == "Я" ? $0.contains("-mic.") : $0.contains("-remote.")
              }) ?? meeting.audioFiles.first,
              meeting.audioFiles.contains(filename) else { return nil }
        let offset = meeting.audioOffsets[filename] ?? 0
        guard offset.isFinite, min(sample.end, sample.start + 8) - max(sample.start, offset) >= 2,
              let url = try? library.audioURL(filename),
              SavedVoiceAudio.isRegularAudio(url, in: library.audioDirectory),
              let file = try? AVAudioFile(forReading: url) else { return nil }
        let duration = Double(file.length) / file.processingFormat.sampleRate
        return automaticVoiceSample(for: segmentID, in: meeting, audioDurations: [filename: duration])
    }
    func assignVoice(meetingID: UUID, segmentID: UUID, name: String, allMatching: Bool, remember: Bool,
                     extractEmbedding: (@Sendable ([Float]) throws -> [Float]?)? = nil) async throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try Task.checkCancellation()
        guard !clean.isEmpty else { throw PisaError.message(L("Введите имя участника")) }
        guard let m = meetings.first(where: { $0.id == meetingID }), canModify(m),
              let sample = m.segments.first(where: { $0.id == segmentID }) else {
            throw PisaError.message(L("Фрагмент недоступен. Выберите другую реплику."))
        }
        if remember { try validateSavedVoiceName(clean) }
        func applyingName(to original: Meeting) -> Meeting {
            var meeting = original
            for index in meeting.segments.indices
                where meeting.segments[index].id == segmentID || (allMatching && meeting.segments[index].speaker == sample.speaker) {
                // Preserve the original track when a microphone label is renamed.
                if meeting.segments[index].audioFile == nil {
                    meeting.segments[index].audioFile = meeting.audioFiles.first {
                        meeting.segments[index].speaker == "Я" ? $0.contains("-mic.") : $0.contains("-remote.")
                    } ?? meeting.audioFiles.first
                }
                meeting.segments[index].speaker = clean
            }
            return meeting
        }
        let request = UUID()
        voiceAssignmentRequests[meetingID] = request
        defer { if voiceAssignmentRequests[meetingID] == request { voiceAssignmentRequests[meetingID] = nil } }
        guard remember else {
            try saveMeetingUpdate(applyingName(to: m))
            Analytics.voiceAssigned(remembered: false, allMatching: allMatching)
            return
        }

        guard let automatic = voiceSample(for: sample.id, in: m), let filename = automatic.audioFile else {
            throw PisaError.message(L("В выбранной реплике нет 2 секунд доступного аудио без отмеченных наложений"))
        }
        let profileID = voiceProfiles.first(where: { $0.name == clean })?.id
        let source = try library.audioURL(filename)
        let offset = m.audioOffsets[filename] ?? 0
        let model = speakerEmbeddingModel
        let knownProfiles = voiceProfiles
        let clipName = UUID().uuidString + ".caf"
        let destination = library.root.appendingPathComponent("VoiceSamples").appendingPathComponent(clipName)
        var saved = false
        defer { if !saved { try? FileManager.default.removeItem(at: destination) } }
        let task = Task.detached(priority: .userInitiated) {
            try SavedVoiceAudio.saveSample(source: source, start: automatic.start - offset, end: automatic.end - offset,
                                          destination: destination, model: model, extractEmbedding: extractEmbedding,
                                          profiles: knownProfiles, name: clean)
        }
        let embedding = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        guard voiceAssignmentRequests[meetingID] == request else { throw CancellationError() }
        guard let latest = meetings.first(where: { $0.id == meetingID }), canModify(latest, allowActiveVoiceAssignment: true),
              latest.deletedAt == m.deletedAt, latest.segments == m.segments,
              latest.audioFiles == m.audioFiles, latest.audioOffsets == m.audioOffsets,
              voiceProfiles == knownProfiles,
              profileID == nil || voiceProfiles.contains(where: { $0.id == profileID && $0.name == clean }) else {
            throw PisaError.message(L("Запись или голос изменились. Выберите фрагмент заново"))
        }
        let example = VoiceExample(file: clipName, meetingID: meetingID, segmentID: sample.id, embedding: embedding)
            .withCurrentEmbedding(embedding)
        let speakerBySegmentID = Dictionary(
            latest.segments
                .filter { $0.id == segmentID || (allMatching && $0.speaker == sample.speaker) }
                .map { ($0.id, clean) },
            uniquingKeysWith: { _, latest in latest }
        )
        let profiles = voiceProfilesAdding(example, name: clean)
        try saveVoiceChanges(
            [SegmentSpeakerPatch(meetingID: meetingID, speakerBySegmentID: speakerBySegmentID, preserveAudioTrackOnRoleChange: true)],
            profiles: profiles
        )
        saved = true
        Analytics.voiceAssigned(remembered: true, allMatching: allMatching)
    }
    private var speakerEmbeddingModel: URL {
        library.root.appendingPathComponent("Models/Speakers/titanet.onnx")
    }
    private func refreshSavedVoiceEmbeddings() async {
        let examples = voiceProfiles.flatMap { $0.examples ?? [] }.filter(\.needsEmbeddingRefresh)
        let model = speakerEmbeddingModel
        guard !examples.isEmpty, !Task.isCancelled, FileManager.default.fileExists(atPath: model.path) else { return }
        let folder = library.root.appendingPathComponent("VoiceSamples", isDirectory: true)
        let snapshot = voiceProfiles
        let task = Task.detached(priority: .utility) { SavedVoiceAudio.refreshedExamples(snapshot, folder: folder, model: model) }
        let refreshed = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled, !refreshed.isEmpty, voiceProfiles == snapshot else { return }
        var profiles = voiceProfiles
        var changed = false
        for index in profiles.indices where profiles[index].refreshExampleEmbeddings(refreshed) { changed = true }
        guard changed else { return }
        do { try saveVoiceProfiles(profiles) }
        catch { Self.transcriptionLog.error("Could not refresh voice embeddings: \(error.localizedDescription)") }
    }
    private func voiceProfilesAdding(_ example: VoiceExample, name: String) -> [VoiceProfile] {
        var profiles = voiceProfiles
        let destinationID = profiles.first(where: { $0.name == name })?.id
        // A clip belongs to the voice it was most recently assigned to.
        for index in profiles.indices.reversed() {
            let examples = profiles[index].examples ?? []
            let retained = examples.filter { $0.meetingID != example.meetingID || $0.segmentID != example.segmentID }
            guard retained.count != examples.count else { continue }
            replaceVoiceExamples(in: &profiles[index], with: retained)
            if profiles[index].id != destinationID, retained.isEmpty, profiles[index].samples.isEmpty {
                profiles.remove(at: index)
            }
        }
        let index: Int
        if let existing = profiles.firstIndex(where: { $0.id == destinationID }) {
            index = existing
        } else {
            index = profiles.count
            profiles.append(VoiceProfile(name: name, samples: []))
        }
        profiles[index].samples.append(example.embedding)
        profiles[index].examples = (profiles[index].examples ?? []) + [example]
        return profiles
    }

    func cancelProcessing(for id: UUID) {
        guard processingID == id, recordingMeetingID != id, !isStoppingProcessing else { return }
        let task = processingTask ?? liveTask
        isStoppingProcessing = true
        // Cancellation handlers may run synchronously on the caller's thread.
        if let task {
            Task.detached(priority: .userInitiated) { task.cancel() }
        }
    }

    func activeQuitBlocker() -> QuitBlocker? {
        QuitBlocker.evaluate(
            recording: recording,
            starting: starting,
            recordingMeetingID: recordingMeetingID,
            savingMeetingID: savingMeetingID,
            processingID: processingID,
            isStoppingProcessing: isStoppingProcessing,
            meetingTitle: { id in meetings.first(where: { $0.id == id })?.title },
            meetingStatus: { id in meetings.first(where: { $0.id == id })?.status }
        )
    }

    private func clearStaleQuitBlocker() {
        switch quitBlocker {
        case .recording where !recording:
            quitBlocker = nil
        case .saving where recording || !starting:
            quitBlocker = nil
        case .processing(let id, _, _) where processingID != id:
            quitBlocker = nil
        default:
            break
        }
    }

    func presentQuitBlocker(_ blocker: QuitBlocker) {
        quitBlocker = blocker
    }

    func clearQuitBlockerPresentation() {
        quitBlocker = nil
    }

    func dismissQuitBlocker() {
        stopAndQuitTask?.cancel()
        stopAndQuitTask = nil
        quitBlocker = nil
    }

    func consumeForceTerminateAuthorization() -> Bool {
        let authorized = allowForceTerminate
        allowForceTerminate = false
        return authorized
    }

    func forceTerminateNow() {
        stopAndQuitTask?.cancel()
        stopAndQuitTask = nil
        quitBlocker = nil
        allowForceTerminate = true
        NSApp.terminate(nil)
    }

    func stopProcessingAndTerminate(for id: UUID) {
        quitBlocker = nil
        pending.removeAll()
        cancelProcessing(for: id)
        stopAndQuitTask?.cancel()
        stopAndQuitTask = Task { @MainActor [weak self] in
            let deadline = ContinuousClock.now + .milliseconds(2500)
            while let self, !Task.isCancelled {
                if self.activeQuitBlocker() == nil {
                    self.stopAndQuitTask = nil
                    NSApp.terminate(nil)
                    return
                }
                if self.processingID != id || ContinuousClock.now >= deadline {
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, !Task.isCancelled else { return }
            self.stopAndQuitTask = nil
            if self.activeQuitBlocker() == nil {
                NSApp.terminate(nil)
            } else {
                self.quitBlocker = self.activeQuitBlocker()
            }
        }
    }

    func isMeetingVisibleInCurrentScope(_ id: UUID) -> Bool {
        selection == id && filtered.contains(where: { $0.id == id })
    }

    func revealMeeting(_ id: UUID) {
        dismissQuitBlocker()
        guard let meeting = meetings.first(where: { $0.id == id }) else { return }
        showingTrash = (meeting.deletedAt != nil)
        folderFilter = nil
        unfiledOnly = false
        search = ""
        select(id)
        revealMeetingID = id
        revealMeetingToken = UUID()
    }

    func cancelBackgroundMaintenance() {
        titleGenerationToken = UUID()
        titleGenerationTask?.cancel()
        titleGenerationTask = nil
        titleGenerationMeetingID = nil
        cancelAudioArchive()
        dismissQuitBlocker()
    }
    func canReviewTerms(_ meeting: Meeting) -> Bool {
        meeting.status == .ready && meeting.liveCommittedUntil == nil && meeting.deletedAt == nil &&
            !meeting.segments.isEmpty && canModify(meeting)
    }
    func replaceTerms(_ occurrences: [TermOccurrence], with replacement: String, meetingID: UUID) throws {
        guard var meeting = meetings.first(where: { $0.id == meetingID }), canReviewTerms(meeting),
              let updated = TranscriptTerms.replacing(occurrences, with: replacement, in: meeting.segments) else {
            throw PisaError.message(L("Не удалось применить замену. Проверьте написание и найдите термин заново"))
        }
        var before: [UUID: String] = [:]
        var after: [UUID: String] = [:]
        for (original, edited) in zip(meeting.segments, updated) where original.text != edited.text {
            before[original.id] = original.text
            after[original.id] = edited.text
        }
        guard !before.isEmpty else { return }
        meeting.segments = updated
        try library.save(meeting)
        var previousHints: [String: [String]]?
        if !demo {
            let observed = Array(Set(occurrences.map(\.text)))
            let updatedHints = LearnedTermHints.recording(
                observed: observed,
                as: replacement,
                vocabulary: preferences.vocabulary,
                in: preferences.learnedTermHints
            )
            if updatedHints != preferences.learnedTermHints {
                previousHints = preferences.learnedTermHints
                var updatedPreferences = preferences
                updatedPreferences.learnedTermHints = updatedHints
                if (try? library.savePreferences(updatedPreferences)) != nil {
                    preferences = updatedPreferences
                } else {
                    previousHints = nil
                }
            }
        }
        termReplacementUndo[meetingID] = (before, after, previousHints)
        upsert(meeting)
        Analytics.feature(.termsReplaced)
        exportIfConfigured(meeting)
    }
    func recordLearnedTermHint(observed: [String], as term: String) {
        guard !demo, !observed.isEmpty else { return }
        let updatedHints = LearnedTermHints.recording(
            observed: observed,
            as: term,
            vocabulary: preferences.vocabulary,
            in: preferences.learnedTermHints
        )
        guard updatedHints != preferences.learnedTermHints else { return }
        var updatedPreferences = preferences
        updatedPreferences.learnedTermHints = updatedHints
        if (try? library.savePreferences(updatedPreferences)) != nil {
            preferences = updatedPreferences
        }
    }
    func canUndoTermReplacement(meetingID: UUID) -> Bool {
        guard let undo = termReplacementUndo[meetingID],
              let meeting = meetings.first(where: { $0.id == meetingID }), canReviewTerms(meeting) else { return false }
        return meeting.segments.filter { undo.after[$0.id] == $0.text }.count == undo.after.count
    }
    func undoTermReplacement(meetingID: UUID) throws {
        guard canUndoTermReplacement(meetingID: meetingID), let undo = termReplacementUndo[meetingID],
              var meeting = meetings.first(where: { $0.id == meetingID }) else {
            throw PisaError.message(L("Расшифровка изменилась. Последнюю замену уже нельзя отменить"))
        }
        for index in meeting.segments.indices {
            if let original = undo.before[meeting.segments[index].id] { meeting.segments[index].text = original }
        }
        try library.save(meeting)
        if !demo, let previousHints = undo.previousHints {
            var updatedPreferences = preferences
            updatedPreferences.learnedTermHints = previousHints
            if (try? library.savePreferences(updatedPreferences)) != nil {
                preferences = updatedPreferences
            }
        }
        termReplacementUndo[meetingID] = nil
        upsert(meeting)
        exportIfConfigured(meeting)
    }
    func addRecognitionTerm(_ term: String) throws {
        guard !demo else { return }
        var updated = preferences
        updated.vocabulary = TranscriptTerms.adding(term, to: preferences.vocabulary)
        guard updated.vocabulary != preferences.vocabulary else {
            throw PisaError.message(L("Введите один новый термин без запятых и точек с запятой"))
        }
        try library.savePreferences(updated)
        preferences = updated
        Analytics.dictionaryTermAdded(source: .termReview)
    }
    private func preservingAudioFiles(in value: Meeting) -> Meeting {
        var meeting = value
        if let previous = meetings.first(where: { $0.id == meeting.id }) {
            meeting.audioArchive = previous.audioArchive
            let originals = Dictionary(previous.segments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for i in meeting.segments.indices where meeting.segments[i].audioFile == nil {
                let original = originals[meeting.segments[i].id] ?? meeting.segments[i]
                meeting.segments[i].audioFile = original.audioFile ?? meeting.audioFiles.first { original.speaker == "Я" ? $0.contains("-mic.") : $0.contains("-remote.") } ?? meeting.audioFiles.first
            }
        }
        return meeting
    }
    @discardableResult
    func update(_ value: Meeting) -> Bool {
        invalidateAudioStatus(for: value.id)
        guard !demo else { upsert(preservingAudioFiles(in: value)); return false }
        do {
            try saveMeetingUpdate(value)
            return true
        } catch { message = error.localizedDescription; return false }
    }
    private func saveMeetingUpdate(_ value: Meeting) throws {
        let meeting = preservingAudioFiles(in: value)
        try library.save(meeting)
        upsert(meeting)
        if meeting.status == .ready { exportIfConfigured(meeting) }
    }
    @discardableResult
    func editSegmentText(_ text: String, from original: TranscriptSegment, meetingID: UUID) -> Bool {
        guard text != original.text,
              var meeting = meetings.first(where: { $0.id == meetingID }),
              canModify(meeting),
              let index = meeting.segments.firstIndex(where: { $0.id == original.id }),
              meeting.segments[index].text == original.text else { return false }
        meeting.segments[index].text = text
        invalidateAudioStatus(for: meetingID)
        do {
            try saveMeetingUpdate(meeting)
            Analytics.feature(.transcriptEdited)
            return true
        } catch {
            // The editor keeps its draft and presents the error inline.
            return false
        }
    }
    func renameVoice(_ id: UUID, to name: String) throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw PisaError.message(L("Введите имя")) }
        try validateSavedVoiceName(clean)
        guard let index = voiceProfiles.firstIndex(where: { $0.id == id }) else { throw PisaError.message(L("Голос уже удалён")) }
        guard !voiceProfiles.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(clean) == .orderedSame }) else {
            throw PisaError.message(L("Голос с таким именем уже сохранён. Укажите другое имя"))
        }
        let profile = voiceProfiles[index]
        guard profile.name != clean else { return }
        var updated = voiceProfiles
        updated[index].name = clean
        updated[index].requestIdentityRevalidation()
        try saveVoiceNameChange(from: profile, to: clean, profiles: updated)
        if !demo { Analytics.voiceManaged(.rename) }
    }
    func mergeVoice(_ sourceID: UUID, into targetID: UUID) throws {
        try mergeVoices([sourceID], into: targetID)
    }
    func mergeVoices(_ sourceIDs: [UUID], into targetID: UUID) throws {
        var seen: Set<UUID> = [targetID]
        let uniqueSourceIDs = sourceIDs.filter { seen.insert($0).inserted }
        guard !uniqueSourceIDs.isEmpty else { throw PisaError.message(L("Выберите другой голос")) }
        guard let targetIndex = voiceProfiles.firstIndex(where: { $0.id == targetID }) else {
            throw PisaError.message(L("Один из выбранных голосов уже удалён"))
        }
        let sources = try uniqueSourceIDs.map { id -> VoiceProfile in
            guard let source = voiceProfiles.first(where: { $0.id == id }) else {
                throw PisaError.message(L("Один из выбранных голосов уже удалён"))
            }
            return source
        }
        var updated = voiceProfiles
        var merged = updated[targetIndex]
        try validateSavedVoiceName(merged.name)
        var unpaired = unpairedVoiceSamples(in: merged)
        var examples = merged.examples ?? []
        for source in sources {
            unpaired += unpairedVoiceSamples(in: source)
            examples += source.examples ?? []
        }
        merged.samples = unpaired + examples.map(\.embedding)
        if !examples.isEmpty { merged.examples = examples }
        merged.requestIdentityRevalidation()
        updated[targetIndex] = merged
        let removedIDs = Set(uniqueSourceIDs)
        updated.removeAll { removedIDs.contains($0.id) }
        try saveVoiceNameChanges(from: sources, to: merged.name, profiles: updated)
        if !demo { Analytics.voiceManaged(.merge) }
    }
    func willRemoveProfileAfterMovingExample(_ exampleID: UUID, from profile: VoiceProfile) -> Bool {
        let remaining = (profile.examples ?? []).filter { $0.id != exampleID }
        return remaining.isEmpty && unpairedVoiceSamples(in: profile).isEmpty
    }
    func moveVoiceExample(_ exampleID: UUID, from sourceID: UUID, to targetID: UUID) throws {
        guard sourceID != targetID else { throw PisaError.message(L("Выберите другого человека")) }
        guard let sourceIndex = voiceProfiles.firstIndex(where: { $0.id == sourceID }),
              let targetIndex = voiceProfiles.firstIndex(where: { $0.id == targetID }),
              let sourceExamples = voiceProfiles[sourceIndex].examples,
              var moved = sourceExamples.first(where: { $0.id == exampleID }) else {
            throw PisaError.message(L("Образец уже перемещён или удалён"))
        }
        let source = voiceProfiles[sourceIndex]
        let target = voiceProfiles[targetIndex]
        try validateSavedVoiceName(target.name)
        if moved.exclusionReason == .identityConflict {
            moved.excludedFromRecognition = nil
            moved.exclusionReason = nil
            moved.embeddingRevision = nil
        }
        var updated = voiceProfiles
        replaceVoiceExamples(in: &updated[targetIndex], with: (updated[targetIndex].examples ?? []) + [moved])
        updated[targetIndex].requestIdentityRevalidation()
        let remaining = sourceExamples.filter { $0.id != exampleID }
        let unpairedSource = unpairedVoiceSamples(in: updated[sourceIndex])
        if remaining.isEmpty && unpairedSource.isEmpty {
            updated.remove(at: sourceIndex)
        } else {
            replaceVoiceExamples(in: &updated[sourceIndex], with: remaining)
            updated[sourceIndex].requestIdentityRevalidation()
        }
        let changes = try transcriptChangesMovingExample(moved, from: source.name, to: target.name)
        try saveVoiceChanges(changes, profiles: updated)
        if !demo { Analytics.voiceManaged(.moveSample) }
    }
    @discardableResult
    func moveVoiceExample(_ exampleID: UUID, from sourceID: UUID, toNewProfileNamed name: String) throws -> UUID {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw PisaError.message(L("Введите имя")) }
        try validateSavedVoiceName(clean)
        if let existing = voiceProfiles.first(where: { $0.name.localizedCaseInsensitiveCompare(clean) == .orderedSame }) {
            try moveVoiceExample(exampleID, from: sourceID, to: existing.id)
            return existing.id
        }
        guard let sourceIndex = voiceProfiles.firstIndex(where: { $0.id == sourceID }),
              let sourceExamples = voiceProfiles[sourceIndex].examples,
              var moved = sourceExamples.first(where: { $0.id == exampleID }) else {
            throw PisaError.message(L("Образец уже перемещён или удалён"))
        }
        let source = voiceProfiles[sourceIndex]
        if moved.exclusionReason == .identityConflict {
            moved.excludedFromRecognition = nil
            moved.exclusionReason = nil
            moved.embeddingRevision = nil
        }
        var created = VoiceProfile(name: clean, samples: [moved.embedding])
        created.examples = [moved]
        var updated = voiceProfiles
        let remaining = sourceExamples.filter { $0.id != exampleID }
        let unpairedSource = unpairedVoiceSamples(in: updated[sourceIndex])
        if remaining.isEmpty && unpairedSource.isEmpty {
            updated.remove(at: sourceIndex)
        } else {
            replaceVoiceExamples(in: &updated[sourceIndex], with: remaining)
            updated[sourceIndex].requestIdentityRevalidation()
        }
        updated.append(created)
        let changes = try transcriptChangesMovingExample(moved, from: source.name, to: clean)
        try saveVoiceChanges(changes, profiles: updated)
        if !demo { Analytics.voiceManaged(.moveSample) }
        return created.id
    }
    private struct SegmentSpeakerPatch {
        let meetingID: UUID
        let speakerBySegmentID: [UUID: String]
        let preserveAudioTrackOnRoleChange: Bool
    }
    private func transcriptChangesMovingExample(_ example: VoiceExample, from oldName: String, to newName: String) throws -> [SegmentSpeakerPatch] {
        guard oldName != newName, !purgingMeetingIDs.contains(example.meetingID) else { return [] }
        guard let original = try? library.read(example.meetingID),
              original.segments.contains(where: { $0.id == example.segmentID && $0.speaker == oldName }) else {
            return []
        }
        return [
            SegmentSpeakerPatch(
                meetingID: example.meetingID,
                speakerBySegmentID: [example.segmentID: newName],
                preserveAudioTrackOnRoleChange: false
            )
        ]
    }
    private func validateSavedVoiceName(_ name: String) throws {
        guard !isAutomaticSpeakerName(name) else {
            throw PisaError.message(L("Укажите имя участника для сохранённого голоса"))
        }
    }
    private func saveVoiceNameChange(from profile: VoiceProfile, to newName: String, profiles: [VoiceProfile]) throws {
        try saveVoiceNameChanges(from: [profile], to: newName, profiles: profiles)
    }
    private func saveVoiceNameChanges(from sourceProfiles: [VoiceProfile], to newName: String, profiles: [VoiceProfile]) throws {
        let renamedSources = sourceProfiles.filter { $0.name != newName }
        guard !renamedSources.isEmpty else {
            try saveVoiceProfiles(profiles)
            return
        }
        let needsMatcher = renamedSources.contains { $0.name == "Я" || isAutomaticSpeakerName($0.name) }
        let matcher = needsMatcher ? VoiceMatcher(profiles: voiceProfiles) : nil
        let sourceByName = Dictionary(grouping: renamedSources, by: \.name)
        let patches = try library.all(includeDeleted: true).compactMap { original -> SegmentSpeakerPatch? in
            guard !purgingMeetingIDs.contains(original.id) else { return nil }
            var speakerBySegmentID: [UUID: String] = [:]
            for segment in original.segments {
                let oldName = segment.speaker
                guard let matchingProfiles = sourceByName[oldName] else { continue }
                let isDefaultLabel = oldName == "Я" || isAutomaticSpeakerName(oldName)
                let sampleIDs = Set(matchingProfiles.flatMap { $0.examples ?? [] }
                    .filter { $0.meetingID == original.id }
                    .map(\.segmentID))
                if isDefaultLabel && !sampleIDs.contains(segment.id) {
                    // Generic labels are shared by unrelated voices.
                    let isRemote = segment.audioFile.map { !$0.contains("-mic.") } ?? false
                    guard oldName != "Я" || isRemote, let embedding = segment.embedding,
                          matcher?.identify(embedding) == oldName else { continue }
                }
                speakerBySegmentID[segment.id] = newName
            }
            guard !speakerBySegmentID.isEmpty else { return nil }
            return SegmentSpeakerPatch(
                meetingID: original.id,
                speakerBySegmentID: speakerBySegmentID,
                preserveAudioTrackOnRoleChange: true
            )
        }
        try saveVoiceChanges(patches, profiles: profiles)
    }
    private func saveVoiceChanges(_ patches: [SegmentSpeakerPatch], profiles: [VoiceProfile]) throws {
        var applied: [(meetingID: UUID, previousSpeakers: [UUID: String])] = []
        var updatedMeetings: [Meeting] = []
        do {
            for patch in patches {
                guard !purgingMeetingIDs.contains(patch.meetingID) else { continue }
                guard let result = try library.updateSegmentSpeakers(
                    in: patch.meetingID,
                    speakerBySegmentID: patch.speakerBySegmentID,
                    preserveMissingAudioTrackOnSpeakerRoleChange: patch.preserveAudioTrackOnRoleChange
                ) else { continue }
                applied.append((meetingID: patch.meetingID, previousSpeakers: result.previousSpeakers))
                updatedMeetings.append(result.updated)
            }
            try saveVoiceProfiles(profiles)
        } catch {
            var rollbackFailed = false
            for entry in applied.reversed() {
                do {
                    _ = try library.updateSegmentSpeakers(
                        in: entry.meetingID,
                        speakerBySegmentID: entry.previousSpeakers
                    )
                } catch {
                    rollbackFailed = true
                }
            }
            if rollbackFailed {
                throw PisaError.message(L("Не удалось сохранить изменение и восстановить все прежние подписи. Проверьте доступ к библиотеке и повторите действие."))
            }
            throw error
        }
        if !demo {
            var needsSearchRefresh = false
            var exportedMeetings: [Meeting] = []
            for updated in updatedMeetings {
                guard !purgingMeetingIDs.contains(updated.id),
                      let index = meetings.firstIndex(where: { $0.id == updated.id }) else {
                    continue
                }
                let updatedSegmentsByID = Dictionary(
                    updated.segments.map { ($0.id, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                let audioChanged = meetings[index].audioFiles != updated.audioFiles || meetings[index].audioOffsets != updated.audioOffsets
                mergeSpeakerAndAudioState(from: updated, segmentsByID: updatedSegmentsByID, into: &meetings[index])
                if var active = activeMeeting, active.id == updated.id {
                    mergeSpeakerAndAudioState(from: updated, segmentsByID: updatedSegmentsByID, into: &active)
                    activeMeeting = active
                }
                if audioChanged {
                    invalidateAudioStatus(for: meetings[index].id)
                }
                searchIndex.upsert(meetings[index])
                needsSearchRefresh = true
                if meetings[index].status == .ready { exportedMeetings.append(meetings[index]) }
            }
            if needsSearchRefresh, !search.isEmpty {
                refreshSearch()
            }
            for meeting in exportedMeetings {
                exportIfConfigured(meeting)
            }
        }
    }
    private func mergeSpeakerAndAudioState(
        from updated: Meeting,
        segmentsByID: [UUID: TranscriptSegment],
        into target: inout Meeting
    ) {
        for segIndex in target.segments.indices {
            if let savedSegment = segmentsByID[target.segments[segIndex].id] {
                target.segments[segIndex].speaker = savedSegment.speaker
                target.segments[segIndex].audioFile = savedSegment.audioFile
            }
        }
        target.audioFiles = updated.audioFiles
        target.audioOffsets = updated.audioOffsets
        target.interruptedBatchProgress = updated.interruptedBatchProgress
    }
    func removeVoiceExample(_ exampleID: UUID, from profileID: UUID) throws {
        guard let index = voiceProfiles.firstIndex(where: { $0.id == profileID }),
              let examples = voiceProfiles[index].examples,
              examples.contains(where: { $0.id == exampleID }) else {
            throw PisaError.message(L("Образец уже удалён"))
        }
        let retained = examples.filter { $0.id != exampleID }
        guard !retained.isEmpty else {
            throw PisaError.message(L("Последний образец можно удалить вместе с голосом"))
        }
        var updated = voiceProfiles
        replaceVoiceExamples(in: &updated[index], with: retained)
        try saveVoiceProfiles(updated)
        if !demo { Analytics.voiceManaged(.removeSample) }
    }
    private func replaceVoiceExamples(in profile: inout VoiceProfile, with examples: [VoiceExample]) {
        profile.samples = unpairedVoiceSamples(in: profile) + examples.map(\.embedding)
        profile.examples = examples
    }
    private func unpairedVoiceSamples(in profile: VoiceProfile) -> [[Float]] {
        // Older profiles may have embeddings without audio, or fewer embeddings than clips.
        var unpairedSamples = profile.samples
        for example in profile.examples ?? [] {
            if let index = unpairedSamples.firstIndex(of: example.embedding) {
                unpairedSamples.remove(at: index)
            }
        }
        return unpairedSamples
    }
    func forgetVoice(_ id: UUID) throws {
        guard voiceProfiles.contains(where: { $0.id == id }) else { return }
        try saveVoiceProfiles(voiceProfiles.filter { $0.id != id })
        if !demo { Analytics.voiceManaged(.forget) }
    }
    private func saveVoiceProfiles(_ profiles: [VoiceProfile]) throws {
        try library.saveVoices(profiles)
        let previous = voiceProfiles
        if let playingSegmentID,
           previous.contains(where: { $0.examples?.contains(where: { $0.id == playingSegmentID }) == true }),
           !profiles.contains(where: { $0.examples?.contains(where: { $0.id == playingSegmentID }) == true }) {
            stopPlayback()
        }
        voiceProfiles = profiles
        cleanupVoiceExamples(previous: previous, current: profiles)
    }
    private func cleanupVoiceExamples(previous: [VoiceProfile], current: [VoiceProfile]) {
        let retained = Set(current.flatMap { $0.examples ?? [] }.map(\.file))
        let voiceSamplesDirectory = library.root.appendingPathComponent("VoiceSamples", isDirectory: true)
        guard MeetingLibrary.isSafeDirectory(voiceSamplesDirectory) else { return }
        for example in previous.flatMap({ $0.examples ?? [] }) where !retained.contains(example.file) {
            guard MeetingLibrary.isValidStoredFileName(example.file) else { continue }
            let url = voiceSamplesDirectory.appendingPathComponent(example.file)
            guard MeetingLibrary.isSafeRegularFile(url, in: voiceSamplesDirectory) else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }
    private func upsert(_ m: Meeting) {
        if let index = meetings.firstIndex(where: { $0.id == m.id }) { meetings[index] = m } else { meetings.insert(m, at: 0) }
        searchIndex.upsert(m)
        if !search.isEmpty { refreshSearch() }
    }
    func modelURL() -> URL? {
        guard let local = try? RecognitionModelLocations.primary(preferences: preferences, models: library.root.appendingPathComponent("Models")) else { return nil }
        if preferences.parakeetModelBookmark != nil { return local }
        return FileManager.default.fileExists(atPath: local.appendingPathComponent("config.json").path) ? local : nil
    }
    func verifierModelURL() -> URL? {
        try? RecognitionModelLocations.verifier(preferences: preferences, models: library.root.appendingPathComponent("Models"))
    }
    func chooseModel() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = L("Папка Parakeet v3 в формате MLX. Все вычисления останутся на Mac")
        if panel.runModal() == .OK, let url = panel.url {
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            guard SpeechModelFiles.isUsable(at: url, kind: .parakeet) else {
                message = L("В этой папке не найдена модель Parakeet v3 с поддержкой русской речи")
                return
            }
            do { preferences.parakeetModelBookmark = try url.bookmarkData(options: .withSecurityScope); preferences.parakeetModelDisplayPath = url.path; savePreferences(); modelSetup.check(presentWhenNeeded: false); objectWillChange.send() } catch { message = error.localizedDescription }
        }
    }
    func resetModelFolder() {
        preferences.parakeetModelBookmark = nil
        preferences.parakeetModelDisplayPath = nil
        savePreferences()
        modelSetup.check(presentWhenNeeded: false)
        objectWillChange.send()
    }
#if PISA_TESTS
    var pickExportFolder: (() -> URL?)?
#endif
    func chooseExportFolder() {
        let url: URL?
#if PISA_TESTS
        if let pickExportFolder {
            url = pickExportFolder()
        } else {
            let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
            panel.message = L("Папка для Markdown. Если это Dropbox или iCloud, тексты будут синхронизироваться их приложением")
            url = panel.runModal() == .OK ? panel.url : nil
        }
#else
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = L("Папка для Markdown. Если это Dropbox или iCloud, тексты будут синхронизироваться их приложением")
        url = panel.runModal() == .OK ? panel.url : nil
#endif
        guard let url else { return }
        do { try setExportFolder(url) }
        catch { message = error.localizedDescription }
    }
    func disableExportFolder() {
        do { try setExportFolder(nil) }
        catch { message = error.localizedDescription }
    }
    func setExportFolder(_ folder: URL?) throws {
        let wasEnabled = preferences.exportBookmark != nil
        var updated = preferences
        updated.exportBookmark = try folder?.bookmarkData(options: .withSecurityScope)
        updated.exportDisplayPath = folder?.path
        try library.savePreferences(updated)
        preferences = updated
        if wasEnabled != (folder != nil) {
            Analytics.setting(.automaticExport, enabled: folder != nil)
        }
        refreshExportFolderAccess()
    }
    func refreshExportFolderAccess() {
        withConfiguredExportFolder { _ in }
    }
    func exportIfConfigured(_ meeting: Meeting, trackAnalytics: Bool = false) {
        guard meeting.deletedAt == nil else { return }
        do {
            try withConfiguredExportFolder { folder in
                _ = try MarkdownExporter.export(meeting, to: folder)
                if trackAnalytics { Analytics.feature(.autoExported) }
            }
        } catch {
            let detail = error.localizedDescription
            let punctuation = detail.hasSuffix(".") ? "" : "."
            message = Lfmt("Экспорт не выполнен. %@ Расшифровка сохранена на Mac.", detail + punctuation)
        }
    }
    private func withConfiguredExportFolder(_ action: (URL) throws -> Void) rethrows {
        guard !demo else { return }
        guard let data = preferences.exportBookmark else {
            if exportFolderUnavailable { exportFolderUnavailable = false }
            return
        }
        var stale = false
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI, .withoutMounting]
        guard let folder = try? URL(resolvingBookmarkData: data, options: options, bookmarkDataIsStale: &stale),
              folder.startAccessingSecurityScopedResource() else {
            if !exportFolderUnavailable { exportFolderUnavailable = true }
            return
        }
        defer { folder.stopAccessingSecurityScopedResource() }
        guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isWritableKey]),
              values.isDirectory == true, values.isWritable == true else {
            if !exportFolderUnavailable { exportFolderUnavailable = true }
            return
        }

        if exportFolderUnavailable { exportFolderUnavailable = false }
        if stale, let bookmark = try? folder.bookmarkData(options: .withSecurityScope) {
            var updated = preferences
            updated.exportBookmark = bookmark
            updated.exportDisplayPath = folder.path
            if (try? library.savePreferences(updated)) != nil { preferences = updated }
        }
        try action(folder)
    }
    private func canDeleteAudio(_ meeting: Meeting) -> Bool {
        canModify(meeting) && meeting.status == .ready && !audioExports.contains(meeting.id)
    }

    private func canPerformAudioDeletion(_ meeting: Meeting) -> Bool {
        !demo && activeMeeting?.id != meeting.id && processingID != meeting.id && !isQueued(meeting.id) && !purgingMeetingIDs.contains(meeting.id) && meeting.status == .ready && !audioExports.contains(meeting.id) && voiceAssignmentRequests[meeting.id] == nil
    }

    func clearAudioCleanupResult() {
        lastAudioCleanupResult = nil
    }

#if PISA_TESTS
    func setAudioCleanupProgressForTest(_ progress: AudioCleanupProgress?) {
        audioCleanupProgress = progress
    }

    func setTrashPurgeProgressForTest(_ progress: TrashPurgeProgress?) {
        trashPurgeProgress = progress
    }
#endif

    func audioCleanupPlan(olderThan cutoff: Date, usage: LibraryStorageUsage) -> AudioCleanupPlan {
        let excluded = Set(meetings.filter { !canDeleteAudio($0) }.map(\.id))
        return usage.cleanupPlan(olderThan: cutoff, meetings: meetings, excluding: excluded)
    }

    @discardableResult
    func startAudioCleanup(_ approved: AudioCleanupPlan, usage: LibraryStorageUsage) -> Task<AudioCleanupResult, Never>? {
        guard audioCleanupTask == nil else { return nil }
        let current = audioCleanupPlan(olderThan: approved.cutoff, usage: usage)
        var targets: [(meeting: Meeting, names: Set<String>, expectedBytes: Int64)] = []
        for meeting in meetings {
            guard let approvedNames = approved.filesByMeeting[meeting.id],
                  let currentNames = current.filesByMeeting[meeting.id] else { continue }
            let names = Set(approvedNames).intersection(currentNames)
            guard !names.isEmpty else { continue }
            let expectedBytes = names.reduce(Int64(0)) { $0 + (usage.audioFiles[$1] ?? 0) }
            targets.append((meeting: meeting, names: names, expectedBytes: expectedBytes))
        }
        guard !targets.isEmpty else {
            lastAudioCleanupResult = AudioCleanupResult()
            return nil
        }
        lastAudioCleanupResult = nil
        let totalBytes = targets.reduce(Int64(0)) { $0 + $1.expectedBytes }
        let targetIDs = Set(targets.map(\.meeting.id))
        deletingAudioMeetingIDs.formUnion(targetIDs)
        audioCleanupProgress = AudioCleanupProgress(
            completedMeetings: 0,
            totalMeetings: targets.count,
            freedBytes: 0,
            totalBytes: totalBytes
        )
        let task = Task<AudioCleanupResult, Never> { @MainActor [weak self] in
            guard let self else { return AudioCleanupResult() }
            defer {
                self.deletingAudioMeetingIDs.subtract(targetIDs)
                self.audioCleanupProgress = nil
                self.audioCleanupTask = nil
            }
            return await self.performAudioCleanup(targets: targets, totalBytes: totalBytes)
        }
        audioCleanupTask = task
        return task
    }

    @discardableResult
    func cleanUpAudio(_ approved: AudioCleanupPlan, usage: LibraryStorageUsage) async -> AudioCleanupResult {
        if let existing = audioCleanupTask { return await existing.value }
        guard let task = startAudioCleanup(approved, usage: usage) else {
            return lastAudioCleanupResult ?? AudioCleanupResult()
        }
        return await task.value
    }

    private func performAudioCleanup(
        targets: [(meeting: Meeting, names: Set<String>, expectedBytes: Int64)],
        totalBytes: Int64
    ) async -> AudioCleanupResult {
        let library = self.library
        let snapshot: AudioFileReferenceSnapshot
        do {
            snapshot = try await Task.detached(priority: .userInitiated) {
                try library.audioFileReferenceSnapshot()
            }.value
        } catch {
            let result = AudioCleanupResult(meetings: 0, bytes: 0, failedMeetings: targets.count)
            lastAudioCleanupResult = result
            audioCleanupRevision &+= 1
            return result
        }

        var result = AudioCleanupResult()
        for (index, target) in targets.enumerated() {
            let id = target.meeting.id
            guard let current = meetings.first(where: { $0.id == id }),
                  canPerformAudioDeletion(current) else {
                deletingAudioMeetingIDs.remove(id)
                audioCleanupProgress = AudioCleanupProgress(
                    completedMeetings: index + 1,
                    totalMeetings: targets.count,
                    freedBytes: result.bytes,
                    totalBytes: totalBytes
                )
                continue
            }
            stopPlaybackIfNeeded(for: current)
            do {
                let names = target.names
                let removal = try await Task.detached(priority: .userInitiated) {
                    try library.removeAudio(from: current, names: names, referenceSnapshot: snapshot)
                }.value
                invalidateAudioStatus(for: current.id)
                let merged = applyAudioRemovalResult(removal.meeting, for: current.id)
                if selection == current.id { prewarmAudioStatus(for: merged) }
                if removal.meeting.audioFiles != current.audioFiles { result.meetings += 1 }
                result.bytes += removal.bytes
                if removal.failedFiles > 0 { result.failedMeetings += 1 }
            } catch {
                result.failedMeetings += 1
            }
            deletingAudioMeetingIDs.remove(id)
            audioCleanupProgress = AudioCleanupProgress(
                completedMeetings: index + 1,
                totalMeetings: targets.count,
                freedBytes: result.bytes,
                totalBytes: totalBytes
            )
        }
        if result.meetings > 0 { Analytics.feature(.audioCleanedUp) }
        lastAudioCleanupResult = result
        audioCleanupRevision &+= 1
        return result
    }

    func startDeletingAudio(_ meeting: Meeting) {
        Task { @MainActor [weak self] in
            await self?.deleteAudio(meeting)
        }
    }

    func deleteAudio(_ meeting: Meeting) async {
        guard let current = meetings.first(where: { $0.id == meeting.id }), canDeleteAudio(current) else { return }
        deletingAudioMeetingIDs.insert(current.id)
        defer { deletingAudioMeetingIDs.remove(current.id) }
        stopPlaybackIfNeeded(for: current)
        let shared = Set(meetings.filter { $0.id != current.id }.flatMap(\.audioFiles))
        let names = Set(current.audioFiles)
        let library = self.library
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try library.removeAudio(from: current, names: names, keepingFiles: shared)
            }.value
            invalidateAudioStatus(for: current.id)
            let merged = applyAudioRemovalResult(result.meeting, for: current.id)
            if selection == current.id { prewarmAudioStatus(for: merged) }
            audioCleanupRevision &+= 1
            if result.meeting.audioFiles != current.audioFiles { Analytics.feature(.audioDeleted) }
            if result.failedFiles > 0 {
                message = L("Не всё аудио удалось удалить")
            }
        } catch {
            message = Lfmt("Не всё аудио удалось удалить: %@", error.localizedDescription)
        }
    }

    @MainActor
    private func applyAudioRemovalResult(_ removedMeeting: Meeting, for id: UUID) -> Meeting {
        guard var live = meetings.first(where: { $0.id == id }) else {
            return removedMeeting
        }
        let original = live
        live.audioFiles = removedMeeting.audioFiles
        live.audioOffsets = removedMeeting.audioOffsets
        live.interruptedBatchProgress = removedMeeting.interruptedBatchProgress
        if live != original {
            upsert(live)
        }
        return live
    }

    private func stopPlaybackIfNeeded(for meeting: Meeting) {
        if selection == meeting.id || meeting.segments.contains(where: { $0.id == playingSegmentID }) {
            stopPlayback()
            player = nil
            savedAudioPlayer.replaceCurrentItem(with: nil)
        }
    }
    func canExport(_ meeting: Meeting) -> Bool {
        canModify(meeting) && !meeting.segments.isEmpty
    }
    @discardableResult
    func copyTranscript(_ meeting: Meeting) -> Bool {
        guard canExport(meeting) else { return false }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(MarkdownExporter.render(meeting), forType: .string) else { return false }
        transcriptCopyFeedbackID &+= 1
        Analytics.feature(.transcriptCopied)
        return true
    }
    func exportTranscript(_ meeting: Meeting) {
        guard canExport(meeting) else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "\(meeting.title.replacingOccurrences(of: "/", with: "-" )).md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.isExtensionHidden = false; panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try MarkdownExporter.render(meeting).write(to: url, atomically: true, encoding: .utf8)
                Analytics.transcriptExported(format: .markdown)
            } catch { message = error.localizedDescription }
        }
    }
    func exportTranscriptPDF(_ meeting: Meeting) {
        guard canExport(meeting) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(meeting.title.replacingOccurrences(of: "/", with: "-")).pdf"
        panel.allowedContentTypes = [.pdf]
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = PDFExporter.render(meeting, brandMarkBars: BrandMark.bars)
            try data.write(to: url, options: .atomic)
            Analytics.transcriptExported(format: .pdf)
        } catch {
            message = error.localizedDescription
        }
    }
    func canExportAudio(_ meeting: Meeting) -> Bool {
        guard !audioExports.contains(meeting.id), canModify(meeting), !meeting.audioFiles.isEmpty else { return false }
        return cachedOrComputeAudioStatus(for: meeting).hasExportableAudio
    }
    func exportAudio(_ meeting: Meeting) async {
        guard canExportAudio(meeting) else { return }
        audioExports.insert(meeting.id)
        defer { audioExports.remove(meeting.id) }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = meeting.title.replacingOccurrences(of: "/", with: "-") + ".m4a"
        panel.allowedContentTypes = [UTType(filenameExtension: "m4a") ?? .mpeg4Audio]
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        do {
            try await MeetingAudioExport.write(meeting, from: library, to: url)
            Analytics.feature(.audioExported)
        } catch {
            message = Lfmt("Не удалось экспортировать аудио: %@", error.localizedDescription)
        }
    }
    func showDemo() {
        guard !recording, processingID == nil else { return }
        demo.toggle()
        invalidateAllAudioStatuses()
        if !demo {
            meetings = (try? library.all(includeDeleted: true)) ?? []
            replaceSearchIndex()
            selectFirstMatching()
            prewarmAudioStatus(for: selected)
            scheduleNextTitleGeneration()
            return
        }
        requeueAndCancelActiveTitleGeneration()
        cancelAudioArchive()
        dismissQuitBlocker()
        var m = Meeting(title: L("Планы на неделю"), source: L("Толк")); m.duration = 1842; m.status = .ready
        m.segments = [
            .init(start: 12, end: 28, speaker: "Я", text: L("Давайте сверим планы на неделю. Хочется сначала проверить основной сценарий и только потом добавлять новые возможности.")),
            .init(start: 29, end: 48, speaker: L("Даша"), text: L("Да, я подготовлю несколько примеров к среде. Посмотрим, где людям приходится делать лишние шаги.")),
            .init(start: 49, end: 70, speaker: "Я", text: L("Отлично. Тогда в четверг вместе посмотрим результаты. Если что-то не успеваем, сразу обсудим, что можно упростить.")),
            .init(start: 72, end: 94, speaker: L("Даша"), text: L("Договорились. Ещё соберу обратную связь от команды и принесу короткий список вопросов."))]
        meetings = [m]; replaceSearchIndex(); selectAfterSearch = false; selection = m.id
    }
}


struct TrashPurgeProgress: Equatable, Sendable {
    let completedMeetings: Int
    let totalMeetings: Int
}

struct AudioCleanupProgress: Equatable, Sendable {
    let completedMeetings: Int
    let totalMeetings: Int
    let freedBytes: Int64
    let totalBytes: Int64
}

struct AudioCleanupResult: Equatable, Sendable {
    var meetings = 0
    var bytes: Int64 = 0
    var failedMeetings = 0
}

@MainActor
final class RecordingMonitor: ObservableObject {
    var microphone = AudioMeterTrack()
    var system = AudioMeterTrack()
    @Published var now: Double = 0
    @Published private(set) var microphoneName: String?
    private(set) var updatedAt = Date()
    private(set) var began: Double = 0
    func reset() {
        microphone = AudioMeterTrack(); system = AudioMeterTrack()
        microphoneName = nil
        updatedAt = Date()
        began = ProcessInfo.processInfo.systemUptime; now = began
    }
    func update(microphone: CaptureMeterSample, system: CaptureMeterSample, microphoneName: String? = nil) {
        let timestamp = ProcessInfo.processInfo.systemUptime
        self.microphone.update(peak: microphone.peak, seconds: microphone.seconds, lastWrite: microphone.lastWrite, now: timestamp)
        self.system.update(peak: system.peak, seconds: system.seconds, lastWrite: system.lastWrite, now: timestamp)
        let trimmedName = microphoneName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.microphoneName = trimmedName?.isEmpty == false ? trimmedName : nil
        updatedAt = Date()
        now = timestamp
    }

#if PISA_TESTS
    func setMicrophoneNameForInterfaceTest(_ name: String?) {
        microphoneName = name
    }
#endif
}
