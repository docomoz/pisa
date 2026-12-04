import AppKit
import AVFoundation
import Darwin
import os
import ServiceManagement
import SwiftUI

@MainActor
enum InterfaceLayoutTests {
    private struct WebsiteFixture: Decodable {
        struct Line: Decodable {
            let speaker: String
            let text: String
            let start: TimeInterval
            let end: TimeInterval
        }
        struct Recording: Decodable {
            let title: String
            let date: String
            let duration: TimeInterval
        }
        let title: String
        let date: String
        let duration: TimeInterval
        let otherMeetings: [Recording]
        let dialogue: [Line]
    }

    // Render production views from a disposable library, without reading screen pixels.
    static func renderWebsiteScreenshots(fixtureURL: URL, output: URL) throws {
        guard NSScreen.main != nil else { throw PisaError.message("Снимкам нужен сеанс WindowServer") }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let fixture = try JSONDecoder().decode(WebsiteFixture.self, from: Data(contentsOf: fixtureURL))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Website-Render-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let state = AppState(rootURL: root)
        state.modelSetup.phase = .ready
        state.preferences.summaryOnboardingAcknowledged = true
        state.mcpPathOverride = "/Applications/Pisa.app/Contents/Helpers/pisa-mcp"

        func writeSilentAudio(to url: URL, seconds: Int = 12) throws {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(16_000 * seconds)) else {
                throw PisaError.message("Не удалось подготовить демонстрационное аудио")
            }
            buffer.frameLength = buffer.frameCapacity
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }

        let dateParser = ISO8601DateFormatter()
        func recording(title: String, date: String, duration: TimeInterval) throws -> Meeting {
            guard let date = dateParser.date(from: date), duration > 0 else {
                throw PisaError.message("Некорректная дата или длительность демонстрационной встречи")
            }
            var meeting = Meeting(title: title, source: "Zoom")
            meeting.status = .ready
            meeting.date = date
            meeting.duration = duration
            return meeting
        }
        let participantOrder = fixture.dialogue.reduce(into: [String]()) { names, line in
            if !names.contains(line.speaker) { names.append(line.speaker) }
        }
        let screenshotDateReference = dateParser.date(from: "2026-11-12T18:00:00+03:00")

        func speechWaveformPeaks(count: Int) -> [Float] {
            var seed: UInt64 = 0x5EED_C0DE_2026_1112
            func nextUnit() -> Double {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Double((seed >> 11) & 0x1F_FFFF) / Double(0x1F_FFFF)
            }
            var raw: [Double] = []
            raw.reserveCapacity(count)
            var level = 0.65
            var pauseRemaining = 0
            for index in 0..<count {
                if pauseRemaining > 0 {
                    pauseRemaining -= 1
                    raw.append(0.03 + nextUnit() * 0.06)
                    continue
                }
                if index > 4 && index < count - 4 && nextUnit() < 0.075 {
                    pauseRemaining = 1 + Int(nextUnit() * 4)
                    raw.append(0.04 + nextUnit() * 0.07)
                    continue
                }
                let target = 0.22 + 0.78 * pow(nextUnit(), 0.75)
                level = 0.35 * level + 0.65 * target
                let accent = nextUnit() < 0.18 ? 1.15 : 1.0
                raw.append(min(1.0, max(0.05, level * accent)))
            }
            let peakMax = raw.max() ?? 1.0
            return raw.map { Float(min(1.0, max(0.0, $0 / max(peakMax, 0.001)))) }
        }

        func openPlayerAndSave(in host: LayoutHost, fileName: String) throws {
            guard host.wait(seconds: 5, for: {
                host.frames[.transcriptSearch]?.isEmpty == false &&
                    host.frames[.meetingTitle]?.isEmpty == false &&
                    host.frames[.audioToggle]?.isEmpty == false
            }), let audioToggle = host.frames[.audioToggle] else {
                throw PisaError.message("Расшифровка не отобразилась")
            }
            host.click(audioToggle.center)
            guard host.wait(seconds: 5, for: {
                host.frames[.waveform]?.isEmpty == false &&
                    host.frames[.savedAudioTimecodes]?.isEmpty == false &&
                    state.savedAudioPlayer.currentItem != nil
            }) else {
                throw PisaError.message("Плеер встречи не открылся")
            }
            host.blur()
            for _ in 0..<5 { host.settle() }
            try host.savePNG(to: output.appendingPathComponent(fileName))
        }

        let earlierMeetings: [Meeting]
        let meeting: Meeting
        do {
            let host = LayoutHost(MainView().environmentObject(state)
                .environment(\.websiteScreenshotParticipantOrder, participantOrder)
                .environment(\.websiteScreenshotDateReference, screenshotDateReference)
                .environment(\.showsControlKeyboardFocus, false),
                size: CGSize(width: 1480, height: 900), scale: 1)
            defer { host.close() }
            guard host.wait(for: { host.frames[.welcomeTitle]?.isEmpty == false }) else {
                throw PisaError.message("Главный экран не отобразился")
            }
            try host.savePNG(to: output.appendingPathComponent("welcome.png"))

            let audioStartName = "demo-meeting.caf"
            let audioEndName = "demo-meeting-end.caf"
            let clipSeconds = 2
            try writeSilentAudio(to: state.library.audioURL(audioStartName), seconds: clipSeconds)
            try writeSilentAudio(to: state.library.audioURL(audioEndName), seconds: clipSeconds)
            var preparedMeeting = try recording(title: fixture.title, date: fixture.date, duration: fixture.duration)
            preparedMeeting.audioFiles = [audioStartName, audioEndName]
            if preparedMeeting.duration > Double(clipSeconds) {
                preparedMeeting.audioOffsets = [audioEndName: preparedMeeting.duration - Double(clipSeconds)]
            }
            preparedMeeting.segments = try fixture.dialogue.map { line in
                guard line.start >= 0, line.end > line.start, line.end <= preparedMeeting.duration else {
                    throw PisaError.message("Некорректное время демонстрационной реплики")
                }
                var segment = TranscriptSegment(start: line.start, end: line.end, speaker: line.speaker, text: line.text)
                segment.audioFile = audioStartName
                return segment
            }
            var seededEarlier: [Meeting] = []
            for other in fixture.otherMeetings.reversed() {
                var item = try recording(title: other.title, date: other.date, duration: other.duration)
                if other.title == "Подгоняем оценку под обещания" {
                    item.segments = [
                        TranscriptSegment(start: 9, end: 15, speaker: "Аня", text: "По KPI всё зелёное, мы их вовремя поменяли."),
                        TranscriptSegment(start: 17, end: 23, speaker: "Илья", text: "B2B подождёт, сначала решим, кто согласует."),
                    ]
                }
                state.update(item)
                seededEarlier.append(item)
            }
            earlierMeetings = seededEarlier
            meeting = preparedMeeting
            state.update(meeting)

            let sources = MeetingAudioExport.playbackSources(for: meeting, in: state.library)
            guard let fingerprints = AudioFileWaveform.cachedFingerprints(for: sources) else {
                throw PisaError.message("Не удалось подготовить отпечатки демонстрационного аудио")
            }
            let waveform = CachedWaveform(
                duration: meeting.duration,
                sources: fingerprints,
                peaks: speechWaveformPeaks(count: CachedWaveform.binCount)
            )
            try state.library.saveCachedWaveform(waveform, for: meeting.id)
            state.storeCachedWaveform(waveform, for: meeting.id)

            state.select(meeting.id)
            try openPlayerAndSave(in: host, fileName: "transcript.png")
        }

        state.savedAudioPlayer.pause()
        state.savedAudioPlayer.replaceCurrentItem(with: nil)

        do {
            let darkHost = LayoutHost(MainView().environmentObject(state)
                .environment(\.websiteScreenshotParticipantOrder, participantOrder)
                .environment(\.websiteScreenshotDateReference, screenshotDateReference)
                .environment(\.showsControlKeyboardFocus, false),
                size: CGSize(width: 1480, height: 900), scale: 1, appearance: .dark)
            defer { darkHost.close() }
            try openPlayerAndSave(in: darkHost, fileName: "transcript-dark.png")
        }

        // Seed realistic voice profiles and vocabulary for the Settings screenshots.
        let samplesDir = state.library.root.appendingPathComponent("VoiceSamples", isDirectory: true)
        try FileManager.default.createDirectory(at: samplesDir, withIntermediateDirectories: true)
        let sampleA = "sample-anya-1.caf", sampleB = "sample-anya-2.caf", sampleOther = "sample-colleague.caf"
        try writeSilentAudio(to: samplesDir.appendingPathComponent(sampleA), seconds: 6)
        try writeSilentAudio(to: samplesDir.appendingPathComponent(sampleB), seconds: 6)
        try writeSilentAudio(to: samplesDir.appendingPathComponent(sampleOther), seconds: 5)
        let anyaMainSeg = meeting.segments.last { $0.speaker == "Аня" } ?? meeting.segments[0]
        let secondMeeting = earlierMeetings.first { $0.title == "Подгоняем оценку под обещания" } ?? meeting
        let anyaSecondSeg = secondMeeting.segments.first ?? anyaMainSeg

        var profiles: [VoiceProfile] = []
        for (idx, person) in ["Аня", "Дима", "Зоя", "Илья", "Паша"].enumerated() {
            let emb: [Float] = [Float(idx + 1), 1]
            var profile = VoiceProfile(name: person, samples: [emb])
            if person == "Аня" {
                profile.examples = [
                    VoiceExample(file: sampleA, meetingID: meeting.id, segmentID: anyaMainSeg.id, embedding: emb),
                    VoiceExample(file: sampleB, meetingID: secondMeeting.id, segmentID: anyaSecondSeg.id, embedding: emb),
                ]
                profile.samples = [emb, emb]
            } else {
                let seg = meeting.segments.first { $0.speaker == person } ?? anyaMainSeg
                profile.examples = [VoiceExample(file: sampleOther, meetingID: meeting.id, segmentID: seg.id, embedding: emb)]
            }
            profiles.append(profile)
        }
        try state.library.saveVoices(profiles)
        state.voiceProfiles = profiles
        try state.saveVocabulary(["2ГИС", "Claude Code", "Codex", "JTBD", "KPI", "north star", "Obsidian", "roadmap"].joined(separator: "\n"))

        let referenceDate = dateParser.date(from: "2026-11-14T12:00:00+03:00") ?? meeting.date
        let settingsSize = SettingsWindowController.defaultSize
        do {
            let voicesHost = LayoutHost(SettingsView(initialSection: .voices, dateReference: referenceDate)
                .environmentObject(state).environment(\.showsControlKeyboardFocus, false),
                size: settingsSize, scale: 1)
            defer { voicesHost.close() }
            _ = voicesHost.wait(for: { voicesHost.frames[.savedVoiceSearch] != nil })
            voicesHost.blur()
            try voicesHost.savePNG(to: output.appendingPathComponent("settings-voices.png"))
        }
        do {
            let dictHost = LayoutHost(SettingsView(initialSection: .dictionary, dateReference: referenceDate)
                .environmentObject(state).environment(\.showsControlKeyboardFocus, false),
                size: settingsSize, scale: 1)
            defer { dictHost.close() }
            _ = dictHost.wait(for: { dictHost.frames[.settingsContent(SettingsSection.dictionary.rawValue)] != nil })
            dictHost.blur()
            try dictHost.savePNG(to: output.appendingPathComponent("settings-dictionary.png"))
        }
        do {
            let obsidianFolder = root.appendingPathComponent("Obsidian/Встречи", isDirectory: true)
            try FileManager.default.createDirectory(at: obsidianFolder, withIntermediateDirectories: true)
            try state.setExportFolder(obsidianFolder)
            state.preferences.exportDisplayPath = "~/Documents/Obsidian/Встречи"
            state.preferences.mcpEnabled = true
            let mcpHost = LayoutHost(SettingsView(initialSection: .exportAndMCP, dateReference: referenceDate)
                .environmentObject(state).environment(\.showsControlKeyboardFocus, false),
                size: settingsSize, scale: 1)
            defer { mcpHost.close() }
            _ = mcpHost.wait(for: { mcpHost.frames[.exportPath] != nil })
            state.preferences.exportDisplayPath = "~/Documents/Obsidian/Встречи"
            mcpHost.blur()
            try mcpHost.savePNG(to: output.appendingPathComponent("settings-mcp.png"))
        }

        // Render the in-meeting speaker and term labeling dialogs on a compact meeting.
        let labelingRoot = root.appendingPathComponent("Labeling", isDirectory: true)
        try FileManager.default.createDirectory(at: labelingRoot, withIntermediateDirectories: true)
        let labelingState = AppState(rootURL: labelingRoot)
        labelingState.modelSetup.phase = .ready
        let labelingAudio = "labeling.caf"
        try writeSilentAudio(to: labelingState.library.audioURL(labelingAudio), seconds: 45)
        var labelingMeeting = Meeting(title: "Сверка роадмэпа", source: "Zoom")
        labelingMeeting.status = .ready
        labelingMeeting.duration = 45
        labelingMeeting.audioFiles = [labelingAudio]
        let lines: [(TimeInterval, TimeInterval, String, String)] = [
            (1, 7, "Спикер 1", "Сверим роадмэп: он всё ещё про прошлый квартал."),
            (9, 15, "Аня", "По KPI всё зелёное, мы их вовремя поменяли."),
            (17, 23, "Илья", "B2B подождёт, сначала решим, кто согласует."),
            (25, 30, "Спикер 1", "Обновим роадмэп, но смысл оставим прежним."),
            (32, 38, "Аня", "Созвонимся ещё раз и зафиксируем, что созвонились."),
        ]
        labelingMeeting.segments = lines.map { start, end, speaker, text in
            var seg = TranscriptSegment(start: start, end: end, speaker: speaker, text: text)
            seg.audioFile = labelingAudio
            seg.embedding = speaker == "Спикер 1" ? [1, 0] : [0, 1]
            return seg
        }
        labelingState.update(labelingMeeting)
        let dialogSize = CGSize(width: 940, height: 660)
        do {
            let voiceHost = LayoutHost(VoiceManager(meetingID: labelingMeeting.id)
                .environmentObject(labelingState).environment(\.showsControlKeyboardFocus, false),
                size: dialogSize, scale: 1)
            defer { voiceHost.close() }
            let firstID = labelingMeeting.segments[0].id
            guard voiceHost.wait(for: { voiceHost.frames[.voiceSample(firstID)] != nil }),
                  let sampleFrame = voiceHost.frames[.voiceSample(firstID)] else {
                throw PisaError.message("Не отобразился список реплик в разметке голосов")
            }
            voiceHost.click(sampleFrame.center)
            labelingState.stopPlayback()
            guard voiceHost.wait(for: { voiceHost.frames[.voiceName] != nil }),
                  let nameField = voiceHost.field(in: .zero, placeholder: "Имя участника"),
                  voiceHost.type("Паша", into: nameField) else {
                throw PisaError.message("Не удалось заполнить имя спикера")
            }
            voiceHost.blur()
            try voiceHost.savePNG(to: output.appendingPathComponent("speaker-labeling.png"))
        }

        var termError: Error?
        Task { @MainActor in
            defer { CFRunLoopStop(CFRunLoopGetMain()) }
            do {
                let candidates = TermReview.CandidateList()
                let termHost = LayoutHost(TermReview(meeting: labelingMeeting, candidateList: candidates)
                    .environmentObject(labelingState).environment(\.showsControlKeyboardFocus, false),
                    size: dialogSize, scale: 1)
                defer { termHost.close() }
                let deadline = ContinuousClock.now + .seconds(10)
                while ContinuousClock.now < deadline {
                    termHost.settle()
                    if termHost.frames[.termCandidate("B2B")] != nil { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                guard let searchField = termHost.field(in: .zero, placeholder: "Слово или фраза"),
                      termHost.type("роадмэп", into: searchField) else {
                    throw PisaError.message("Не найдено поле поиска термина")
                }
                termHost.pressReturn()
                let matchDeadline = ContinuousClock.now + .seconds(10)
                while ContinuousClock.now < matchDeadline {
                    termHost.settle()
                    if termHost.field(in: .zero, placeholder: "Слово") != nil { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                guard let replaceField = termHost.field(in: .zero, placeholder: "Слово"),
                      termHost.type("roadmap", into: replaceField) else {
                    throw PisaError.message("Не найдено поле замены термина")
                }
                for _ in 0..<10 {
                    termHost.settle()
                    try await Task.sleep(for: .milliseconds(20))
                }
                termHost.blur()
                try termHost.savePNG(to: output.appendingPathComponent("term-labeling.png"))
            } catch {
                termError = error
            }
        }
        CFRunLoopRun()
        if let termError { throw termError }
    }

    private static let availableScenarios = [
        "all",
        "about",
        "welcome",
        "main-window",
        "transcript-playback",
        "sidebar-trash",
        "drag-and-drop",
        "large-sidebar",
        "appearance",
        "folder-menu",
        "transcript-review",
        "settings",
        "settings-general",
        "settings-recording",
        "settings-export",
        "settings-storage",
        "model-setup",
        "dictionary",
        "dictionary-search",
        "voices",
        "voice-labeling",
        "voice-suggestions",
        "voice-sample",
        "term-review",
    ]

    static func run() -> Int32 {
        if CommandLine.arguments.contains("--list-layout-scenarios") {
            for name in availableScenarios { print(name) }
            return 0
        }
        let environment = ProcessInfo.processInfo.environment
        WindowTabOrder.disabledForTesting = environment["PISA_LAYOUT_DISABLE_WINDOW_TAB_ORDER"] == "1" ||
            environment["PISA_LAYOUT_DISABLE_SHEET_TAB_ORDER"] == "1"
        let app = NSApplication.shared
        guard NSScreen.main != nil else {
            fputs("BLOCKED: interface layout checks require a macOS WindowServer session\n", stderr)
            return 77
        }
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let frontmostBefore = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let activationObserver = environment["PISA_LAYOUT_STOP_IF_FRONTMOST_CHANGES"] == "1"
            ? NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { notification in
                let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if activated?.bundleIdentifier != frontmostBefore ||
                    activated?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                    let destination = activated?.bundleIdentifier ?? "unknown"
                    let testProcess = activated?.processIdentifier == ProcessInfo.processInfo.processIdentifier
                    fputs("BLOCKED: frontmost app changed from \(frontmostBefore ?? "unknown") to \(destination), PisaTests active: \(testProcess)\n", stderr)
                    exit(77)
                }
            }
            : nil
        defer {
            if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        }
        let previousHeadlessAbout = AboutWindowController.headlessTestMode
        let previousHeadlessSettings = SettingsWindowController.headlessTestMode
        let appearanceKey = AppAppearance.preferenceKey
        let previousAppearance = UserDefaults.standard.object(forKey: appearanceKey)
        let previousAppAppearance = NSApp.appearance
        UserDefaults.standard.set(AppAppearance.light.rawValue, forKey: appearanceKey)
        let previousBannerDuration = VocabularyDictionaryView.removalBannerDuration
        AboutWindowController.headlessTestMode = true
        SettingsWindowController.headlessTestMode = true
        VocabularyDictionaryView.removalBannerDuration = .seconds(3)
        defer {
            UserDefaults.standard.set(previousAppearance, forKey: appearanceKey)
            NSApp.appearance = previousAppAppearance
            AboutWindowController.headlessTestMode = previousHeadlessAbout
            SettingsWindowController.headlessTestMode = previousHeadlessSettings
            VocabularyDictionaryView.removalBannerDuration = previousBannerDuration
        }

        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Interface-Tests-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let state = AppState(
                rootURL: root,
                launchAtLogin: LaunchAtLogin(service: LayoutLoginItem()),
                memoryPolicy: SystemMemoryPolicy(physicalMemoryBytes: 16 * 1024 * 1024 * 1024)
            )
            state.modelSetup.phase = .ready
            let suite = LayoutSuite()
            let rawScenario = ProcessInfo.processInfo.environment["PISA_LAYOUT_SCENARIO"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let tokens: Set<String>
            if let rawScenario, !rawScenario.isEmpty, rawScenario != "all" {
                let parsed = rawScenario.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                for token in parsed where !availableScenarios.contains(token) {
                    throw PisaError.message("Неизвестный сценарий проверки интерфейса: \(token)")
                }
                tokens = Set(parsed)
            } else {
                tokens = ["all"]
            }

            let runAll = tokens.contains("all")
            let runAbout = runAll || tokens.contains("about")
            let runMainWindow = runAll || tokens.contains("welcome") || tokens.contains("main-window")
            let runTranscriptPlayback = runAll || tokens.contains("transcript-playback")
            let runSidebarTrash = runAll || tokens.contains("sidebar-trash")
            let runLargeSidebar = runAll || tokens.contains("large-sidebar")
            let runFolderMenu = runAll || runMainWindow || tokens.contains("folder-menu")
            let runTranscriptReview = runAll || tokens.contains("transcript-review")
            let runSettingsAll = tokens.contains("settings")
            let runDictionarySearch = runAll || runSettingsAll || tokens.contains("dictionary") || tokens.contains("dictionary-search")
            let runTermReview = runAll || tokens.contains("term-review")
            let runVoiceSample = runAll || tokens.contains("voice-labeling") || tokens.contains("voice-sample")
            let runVoiceSuggestions = !runAll && (tokens.contains("voice-labeling") || tokens.contains("voice-suggestions"))
            let runModelSettings = runAll || runSettingsAll || tokens.contains("settings-storage") || tokens.contains("model-setup")

            var settingsMeeting = Meeting(title: "Проверка планов и результатов", source: "Тестовое аудио")
            settingsMeeting.status = .ready
            settingsMeeting.duration = 1
            settingsMeeting.segments = [.init(start: 0, end: 1, speaker: "Анна", text: "Обсудили сроки и проверили написание названия Pisa.")]

            if runAll || tokens.contains("appearance") {
                try suite.checkAppearance(state: AppState(rootURL: root.appendingPathComponent("appearance"),
                                                          launchAtLogin: LaunchAtLogin(service: LayoutLoginItem())))
            }
            if runDictionarySearch {
                try suite.checkSettingsDictionaryTabOrder(state: AppState(rootURL: root.appendingPathComponent("dictionary-focus")))
                try suite.checkDictionarySearchNavigation(state: AppState(rootURL: root.appendingPathComponent("dictionary-search")))
            }
            if runAll || runSettingsAll || tokens.contains("voices") {
                let state = AppState(rootURL: root.appendingPathComponent("saved-voices-focus"))
                try suite.checkSettingsVoicesTabOrder(state: state, meeting: settingsMeeting)
            }
            if runAll || runSettingsAll || tokens.contains("settings-general") {
                let state = AppState(rootURL: root.appendingPathComponent("settings-general-focus"),
                                     launchAtLogin: LaunchAtLogin(service: LayoutLoginItem()))
                try suite.checkSettingsGeneralTabOrder(state: state)
            }
            if runAll || runSettingsAll || tokens.contains("settings-recording") {
                let state = AppState(
                    rootURL: root.appendingPathComponent("settings-recording-focus"),
                    memoryPolicy: SystemMemoryPolicy(physicalMemoryBytes: 16 * 1024 * 1024 * 1024)
                )
                try suite.checkSettingsRecordingTabOrder(state: state)
                let constrainedState = AppState(
                    rootURL: root.appendingPathComponent("settings-recording-constrained-focus"),
                    memoryPolicy: SystemMemoryPolicy(physicalMemoryBytes: 8 * 1024 * 1024 * 1024)
                )
                try suite.checkSettingsRecordingConstrainedTabOrder(state: constrainedState)
            }
            if runAll || runSettingsAll || tokens.contains("settings-export") {
                let state = AppState(rootURL: root.appendingPathComponent("settings-export-focus"))
                try suite.checkSettingsExportTabOrder(state: state)
            }
            if runAll || runSettingsAll || tokens.contains("settings-storage") {
                let state = AppState(rootURL: root.appendingPathComponent("settings-storage-focus"))
                state.modelSetup.phase = .ready
                try suite.checkSettingsStorageTabOrder(state: state)
            }
            if runTermReview {
                try suite.checkTermSuggestions(state: AppState(rootURL: root.appendingPathComponent("term-suggestions")))
                // Run in AppKit's event loop so the candidate and occurrence tasks can resume.
                if !runTermReplacement(state: AppState(rootURL: root.appendingPathComponent("term-review")), app: app) {
                    return 1
                }
            }
            if runVoiceSample {
                try suite.checkVoiceSample(state: AppState(rootURL: root.appendingPathComponent("voice-sample")))
            }
            if tokens.contains("voice-labeling") {
                try suite.checkVoiceTabOrder(state: AppState(rootURL: root.appendingPathComponent("voice-tab-order")))
            }
            if runVoiceSuggestions {
                try suite.checkVoiceSuggestions(state: AppState(rootURL: root.appendingPathComponent("voice-suggestions")))
            }
            if runAbout {
                try suite.checkAboutWindow()
            }
            if runFolderMenu {
                try suite.checkFolderMenu(state: AppState(rootURL: root.appendingPathComponent("folder-menu")))
            }
            if runMainWindow {
                try suite.checkActiveRecordingFolder(state: AppState(rootURL: root.appendingPathComponent("active-folder")))
                try suite.checkRecordingHeaderSeparator(state: AppState(rootURL: root.appendingPathComponent("recording-header-separator")))
                try suite.checkSpeakerFilter(state: AppState(rootURL: root.appendingPathComponent("speaker-filter")))
                try suite.checkTranscriptSearch(state: AppState(rootURL: root.appendingPathComponent("transcript-search")))
                for scale: CGFloat in [1.0, 1.2] {
                    suite.checkRecordingLevels(state.recordingMonitor, scale: scale)
                }
                try suite.checkScreens(state: state, mainWindowOnly: !runAll)
            }
            if runSidebarTrash {
                try suite.checkSidebarTrashEmptying(root: root)
            }
            if runAll || tokens.contains("drag-and-drop") {
                try suite.checkDragAndDrop(state: AppState(rootURL: root.appendingPathComponent("drag-and-drop")))
            }
            if runLargeSidebar && !runMainWindow {
                try suite.checkLargeLibrarySidebarStability(root: root.appendingPathComponent("large-sidebar"))
            }

            if !runAll {
                let settingsState = AppState(
                    rootURL: root.appendingPathComponent("settings-isolated"),
                    launchAtLogin: LaunchAtLogin(service: LayoutLoginItem()),
                    memoryPolicy: SystemMemoryPolicy(physicalMemoryBytes: 16 * 1024 * 1024 * 1024)
                )
                settingsState.modelSetup.phase = .ready
                settingsState.update(settingsMeeting)
                settingsState.preferences.vocabulary = "Pisa\nЯндекс"

                if runSettingsAll || tokens.contains("settings-general") {
                    suite.checkSettingsWindowLifecycle(state: settingsState)
                    try suite.checkTextScaleLiveUpdate(state: settingsState)
                }

                var requestedSections: Set<SettingsSection> = []
                if runSettingsAll {
                    requestedSections = Set(SettingsSection.allCases)
                } else {
                    if tokens.contains("settings-general") { requestedSections.insert(.general) }
                    if tokens.contains("settings-recording") { requestedSections.insert(.recording) }
                    if tokens.contains("settings-storage") || tokens.contains("model-setup") { requestedSections.insert(.storage) }
                    if tokens.contains("dictionary") { requestedSections.insert(.dictionary) }
                }
                if !requestedSections.isEmpty {
                    for scale: CGFloat in [1.0, 1.2] {
                        try suite.checkForms(state: settingsState, meeting: settingsMeeting, scale: scale, sections: requestedSections)
                    }
                }
                if tokens.contains("settings-storage") || tokens.contains("model-setup") {
                    for scale: CGFloat in [1.0, 1.2] {
                        suite.checkSetup(settingsState.modelSetup, scale: scale)
                    }
                }
                if runSettingsAll || tokens.contains("settings-export") {
                    for scale: CGFloat in [1.0, 1.2] {
                        try suite.checkIntegrationSettings(state: settingsState, scale: scale)
                    }
                }
                if runSettingsAll || tokens.contains("voices") {
                    for scale: CGFloat in [1.0, 1.2] {
                        try suite.checkSavedVoicesSettings(state: settingsState, meeting: settingsMeeting, scale: scale)
                    }
                }
            }

            if runTranscriptPlayback || runTranscriptReview || runModelSettings {
                var result: Int32 = 1
                var finished = false
                // Keep the focus probes outside a MainActor task. The model actions
                // suspend separately so the run loop can deliver their results.
                Task { @MainActor in
                    defer {
                        finished = true
                        CFRunLoopStop(CFRunLoopGetMain())
                    }
                    do {
                        if runTranscriptPlayback {
                            try await suite.checkTranscriptPlayback(state: AppState(rootURL: root.appendingPathComponent("transcript-playback")))
                        }
                        if runTranscriptReview {
                            try await suite.checkTranscriptReview(state: AppState(rootURL: root.appendingPathComponent("transcript-review")))
                        }
                        if runModelSettings {
                            let modelState = AppState(rootURL: root.appendingPathComponent("model-settings"),
                                                      launchAtLogin: LaunchAtLogin(service: LayoutLoginItem()))
                            modelState.modelSetup.phase = .ready
                            modelState.update(settingsMeeting)
                            for scale: CGFloat in [1.0, 1.2] {
                                try await suite.checkModelSettings(state: modelState, scale: scale)
                            }
                        }
                        suite.checkFocusNotStolen(frontmostBefore: frontmostBefore, app: app)
                        print("INTERFACE_LAYOUT_TEST_RESULT checks=\(suite.checks) failures=\(suite.failures)")
                        fflush(stdout)
                        result = suite.failures == 0 && suite.checks > 0 ? 0 : 1
                    } catch {
                        fputs("INTERFACE_LAYOUT_TEST_FAILED: \(error)\n", stderr)
                        fflush(stderr)
                    }
                }
                while !finished {
                    CFRunLoopRunInMode(.defaultMode, 0.05, false)
                }
                return result
            }

            suite.checkFocusNotStolen(frontmostBefore: frontmostBefore, app: app)
            print("INTERFACE_LAYOUT_TEST_RESULT checks=\(suite.checks) failures=\(suite.failures)")
            return suite.failures == 0 && suite.checks > 0 ? 0 : 1
        } catch {
            fputs("INTERFACE_LAYOUT_TEST_FAILED: \(error)\n", stderr)
            return 1
        }
    }

    private static func runTermReplacement(state: AppState, app: NSApplication) -> Bool {
        var passed = false
        Task { @MainActor in
            do {
                try await checkTermReplacement(state: state)
                try await checkTermTabOrder(state: state)
                passed = true
            } catch {
                fputs("TERM_REVIEW_INTERFACE_FAILED: \(error)\n", stderr)
            }
            app.stop(nil)
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                app.postEvent(event, atStart: true)
            }
        }
        app.run()
        return passed
    }

    private static func checkTermTabOrder(state: AppState) async throws {
        defer { state.stopPlayback() }
        let audioFile = "term-tab-fixture.caf"
        try writeSyntheticAudio(to: state.library.audioURL(audioFile), durationSeconds: 12)
        for (percent, scale) in [(100, 1.0), (120, 1.2)] {
            var meeting = Meeting(title: "Проверка обхода терминов", source: "Тестовое аудио")
            meeting.status = .ready
            meeting.duration = 12
            meeting.audioFiles = percent == 100 ? [audioFile] : []
            for index in 0..<3 {
                let start = Double(index * 4)
                meeting.segments.append(.init(start: start, end: start + 3, speaker: "Анна",
                                              text: "Обсудили MapKit, LLM и Qwen3-ASR. Открыли справочник."))
            }
            state.update(meeting)
            state.preferences.vocabulary = "База знаний\nБаза звонков\nMapKit Enterprise"
            let candidates = TermReview.CandidateList()
            let host = LayoutHost(TermReview(meeting: meeting, candidateList: candidates).environmentObject(state),
                                  size: CGSize(width: 940, height: 660), scale: scale)
            defer { host.close() }
            func wait(line: UInt = #line, _ condition: () -> Bool) async throws {
                for _ in 0..<100 {
                    try await Task.sleep(for: .milliseconds(20))
                    host.settle()
                    if condition() { return }
                }
                throw PisaError.message("Term Tab fixture did not settle at \(percent)% (line \(line), focus: \(String(describing: host.focusedElement)), undo: \(state.canUndoTermReplacement(meetingID: meeting.id)))")
            }
            func tab(_ expected: InterfaceLayoutElement, backwards: Bool = false, line: UInt = #line) async throws {
                host.tab(backwards: backwards)
                try await wait { host.focusedElement == expected || !host.windowIsFirstResponder }
                try host.requireFocus(expected, line: line)
            }
            func focusFill(_ element: InterfaceLayoutElement, from neutral: NSBitmapImageRep?,
                           named name: String? = nil) throws {
                try host.requireFocusFill(element, from: neutral)
                if let name { try host.saveFocusScreenshot(name + "-\(percent)") }
            }

            try await wait { candidates.snapshot?.candidates.isEmpty == false }
            guard let search = host.field(in: .zero, placeholder: "Слово или фраза"),
                  let candidate = host.frames[.termCandidate("MapKit")],
                  host.type("справочник", into: search) else {
                throw PisaError.message("Term Tab fixture search or candidate is missing")
            }
            host.click(candidate.center)
            let occurrences = TranscriptTerms.matches("MapKit", in: meeting.segments).map { InterfaceLayoutElement.termOccurrence($0.id) }
            try await wait { occurrences.allSatisfy { host.frames[$0] != nil } }
            guard let field = host.field(in: .zero, placeholder: "Слово") else {
                throw PisaError.message("Term Tab fixture editor is missing")
            }
            let rows = candidates.snapshot?.candidates.map { InterfaceLayoutElement.termCandidate($0.observedLabel) } ?? []
            guard !rows.isEmpty else { throw PisaError.message("No candidates in the Tab fixture") }

            _ = host.type("Лунограф", into: field)
            try await tab(.termApply)

            _ = host.type("", into: search)
            for element in rows + [.termReplacement] { try await tab(element) }
            try await tab(rows.last!, backwards: true)
            _ = host.type("справочник", into: search)
            try await tab(.termSearch)
            guard !host.isEditing(search) else { throw PisaError.message("Tab must focus the search clear button") }
            for element in [.termFind] + rows + [.termReplacement] { try await tab(element) }

            _ = host.type("Лунограф", into: field)
            let beforeApply = host.snapshotBitmap()
            try await tab(.termApply)
            try focusFill(.termApply, from: beforeApply, named: percent == 100 ? "term-apply" : nil)
            try await tab(.termReplacement, backwards: true)
            try await tab(.termApply)
            try await tab(.termAdd)
            if !meeting.audioFiles.isEmpty {
                for occurrence in occurrences { try await tab(occurrence) }
            }
            let predecessor = meeting.audioFiles.isEmpty ? InterfaceLayoutElement.termAdd : occurrences.last!
            host.blur()
            let beforeDone = host.snapshotBitmap()
            try await tab(.termDone, backwards: true)
            try focusFill(.termDone, from: beforeDone)
            try await tab(predecessor, backwards: true)
            try await tab(.termDone)
            host.blur()
            let beforeTabs = host.snapshotBitmap()
            try await tab(.reviewTabSegments)
            try focusFill(.reviewTabSegments, from: beforeTabs, named: percent == 100 ? "review-tab-segments" : nil)
            try await tab(.termDone, backwards: true)
            try await tab(.reviewTabSegments)
            try await tab(.reviewTabTerms)
            try await tab(.termSearch)
            guard host.isEditing(search) else { throw PisaError.message("Tab should wrap to the search editor") }
            let beforeTabTerms = host.snapshotBitmap()
            try await tab(.reviewTabTerms, backwards: true)
            try focusFill(.reviewTabTerms, from: beforeTabTerms, named: percent == 100 ? "review-tab-terms" : nil)
            try await tab(.reviewTabSegments, backwards: true)
            try await tab(.termDone, backwards: true)
            try await tab(.reviewTabSegments)
            try await tab(.reviewTabTerms)
            try await tab(.termSearch)
            guard host.isEditing(search) else { throw PisaError.message("Tab should wrap to the search editor") }

            _ = host.type("База", into: field)
            try await wait { host.frames[.termSuggestion("База знаний")] != nil }
            host.tab()
            try await wait { host.isSuggestionListFocused }
            try await tab(.termApply)
            try await tab(.termAdd)

            _ = host.type("Баз", into: field)
            host.tab()
            try await wait { host.isSuggestionListFocused }
            try await tab(.termReplacement, backwards: true)

            _ = host.type("MapKit", into: field)
            try await wait { host.frames[.termSuggestion("MapKit Enterprise")] != nil }
            host.tab()
            try await wait { host.isSuggestionListFocused }
            try await tab(.termAdd)
            try await tab(.termReplacement, backwards: true)
            let beforeAdd = host.snapshotBitmap()
            try await tab(.termAdd)
            try focusFill(.termAdd, from: beforeAdd, named: percent == 120 ? "term-add" : nil)

            guard host.type("Лунограф", into: field) else {
                throw PisaError.message("Term Tab fixture could not focus the editor before applying")
            }
            try await wait { host.isEditing(field) }
            host.pressReturn()
            try await wait { state.canUndoTermReplacement(meetingID: meeting.id) }
            try await wait { host.windowIsFirstResponder }
            try await tab(.reviewTabSegments)
            try await tab(.reviewTabTerms)
            try await tab(.termSearch)

            _ = host.type("Лунографика", into: field)
            try await tab(.termApply)
            try await tab(.termAdd)
            if !meeting.audioFiles.isEmpty {
                let corrected = state.meetings.first { $0.id == meeting.id }?.segments ?? []
                for occurrence in TranscriptTerms.matches("Лунограф", in: corrected) {
                    try await tab(.termOccurrence(occurrence.id))
                }
            }
            try await tab(.termUndo)
            try await tab(.termDone)
            try await tab(.reviewTabSegments)
            try await tab(.reviewTabTerms)
            try await tab(.termSearch)
            print("TERM_TAB_ORDER_OK scale=\(percent)")
        }
    }

    private static func checkTermReplacement(state: AppState) async throws {
        defer { state.stopPlayback() }
        let audioFile = "term-review-fixture.caf"
        try writeSyntheticAudio(to: state.library.audioURL(audioFile), durationSeconds: 5)
        var meeting = Meeting(title: "Разметка терминов", source: "Тест интерфейса")
        meeting.status = .ready
        meeting.duration = 1_800
        meeting.audioFiles = [audioFile]
        meeting.segments = (0..<1_800).map { index in
            TranscriptSegment(start: Double(index), end: Double(index + 1), speaker: "Анна",
                              text: "Обсудили MapKit, LLM и Qwen3-ASR. Нашли резюме на хедхантере.")
        }
        let mapKitOccurrences = TranscriptTerms.matches("MapKit", in: meeting.segments)
        guard let firstOccurrence = mapKitOccurrences.first else {
            throw PisaError.message("Term review fixture has no MapKit occurrence")
        }
        state.update(meeting)
        state.preferences.vocabulary = TranscriptTerms.adding("Cluster Kubernetes", to: state.preferences.vocabulary)
        let originalVocabulary = state.preferences.vocabulary
        let candidates = TermReview.CandidateList()
        let size = CGSize(width: 940, height: 660)
        let screenshotDirectory = ProcessInfo.processInfo.environment["PISA_TERM_REVIEW_TEST_SCREENSHOTS"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let layoutScreenshotDirectory = ProcessInfo.processInfo.environment["PISA_LAYOUT_SCREENSHOTS"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        func capture(_ name: String, in host: LayoutHost) throws {
            guard let screenshotDirectory else { return }
            try FileManager.default.createDirectory(at: screenshotDirectory, withIntermediateDirectories: true)
            host.settle()
            try host.savePNG(to: screenshotDirectory.appendingPathComponent(name + ".png"))
        }
        func captureLayout(_ name: String, in host: LayoutHost) throws {
            guard let layoutScreenshotDirectory else { return }
            try FileManager.default.createDirectory(at: layoutScreenshotDirectory, withIntermediateDirectories: true)
            host.settle()
            try host.savePNG(to: layoutScreenshotDirectory.appendingPathComponent(name + ".png"))
        }
        func click(_ element: InterfaceLayoutElement, relativeTo anchor: InterfaceLayoutElement,
                   placeholder: String, in host: LayoutHost) throws {
            guard let button = host.frames[element], let anchorFrame = host.frames[anchor],
                  let field = host.field(in: .zero, placeholder: placeholder) else {
                throw PisaError.message("The term review action did not render: \(element)")
            }
            // Each HSplitView pane can report SwiftUI frames in its local
            // coordinates. Anchor the click with its field's AppKit position.
            let center = host.center(of: field)
            host.click(CGPoint(x: center.x + button.midX - anchorFrame.midX,
                               y: center.y + button.midY - anchorFrame.midY))
        }
        func wait(in host: LayoutHost, for condition: () -> Bool) async throws -> Bool {
            let deadline = ContinuousClock.now + .seconds(20)
            repeat {
                host.settle()
                if condition() { return true }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            return false
        }
        do {
            let host = LayoutHost(TermReview(meeting: meeting, candidateList: candidates).environmentObject(state),
                                  size: size, scale: 1)
            defer { host.close() }
            guard try await wait(in: host, for: { host.frames[.termCandidate("MapKit")] != nil }),
                  let initial = candidates.snapshot?.candidates.map(\.text),
                  host.frames[.termCandidate("хедхантере")] != nil,
                  host.frames[.termCandidate("HeadHunter")] == nil,
                  let search = host.field(in: .zero, placeholder: "Слово или фраза"),
                  host.type("MapKit", into: search) else {
                throw PisaError.message("Candidate rows did not show the spellings in the transcript")
            }
            host.pressReturn()
            try capture("01-selected", in: host)
            let firstOccurrenceElement = InterfaceLayoutElement.termOccurrence(firstOccurrence.id)
            guard try await wait(in: host, for: { host.frames[firstOccurrenceElement] != nil }),
                  let occFrame = host.frames[firstOccurrenceElement],
                  let anchorFrame = host.frames[.termReplacement],
                  let replacementField = host.field(in: .zero, placeholder: "Слово") else {
                throw PisaError.message("Term occurrence card did not render for playback test")
            }
            try captureLayout("term-review-selected-100", in: host)
            let fieldCenter = host.center(of: replacementField)
            let textPoint = CGPoint(x: fieldCenter.x + (occFrame.minX + 120) - anchorFrame.midX,
                                    y: fieldCenter.y + (occFrame.minY + 18) - anchorFrame.midY)
            let bottomRightPoint = CGPoint(x: fieldCenter.x + (occFrame.maxX - 20) - anchorFrame.midX,
                                           y: fieldCenter.y + (occFrame.maxY - 14) - anchorFrame.midY)
            host.click(textPoint)
            guard try await wait(in: host, for: { state.playingSegmentID == firstOccurrence.segmentID }) else {
                throw PisaError.message("Clicking the occurrence card text did not start playback")
            }
            try captureLayout("term-review-playing-100", in: host)
            host.click(bottomRightPoint)
            guard try await wait(in: host, for: { state.playingSegmentID == nil }) else {
                throw PisaError.message("Clicking the occurrence card surface again did not stop playback")
            }
            host.click(bottomRightPoint)
            guard try await wait(in: host, for: { state.playingSegmentID == firstOccurrence.segmentID }) else {
                throw PisaError.message("Clicking the bottom-right area of the occurrence card did not start playback")
            }
            host.click(textPoint)
            guard try await wait(in: host, for: { state.playingSegmentID == nil }) else {
                throw PisaError.message("Clicking the occurrence card again did not stop playback")
            }
            state.stopPlayback()
            let suggestion = InterfaceLayoutElement.termSuggestion("Cluster Kubernetes")
            guard let replacement = host.field(in: .zero, placeholder: "Слово"),
                  host.type("Kubernetes", into: replacement),
                  try await wait(in: host, for: { host.frames[suggestion] != nil }) else {
                throw PisaError.message("Replacement field did not show the dictionary suggestion")
            }
            host.pressKey("\u{f701}", keyCode: 125)
            host.pressReturn()
            guard replacement.currentEditor()?.string == "Cluster Kubernetes",
                  !state.canUndoTermReplacement(meetingID: meeting.id),
                  host.type("Kubernetes", into: replacement),
                  try await wait(in: host, for: { host.frames[suggestion] != nil }) else {
                throw PisaError.message("Return did not fill the selected suggestion without applying a correction")
            }
            // With the same dropdown visible but no selected row, Return still submits the typed correction.
            guard try await wait(in: host, for: {
                host.pressReturn(settle: false)
                return state.canUndoTermReplacement(meetingID: meeting.id)
            }) else {
                throw PisaError.message("Term review did not save the correction")
            }
            let expectedAfterCorrection = initial.filter { $0 != "MapKit" }
            guard candidates.snapshot?.candidates.map(\.text) == expectedAfterCorrection,
                  try await wait(in: host, for: { host.frames[.termCandidate("MapKit")] == nil &&
                      host.frames[.termCandidate("LLM")] != nil && host.frames[.termCandidate("Qwen3-ASR")] != nil }),
                  let current = state.meetings.first(where: { $0.id == meeting.id }),
                  TranscriptTerms.candidates(in: [current.segments[0]], vocabulary: "").contains(where: { $0.text == "Kubernetes" }) else {
                throw PisaError.message("Correction changed unrelated rows or the fixture cannot detect a rescan")
            }

            try capture("02-corrected", in: host)
            try click(.termCandidate("LLM"), relativeTo: .termSearch, placeholder: "Слово или фраза", in: host)
            guard host.field(in: .zero, placeholder: "Слово")?.stringValue == "LLM" else {
                throw PisaError.message("The next candidate did not open")
            }
            try click(.termAdd, relativeTo: .termReplacement, placeholder: "Слово", in: host)
            let expectedAfterAddition = expectedAfterCorrection.filter { $0 != "LLM" }
            guard state.preferences.vocabulary == TranscriptTerms.adding("LLM", to: originalVocabulary) else {
                throw PisaError.message("The selected term was not saved to the dictionary")
            }
            guard candidates.snapshot?.candidates.map(\.text) == expectedAfterAddition,
                  try await wait(in: host, for: { host.frames[.termCandidate("LLM")] == nil &&
                      host.frames[.termCandidate("Qwen3-ASR")] != nil }),
                  let undo = host.frames[.termUndo] else {
                throw PisaError.message("Adding to the dictionary reset the candidate list or kept a known term")
            }
            try capture("03-dictionary", in: host)
            host.click(CGPoint(x: undo.midX, y: undo.midY))
            guard !state.canUndoTermReplacement(meetingID: meeting.id),
                  candidates.snapshot?.candidates.map(\.text) == initial.filter({ $0 != "LLM" }),
                  try await wait(in: host, for: { host.frames[.termCandidate("MapKit")] != nil &&
                      host.frames[.termCandidate("LLM")] == nil }) else {
                throw PisaError.message("Undo did not restore the candidate list while preserving the dictionary addition")
            }
            try capture("04-undone", in: host)
        }

        // Reopen after a saved edit made outside the dialog invalidates its prewarmed list.
        guard let current = state.meetings.first(where: { $0.id == meeting.id }) else {
            throw PisaError.message("The corrected meeting is missing")
        }
        let qwen = TranscriptTerms.matches("Qwen3-ASR", in: current.segments)
        guard !qwen.isEmpty else { throw PisaError.message("The second candidate has no test occurrences") }
        try state.replaceTerms(qwen, with: "модель", meetingID: meeting.id)
        let reopened = LayoutHost(TermReview(meeting: current, candidateList: candidates).environmentObject(state),
                                  size: size, scale: 1.2)
        defer { reopened.close() }
        guard reopened.frames[.termCandidate("Qwen3-ASR")] == nil else {
            throw PisaError.message("Reopening showed an old candidate before the scan")
        }
        guard try await wait(in: reopened, for: { reopened.frames[.termCandidate("хедхантере")] != nil }) else {
            throw PisaError.message("Reopening did not show the refreshed candidates")
        }
        guard reopened.frames[.termCandidate("Qwen3-ASR")] == nil else {
            throw PisaError.message("Reopening showed an old candidate after the scan")
        }
        try capture("05-large-reopen", in: reopened)
        print("TERM_REVIEW_INTERFACE_OK observed_labels stable_corrections stable_dictionary_add undo fresh_reopen")
    }
}

@MainActor
private final class LayoutSuite {
    private(set) var checks = 0
    private(set) var failures = 0
    private var scenario = ""

    private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !condition() {
            failures += 1
            fputs("FAIL [\(scenario)] \(message)\n", stderr)
        }
    }

    private func equal(_ actual: CGFloat, _ expected: CGFloat, _ message: String) {
        check(abs(actual - expected) <= 0.5, "\(message) (actual \(actual), expected \(expected) pt)")
    }

    private func frames(_ elements: [InterfaceLayoutElement], in host: LayoutHost) -> [CGRect]? {
        let ready = host.wait { elements.allSatisfy { host.frames[$0]?.isEmpty == false } }
        check(ready, "rendered \(elements); found \(host.frames.keys)")
        return ready ? elements.compactMap { host.frames[$0] } : nil
    }

    private func saveScreenshot(_ name: String, in host: LayoutHost) throws {
        guard let path = ProcessInfo.processInfo.environment["PISA_LAYOUT_SCREENSHOTS"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try host.savePNG(to: directory.appendingPathComponent(name + ".png"))
    }

    func checkDragAndDrop(state: AppState) throws {
        guard let folderID = state.saveFolder("Обсуждения с командой") else {
            throw PisaError.message("Could not create the drag-and-drop folder fixture")
        }
        var meeting = Meeting(title: "Планирование", source: "Тестовое аудио")
        meeting.status = .ready
        state.update(meeting)

        for (size, scale) in [(CGSize(width: 1200, height: 800), 1.0), (CGSize(width: 980, height: 660), 1.2)] {
            let percent = Int(scale * 100)
            state.select(nil)
            scenario = "file drop overlay, \(percent)%"
            let window = LayoutHost(MainView().environmentObject(state), size: size, scale: scale)
            defer { window.close() }
            window.settle()
            check(window.frames[.audioImportOverlay] == nil, "normal window has no drop overlay")
            let overlay = LayoutHost(
                MainView().environmentObject(state).environment(\.showsAudioImportDropForTest, true),
                size: size, scale: scale
            )
            defer { overlay.close() }
            if let measured = frames([.audioImportOverlay, .audioImportOverlayIcon, .audioImportOverlayHeading], in: overlay) {
                let (surface, icon, heading) = (measured[0], measured[1], measured[2])
                check(overlay.bounds.contains(surface) && surface.contains(icon) && surface.contains(heading),
                      "drop icon and heading fit inside the window overlay")
                equal(surface.midX, overlay.bounds.midX, "overlay is horizontally centered")
                equal(surface.midY, overlay.bounds.midY, "overlay is vertically centered")
                equal(heading.minY - icon.maxY, PisaDesign.Spacing.content, "icon and heading use shared spacing")
                equal(heading.midX, surface.midX, "heading is centered in the overlay")
            }
            try saveScreenshot("audio-import-drop-\(percent)", in: overlay)

            scenario = "sidebar drop highlights, \(percent)%"
            let targets: [(RecordingDropDestination, String, InterfaceLayoutElement)] = [
                (.folder(folderID), "folder", .sidebarFolder(folderID)),
                (.folder(nil), "unfiled", .sidebarUnfiled),
                (.trash, "trash", .sidebarTrash)
            ]
            for (target, name, row) in targets {
                let highlighted = LayoutHost(
                    MainView().environmentObject(state).environment(\.recordingDropDestinationForTest, target),
                    size: size, scale: scale
                )
                defer { highlighted.close() }
                check(window.frames[.sidebarDropHighlight(target)] == nil, "ordinary row has no drop highlight")
                if let baseline = frames([row], in: window)?.first,
                   let measured = frames([row, .sidebarDropHighlight(target), .sidebarRecording(meeting.id)], in: highlighted) {
                    let (targetRow, fill, recording) = (measured[0], measured[1], measured[2])
                    check(targetRow == baseline, "drop highlight leaves the target row geometry unchanged")
                    check(fill == targetRow, "drop highlight fills the target row")
                    check(highlighted.bounds.contains(fill) && !fill.intersects(recording),
                          "drop highlight fits its row without covering a recording")
                }
                try saveScreenshot("recording-drop-\(name)-\(percent)", in: highlighted)
            }

            if let row = frames([.sidebarRecording(meeting.id)], in: window)?.first {
                window.click(row.center)
                check(window.wait { state.selection == meeting.id }, "a click still selects a draggable recording")
            }
            state.demo = true
            check(overlay.wait { overlay.frames[.audioImportOverlay] == nil }, "demo suppresses the targeted file overlay")
            state.demo = false
        }
    }

    func checkTranscriptReview(state: AppState) async throws {
        var meeting = Meeting(title: "Подготовка к выставке", source: "Тестовое аудио")
        meeting.status = .ready
        meeting.duration = 15
        let first = TranscriptSegment(start: 1, end: 4, speaker: "Анна", text: "Уточним дату")
        let second = TranscriptSegment(start: 5, end: 10, speaker: "Я", text: "Привезём три плаката")
        let third = TranscriptSegment(start: 11, end: 15, speaker: "Анна", text: "Спасибо")
        meeting.segments = [first, second, third]
        let report = TranscriptReviewReport(schemaVersion: 1, meetingID: meeting.id, marks: [
            .init(segmentID: first.id, originalText: first.text, reason: "Дата звучит неотчётливо"),
            .init(segmentID: third.id, originalText: "Другая фраза", reason: "Устаревшая отметка"),
            .init(segmentID: second.id, originalText: second.text, reason: "Число отличается от произнесённого",
                  reading: "Привезём четыре плаката", evidence: "В начале реплики слышно полное числительное. Дальше участники отдельно обсуждают, куда повесить каждый плакат. При проверке использовалась дорожка говорящего, на которой слышен конец фразы.")
        ])
        let url = state.library.transcriptReviewURL(meeting.id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(report).write(to: url, options: .atomic)
        state.modelSetup.phase = .ready
        state.preferences.summaryOnboardingAcknowledged = true
        for (size, scale) in [(CGSize(width: 980, height: 660), 1.2), (CGSize(width: 1200, height: 800), 1.0)] {
            scenario = "transcript review \(Int(size.width)), \(Int(scale * 100))%"
            state.update(meeting)
            state.select(meeting.id)
            let host = LayoutHost(MainView().environmentObject(state), size: size, scale: scale)
            defer { host.close() }
            let deadline = ContinuousClock.now + .seconds(5)
            while host.frames[.reviewDisclosure(second.id)] == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
                host.settle()
            }
            guard let collapsed = frames([.reviewDisclosure(second.id), .reviewReason(second.id)], in: host) else { continue }
            check(host.frames[.reviewReason(first.id)] != nil && host.frames[.reviewDisclosure(first.id)] == nil,
                  "a reason without a reading or evidence is visible without a disclosure")
            check(host.frames[.reviewDetails(second.id)] == nil && host.frames[.reviewReason(third.id)] == nil,
                  "only the matching row shows a reason and its details start collapsed")
            try saveScreenshot("review-collapsed-\(Int(size.width))", in: host)
            host.click(collapsed[0].center)
            guard let expanded = frames([.reviewReason(second.id), .reviewDetails(second.id)], in: host) else { continue }
            check(expanded[1].minY >= expanded[0].maxY && expanded[1].height > 0, "the expanded details follow the reason")
            if let viewport = host.scrollToBottom(containing: collapsed[0].center),
               let visible = host.frames[.reviewDetails(second.id)] {
                check(visible.maxY <= viewport.maxY + 1, "the end of the review details is reachable")
            } else { check(false, "the transcript scroll view contains the review") }
            try saveScreenshot("review-expanded-\(Int(size.width))", in: host)
            state.editSegmentText("Привезём четыре плаката", from: second, meetingID: meeting.id)
            check(host.wait { host.frames[.reviewReason(second.id)] == nil && host.frames[.reviewDetails(second.id)] == nil },
                  "editing the transcript removes the obsolete review from the same window")
        }

        // Unified "Проверка расшифровки" flow: button/badge, tabs, Tab order, dismiss/undo, save, completion, no-marks default.
        func activeReviewMarks(for targetMeeting: Meeting) -> [UUID: TranscriptReviewReport.Mark] {
            let stored = state.library.transcriptReviewMarks(for: targetMeeting.id)
            return targetMeeting.segments.reduce(into: [:]) { active, segment in
                if let mark = stored[segment.id], mark.matches(segment) {
                    active[segment.id] = mark
                }
            }
        }
        state.update(meeting)
        state.select(meeting.id)
        let reviewMarks = activeReviewMarks(for: meeting)
        check(reviewMarks.count == 2 && reviewMarks[first.id] != nil && reviewMarks[second.id] != nil && reviewMarks[third.id] == nil,
              "activeReviewMarks loads only the two active matching marks")

        func waitAsync(in host: LayoutHost, line: UInt = #line, _ condition: () -> Bool) async throws {
            for _ in 0..<250 {
                host.settle()
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw PisaError.message("Transcript review fixture did not settle (line \(line), focus: \(String(describing: host.focusedElement)), frames: \(host.frames.keys))")
        }

        func probeWidth<Content: View>(_ content: Content, scale: CGFloat) -> CGFloat {
            let probe = NSHostingView(
                rootView: content
                    .fixedSize()
                    .environment(\.appTextScale, scale)
                    .environment(\.locale, Locale(identifier: "ru_RU"))
            )
            probe.sizingOptions = [.intrinsicContentSize]
            probe.layoutSubtreeIfNeeded()
            return probe.fittingSize.width
        }

        func probeHeight<Content: View>(_ content: Content, width: CGFloat, scale: CGFloat) -> CGFloat {
            let probe = NSHostingView(
                rootView: content
                    .frame(width: width, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.appTextScale, scale)
                    .environment(\.locale, Locale(identifier: "ru_RU"))
            )
            probe.sizingOptions = [.intrinsicContentSize]
            probe.layoutSubtreeIfNeeded()
            return probe.fittingSize.height
        }

        func checkReviewButtonNotTruncated(in host: LayoutHost, scale: CGFloat, buttonSize: ActionButtonSize, context: String) {
            guard let measured = frames([.firstMeetingAction, .reviewTranscriptButton, .reviewTranscriptLabel, .reviewTranscriptBadge], in: host) else { return }
            let (firstAction, reviewBtn, labelFrame, badge) = (measured[0], measured[1], measured[2], measured[3])
            let titleStyle = buttonSize == .small ? PisaDesign.Typography.smallButton : PisaDesign.Typography.button
            let longestWordWidth = probeWidth(screenText("расшифровку").textStyle(titleStyle), scale: scale)
            let requiredHeight = probeHeight(
                screenText("Проверить расшифровку")
                    .textStyle(titleStyle)
                    .multilineTextAlignment(.leading),
                width: labelFrame.width,
                scale: scale
            )
            let twoDigitBadgeWidth = probeWidth(
                screenText(verbatim: "99")
                    .textStyle(PisaDesign.Typography.footnoteMedium)
                    .monospacedDigit()
                    .padding(.horizontal, PisaDesign.Spacing.inline)
                    .padding(.vertical, PisaDesign.Spacing.hairline),
                scale: scale
            )
            check(firstAction.maxY <= reviewBtn.minY + 0.5, "\(context): review button stacks below voice labeling button")
            check(host.bounds.contains(reviewBtn), "\(context): review button fits inside window without clipping")
            check(badge.width > 0 && badge.height > 0 && reviewBtn.insetBy(dx: -0.5, dy: -0.5).contains(badge),
                  "\(context): review count badge renders cleanly inside the review button without clipping")
            check(reviewBtn.insetBy(dx: -0.5, dy: -0.5).contains(labelFrame),
                  "\(context): review button title renders inside the review button without clipping")
            check(labelFrame.minY - reviewBtn.minY >= PisaDesign.Spacing.compact - 0.5
                  && reviewBtn.maxY - labelFrame.maxY >= PisaDesign.Spacing.compact - 0.5,
                  "\(context): review button title keeps vertical padding from button edges")
            check(labelFrame.width >= longestWordWidth - 0.5,
                  "\(context): review button fits longest word without mid-word truncation (\(labelFrame.width) >= \(longestWordWidth))")
            check(labelFrame.height >= requiredHeight - 0.5,
                  "\(context): review button title fits vertically without line truncation (\(labelFrame.height) >= \(requiredHeight))")
            check(labelFrame.maxX + PisaDesign.Spacing.inline <= badge.minX + 0.5,
                  "\(context): review button title and badge do not overlap")
            check(badge.maxX - labelFrame.minX >= longestWordWidth + PisaDesign.Spacing.inline + twoDigitBadgeWidth - 0.5,
                  "\(context): review button fits longest word and 2-digit badge (\(badge.maxX - labelFrame.minX) >= \(longestWordWidth + PisaDesign.Spacing.inline + twoDigitBadgeWidth))")
        }

        equal(MeetingView.detailsColumnWidth(for: 1.0), 244, "details column keeps pre-d71baec base width")
        equal(MeetingView.detailsPopoverWidth(for: 1.0), 256, "details popover keeps pre-d71baec base width")

        // 1. Verify .reviewTranscriptButton + badge in MainView at 1200x800 (100%), 1200x800 (120%), and narrow 980x660 (120%) Details popover.
        for (size, scale, screenshotName) in [
            (CGSize(width: 1200, height: 800), CGFloat(1.0), "transcript-review-main-badge"),
            (CGSize(width: 1200, height: 800), CGFloat(1.2), "transcript-review-main-120")
        ] {
            scenario = "transcript review button \(Int(size.width))x\(Int(size.height)), \(Int(scale * 100))%"
            let host = LayoutHost(MainView().environmentObject(state), size: size, scale: scale)
            defer { host.close() }
            try await waitAsync(in: host) {
                host.frames[.firstMeetingAction] != nil &&
                    host.frames[.reviewTranscriptButton] != nil &&
                    host.frames[.reviewTranscriptLabel] != nil &&
                    host.frames[.reviewTranscriptBadge] != nil &&
                    host.frames[.reviewDisclosure(second.id)] != nil
            }
            check(host.frames[.detailsButton] == nil, "wide window shows inline details column instead of Details button")
            checkReviewButtonNotTruncated(in: host, scale: scale, buttonSize: .regular,
                                          context: "main \(Int(scale * 100))%")
            try saveScreenshot(screenshotName, in: host)
        }

        do {
            scenario = "transcript review narrow 980x660, 120% Details popover"
            let narrowHost = LayoutHost(MainView().environmentObject(state),
                                        size: CGSize(width: 980, height: 660), scale: 1.2)
            defer { narrowHost.close() }
            try await waitAsync(in: narrowHost) {
                narrowHost.frames[.detailsButton] != nil && narrowHost.frames[.reviewDisclosure(second.id)] != nil
            }
            check(narrowHost.frames[.reviewTranscriptButton] == nil,
                  "narrow 980x660 window keeps the review button inside the Details popover")

            for popoverScale in [CGFloat(1.0), CGFloat(1.2)] {
                let popoverHost = LayoutHost(
                    MeetingView(meeting: meeting, dateReference: .now)
                        .environmentObject(state)
                        .environment(\.showsMeetingDetailsPopoverForTest, true),
                    size: CGSize(width: MeetingView.detailsPopoverWidth(for: popoverScale), height: 360),
                    scale: popoverScale
                )
                defer { popoverHost.close() }
                try await waitAsync(in: popoverHost) {
                    popoverHost.frames[.firstMeetingAction] != nil &&
                        popoverHost.frames[.reviewTranscriptButton] != nil &&
                        popoverHost.frames[.reviewTranscriptLabel] != nil &&
                        popoverHost.frames[.reviewTranscriptBadge] != nil
                }
                checkReviewButtonNotTruncated(in: popoverHost, scale: popoverScale, buttonSize: .small,
                                              context: "popover \(Int(popoverScale * 100))%")
                if popoverScale == 1.2 {
                    try saveScreenshot("transcript-review-popover-120", in: popoverHost)
                }
            }
        }

        func verifySegmentsInitialLayout(in host: LayoutHost, scalePercent: Int) throws {
            guard let measured = frames([
                .reviewTabSegments, .reviewTabTerms,
                .reviewSegmentItem(first.id), .reviewSegmentItem(second.id),
                .reviewSegmentEditor, .reviewSegmentSave, .reviewSegmentDismiss, .termDone
            ], in: host) else { return }
            let (tabSegments, tabTerms, firstRow, secondRow, editor, saveBtn, dismissBtn, doneBtn) = (
                measured[0], measured[1], measured[2], measured[3], measured[4], measured[5], measured[6], measured[7]
            )
            check(host.frames[.reviewSegmentItem(third.id)] == nil,
                  "stale review mark does not appear at \(scalePercent)%")
            check(host.frames[.termSearch] == nil,
                  "sheet with active marks defaults to the segments tab at \(scalePercent)%")
            check(measured.allSatisfy { host.bounds.contains($0) },
                  "all segment review controls fit inside sheet bounds at \(scalePercent)%")
            check(tabSegments.maxX <= tabTerms.minX + 0.5,
                  "segmented tab buttons do not overlap at \(scalePercent)%")
            check(tabTerms.maxY <= firstRow.minY + 0.5,
                  "segment list starts below the tab bar at \(scalePercent)%")
            check(firstRow.maxY <= secondRow.minY + 0.5,
                  "flagged segment rows stack without overlap at \(scalePercent)%")
            check(firstRow.maxX < editor.minX,
                  "segment list and detail editor sit in distinct columns at \(scalePercent)%")
            check(editor.maxY <= saveBtn.minY + 0.5 && editor.maxY <= dismissBtn.minY + 0.5,
                  "segment action buttons sit below the text editor at \(scalePercent)%")
            check(saveBtn.maxX <= dismissBtn.minX + 0.5 && abs(saveBtn.midY - dismissBtn.midY) <= 1,
                  "save and dismiss buttons align side-by-side without overlap at \(scalePercent)%")
            check(doneBtn.maxX <= host.bounds.maxX && tabTerms.maxX <= doneBtn.maxX,
                  "Done button sits inside the header at \(scalePercent)%")
            check(host.textEditor(for: .reviewSegmentEditor)?.string == first.displayText,
                  "first matching segment text loads into the editor at \(scalePercent)%")
        }

        // 2. Verify 120% initial segments layout and screenshot.
        do {
            scenario = "unified transcript review sheet, 120%"
            let host120 = LayoutHost(TermReview(meeting: meeting, initialReviewMarks: reviewMarks).environmentObject(state),
                                     size: CGSize(width: 940, height: 660), scale: 1.2)
            defer { host120.close() }
            try await waitAsync(in: host120) {
                host120.frames[.reviewSegmentItem(first.id)] != nil &&
                    host120.frames[.reviewSegmentEditor] != nil &&
                    host120.frames[.reviewSegmentSave] != nil &&
                    host120.frames[.reviewSegmentDismiss] != nil
            }
            try verifySegmentsInitialLayout(in: host120, scalePercent: 120)
            try saveScreenshot("transcript-review-sheet-segments-120", in: host120)
        }

        // 3. Verify 100% segments layout, Tab/Shift+Tab order + focus fills, dismiss/undo, save, completion, and Go to Terms.
        do {
            scenario = "unified transcript review sheet, 100%"
            let host = LayoutHost(TermReview(meeting: meeting, initialReviewMarks: reviewMarks).environmentObject(state),
                                  size: CGSize(width: 940, height: 660), scale: 1.0)
            defer { host.close() }
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(first.id)] != nil &&
                    host.frames[.reviewSegmentEditor] != nil &&
                    host.frames[.reviewSegmentSave] != nil &&
                    host.frames[.reviewSegmentDismiss] != nil
            }
            try verifySegmentsInitialLayout(in: host, scalePercent: 100)
            try saveScreenshot("transcript-review-sheet-segments", in: host)

            func tab(_ expected: InterfaceLayoutElement, backwards: Bool = false, line: UInt = #line) async throws {
                host.tab(backwards: backwards)
                try await waitAsync(in: host, line: line) { host.focusedElement == expected || !host.windowIsFirstResponder }
                try host.requireFocus(expected, line: line)
            }
            func replaceSegmentEditorText(_ text: String) throws -> NSTextView {
                let editor = try host.focusTextEditor(for: .reviewSegmentEditor)
                let length = (editor.string as NSString).length
                editor.setSelectedRange(NSRange(location: 0, length: length))
                editor.insertText(text, replacementRange: editor.selectedRange())
                host.settle()
                return editor
            }

            // (c) Tab and Shift+Tab on "Реплики" tab + focus fill without outer focus ring.
            host.blur()
            let neutral = host.snapshotBitmap()
            try await tab(.reviewTabSegments)
            try host.requireFocusFill(.reviewTabSegments, from: neutral)
            try await tab(.reviewTabTerms)
            let beforeFirstRow = host.snapshotBitmap()
            try await tab(.reviewSegmentItem(first.id))
            try host.requireFocusFill(.reviewSegmentItem(first.id), from: beforeFirstRow)
            let beforeTabTerms = host.snapshotBitmap()
            try await tab(.reviewTabTerms, backwards: true)
            try host.requireFocusFill(.reviewTabTerms, from: beforeTabTerms)
            try await tab(.reviewSegmentItem(first.id))
            try await tab(.reviewSegmentItem(second.id))
            try await tab(.reviewSegmentEditor)
            try await tab(.reviewSegmentDismiss)
            try await tab(.reviewSegmentEditor, backwards: true)

            _ = try replaceSegmentEditorText("Уточним дату завтра")
            try await waitAsync(in: host) { host.hasKeyView(for: .reviewSegmentSave) }
            let beforeSave = host.snapshotBitmap()
            try await tab(.reviewSegmentSave)
            try host.requireFocusFill(.reviewSegmentSave, from: beforeSave)
            try await tab(.reviewSegmentDismiss)
            let beforeDone = host.snapshotBitmap()
            try await tab(.termDone)
            try host.requireFocusFill(.termDone, from: beforeDone)
            let beforeDismiss = host.snapshotBitmap()
            try await tab(.reviewSegmentDismiss, backwards: true)
            try host.requireFocusFill(.reviewSegmentDismiss, from: beforeDismiss)
            try await tab(.reviewSegmentSave, backwards: true)
            try await tab(.reviewSegmentEditor, backwards: true)
            try await tab(.reviewSegmentItem(second.id), backwards: true)
            try await tab(.reviewSegmentItem(first.id), backwards: true)
            try await tab(.reviewTabTerms, backwards: true)
            try await tab(.reviewTabSegments, backwards: true)
            try await tab(.termDone, backwards: true)

            // Reset draft to match original segment before dismiss test.
            _ = try replaceSegmentEditorText(first.displayText)
            try await waitAsync(in: host) { !host.hasKeyView(for: .reviewSegmentSave) }
            host.blur()

            // (d) Click "Оставить как есть" -> dismiss persists, advances to next segment, undo restores mark.
            try host.clickElement(.reviewSegmentDismiss)
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(first.id)] == nil &&
                    host.frames[.reviewSegmentItem(second.id)] != nil &&
                    host.frames[.reviewSegmentUndo] != nil
            }
            let rawAfterDismiss = state.library.transcriptReviewMarks(for: meeting.id)
            let afterDismiss = activeReviewMarks(for: meeting)
            check(rawAfterDismiss[first.id] == nil && rawAfterDismiss[second.id] != nil &&
                  afterDismiss.count == 1 && afterDismiss[first.id] == nil && afterDismiss[second.id] != nil,
                  "dismissing a mark persists dismissal and keeps remaining marks active")
            check(host.textEditor(for: .reviewSegmentEditor)?.string == second.displayText,
                  "dismissing advances selection to the next flagged segment")

            try host.clickElement(.reviewSegmentUndo)
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(first.id)] != nil &&
                    host.frames[.reviewSegmentUndo] == nil
            }
            let rawAfterUndo = state.library.transcriptReviewMarks(for: meeting.id)
            let afterUndo = activeReviewMarks(for: meeting)
            check(rawAfterUndo[first.id] != nil && rawAfterUndo[second.id] != nil &&
                  afterUndo.count == 2 && afterUndo[first.id] != nil && afterUndo[second.id] != nil,
                  "undoing dismissal restores the persisted review mark")
            check(host.textEditor(for: .reviewSegmentEditor)?.string == first.displayText,
                  "undoing dismissal restores selection to the first segment")

            // (e) Edit and save both flagged segments -> completion state -> "Перейти к терминам".
            _ = try replaceSegmentEditorText("Уточним дату завтра")
            try await waitAsync(in: host) { host.hasKeyView(for: .reviewSegmentSave) }
            try host.clickElement(.reviewSegmentSave)
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(first.id)] == nil &&
                    host.frames[.reviewSegmentItem(second.id)] != nil &&
                    host.frames[.reviewSegmentUndo] != nil
            }
            let updatedAfterFirstSave = state.meetings.first { $0.id == meeting.id }
            check(updatedAfterFirstSave?.segments.first(where: { $0.id == first.id })?.text == "Уточним дату завтра",
                  "saving segment edit persists updated transcript text")
            let activeAfterFirstSave = updatedAfterFirstSave.map { activeReviewMarks(for: $0) } ?? [:]
            check(activeAfterFirstSave.count == 1 && activeAfterFirstSave[first.id] == nil && activeAfterFirstSave[second.id] != nil,
                  "saving segment edit clears the old active review mark")

            _ = try replaceSegmentEditorText("Привезём четыре плаката")
            try await waitAsync(in: host) { host.hasKeyView(for: .reviewSegmentSave) }
            if let editorFrame = host.frames[.reviewSegmentEditor] {
                _ = host.scrollToBottom(containing: editorFrame.center)
            }
            try host.clickElement(.reviewSegmentSave)
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(second.id)] == nil &&
                    host.frames[.reviewGoToTerms] != nil &&
                    host.frames[.reviewSegmentEditor] == nil
            }
            if let goToTerms = host.frames[.reviewGoToTerms] {
                check(host.bounds.contains(goToTerms), "Go to Terms button fits inside completion view")
            }
            try saveScreenshot("transcript-review-sheet-done", in: host)

            try host.clickElement(.reviewGoToTerms)
            try await waitAsync(in: host) {
                host.frames[.termSearch] != nil && host.frames[.reviewGoToTerms] == nil
            }
            try saveScreenshot("transcript-review-sheet-terms", in: host)
        }

        // (f) TermReview with NO review marks defaults immediately to "Термины и словарь".
        do {
            scenario = "unified transcript review without marks"
            var cleanMeeting = Meeting(title: "Чистая расшифровка", source: "Тестовое аудио")
            cleanMeeting.status = .ready
            cleanMeeting.duration = 10
            cleanMeeting.segments = [
                TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Обсудили MapKit и Qwen3-ASR.")
            ]
            state.update(cleanMeeting)
            let cleanHost = LayoutHost(TermReview(meeting: cleanMeeting).environmentObject(state),
                                       size: CGSize(width: 940, height: 660), scale: 1.0)
            defer { cleanHost.close() }
            try await waitAsync(in: cleanHost) {
                cleanHost.frames[.reviewTabSegments] != nil &&
                    cleanHost.frames[.reviewTabTerms] != nil &&
                    cleanHost.frames[.termSearch] != nil &&
                    cleanHost.frames[.termDone] != nil
            }
            check(cleanHost.frames[.reviewSegmentEditor] == nil && cleanHost.frames[.reviewGoToTerms] == nil,
                  "meeting without review marks opens directly on the terms tab")
        }

        func replaceEditorText(_ text: String, in host: LayoutHost) throws -> NSTextView {
            let editor = try host.focusTextEditor(for: .reviewSegmentEditor)
            let length = (editor.string as NSString).length
            editor.setSelectedRange(NSRange(location: 0, length: length))
            editor.insertText(text, replacementRange: editor.selectedRange())
            host.settle()
            return editor
        }

        func moveTab(_ expected: InterfaceLayoutElement, backwards: Bool = false, in host: LayoutHost, line: UInt = #line) async throws {
            host.tab(backwards: backwards)
            try await waitAsync(in: host, line: line) { host.focusedElement == expected || !host.windowIsFirstResponder }
            try host.requireFocus(expected, line: line)
        }

        func persistedMeeting(id: UUID) throws -> Meeting? {
            try state.library.loadAll().meetings.first { $0.id == id }
        }

        func makeFlaggedMeeting(
            title: String,
            segments: [TranscriptSegment],
            flagged: [(Int, String)]
        ) throws -> (Meeting, [UUID: TranscriptReviewReport.Mark]) {
            var created = Meeting(title: title, source: "Тестовое аудио")
            created.status = .ready
            created.duration = max(10, segments.last?.end ?? 10)
            created.segments = segments
            let marks = flagged.map { index, reason in
                TranscriptReviewReport.Mark(
                    segmentID: segments[index].id,
                    originalText: segments[index].text,
                    reason: reason
                )
            }
            let report = TranscriptReviewReport(schemaVersion: 1, meetingID: created.id, marks: marks)
            let reportURL = state.library.transcriptReviewURL(created.id)
            try FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(report).write(to: reportURL, options: .atomic)
            state.update(created)
            return (created, activeReviewMarks(for: created))
        }

        func applyTermReplacement(
            searchTerm: String,
            replacementText: String,
            expectedSegmentID: UUID,
            in host: LayoutHost,
            meetingID: UUID
        ) async throws {
            try host.clickElement(.reviewTabTerms)
            try await waitAsync(in: host) {
                host.frames[.termSearch] != nil &&
                    host.field(in: .zero, placeholder: "Слово или фраза") != nil
            }
            guard let searchField = host.field(in: .zero, placeholder: "Слово или фраза"),
                  host.type(searchTerm, into: searchField) else {
                throw PisaError.message("Could not type search query '\(searchTerm)' on terms tab")
            }
            host.pressReturn()
            let updatedSegments = state.meetings.first(where: { $0.id == meetingID })?.segments ?? []
            guard let expectedOccurrence = TranscriptTerms.matches(searchTerm, in: updatedSegments)
                .first(where: { $0.segmentID == expectedSegmentID }) else {
                throw PisaError.message("Expected occurrence for '\(searchTerm)' in segment \(expectedSegmentID)")
            }
            try await waitAsync(in: host) {
                host.frames[.termOccurrence(expectedOccurrence.id)] != nil &&
                    host.frames[.termReplacement] != nil &&
                    host.field(in: .zero, placeholder: "Слово") != nil
            }
            guard let replacementField = host.field(in: .zero, placeholder: "Слово"),
                  host.type(replacementText, into: replacementField) else {
                throw PisaError.message("Could not type replacement '\(replacementText)' on terms tab")
            }
            try await waitAsync(in: host) { host.hasKeyView(for: .termApply) }
            try host.clickElement(.termApply)
            try await waitAsync(in: host) { state.canUndoTermReplacement(meetingID: meetingID) }
        }

        // (g) #3 Per-segment unsaved draft preservation + close guard ("Готово") + Tab/Shift+Tab + discard/clean dismiss.
        do {
            scenario = "transcript review unsaved draft preservation and close guard"
            let seg1 = TranscriptSegment(start: 0, end: 4, speaker: "Анна", text: "Уточним дату")
            let seg2 = TranscriptSegment(start: 5, end: 9, speaker: "Я", text: "Привезём три плаката")
            let (draftMeeting, draftMarks) = try makeFlaggedMeeting(
                title: "Черновики реплик",
                segments: [seg1, seg2],
                flagged: [(0, "Уточнить дату"), (1, "Проверить число")]
            )

            let host = LayoutHost(
                TermReview(meeting: draftMeeting, initialReviewMarks: draftMarks).environmentObject(state),
                size: CGSize(width: 940, height: 660),
                scale: 1.0
            )
            defer { host.close() }
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(seg1.id)] != nil &&
                    host.frames[.reviewSegmentItem(seg2.id)] != nil &&
                    host.frames[.reviewSegmentEditor] != nil &&
                    host.frames[.termDone] != nil
            }
            check(host.textEditor(for: .reviewSegmentEditor)?.string == seg1.displayText,
                  "segment 1 loads its original text initially")

            // Edit segment 1 without saving, switch to segment 2, then back to segment 1.
            _ = try replaceEditorText("Черновик первой реплики", in: host)
            try await waitAsync(in: host) { host.hasKeyView(for: .reviewSegmentSave) }
            try host.clickElement(.reviewSegmentItem(seg2.id))
            try await waitAsync(in: host) { host.textEditor(for: .reviewSegmentEditor)?.string == seg2.displayText }
            check(host.textEditor(for: .reviewSegmentEditor)?.string == seg2.displayText,
                  "switching to segment 2 shows segment 2's own text")
            try host.clickElement(.reviewSegmentItem(seg1.id))
            try await waitAsync(in: host) { host.textEditor(for: .reviewSegmentEditor)?.string == "Черновик первой реплики" }
            check(host.textEditor(for: .reviewSegmentEditor)?.string == "Черновик первой реплики",
                  "switching back to segment 1 preserves the unsaved draft")
            check(host.hasKeyView(for: .reviewSegmentSave),
                  "Save button stays enabled when returning to segment 1 with its unsaved draft")

            // Trigger "Готово" with unsaved draft -> confirmation banner appears, sheet stays open.
            try host.clickElement(.termDone)
            try await waitAsync(in: host) {
                host.frames[.reviewDiscardConfirmationBanner] != nil &&
                    host.frames[.reviewStayButton] != nil &&
                    host.frames[.reviewDiscardConfirmButton] != nil
            }
            check(host.frames[.reviewSegmentEditor] != nil && host.frames[.termDone] != nil,
                  "discard-draft confirmation keeps the TermReview sheet open")
            if let measured = frames([
                .reviewDiscardConfirmationBanner, .reviewStayButton, .reviewDiscardConfirmButton, .termDone, .reviewTabSegments
            ], in: host) {
                let (banner, stayBtn, discardBtn, doneBtn, tabSegments) = (
                    measured[0], measured[1], measured[2], measured[3], measured[4]
                )
                check(host.bounds.contains(banner), "discard-draft banner fits inside sheet bounds")
                check(banner.contains(stayBtn) && banner.contains(discardBtn),
                      "Stay and Discard buttons fit inside discard-draft confirmation banner")
                check(stayBtn.maxX <= discardBtn.minX + 0.5 && abs(stayBtn.midY - discardBtn.midY) <= 1,
                      "Stay and Discard buttons align side-by-side without overlap")
                check(doneBtn.maxY <= banner.minY + 0.5 && banner.maxY <= tabSegments.minY + 0.5,
                      "discard-draft banner sits between header and tab picker without overlap")
            }

            // Initial focus lands on "Остаться"; capture screenshot of confirmation banner state.
            try await waitAsync(in: host) { host.focusedElement == .reviewStayButton }
            try host.requireFocus(.reviewStayButton, line: #line)
            try saveScreenshot("transcript-review-discard-draft-banner", in: host)

            // Verify Tab / Shift+Tab and interior focus fill (no outer focus ring) on both banner buttons.
            try await moveTab(.termDone, backwards: true, in: host)
            let beforeStay = host.snapshotBitmap()
            try await moveTab(.reviewStayButton, in: host)
            try host.requireFocusFill(.reviewStayButton, from: beforeStay)
            let beforeDiscard = host.snapshotBitmap()
            try await moveTab(.reviewDiscardConfirmButton, in: host)
            try host.requireFocusFill(.reviewDiscardConfirmButton, from: beforeDiscard)
            try await moveTab(.reviewTabSegments, in: host)
            try await moveTab(.reviewDiscardConfirmButton, backwards: true, in: host)
            try await moveTab(.reviewStayButton, backwards: true, in: host)
            try await moveTab(.termDone, backwards: true, in: host)

            // Click "Остаться" -> banner disappears, sheet stays open, unsaved draft intact.
            try host.clickElement(.reviewStayButton)
            try await waitAsync(in: host) { host.frames[.reviewDiscardConfirmationBanner] == nil }
            check(host.frames[.reviewStayButton] == nil && host.frames[.reviewDiscardConfirmButton] == nil,
                  "clicking Stay hides the discard-draft confirmation banner")
            check(host.frames[.reviewSegmentEditor] != nil && host.frames[.termDone] != nil,
                  "clicking Stay keeps the TermReview sheet open")
            check(host.textEditor(for: .reviewSegmentEditor)?.string == "Черновик первой реплики",
                  "clicking Stay preserves the unsaved segment draft")

            // Verify clean close dismisses immediately with no confirmation banner.
            let cleanProbe = DismissProbeState()
            let cleanProbeHost = LayoutHost(
                TermReviewDismissProbe(probe: cleanProbe, meeting: draftMeeting, initialReviewMarks: draftMarks)
                    .environmentObject(state),
                size: CGSize(width: 940, height: 680),
                scale: 1.0
            )
            defer { cleanProbeHost.close() }
            try await waitAsync(in: cleanProbeHost) {
                cleanProbeHost.frames[.termDone] != nil && cleanProbeHost.frames[.reviewSegmentEditor] != nil
            }
            try cleanProbeHost.clickElement(.termDone)
            try await waitAsync(in: cleanProbeHost) { cleanProbe.dismissCount == 1 && cleanProbe.path.isEmpty }
            check(cleanProbe.dismissCount == 1 && cleanProbe.path.isEmpty &&
                  cleanProbeHost.frames[.reviewDiscardConfirmationBanner] == nil,
                  "clicking Done without unsaved drafts dismisses immediately with no banner")

            // Verify "Закрыть без сохранения" actually dismisses and leaves segment on disk unchanged.
            let discardProbe = DismissProbeState()
            let discardProbeHost = LayoutHost(
                TermReviewDismissProbe(probe: discardProbe, meeting: draftMeeting, initialReviewMarks: draftMarks)
                    .environmentObject(state),
                size: CGSize(width: 940, height: 680),
                scale: 1.0
            )
            defer { discardProbeHost.close() }
            try await waitAsync(in: discardProbeHost) {
                discardProbeHost.frames[.reviewSegmentEditor] != nil && discardProbeHost.frames[.termDone] != nil
            }
            _ = try replaceEditorText("Черновик к сбросу", in: discardProbeHost)
            try await waitAsync(in: discardProbeHost) { discardProbeHost.hasKeyView(for: .reviewSegmentSave) }
            try discardProbeHost.clickElement(.termDone)
            try await waitAsync(in: discardProbeHost) {
                discardProbeHost.frames[.reviewDiscardConfirmationBanner] != nil &&
                    discardProbeHost.frames[.reviewStayButton] != nil &&
                    discardProbeHost.frames[.reviewDiscardConfirmButton] != nil &&
                    discardProbeHost.hasKeyView(for: .reviewDiscardConfirmButton) &&
                    discardProbeHost.focusedElement == .reviewStayButton
            }
            check(discardProbe.dismissCount == 0 && !discardProbe.path.isEmpty,
                  "clicking Done with unsaved draft keeps sheet open until confirmed")
            try discardProbeHost.clickElement(.reviewDiscardConfirmButton)
            try await waitAsync(in: discardProbeHost) { discardProbe.dismissCount == 1 && discardProbe.path.isEmpty }
            check(discardProbe.dismissCount == 1 && discardProbe.path.isEmpty,
                  "clicking Discard Without Saving dismisses the sheet")
            let persistedDraft = try persistedMeeting(id: draftMeeting.id)
            check(persistedDraft?.segments.first(where: { $0.id == seg1.id })?.text == seg1.text,
                  "discarding unsaved draft leaves the persisted segment unchanged on disk")
        }

        // (h) #1 Cross-tab undo protection (Order A, Order B, and .dismiss invalidation).
        do {
            scenario = "transcript review cross-tab undo protection (Order A)"
            let seg1 = TranscriptSegment(start: 0, end: 4, speaker: "Анна", text: "Уточним Кьювен три")
            let seg2 = TranscriptSegment(start: 5, end: 9, speaker: "Я", text: "Привезём плакат")
            let (orderAMeeting, orderAMarks) = try makeFlaggedMeeting(
                title: "Порядок А",
                segments: [seg1, seg2],
                flagged: [(0, "Проверить термин"), (1, "Проверить число")]
            )
            let host = LayoutHost(
                TermReview(meeting: orderAMeeting, initialReviewMarks: orderAMarks).environmentObject(state),
                size: CGSize(width: 940, height: 660),
                scale: 1.0
            )
            defer { host.close() }
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(seg1.id)] != nil && host.frames[.reviewSegmentEditor] != nil
            }
            _ = try replaceEditorText("Уточним Кьювен три завтра", in: host)
            try await waitAsync(in: host) { host.hasKeyView(for: .reviewSegmentSave) }
            try host.clickElement(.reviewSegmentSave)
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(seg1.id)] == nil && host.frames[.reviewSegmentUndo] != nil
            }

            try await applyTermReplacement(
                searchTerm: "Кьювен",
                replacementText: "Qwen",
                expectedSegmentID: seg1.id,
                in: host,
                meetingID: orderAMeeting.id
            )
            try host.clickElement(.reviewTabSegments)
            try await waitAsync(in: host) {
                host.frames[.termSearch] == nil && host.frames[.reviewSegmentItem(seg2.id)] != nil
            }
            check(host.frames[.reviewSegmentUndo] == nil,
                  "Order A: term replacement on segment 1 invalidates segment undo banner")
            host.blur()
            host.pressKey("z", keyCode: 6, modifiers: [.command], throughApplication: true)
            try await Task.sleep(for: .milliseconds(40))
            host.settle()
            let persistedOrderA = try persistedMeeting(id: orderAMeeting.id)
            check(persistedOrderA?.segments.first(where: { $0.id == seg1.id })?.text == "Уточним Qwen три завтра",
                  "Order A: term replacement on segment 1 stays preserved on disk and cannot be undone by segment undo")
        }

        do {
            scenario = "transcript review cross-tab undo protection (Order B)"
            let segA = TranscriptSegment(start: 0, end: 4, speaker: "Анна", text: "Настроили Кьювен на стенде")
            let segB = TranscriptSegment(start: 5, end: 9, speaker: "Я", text: "Проверим дату")
            let (orderBMeeting, orderBMarks) = try makeFlaggedMeeting(
                title: "Порядок Б",
                segments: [segA, segB],
                flagged: [(1, "Проверить дату")]
            )
            let host = LayoutHost(
                TermReview(meeting: orderBMeeting, initialReviewMarks: orderBMarks).environmentObject(state),
                size: CGSize(width: 940, height: 660),
                scale: 1.0
            )
            defer { host.close() }
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(segB.id)] != nil && host.frames[.reviewSegmentEditor] != nil
            }

            try await applyTermReplacement(
                searchTerm: "Кьювен",
                replacementText: "Qwen",
                expectedSegmentID: segA.id,
                in: host,
                meetingID: orderBMeeting.id
            )
            try host.clickElement(.reviewTabSegments)
            try await waitAsync(in: host) {
                host.frames[.termSearch] == nil &&
                    host.frames[.reviewSegmentEditor] != nil &&
                    host.textEditor(for: .reviewSegmentEditor) != nil
            }
            _ = try replaceEditorText("Проверим дату завтра", in: host)
            try await waitAsync(in: host) { host.hasKeyView(for: .reviewSegmentSave) }
            try host.clickElement(.reviewSegmentSave)
            try await waitAsync(in: host) { host.frames[.reviewSegmentUndo] != nil }
            try host.clickElement(.reviewSegmentUndo)
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentUndo] == nil && host.frames[.reviewSegmentItem(segB.id)] != nil
            }
            let persisted = try persistedMeeting(id: orderBMeeting.id)
            check(persisted?.segments.first(where: { $0.id == segB.id })?.text == "Проверим дату",
                  "Order B: undoing segment B reverts only segment B")
            check(persisted?.segments.first(where: { $0.id == segA.id })?.text == "Настроили Qwen на стенде",
                  "Order B: earlier term replacement on segment A remains intact on disk")
        }

        do {
            scenario = "transcript review dismiss undo invalidation after term edit"
            let segD = TranscriptSegment(start: 0, end: 4, speaker: "Анна", text: "Уточним Кьювен")
            let segKeep = TranscriptSegment(start: 5, end: 9, speaker: "Я", text: "Проверим макет")
            let (dismissMeeting, dismissMarks) = try makeFlaggedMeeting(
                title: "Отмена снятия метки",
                segments: [segD, segKeep],
                flagged: [(0, "Проверить термин"), (1, "Проверить макет")]
            )
            let host = LayoutHost(
                TermReview(meeting: dismissMeeting, initialReviewMarks: dismissMarks).environmentObject(state),
                size: CGSize(width: 940, height: 660),
                scale: 1.0
            )
            defer { host.close() }
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(segD.id)] != nil && host.frames[.reviewSegmentDismiss] != nil
            }
            try host.clickElement(.reviewSegmentDismiss)
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(segD.id)] == nil && host.frames[.reviewSegmentUndo] != nil
            }

            try await applyTermReplacement(
                searchTerm: "Кьювен",
                replacementText: "Qwen",
                expectedSegmentID: segD.id,
                in: host,
                meetingID: dismissMeeting.id
            )
            try host.clickElement(.reviewTabSegments)
            try await waitAsync(in: host) {
                host.frames[.termSearch] == nil && host.frames[.reviewSegmentItem(segKeep.id)] != nil
            }
            check(host.frames[.reviewSegmentUndo] == nil,
                  "modifying a dismissed segment on terms tab hides segment undo banner")
            host.blur()
            host.pressKey("z", keyCode: 6, modifiers: [.command], throughApplication: true)
            try await Task.sleep(for: .milliseconds(40))
            host.settle()
            let marksAfter = state.library.transcriptReviewMarks(for: dismissMeeting.id)
            check(marksAfter[segD.id] == nil && host.frames[.reviewSegmentItem(segD.id)] == nil,
                  "stale dismissed mark cannot be restored after segment text changed on terms tab")
            let persistedDismiss = try persistedMeeting(id: dismissMeeting.id)
            check(persistedDismiss?.segments.first(where: { $0.id == segD.id })?.text == "Уточним Qwen",
                  "term replacement on dismissed segment remains preserved on disk")
        }

        // (i) Extra TermReview bug checks: Cmd+Z editor collision and async tab hijack.
        do {
            scenario = "transcript review Cmd+Z editor collision"
            let seg1 = TranscriptSegment(start: 0, end: 4, speaker: "Анна", text: "Уточним дату")
            let seg2 = TranscriptSegment(start: 5, end: 9, speaker: "Я", text: "Привезём три плаката")
            let (cmdZMeeting, cmdZMarks) = try makeFlaggedMeeting(
                title: "Проверка Cmd+Z",
                segments: [seg1, seg2],
                flagged: [(0, "Уточнить дату"), (1, "Проверить число")]
            )
            let host = LayoutHost(
                TermReview(meeting: cmdZMeeting, initialReviewMarks: cmdZMarks).environmentObject(state),
                size: CGSize(width: 940, height: 660),
                scale: 1.0
            )
            defer { host.close() }
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(seg1.id)] != nil && host.frames[.reviewSegmentEditor] != nil
            }
            _ = try replaceEditorText("Уточним дату завтра", in: host)
            try await waitAsync(in: host) { host.hasKeyView(for: .reviewSegmentSave) }
            try host.clickElement(.reviewSegmentSave)
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentItem(seg1.id)] == nil && host.frames[.reviewSegmentUndo] != nil
            }

            let editor = try host.focusTextEditor(for: .reviewSegmentEditor)
            editor.insertText(" (черновик)", replacementRange: editor.selectedRange())
            host.settle()
            check(host.isFirstResponderTextView, "FormTextEditor holds NSTextView firstResponder before Cmd+Z")
            host.pressKey("z", keyCode: 6, modifiers: [.command], throughApplication: true)
            try await Task.sleep(for: .milliseconds(40))
            host.settle()
            check(host.frames[.reviewSegmentUndo] != nil && host.frames[.reviewSegmentItem(seg1.id)] == nil,
                  "Cmd+Z while FormTextEditor has focus does not trigger segment undo")
            let persistedBeforeUndo = try persistedMeeting(id: cmdZMeeting.id)
            check(persistedBeforeUndo?.segments.first(where: { $0.id == seg1.id })?.text == "Уточним дату завтра",
                  "Cmd+Z while FormTextEditor has focus does not revert segment 1 on disk")

            // Move focus outside the text editor -> Cmd+Z triggers segment undo cleanly.
            let nextFocusTarget: InterfaceLayoutElement = host.hasKeyView(for: .reviewSegmentSave)
                ? .reviewSegmentSave
                : .reviewSegmentDismiss
            try await moveTab(nextFocusTarget, in: host)
            check(!host.isFirstResponderTextView, "focus moved outside NSTextView before Cmd+Z segment undo")
            host.pressKey("z", keyCode: 6, modifiers: [.command], throughApplication: true)
            try await waitAsync(in: host) {
                host.frames[.reviewSegmentUndo] == nil && host.frames[.reviewSegmentItem(seg1.id)] != nil
            }
            let persistedAfterUndo = try persistedMeeting(id: cmdZMeeting.id)
            check(persistedAfterUndo?.segments.first(where: { $0.id == seg1.id })?.text == "Уточним дату",
                  "Cmd+Z outside FormTextEditor triggers segment undo and reverts segment 1 on disk")
        }

        do {
            scenario = "transcript review async marks do not hijack active terms tab"
            let seg = TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Обсудили Кьювен на встрече")
            var asyncMeeting = Meeting(title: "Асинхронная загрузка", source: "Тестовое аудио")
            asyncMeeting.status = .ready
            asyncMeeting.duration = 10
            asyncMeeting.segments = [seg]
            state.update(asyncMeeting)

            let loadedMark = TranscriptReviewReport.Mark(
                segmentID: seg.id,
                originalText: seg.text,
                reason: "Уточнить термин"
            )
            let loadedMarks = [seg.id: loadedMark]
            let gate = AsyncMarkGate()
            defer { gate.release() }

            let asyncHost = LayoutHost(
                TermReview(
                    meeting: asyncMeeting,
                    loadReviewMarks: { _ in
                        await gate.wait()
                        return loadedMarks
                    }
                ).environmentObject(state),
                size: CGSize(width: 940, height: 660),
                scale: 1.0
            )
            defer { asyncHost.close() }
            try await waitAsync(in: asyncHost) {
                asyncHost.frames[.termSearch] != nil && asyncHost.frames[.reviewTabSegments] != nil
            }
            let initialSegmentsTabWidth = asyncHost.frames[.reviewTabSegments]?.width ?? 0
            check(asyncHost.frames[.reviewSegmentEditor] == nil,
                  "TermReview with empty initialReviewMarks starts on terms tab")

            guard let searchField = asyncHost.field(in: .zero, placeholder: "Слово или фраза"),
                  asyncHost.type("Кьювен", into: searchField) else {
                throw PisaError.message("Could not type into terms search field before async marks finished")
            }

            // Allow the async marks load to complete after the user interacted with terms.
            gate.release()
            try await waitAsync(in: asyncHost) {
                (asyncHost.frames[.reviewTabSegments]?.width ?? 0) > initialSegmentsTabWidth + 4
            }
            check(asyncHost.frames[.termSearch] != nil,
                  "async marks finishing after terms interaction does not hijack activeTab away from terms")
            check(asyncHost.frames[.reviewSegmentEditor] == nil,
                  "segment editor remains closed while activeTab stays on terms")
            check(searchField.stringValue == "Кьювен",
                  "terms search input remains intact after async marks finish loading")

            // Confirm the async marks actually loaded and appear when manually switching to Segments.
            try asyncHost.clickElement(.reviewTabSegments)
            try await waitAsync(in: asyncHost) { asyncHost.frames[.reviewSegmentItem(seg.id)] != nil }
            check(asyncHost.frames[.reviewSegmentItem(seg.id)] != nil,
                  "async-loaded review mark is available when user switches to Segments")
        }
    }

    func checkFolderMenu(state: AppState) throws {
        state.modelSetup.phase = .ready
        var meeting = Meeting(title: "Команда трансформации — встреча 1", source: "Системный звук")
        meeting.status = .ready
        let folders: [(String, String)] = [
            ("1–1", "person"),
            ("Встречи", "bubble.left.and.bubble.right"),
            ("Стратегия", "safari"),
            ("Цифровой город", "mappin.and.ellipse"),
            ("Собесы", "person.crop.rectangle"),
            ("Планёрки", FolderIcon.necktie),
            ("Обратная связь", FolderIcon.gavel),
            ("Очень длинное название папки для проверки обрезки перед галочкой", "folder"),
            ("Командное", "waveform.path.ecg")
        ]
        var folderIDs: [String: UUID] = [:]
        for (name, symbol) in folders {
            guard let id = state.saveFolder(name, symbol: symbol) else {
                throw PisaError.message("Не удалось создать папку «\(name)»")
            }
            folderIDs[name] = id
        }
        guard let teamID = folderIDs["Командное"], let syncsID = folderIDs["Планёрки"] else {
            throw PisaError.message("Не найдены тестовые папки")
        }
        meeting.folderID = teamID
        state.update(meeting)

        guard let saved = state.meetings.first(where: { $0.id == meeting.id }) else {
            throw PisaError.message("Тестовая встреча не найдена в состоянии")
        }
        let actions = MeetingActionSet(state: state, meeting: saved)
        guard let sidebarMenu = actions.contextMenuItems.first(where: { $0.title == "Переместить в папку" })?.submenu else {
            throw PisaError.message("В контекстном меню нет подменю «Переместить в папку»")
        }
        let detailsMenu = nativeActionMenu(items: actions.folderMenuItems(beforeNewFolder: {}), minimumWidth: 230)

        scenario = "folder menu geometry"
        for (menu, label) in [(sidebarMenu, "сайдбар"), (detailsMenu, "карточка встречи")] {
            check(!menu.showsStateColumn, "\(label): не должно быть левой колонки галочек")
            let rows = menu.items.compactMap { item -> (NSMenuItem, IconActionMenuRowView)? in
                guard !item.isSeparatorItem else { return nil }
                guard let view = item.view as? IconActionMenuRowView else {
                    check(false, "\(label): у пункта «\(item.title)» отсутствует IconActionMenuRowView")
                    return nil
                }
                return (item, view)
            }
            check(rows.count == folders.count + 2, "\(label): все папки плюс «Без папки» и «Новая папка…»")
            check(menu.items.filter { $0.state == .on }.map(\.title) == ["Командное"], "\(label): state == .on только у «Командное»")

            var expectedIconMinX: CGFloat?
            var expectedTitleMinX: CGFloat?
            var expectedCheckMinX: CGFloat?
            for (item, row) in rows {
                row.layout()
                check(item.image?.isTemplate == true, "\(label): «\(item.title)» хранит template-иконку")
                check(row.iconView.image != nil, "\(label): «\(item.title)» показывает иконку слева")
                let iconFrame = row.iconView.frame
                let titleFrame = row.titleLabel.frame
                let checkFrame = row.checkmarkView.frame
                check(iconFrame.width > 0 && iconFrame.height > 0, "\(label): «\(item.title)» имеет ненулевую иконку")
                check(iconFrame.maxX <= titleFrame.minX - PisaDesign.Spacing.inline + 0.5,
                      "\(label): «\(item.title)» иконка строго слева от заголовка")
                check(titleFrame.maxX <= checkFrame.minX - PisaDesign.Spacing.related + 0.5,
                      "\(label): «\(item.title)» заголовок не пересекается с колонкой галочки")
                if let expectedIconMinX { equal(iconFrame.minX, expectedIconMinX, "\(label): ровная колонка иконок") }
                else { expectedIconMinX = iconFrame.minX }
                if let expectedTitleMinX { equal(titleFrame.minX, expectedTitleMinX, "\(label): ровная колонка заголовков") }
                else { expectedTitleMinX = titleFrame.minX }
                if let expectedCheckMinX { equal(checkFrame.minX, expectedCheckMinX, "\(label): ровная колонка галочек") }
                else { expectedCheckMinX = checkFrame.minX }

                let shouldCheck = item.title == "Командное"
                check(row.checkmarkView.isHidden == !shouldCheck,
                      "\(label): галочка справа для «\(item.title)» должна быть \(shouldCheck ? "видна" : "скрыта")")
                if shouldCheck {
                    check(row.checkmarkView.image != nil, "\(label): изображение галочки справа присутствует")
                }
            }
        }

        if let hovered = detailsMenu.item(withTitle: "Собесы"),
           let hoveredRow = hovered.view as? IconActionMenuRowView,
           let teamRow = detailsMenu.item(withTitle: "Командное")?.view as? IconActionMenuRowView {
            detailsMenu.delegate?.menu?(detailsMenu, willHighlight: hovered)
            check(hoveredRow.menuHighlighted, "подсветка включается на наведённой строке")
            check(!teamRow.menuHighlighted, "подсветка снимается с остальных строк")
            check(hoveredRow.titleLabel.textColor == .selectedMenuItemTextColor, "текст наведённой строки использует selectedMenuItemTextColor")
            check(hoveredRow.iconView.contentTintColor == .selectedMenuItemTextColor, "иконка наведённой строки использует selectedMenuItemTextColor")
        } else {
            check(false, "не найдены тестовые строки «Собесы» и «Командное»")
        }

        try saveFolderMenuSnapshot(name: "folder-menu-light", appearance: NSAppearance(named: .aqua), actions: actions)
        try saveFolderMenuSnapshot(name: "folder-menu-dark", appearance: NSAppearance(named: .darkAqua), actions: actions)

        if let syncsRow = sidebarMenu.item(withTitle: "Планёрки")?.view as? IconActionMenuRowView {
            syncsRow.triggerMenuAction()
            let updated = state.meetings.first(where: { $0.id == meeting.id })
            check(updated?.folderID == syncsID, "клик по строке перемещает встречу в выбранную папку")
        } else {
            check(false, "не найдена строка «Планёрки» для проверки действия")
        }
    }

    private func saveFolderMenuSnapshot(name: String, appearance: NSAppearance?, actions: MeetingActionSet) throws {
        guard let path = ProcessInfo.processInfo.environment["PISA_LAYOUT_SCREENSHOTS"] else { return }
        let isDark = appearance?.name == .darkAqua

        final class SnapshotSurfaceView: NSView {
            let fillColor: NSColor
            let borderColor: NSColor?
            let borderWidth: CGFloat
            let cornerRadius: CGFloat

            init(frame: NSRect, fillColor: NSColor, borderColor: NSColor? = nil, borderWidth: CGFloat = 0, cornerRadius: CGFloat = 0) {
                self.fillColor = fillColor
                self.borderColor = borderColor
                self.borderWidth = borderWidth
                self.cornerRadius = cornerRadius
                super.init(frame: frame)
            }

            required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

            override func draw(_ dirtyRect: NSRect) {
                let path = cornerRadius > 0
                    ? NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
                    : NSBezierPath(rect: bounds)
                fillColor.setFill()
                path.fill()
                if let borderColor, borderWidth > 0 {
                    borderColor.setStroke()
                    let strokeRect = bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
                    let strokePath = cornerRadius > 0
                        ? NSBezierPath(roundedRect: strokeRect, xRadius: max(0, cornerRadius - borderWidth / 2), yRadius: max(0, cornerRadius - borderWidth / 2))
                        : NSBezierPath(rect: strokeRect)
                    strokePath.lineWidth = borderWidth
                    strokePath.stroke()
                }
            }
        }

        func buildMenuPanel(hoveredTitle: String) -> (NSView, [IconActionMenuRowView]) {
            let menu = nativeActionMenu(items: actions.folderMenuItems(beforeNewFolder: {}), minimumWidth: 240)
            if let hovered = menu.item(withTitle: hoveredTitle) {
                menu.delegate?.menu?(menu, willHighlight: hovered)
            }
            let paddingV: CGFloat = 6
            let sepHeight: CGFloat = 9
            let width = max(menu.minimumWidth, 240)
            var totalHeight = paddingV * 2
            for item in menu.items {
                totalHeight += item.isSeparatorItem ? sepHeight : (item.view?.frame.height ?? PisaDesign.Spacing.section)
            }

            let card = SnapshotSurfaceView(
                frame: NSRect(x: 0, y: 0, width: width, height: totalHeight),
                fillColor: isDark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.99, alpha: 1),
                borderColor: isDark ? NSColor(white: 1, alpha: 0.16) : NSColor(white: 0, alpha: 0.12),
                borderWidth: 0.5,
                cornerRadius: PisaDesign.Metrics.surfaceRadius
            )

            var y = totalHeight - paddingV
            var panelRows: [IconActionMenuRowView] = []
            for item in menu.items {
                if item.isSeparatorItem {
                    y -= sepHeight
                    let line = SnapshotSurfaceView(
                        frame: NSRect(x: PisaDesign.Spacing.related, y: y + floor(sepHeight / 2), width: width - PisaDesign.Spacing.related * 2, height: 1),
                        fillColor: isDark ? NSColor(white: 1, alpha: 0.12) : NSColor(white: 0, alpha: 0.10)
                    )
                    card.addSubview(line)
                } else if let row = item.view as? IconActionMenuRowView {
                    let h = row.frame.height
                    y -= h
                    item.view = nil
                    row.translatesAutoresizingMaskIntoConstraints = true
                    row.frame = NSRect(x: 0, y: y, width: width, height: h)
                    card.addSubview(row)
                    row.layout()
                    panelRows.append(row)
                }
            }
            return (card, panelRows)
        }

        let (leftPanel, leftRows) = buildMenuPanel(hoveredTitle: "Собесы")
        let (rightPanel, rightRows) = buildMenuPanel(hoveredTitle: "Командное")
        let margin: CGFloat = 20
        let gap: CGFloat = 18
        let canvasSize = NSSize(
            width: margin * 2 + leftPanel.frame.width + gap + rightPanel.frame.width,
            height: margin * 2 + max(leftPanel.frame.height, rightPanel.frame.height)
        )
        let canvas = SnapshotSurfaceView(
            frame: NSRect(origin: .zero, size: canvasSize),
            fillColor: isDark ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.93, alpha: 1)
        )
        canvas.appearance = appearance
        leftPanel.frame.origin = NSPoint(x: margin, y: margin)
        rightPanel.frame.origin = NSPoint(x: margin + leftPanel.frame.width + gap, y: margin)
        canvas.addSubview(leftPanel)
        canvas.addSubview(rightPanel)

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: canvasSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        window.animationBehavior = .none
        window.appearance = appearance
        window.contentView = canvas
        window.orderBack(nil)
        defer { window.close() }
        canvas.layoutSubtreeIfNeeded()
        for (panelLabel, panelRows) in [("левая карточка", leftRows), ("правая карточка", rightRows)] {
            let ys = panelRows.map(\.frame.origin.y)
            let strictlyDecreasing = zip(ys, ys.dropFirst()).allSatisfy { $0 > $1 }
            if !strictlyDecreasing {
                fputs("folder-menu snapshot \(name) \(panelLabel) row ys not strictly decreasing: \(ys)\n", stderr)
            }
            check(strictlyDecreasing, "снимок \(name) (\(panelLabel)): у всех строк строго убывающие координаты y")
        }
        canvas.displayIfNeeded()
        guard let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else {
            throw PisaError.message("Не удалось создать растровое представление меню папок")
        }
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw PisaError.message("Не удалось сохранить PNG меню папок")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    }

    func checkActiveRecordingFolder(state: AppState) throws {
        state.modelSetup.phase = .ready
        var meeting = Meeting(title: "Текущая запись", source: "Системный звук")
        meeting.audioFiles = ["\(meeting.id)-mic.caf"]
        let folderName = "Документы и рабочие созвоны"
        guard let folder = state.saveFolder(folderName, symbol: "pisa.necktie") else {
            throw PisaError.message("Не удалось создать папку для проверки переноса")
        }
        state.update(meeting)
        state.beginRecordingSession(meeting, automatic: false)
        let menu = MeetingActionSet(state: state, meeting: meeting).contextMenuItems
        guard let submenu = menu.first(where: { $0.title == "Переместить в папку" })?.submenu,
              let destination = submenu.item(withTitle: folderName) else {
            throw PisaError.message("В меню записи нет папки для переноса")
        }
        scenario = "folder menu"
        check(destination.image?.isTemplate == true, "the folder menu draws the custom icon as a template")
        let recordingRow = InterfaceLayoutElement.sidebarRecording(meeting.id)
        let folderLabel = InterfaceLayoutElement.sidebarRecordingFolder(meeting.id)
        for (width, height, scale) in [(980, 660, 1.2), (1200, 800, 1.0)] {
            scenario = "active recording folder \(width)×\(height), \(Int(scale * 100))%"
            let host = LayoutHost(MainView().environmentObject(state), size: CGSize(width: width, height: height), scale: scale)
            defer { host.close() }
            checkMainHeader(in: host, showsBrandMood: false)
            if state.folderFilter != nil { state.openFolder() }
            state.move(meeting, to: nil)
            host.settle()
            check(host.frames[folderLabel] == nil, "unfiled recording has no folder indicator")
            let unfiledRow = frames([recordingRow], in: host)?.first
            check(host.frames[.sidebarTranscriptionStatus(meeting.id, "Ещё не расшифрована")] == nil,
                  "an active recording with a journaled audio path has no pending transcription label")
            submenu.performActionForItem(at: submenu.index(of: destination))
            do {
                let saved = try state.library.read(meeting.id)
                check(saved.folderID == folder && state.recordingMeetingID == meeting.id, "the folder move was saved while recording continued")
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError {
                let fileExists = FileManager.default.fileExists(atPath: state.library.meetingsDirectory.appendingPathComponent(meeting.id.uuidString + ".json").path)
                check(fileExists && state.meetings.first { $0.id == meeting.id }?.folderID == folder && state.recordingMeetingID == meeting.id,
                      "the folder move stayed active while protected file read was blocked by screen lock")
                print("NOTE: skipped protected JSON readback while macOS screen is locked")
            }
            if let measured = frames([recordingRow, folderLabel], in: host) {
                check(measured[0].contains(measured[1]), "folder indicator fits within the active recording row")
                if let unfiledRow {
                    equal(measured[0].height, unfiledRow.height, "the folder indicator does not add a line")
                }
            }
            try saveScreenshot("active-recording-folder-\(width)-\(Int(scale * 100))", in: host)
            state.openFolder(folder)
            check(state.filtered.map(\.id) == [meeting.id], "the active recording appears in the destination folder")
        }
    }

    func checkRecordingHeaderSeparator(state: AppState) throws {
        var meeting = Meeting(title: "Созвон", source: "Системный звук")
        state.modelSetup.phase = .ready
        state.preferences.summaryOnboardingAcknowledged = true
        state.update(meeting)

        for (size, scale) in [(CGSize(width: 980, height: 660), 1.2), (CGSize(width: 1200, height: 800), 1.0)] {
            scenario = "recording header idle \(Int(size.width))×\(Int(size.height)), \(Int(scale * 100))%"
            meeting.status = .recorded
            meeting.segments = []
            state.processingID = nil
            state.liveStatus = ""
            state.livePaused = false
            state.update(meeting)
            state.beginRecordingSession(meeting, automatic: false)

            let host = LayoutHost(MainView().environmentObject(state), size: size, scale: scale)
            defer { host.close() }
            host.settle()

            if let title = checkMeetingHeader(in: host, titleGap: 16),
               let measured = frames([.recordingHeaderSeparator, .meetingContent], in: host) {
                let (separator, content) = (measured[0], measured[1])
                equal(separator.height, 1, "recording header separator is 1 pt tall")
                equal(separator.minX, title.minX, "recording header separator aligns with the title left edge")
                equal(separator.maxX, content.maxX, "recording header separator reaches the content right edge")
                equal(separator.minY - title.maxY, PisaDesign.Spacing.content,
                      "recording header separator sits one content gap below the title")
                check(host.hasHorizontalRule(in: separator.insetBy(dx: 0, dy: -2)),
                      "recording header separator is visible below the title")
            }
            try saveScreenshot("recording-header-idle-\(Int(size.width))-\(Int(scale * 100))", in: host)

            scenario = "recording header waiting \(Int(size.width))×\(Int(size.height)), \(Int(scale * 100))%"
            meeting.status = .processing
            state.update(meeting)
            state.processingID = meeting.id
            state.liveStatus = "Готовлю черновик"
            state.livePaused = false
            host.settle()

            if let title = checkMeetingHeader(in: host, titleGap: 8),
               let measured = frames([.meetingStatus, .recordingHeaderSeparator, .meetingContent], in: host) {
                let (status, separator, content) = (measured[0], measured[1], measured[2])
                equal(separator.height, 1, "recording header separator keeps 1 pt height while waiting")
                equal(separator.minX, title.minX, "recording header separator aligns with the title left edge while waiting")
                equal(separator.maxX, content.maxX, "recording header separator reaches the content right edge while waiting")
                equal(separator.minY - status.maxY, PisaDesign.Spacing.related,
                      "recording header separator sits one related gap below live status")
                check(host.hasHorizontalRule(in: separator.insetBy(dx: 0, dy: -2)),
                      "recording header separator is visible below live status")
            }
            try saveScreenshot("recording-header-waiting-\(Int(size.width))-\(Int(scale * 100))", in: host)

            scenario = "recording header paused \(Int(size.width))×\(Int(size.height)), \(Int(scale * 100))%"
            state.livePaused = true
            host.settle()

            if let measured = frames([.meetingStatus, .recordingHeaderSeparator], in: host) {
                let (status, separator) = (measured[0], measured[1])
                equal(separator.minY - status.maxY, PisaDesign.Spacing.related,
                      "recording header separator sits one related gap below paused status")
                check(host.hasHorizontalRule(in: separator.insetBy(dx: 0, dy: -2)),
                      "recording header separator is visible while transcription is paused")
            }
            try saveScreenshot("recording-header-paused-\(Int(size.width))-\(Int(scale * 100))", in: host)

            scenario = "recording header live \(Int(size.width))×\(Int(size.height)), \(Int(scale * 100))%"
            state.livePaused = false
            meeting.segments = (0..<18).map { index in
                TranscriptSegment(
                    start: TimeInterval(index * 12),
                    end: TimeInterval(index * 12 + 9),
                    speaker: index.isMultiple(of: 2) ? "Я" : "Собеседник",
                    text: "Проверяем закреплённую шапку записи и читаемость реплики №\(index + 1) при живой расшифровке и прокрутке длинного разговора."
                )
            }
            state.update(meeting)
            host.settle()

            if let measured = frames([.meetingStatus, .recordingHeaderSeparator, .transcriptScroll], in: host) {
                let (status, separator, scroll) = (measured[0], measured[1], measured[2])
                equal(separator.minY - status.maxY, PisaDesign.Spacing.related,
                      "recording header separator sits one related gap below live status with segments")
                equal(scroll.minY, separator.maxY,
                      "transcript scroll starts directly below the recording header separator")
                check(host.frames[.transcriptTopFade] == nil,
                      "top fade stays hidden before scrolling during recording")
                check(host.hasHorizontalRule(in: separator.insetBy(dx: 0, dy: -2)),
                      "recording header separator is visible above live transcript")
                try saveScreenshot("recording-header-live-\(Int(size.width))-\(Int(scale * 100))", in: host)

                check(host.scroll(containing: scroll.center, by: 140), "live transcript scrolls during recording")
                if let fade = frames([.transcriptTopFade], in: host)?.first {
                    equal(fade.minY, separator.maxY,
                          "transcript top fade sits directly below the recording header separator")
                    check(host.hasHorizontalRule(in: separator.insetBy(dx: 0, dy: -2)),
                          "scrolled transcript top fade keeps the recording header separator visible")
                }
                try saveScreenshot("recording-header-scrolled-\(Int(size.width))-\(Int(scale * 100))", in: host)
            }

            scenario = "recording header hidden outside recording \(Int(size.width))×\(Int(size.height)), \(Int(scale * 100))%"
            state.recording = false
            state.processingID = nil
            state.liveStatus = ""
            meeting.status = .ready
            state.update(meeting)
            host.settle()
            check(host.frames[.recordingHeaderSeparator] == nil,
                  "non-recording state hides the recording header separator")

            var completed = meeting
            completed.id = UUID()
            state.update(completed)
            state.select(completed.id)
            host.settle()
            check(host.frames[.recordingHeaderSeparator] == nil && host.frames[.transcriptHeading] != nil,
                  "completed meeting hides the recording header separator")
        }
    }

    func checkScreens(state: AppState, mainWindowOnly: Bool) throws {
        scenario = "global shortcuts and transcript copy"
        check(GlobalSpacePlaybackPolicy.shouldHandleGlobalSpacePlayback(firstResponder: nil), "space playback accepts an unfocused window")
        check(!GlobalSpacePlaybackPolicy.shouldHandleGlobalSpacePlayback(firstResponder: NSButton(frame: .zero)), "space playback leaves focused buttons alone")
        check(!GlobalSpacePlaybackPolicy.shouldHandleGlobalSpacePlayback(firstResponder: NSTextField(frame: .zero)), "space playback leaves text fields alone")
        check(!GlobalSpacePlaybackPolicy.shouldHandleGlobalSpacePlayback(firstResponder: NSTextView(frame: .zero)), "space playback leaves text editors alone")
        let file = "interface-fixture-mic.caf"
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000),
              let samples = buffer.floatChannelData?[0] else {
            throw PisaError.message("Could not create the synthetic audio fixture")
        }
        buffer.frameLength = 16_000
        samples.initialize(repeating: 0.05, count: 16_000)
        let writer = try AVAudioFile(forWriting: state.library.audioURL(file), settings: format.settings)
        try writer.write(from: buffer)
        writer.close()

        var ready = Meeting(title: "Проверка планов и результатов", source: "Тестовое аудио")
        ready.folderID = state.saveFolder("Обратная связь", symbol: "pisa.gavel")
        ready.status = .ready
        ready.duration = 1
        ready.audioFiles = [file]
        ready.segments = [
            .init(start: 0, end: 1, speaker: "Анна", text: "Обсудили сроки и проверили написание названия Pisa.")
        ]
        var saved = Meeting(title: "Сохранённое аудио", source: ready.source)
        saved.duration = ready.duration
        saved.audioFiles = ready.audioFiles
        var queued = saved
        queued.id = UUID()
        queued.title = "Планирование"
        var processing = saved
        processing.id = UUID()
        processing.title = "Обсуждение результатов прошлогодней встречи с командой"
        processing.date = Calendar.current.date(byAdding: .year, value: -2, to: .now) ?? .now
        processing.duration = 3_670
        processing.folderID = state.saveFolder("Документы и рабочие созвоны")
        processing.status = .processing
        saved.folderID = processing.folderID
        var interrupted = ready
        interrupted.id = UUID()
        interrupted.title = "Разбор прототипа"
        interrupted.status = .failed
        interrupted.liveCommittedUntil = 0.4
        interrupted.error = "Обработка остановлена. Аудио сохранено."
        for meeting in [ready, saved, queued, processing, interrupted] { state.update(meeting) }
        state.processingID = processing.id
        state.phase = "Доля обработанного аудио"
        state.progress = 0.99
        state.preferences.quietProcessing = false
        state.enqueue(queued.id)
        state.preferences.vocabulary = "Pisa\nЯндекс"

        for (size, scale) in [(CGSize(width: 980, height: 660), 1.2), (CGSize(width: 1200, height: 800), 1.0)] {
            scenario = "main \(Int(size.width))×\(Int(size.height)), \(Int(scale * 100))%"
            state.select(nil)
            let host = LayoutHost(MainView(installUpdate: {}, canInstallUpdate: false).environmentObject(state),
                                  size: size, scale: scale)
            defer { host.close() }
            checkMainHeader(in: host)
            checkWelcome(in: host)
            check(host.frames[.updateFooterLink] == nil, "hide the unavailable update action on the welcome screen")
            try saveScreenshot("welcome-\(Int(size.width))-\(Int(scale * 100))", in: host)
            checkSidebarStatuses(in: host, state: state, saved: saved.id, queued: queued.id, processing: processing.id,
                                 interrupted: interrupted)
            checkSidebarScopedSearch(in: host, state: state, local: ready, other: processing)
            state.select(ready.id)
            guard let reference = checkMeetingHeader(in: host) else { continue }
            let beforeCopyLayout = host.frames[.meetingContent]
            check(state.copyTranscript(ready), "a ready transcript copies to the system pasteboard")
            check(NSPasteboard.general.string(forType: .string)?.contains("Обсудили сроки") == true, "copied transcript contains rendered Markdown text")
            let shareTitles = MeetingActionSet(state: state, meeting: ready).shareMenuItems.map(\.title)
            check(shareTitles.first == "Скопировать расшифровку" && shareTitles.contains("Расшифровка…"), "share menu keeps copy first and preserves the existing export title")
            state.transcriptCopyFeedbackID &+= 1
            check(host.wait { host.frames[.transcriptCopyFeedback] != nil }, "copy feedback appears in the main window")
            if let beforeCopyLayout, let afterCopyLayout = host.frames[.meetingContent] {
                equal(afterCopyLayout.minY, beforeCopyLayout.minY, "copy feedback does not move meeting content")
                equal(afterCopyLayout.height, beforeCopyLayout.height, "copy feedback does not change meeting content height")
            }
            checkTranscript(in: host, wide: size.width > 980)
            try saveScreenshot("meeting-\(Int(size.width))-\(Int(scale * 100))", in: host)
            check(host.frames[.updateFooterLink] == nil, "hide the unavailable update action beside the recognition footer")
            try checkUpdateFooter(state: state, size: size, scale: scale)

            var processingPositions: (heading: CGRect, action: CGRect, progress: CGRect)?
            for (meeting, firstContent) in [(saved, InterfaceLayoutElement.waveform), (queued, .meetingStatus),
                                            (processing, .meetingStatus), (interrupted, .meetingStatus)] {
                scenario = "\(meeting.title) \(Int(size.width))×\(Int(size.height)), \(Int(scale * 100))%"
                state.select(meeting.id)
                host.settle()
                if let title = checkMeetingHeader(in: host, titleGap: firstContent == .meetingStatus ? 8 : 16) {
                    equal(title.minY, reference.minY, "meeting title keeps its top inset across states")
                    equal(title.minX, reference.minX, "meeting title keeps its left inset across states")
                }
                if let measured = frames([firstContent, .meetingContent], in: host) {
                    let first = measured[0]
                    let content = measured[1]
                    equal(first.minX, content.minX, "first content is aligned to the meeting's left edge")
                    equal(first.minY - content.minY, firstContent == .waveform ? 12 : 0, "first content keeps the intended top spacing")
                    if firstContent == .waveform {
                        equal(first.maxX, content.maxX, "automatic waveform fills the content width")
                    }
                }
                if meeting.id == processing.id {
                    processingPositions = checkTranscriptionProgress(in: host)
                    // Preparing a resumed recording has no known duration yet.
                    // Its caption and bar must not disappear and shift the transcript.
                    state.liveStatus = "Подготавливаю аудио"
                    host.settle()
                    if let preparing = checkTranscriptionProgress(in: host), let processingPositions {
                        equal(preparing.progress.minY, processingPositions.progress.minY, "preparing keeps the progress bar in place")
                    }
                    state.liveStatus = ""
                    if let processingPositions {
                        host.settle()
                        try saveScreenshot("processing-\(Int(size.width))-\(Int(scale * 100))", in: host)
                        host.click(processingPositions.action.center)
                        check(state.isStoppingProcessing && state.processingID == processing.id,
                              "click acknowledges the stop while the current recording is still processing")
                        if let stopping = checkTranscriptionProgress(in: host, stopping: true) {
                            check(host.bounds.contains(stopping.action), "stopping button fits in the window")
                            equal(stopping.action.maxX, processingPositions.action.maxX, "stopping button stays right-aligned")
                            equal(stopping.progress.minY, processingPositions.progress.minY, "stopping keeps the progress bar in place")
                        }
                        try saveScreenshot("stopping-\(Int(size.width))-\(Int(scale * 100))", in: host)
                        state.processingID = nil
                        check(!state.isStoppingProcessing, "finishing the stop clears the pending state")
                        state.processingID = processing.id
                    }
                } else if meeting.id == interrupted.id,
                          let interruptedPositions = checkTranscriptionProgress(in: host),
                          let processingPositions {
                    equal(interruptedPositions.heading.minY, processingPositions.heading.minY, "status heading starts at the same height")
                    equal(interruptedPositions.action.minY, processingPositions.action.minY, "action starts at the same height")
                    equal(interruptedPositions.progress.minY, processingPositions.progress.minY, "progress stays at the same height when transcription stops")
                    try saveScreenshot("interrupted-\(Int(size.width))-\(Int(scale * 100))", in: host)
                }
            }
            if let output = ProcessInfo.processInfo.environment["PISA_SIDEBAR_TEST_SCREENSHOTS"] {
                let name = "sidebar-\(Int(size.width))x\(Int(size.height))-\(Int(scale * 100)).png"
                try host.savePNG(to: URL(fileURLWithPath: output, isDirectory: true).appendingPathComponent(name))
            }
            checkMainHeader(in: host)

            scenario = "main window focus, \(Int(size.width))×\(Int(size.height)), \(Int(scale * 100))%"
            state.select(ready.id)
            state.search = ""
            host.settle()
            check(host.frames[.sidebarSectionHeading] == nil,
                  "ordinary library feed omits the redundant recordings heading")
            check(host.frames[.sidebarDateSectionHeading("today")] != nil,
                  "ordinary library feed begins with the pinned today section")
            checkField(.meetingTitle, placeholder: false, in: host)
            checkField(.transcriptSearch, placeholder: true, value: "ПППППП", in: host)
            checkField(.librarySearch, placeholder: true, value: "ПППППП", in: host)
            state.search = ""
            host.blur()
        }
        try checkLargeLibrarySidebarStability(root: state.library.root)
        if mainWindowOnly { return }
        try checkSavedAudioModelReadiness(state: state, saved: saved)
        checkSettingsWindowLifecycle(state: state)
        try checkTextScaleLiveUpdate(state: state)
        var voiceMeeting = ready
        voiceMeeting.id = UUID()
        voiceMeeting.audioFiles = []
        state.update(voiceMeeting)
        let savedVoice = VoiceProfile(name: "ПППППП", samples: [[1, 0]])
        state.voiceProfiles = [savedVoice]
        for scale: CGFloat in [1.0, 1.2] {
            checkSetup(state.modelSetup, scale: scale)
            checkRecordingLevels(state.recordingMonitor, scale: scale)
            try checkForms(state: state, meeting: ready, scale: scale)
            try checkIntegrationSettings(state: state, scale: scale)
            try checkScreenFields(state: state, meeting: ready, voiceMeeting: voiceMeeting, savedVoice: savedVoice, scale: scale)
        }
    }

    private func checkSavedAudioModelReadiness(state: AppState, saved: Meeting) throws {
        var meeting = saved
        meeting.id = UUID()
        meeting.title = "Прерванная расшифровка"
        meeting.status = .failed
        meeting.error = TranscriptionStatus.interruptedMessage
        meeting.interruptedBatchProgress = 0.4
        state.update(meeting)
        defer {
            state.modelSetup.phase = .ready
            state.modelSetup.presented = false
        }

        for (size, scale) in [(CGSize(width: 680, height: 610), 1.2), (CGSize(width: 900, height: 750), 1.0)] {
            scenario = "saved audio model readiness \(Int(size.width)) pt at \(Int(scale * 100))%"
            state.modelSetup.phase = .checking
            let host = LayoutHost(MeetingView(meeting: meeting, dateReference: .now).environmentObject(state),
                                  size: size, scale: scale)
            defer { host.close() }

            for (phase, name, title) in [(ModelSetup.Phase.checking, "checking", "Проверяем модели…"),
                                         (.downloading, "downloading", "Загружаем модели…"),
                                         (.ready, "ready", "Продолжить расшифровку"),
                                         (.available, "missing", "Добавить модель")] {
                state.modelSetup.phase = phase
                guard let action = frames([.savedAudioTranscriptionAction(title)], in: host)?.first else { continue }
                try saveScreenshot("saved-audio-model-\(Int(size.width))-\(name)", in: host)
                host.click(action.center)
                switch phase {
                case .checking, .downloading:
                    check(!state.modelSetup.presented && !state.isQueued(meeting.id),
                          "\(name): the card action should wait for model readiness")
                    state.modelSetup.presented = false
                    check(!MeetingActionSet(state: state, meeting: meeting).transcribe.enabled,
                          "\(name): the meeting menu should disable transcription while models are busy")
                    state.enqueue(meeting.id)
                    check(!state.modelSetup.presented && !state.isQueued(meeting.id),
                          "\(name): an existing transcription command should wait for model readiness")
                    state.modelSetup.presented = false
                case .ready:
                    check(state.isQueued(meeting.id) && !state.modelSetup.presented,
                          "verified models let the interrupted recording resume")
                    state.cancelQueued(meeting.id)
                case .available:
                    check(state.modelSetup.presented && !state.isQueued(meeting.id),
                          "missing models still open the setup flow")
                    state.modelSetup.dismiss()
                case .failed:
                    break
                }
            }
        }
    }

    private func checkSidebarStatuses(in host: LayoutHost, state: AppState, saved: UUID, queued: UUID,
                                      processing: UUID, interrupted: Meeting) {
        if let measured = frames([.librarySearch, .sidebarRecording(interrupted.id)], in: host) {
            equal(measured[1].minX, measured[0].minX, "recording selection matches the library search left edge on launch")
            equal(measured[1].maxX, measured[0].maxX, "recording selection matches the library search right edge on launch")
        }
        func checkStatus(_ id: UUID, _ label: String) {
            let element = InterfaceLayoutElement.sidebarTranscriptionStatus(id, label)
            if host.frames[.sidebarRecording(id)] == nil, let scroll = host.frames[.sidebarRecordingsScroll] {
                _ = host.scrollToBottom(containing: scroll.center)
                host.settle()
                if host.frames[.sidebarRecording(id)] == nil {
                    _ = host.scroll(containing: scroll.center, by: -2000)
                    host.settle()
                }
            }
            guard let measured = frames([.sidebarRecording(id), element], in: host) else { return }
            check(measured[0].insetBy(dx: -0.5, dy: -0.5).contains(measured[1]), "full status fits inside the recording row")
        }
        checkStatus(saved, "Ещё не расшифрована")
        checkStatus(queued, "В очереди")
        state.cancelQueued(queued)
        checkStatus(queued, "Ещё не расшифрована")
        state.enqueue(queued)
        checkStatus(queued, "В очереди")
        checkStatus(processing, "Расшифровка · 99%")
        checkStatus(interrupted.id, "Остановлена")

        state.phase = ""
        checkStatus(processing, "Расшифровка")
        state.phase = "Доля обработанного аудио"
        state.progress = 0.9
        checkStatus(processing, "Расшифровка · 90%")
        state.progress = 0.99

        state.enqueue(interrupted.id)
        checkStatus(interrupted.id, "В очереди")
        state.cancelQueued(interrupted.id)
        checkStatus(interrupted.id, "Остановлена")

        var earlyStop = interrupted
        earlyStop.segments = []
        earlyStop.liveCommittedUntil = nil
        earlyStop.error = "Не удалось прочитать аудио"
        state.update(earlyStop)
        let stoppedLabel = InterfaceLayoutElement.sidebarTranscriptionStatus(interrupted.id, "Остановлена")
        check(host.wait { host.frames[.sidebarRecording(interrupted.id)] != nil && host.frames[stoppedLabel] == nil },
              "a transcription error does not display the stopped status")
        earlyStop.error = "Обработка прервалась. Аудио сохранено — можно повторить"
        state.update(earlyStop)
        checkStatus(interrupted.id, "Остановлена")
        state.update(interrupted)
    }

    private func checkSidebarScopedSearch(in host: LayoutHost, state: AppState, local: Meeting, other: Meeting) {
        guard let folderID = local.folderID else { return }
        defer {
            state.search = ""
            state.openFolder()
            host.settle()
        }
        state.openFolder()
        state.search = "результатов"
        let baselineHeader = frames([.sidebarSectionHeading], in: host)?.first
        state.search = ""
        state.openFolder(folderID)
        state.search = "прошлогодней"
        check(host.wait {
            !state.searchInProgress &&
            host.frames[.sidebarOtherFoldersHeading] != nil &&
            host.frames[.sidebarRecording(other.id)] != nil
        }, "searching inside a folder surfaces matches from other folders when the current folder has none")
        if let measured = frames([.librarySearch, .sidebarOtherFoldersHeading, .sidebarRecording(other.id), .sidebarTrash], in: host) {
            let (search, heading, row, trash) = (measured[0], measured[1], measured[2], measured[3])
            check(heading.minY > search.maxY && row.minY > heading.maxY && row.maxY <= trash.minY + 1,
                  "other-folder results appear directly beneath library search and above trash")
            if let baselineHeader {
                equal(heading.minX, baselineHeader.minX, "scrolling search header matches the normal header left edge")
                equal(heading.maxX, baselineHeader.maxX, "scrolling search header matches the normal header right edge")
                equal(heading.minY, baselineHeader.minY, "scrolling search header starts at the same height as the normal header")
            }
        }

        state.search = "результатов"
        check(host.wait {
            !state.searchInProgress &&
            host.frames[.sidebarSectionHeading] != nil &&
            host.frames[.sidebarRecording(local.id)] != nil &&
            host.frames[.sidebarOtherFoldersHeading] != nil &&
            host.frames[.sidebarRecording(other.id)] != nil
        }, "searching inside a folder shows local matches above other-folder matches")
        if let measured = frames([.librarySearch, .sidebarSectionHeading, .sidebarRecording(local.id), .sidebarOtherFoldersHeading, .sidebarRecording(other.id)], in: host) {
            let (search, localHeading, localRow, heading, otherRow) = (measured[0], measured[1], measured[2], measured[3], measured[4])
            check(localRow.minY > search.maxY && heading.minY > localRow.maxY && otherRow.minY > heading.maxY,
                  "local matches precede the other-folders section below search")
            if let baselineHeader {
                equal(localHeading.minX, baselineHeader.minX, "folder search header aligns with the normal header left edge")
                equal(localHeading.maxX, baselineHeader.maxX, "folder search header aligns with the normal header right edge")
                equal(localHeading.minY, baselineHeader.minY, "folder search header starts at the same height as the normal header")
            }
        }

        state.search = ""
        check(host.wait { !state.searchInProgress && host.frames[.sidebarOtherFoldersHeading] == nil },
              "clearing search hides the other-folders section")
    }

    func checkSidebarTrashEmptying(root: URL) throws {
        let trashRoot = root.appendingPathComponent("sidebar-trash", isDirectory: true)
        let state = AppState(rootURL: trashRoot, launchAtLogin: LaunchAtLogin(service: LayoutLoginItem()))
        state.modelSetup.phase = .ready
        var active = Meeting(title: "Активная встреча", source: "Тестовое аудио")
        active.status = .ready
        active.duration = 60
        var trashed1 = Meeting(title: "Удалённая встреча 1", source: "Тестовое аудио")
        trashed1.deletedAt = Date()
        trashed1.duration = 45
        var trashed2 = Meeting(title: "Удалённая встреча 2", source: "Тестовое аудио")
        trashed2.deletedAt = Date()
        trashed2.duration = 30
        for meeting in [active, trashed1, trashed2] {
            state.update(meeting)
        }

        for (size, scale) in [(CGSize(width: 980, height: 660), 1.2), (CGSize(width: 1200, height: 800), 1.0)] {
            let percent = Int(scale * 100)
            scenario = "sidebar trash \(Int(size.width))×\(Int(size.height)), \(percent)%"
            state.setTrashPurgeProgressForTest(nil)
            state.openFolder()
            let host = LayoutHost(MainView().environmentObject(state), size: size, scale: scale)
            defer { host.close() }

            guard let idleTrashRow = frames([.sidebarTrash], in: host)?.first else { continue }
            let idleHeight = idleTrashRow.height

            state.setTrashPurgeProgressForTest(TrashPurgeProgress(completedMeetings: 12, totalMeetings: 30))
            guard let outside = frames([.sidebarTrash, .sidebarTrashLabel, .sidebarTrashProgressCount], in: host) else { continue }
            let (trashRow, label, count) = (outside[0], outside[1], outside[2])
            equal(trashRow.height, idleHeight, "trash row keeps its idle height while emptying")
            check(trashRow.contains(label) && trashRow.contains(count) && label.maxX <= count.minX,
                  "trash label and progress counter fit inside the trash row without overlapping")
            try saveScreenshot("sidebar-trash-emptying-outside-\(percent)", in: host)

            state.openFolder(trash: true)
            guard let inside = frames([.sidebarSectionHeading, .sidebarTrashPurgeProgress, .sidebarTrashPurgeStatus, .sidebarTrash], in: host) else { continue }
            let (heading, progressBar, status, row) = (inside[0], inside[1], inside[2], inside[3])
            check(progressBar.maxX <= row.maxX + 0.5 && status.maxX <= row.maxX + 0.5 &&
                  progressBar.height > 0 && status.height > 0,
                  "trash purge progress bar and status fit inside the sidebar width with positive height")
            check(heading.maxY < progressBar.minY && progressBar.maxY < status.minY,
                  "trash purge progress stacks cleanly below the sidebar section heading")
            try saveScreenshot("sidebar-trash-emptying-inside-\(percent)", in: host)

            state.setTrashPurgeProgressForTest(nil)
            check(host.wait {
                host.frames[.sidebarTrashPurgeProgress] == nil &&
                host.frames[.sidebarTrashProgressCount] == nil
            }, "clearing trash purge progress hides sidebar progress UI")
        }
    }

    func checkLargeLibrarySidebarStability(root: URL) throws {
        let largeRoot = root.appendingPathComponent("LargeLibrary", isDirectory: true)
        try FileManager.default.createDirectory(at: largeRoot, withIntermediateDirectories: true)
        let state = AppState(rootURL: largeRoot)
        state.modelSetup.phase = .ready
        state.preferences.summaryOnboardingAcknowledged = true
        let folderIDs = (1...10).compactMap { state.saveFolder("Рабочая папка \($0) с длинным названием") }
        var meetings: [Meeting] = []
        for index in 0..<65 {
            var meeting = Meeting(title: "Встреча #\(index + 1): обсуждение плана и результатов проекта с командой", source: "Zoom")
            meeting.date = Calendar.current.date(byAdding: .day, value: -(index * 2), to: .now) ?? .now
            meeting.duration = TimeInterval(600 + (index % 7) * 420)
            if !folderIDs.isEmpty { meeting.folderID = folderIDs[index % folderIDs.count] }
            meeting.status = index % 5 == 0 ? .failed : .ready
            if meeting.status == .failed {
                meeting.error = "Обработка остановлена. Аудио сохранено."
            } else if index == 1 {
                var lines: [TranscriptSegment] = []
                for line in 0..<24 {
                    let start = TimeInterval(line * 15)
                    let end = start + 12
                    let speaker = line.isMultiple(of: 2) ? "Спикер" : "Собеседники"
                    let number = line + 1
                    lines.append(TranscriptSegment(
                        start: start,
                        end: end,
                        speaker: speaker,
                        text: "Обсуждаем динамику метрик и результаты этапа #\(number), сверяя планы команды по кварталу и следующие шаги."
                    ))
                }
                meeting.segments = lines
            }
            meetings.append(meeting)
        }
        state.meetings = meetings
        state.select(meetings.first?.id)

        for (size, scale) in [(CGSize(width: 980, height: 660), 1.0), (CGSize(width: 1200, height: 800), 1.2)] {
            scenario = "large library sidebar \(Int(size.width))×\(Int(size.height)), \(Int(scale * 100))%"
            state.select(meetings.first?.id)
            var bodyEvaluations = 0
            LibrarySidebar.interfaceTestBodyObserver = { bodyEvaluations += 1 }
            defer { LibrarySidebar.interfaceTestBodyObserver = nil }

            let host = LayoutHost(MainView(installUpdate: {}, canInstallUpdate: false).environmentObject(state),
                                  size: size, scale: scale)
            defer { host.close() }
            try saveScreenshot("large-sidebar-\(Int(size.width))-\(Int(scale * 100))", in: host)
            checkMainHeader(in: host)
            check(host.frames[.sidebarSectionHeading] == nil,
                  "large ordinary library feed omits the recordings heading at \(Int(scale * 100))%")
            check(host.frames[.sidebarDateSectionHeading("today")] != nil,
                  "large ordinary library feed shows the first date section at \(Int(scale * 100))%")
            if let first = meetings.first,
               let measured = frames([.librarySearch, .sidebarRecording(first.id)], in: host) {
                equal(measured[1].minX, measured[0].minX, "large library recording matches the search left edge")
                equal(measured[1].maxX, measured[0].maxX, "large library recording matches the search right edge")
                check(host.bounds.contains(measured[1]), "large library recording fits inside the window")
            }

            if let scrollFrame = host.frames[.sidebarRecordingsScroll] {
                let grouped = SidebarDateGrouping.sections(for: meetings, now: .now, calendar: .current)
                if let oldSection = grouped.first(where: \.isCollapsible),
                   let hiddenMeeting = oldSection.meetings.first {
                    if host.frames[.sidebarDateSectionToggle(oldSection.id)] == nil {
                        state.select(hiddenMeeting.id)
                        _ = host.wait { host.frames[.sidebarDateSectionToggle(oldSection.id)] != nil }
                    }
                    guard let toggle = host.frames[.sidebarDateSectionToggle(oldSection.id)] else {
                        check(false, "large library test fixture exposes an older collapsible month at \(Int(scale * 100))%")
                        continue
                    }
                    check(host.frames[.sidebarDateSectionHeading(oldSection.id)] != nil,
                          "older month header is pinned and measured at \(Int(scale * 100))%")
                    host.click(toggle.center)
                    check(host.wait { host.frames[.sidebarRecording(hiddenMeeting.id)] == nil },
                          "collapsing an older month hides its recordings at \(Int(scale * 100))%")
                    if let collapsedHeader = host.frames[.sidebarDateSectionToggle(oldSection.id)] {
                        check(collapsedHeader.height > 0 && collapsedHeader.maxX <= scrollFrame.maxX + 1,
                              "collapsed month header and count fit at \(Int(scale * 100))%")
                    }
                    try saveScreenshot("large-sidebar-collapsed-\(Int(size.width))-\(Int(scale * 100))", in: host)
                    if let collapsedHeader = host.frames[.sidebarDateSectionToggle(oldSection.id)] {
                        host.click(collapsedHeader.center)
                        check(host.wait { host.frames[.sidebarRecording(hiddenMeeting.id)] != nil },
                              "expanding an older month restores its recordings at \(Int(scale * 100))%")
                    }
                } else {
                    check(false, "large library test fixture exposes an older collapsible month at \(Int(scale * 100))%")
                }
            }

            let settledCount = bodyEvaluations
            let start = Date()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let elapsed = Date().timeIntervalSince(start)
            let extraEvaluations = bodyEvaluations - settledCount
            check(extraEvaluations <= 1,
                  "large library sidebar stays idle after settling without scroll-geometry redraw loops (extra=\(extraEvaluations))")
            check(elapsed < 1.0,
                  "large library sidebar does not stall the main run loop (elapsed=\(elapsed)s)")

            if meetings.count > 1 {
                scenario = "transcript fades and footer \(Int(size.width))×\(Int(size.height)), \(Int(scale * 100))%"
                state.select(meetings[1].id)
                host.settle()
                check(host.frames[.transcriptTopFade] == nil, "top fade stays hidden while scrolled to the top")
                if let measured = frames([
                    .sidebarBottomFade, .transcriptBottomFade,
                    .sidebarRecordingsScroll, .transcriptScroll,
                    .sidebarTrashLabel, .recognitionFooterLabel,
                    .transcriptHeading, .transcriptFragmentCount
                ], in: host) {
                    let (sidebarFade, transcriptFade, sidebarScroll, transcriptScroll,
                         trashLabel, footerLabel, heading, count) = (
                        measured[0], measured[1], measured[2], measured[3],
                        measured[4], measured[5], measured[6], measured[7]
                    )
                    equal(sidebarFade.height, PisaDesign.Spacing.related, "sidebar bottom fade keeps standard height")
                    equal(transcriptFade.height, sidebarFade.height, "transcript bottom fade matches the sidebar fade height")
                    equal(transcriptFade.maxY, sidebarFade.maxY, "distance from window bottom to fade matches in sidebar and main window")
                    equal(transcriptScroll.maxY, sidebarScroll.maxY, "transcript scroll bottom matches the sidebar list bottom")
                    equal(footerLabel.midY, trashLabel.midY, "recognition footer shares the sidebar trash baseline")
                    equal(footerLabel.maxY, trashLabel.maxY, "recognition footer matches the sidebar trash bottom edge")
                    equal(footerLabel.height, trashLabel.height, "recognition footer matches the sidebar trash text height")
                    equal(count.midY, heading.midY, "fragment count shares the transcript heading baseline")
                    equal(count.height, heading.height, "fragment count matches the transcript heading height")
                    equal(transcriptScroll.minY - heading.maxY, PisaDesign.Spacing.inline, "transcript starts directly below its heading without a divider")
                    let gap = CGRect(x: heading.minX, y: heading.maxY, width: count.maxX - heading.minX, height: transcriptScroll.minY - heading.maxY)
                    check(!host.hasHorizontalRule(in: gap), "no gray divider line appears below the transcript heading")

                    check(host.scroll(containing: transcriptScroll.center, by: 120), "transcript scrolls down to reveal the top fade")
                    if let scrolled = frames([.transcriptTopFade, .transcriptBottomFade], in: host) {
                        equal(scrolled[0].minY, transcriptScroll.minY, "top fade sits at the top edge of the transcript scroll view")
                        equal(scrolled[0].height, PisaDesign.Spacing.related, "top fade matches the sidebar fade height")
                        equal(scrolled[1].maxY, sidebarFade.maxY, "scrolled transcript keeps the bottom fade aligned with the sidebar")
                    }
                    try saveScreenshot("transcript-fades-\(Int(size.width))-\(Int(scale * 100))", in: host)
                }
            }
        }
    }

    func checkSpeakerFilter(state: AppState) throws {
        let longName = "Александра Константиновна Преображенская"
        let colleague = TranscriptSegment(start: 0, end: 29, speaker: longName, text: "Уточним сроки")
        let own = TranscriptSegment(start: 29, end: 100, speaker: "Я", text: "Подготовим решение")
        let unidentified = TranscriptSegment(start: 100, end: 110, speaker: TranscriptSegment.unidentifiedSpeaker,
                                              text: "Уже обсудили")
        var meeting = Meeting(title: "План проекта", source: "Тестовое аудио")
        meeting.status = .ready
        meeting.duration = unidentified.end
        meeting.segments = [colleague, own, unidentified]
        var another = Meeting(title: "Следующая встреча", source: "Тестовое аудио")
        another.status = .ready
        another.segments = [own]

        for scale: CGFloat in [1.0, 1.2] {
            let percent = Int(scale * 100)
            scenario = "speaker filter, \(percent)%"
            state.meetings = [meeting, another]
            state.select(meeting.id)
            let viewport = SpeakerFilterTestViewport()
            let host = LayoutHost(SpeakerFilterTestWindow(viewport: viewport).environmentObject(state),
                                  size: CGSize(width: 1200, height: 820), scale: scale)
            defer { host.close() }

            guard let baseline = frames([.participantsHeading, .participantRow("Я"), .participantRow(longName),
                                         .participantName(longName), .participantStatistics(longName),
                                         .transcriptSearch, .transcriptSegment(unidentified.id)], in: host) else { continue }
            let heading = baseline[0], ownRow = baseline[1], longRow = baseline[2]
            let name = baseline[3], statistics = baseline[4]
            check(heading.maxY <= ownRow.minY && ownRow.maxY <= longRow.minY, "participant rows follow the heading and talk-time order")
            equal(name.minX, heading.minX, "participant row content aligns with the heading")
            check(host.bounds.contains(longRow) && longRow.contains(name) && longRow.contains(statistics),
                  "long participant name and numbers fit inside the row and window")
            check(name.maxX + PisaDesign.Spacing.inline <= statistics.minX + 0.5, "long name leaves room for the statistics")
            check(abs(name.midY - statistics.midY) <= 4
                  && longRow.height <= max(name.height, statistics.height) + PisaDesign.Spacing.compact * 2 + 2,
                  "participant row stays single-line and compact")
            check(host.frames[.participantRow(TranscriptSegment.unidentifiedSpeaker)] == nil, "unidentified turns do not create a participant row")
            try saveScreenshot("speakers-\(percent)", in: host)

            host.click(longRow.center)
            check(host.wait { host.frames[.transcriptSegment(colleague.id)] != nil && host.frames[.transcriptSegment(own.id)] == nil
                && host.frames[.transcriptSegment(unidentified.id)] == nil && host.frames[.participantsReset] != nil
                && host.frames[.transcriptSpeakerReset] != nil },
                  "clicking a row hides the other participants' turns")
            if let active = frames([.participantsHeading, .participantsReset, .transcriptHeading,
                                    .transcriptFragmentCount, .transcriptSpeakerReset], in: host) {
                equal(active[0].minX, heading.minX, "reset does not shift the participants heading horizontally")
                equal(active[0].minY, heading.minY, "reset does not shift the participants heading vertically")
                check(active[0].maxX <= active[1].minX, "participants heading and reset do not overlap")
                check(active[2].maxX <= active[3].minX && active[3].maxX <= active[4].minX,
                      "transcript heading, filtered count and reset do not overlap")
            }
            try saveScreenshot("speakers-filtered-\(percent)", in: host)

            host.click(ownRow.center)
            check(host.wait { host.frames[.transcriptSegment(own.id)] != nil && host.frames[.transcriptSegment(colleague.id)] == nil
                && host.frames[.transcriptSegment(unidentified.id)] == nil && host.frames[.participantsReset] != nil
                && host.frames[.transcriptSpeakerReset] != nil },
                  "clicking another speaker switches selection instead of multi-selecting")
            host.click(ownRow.center)
            check(host.wait { host.frames[.transcriptSegment(colleague.id)] != nil && host.frames[.transcriptSegment(own.id)] != nil
                && host.frames[.transcriptSegment(unidentified.id)] != nil && host.frames[.participantsReset] == nil
                && host.frames[.transcriptSpeakerReset] == nil },
                  "clicking the selected row again clears the speaker filter")
            host.click(longRow.center)
            check(host.wait { host.frames[.transcriptSegment(colleague.id)] != nil && host.frames[.transcriptSegment(own.id)] == nil
                && host.frames[.transcriptSegment(unidentified.id)] == nil },
                  "clicking the colleague row filters the transcript before search")

            if let search = host.field(in: baseline[5], placeholder: "Поиск внутри записи") {
                check(host.type("решение", into: search), "transcript search accepts a query with a speaker selected")
                check(host.wait { host.frames[.transcriptSearchCount("Нет совпадений")] != nil
                    && host.frames[.transcriptSegment(colleague.id)] != nil },
                      "context keeps the selected speaker's turn when the query has no hits")
                if let matches = frames([.transcriptSearchMatches], in: host)?.first {
                    host.click(matches.center)
                }
                if let empty = frames([.transcriptNoMatches, .emptyTranscriptSpeakerReset], in: host) {
                    check(empty[0].maxY <= empty[1].minY, "empty-state reset is below the heading")
                    try saveScreenshot("speakers-no-matches-\(percent)", in: host)
                    host.click(empty[1].center)
                    check(host.wait { host.frames[.transcriptSegment(own.id)] != nil && host.frames[.transcriptSegment(colleague.id)] == nil
                        && host.frames[.transcriptSpeakerReset] == nil }, "empty-state reset restores matches for the same query")
                }
                check(host.type("", into: search), "transcript search can be cleared")
                host.blur()
            } else {
                check(false, "transcript search is available for the filter test")
            }

            host.click(longRow.center)
            if let reset = frames([.participantsReset], in: host)?.first {
                host.click(reset.center)
                check(host.wait { host.frames[.transcriptSegment(unidentified.id)] != nil && host.frames[.transcriptSpeakerReset] == nil },
                      "participants reset restores the whole transcript")
            }

            host.click(longRow.center)
            viewport.width = 980
            if let narrow = frames([.detailsButton, .transcriptHeading, .transcriptFragmentCount, .transcriptSpeakerReset], in: host) {
                check(host.frames[.participantsHeading] == nil, "the narrow window uses the Details button")
                check(narrow[1].maxX <= narrow[2].minX && narrow[2].maxX <= narrow[3].minX && narrow[3].maxX <= viewport.width,
                      "heading, count and reset fit the narrow transcript")
                host.click(narrow[3].center)
                check(host.wait { host.frames[.transcriptSegment(unidentified.id)] != nil && host.frames[.transcriptSpeakerReset] == nil },
                      "the transcript reset works with the details column hidden")
            }
            viewport.width = 1200
            host.settle()

            host.click(longRow.center)
            state.select(another.id)
            check(host.wait { host.frames[.transcriptSegment(own.id)] != nil && host.frames[.transcriptSpeakerReset] == nil
                && host.frames[.participantRow(longName)] == nil }, "a different meeting starts without a speaker filter")
            state.select(meeting.id)
            if let restoredRow = frames([.participantRow(longName)], in: host)?.first {
                host.click(restoredRow.center)
                check(host.wait { host.frames[.transcriptSpeakerReset] != nil }, "a speaker can be selected again after returning")
                var failed = meeting
                failed.status = .failed
                state.meetings = [failed, another]
                check(host.wait { host.frames[.transcriptHeading] == nil }, "leaving the ready state hides transcript tools")
                state.meetings = [meeting, another]
                check(host.wait { host.frames[.transcriptSegment(unidentified.id)] != nil && host.frames[.transcriptSpeakerReset] == nil },
                      "returning to ready clears the speaker filter")
            }
        }
    }

    func checkTranscriptSearch(state: AppState) throws {
        let context = TranscriptSegment(start: 16, end: 17, speaker: "Анна", text: "Обсудим порядок работы.")
        let first = TranscriptSegment(start: 17, end: 18, speaker: "Анна", text: "На этой неделе готовим релиз.")
        let neighbor = TranscriptSegment(start: 35, end: 36, speaker: "Борис", text: "Осталось подтвердить сроки.")
        let next = TranscriptSegment(start: 36, end: 37, speaker: "Борис", text: "Релиз выйдет в пятницу.")
        let filler = (0..<35).map { start in
            TranscriptSegment(start: Double(start), end: Double(start + 1), speaker: "Анна",
                              text: "Уточним детали плана и зафиксируем договорённости.")
        }
        var meeting = Meeting(title: "План проекта", source: "Тестовое аудио")
        meeting.status = .ready
        meeting.segments = Array(filler.prefix(16)) + [context, first] + Array(filler.dropFirst(18)) + [neighbor, next]
        var titleOnly = Meeting(title: "Релиз", source: "Тестовое аудио")
        titleOnly.status = .ready
        titleOnly.segments = [context]
        state.update(titleOnly)
        state.update(meeting)

        for width in [980, 1200] {
            for scale: CGFloat in [1.0, 1.2] {
                let suffix = "\(width)-\(Int(scale * 100))"
                scenario = "transcript search \(suffix)"
                let size = CGSize(width: width, height: width == 980 ? 660 : 800)
                state.search = ""
                state.select(nil)
                let host = LayoutHost(MainView(installUpdate: {}, canInstallUpdate: false).environmentObject(state),
                                      size: size, scale: scale)
                defer { host.close() }

                state.search = "релиз"
                guard let sidebar = frames([.sidebarRecording(meeting.id), .sidebarSearchSnippet(meeting.id),
                                            .sidebarRecording(titleOnly.id), .sidebarRecordingsScroll], in: host) else { continue }
                check(sidebar[0].contains(sidebar[1]) && sidebar[3].contains(sidebar[1]),
                      "snippet fits inside the sidebar card and the list viewport")
                check(host.frames[.sidebarSearchSnippet(titleOnly.id)] == nil, "title-only result has no transcript snippet")
                let result = CGPoint(x: sidebar[0].minX + PisaDesign.Spacing.related,
                                     y: sidebar[0].minY + PisaDesign.Spacing.related)
                host.click(result)
                let controls: [InterfaceLayoutElement] = [
                    .transcriptSearch, .transcriptSearchCount("1 из 2"), .transcriptSearchPrevious,
                    .transcriptSearchNext, .transcriptSearchContext, .transcriptSearchMatches, .meetingContent
                ]
                guard let layout = frames(controls, in: host),
                      let search = host.field(in: layout[0], placeholder: "Поиск внутри записи") else { continue }
                func searchValue() -> String {
                    (search.currentEditor() as? NSTextView)?.string ?? search.stringValue
                }
                check(state.selection == meeting.id && searchValue() == state.search,
                      "clicking a result carries the library query into the selected meeting")
                let navigation = Array(layout[1...5])
                check(navigation.allSatisfy { layout[6].contains($0) && host.bounds.contains($0) },
                      "all navigation controls fit inside the meeting column")
                check(zip(navigation, navigation.dropFirst()).allSatisfy { $0.0.maxX <= $0.1.minX },
                      "counter, arrows and mode buttons do not overlap")
                check(navigation.allSatisfy { layout[0].maxY <= $0.minY }, "navigation stays below the unchanged search field")

                func activeMatchVisible(_ id: UUID) -> Bool {
                    guard let highlight = host.frames[.transcriptActiveMatch(id)],
                          let scroll = host.frames[.transcriptScroll] else { return false }
                    return scroll.minY <= highlight.midY && highlight.midY <= scroll.maxY
                }
                check(host.wait { activeMatchVisible(first.id) && host.frames[.transcriptSegment(context.id)] != nil },
                      "the first active hit is visible along with its neighboring turn")
                try saveScreenshot("transcript-search-context-\(suffix)", in: host)

                state.focusTranscriptSearchTrigger &+= 1
                check(host.wait { host.isEditing(search) }, "the Find command focuses the transcript search field")
                host.pressReturn()
                check(host.wait { host.frames[.transcriptSearchCount("2 из 2")] != nil && activeMatchVisible(next.id) },
                      "Return advances to the distant hit and scrolls it into view")
                if let nextButton = host.frames[.transcriptSearchNext] {
                    equal(nextButton.minX, layout[3].minX, "changing the counter keeps the navigation position")
                }
                host.pressKey("\r", keyCode: 36, modifiers: .shift)
                check(host.wait { host.frames[.transcriptSearchCount("1 из 2")] != nil && activeMatchVisible(first.id) },
                      "Shift-Return goes to the previous hit")
                host.click(layout[2].center)
                check(host.wait { host.frames[.transcriptSearchCount("2 из 2")] != nil && activeMatchVisible(next.id) },
                      "clicking the previous arrow at the first hit wraps to the last")
                host.click(layout[5].center)
                check(host.wait { host.frames[.transcriptSegment(neighbor.id)] == nil && activeMatchVisible(next.id) },
                      "matches-only mode removes neighboring turns and retains the active hit")
                try saveScreenshot("transcript-search-matches-\(suffix)", in: host)
                host.click(layout[4].center)
                check(host.wait { host.frames[.transcriptSegment(neighbor.id)] != nil && activeMatchVisible(next.id) },
                      "returning to context restores adjacent turns at the current hit")

                check(host.type("несуществующий запрос", into: search), "the transcript query can be edited independently")
                check(host.wait { host.frames[.transcriptSearchCount("Нет совпадений")] != nil },
                      "an unmatched query displays the empty counter")
                host.click(result)
                check(searchValue() == "несуществующий запрос", "reselecting the result keeps a manually entered query")
                host.click(CGPoint(x: layout[0].maxX - PisaDesign.Spacing.related - PisaDesign.Spacing.inline, y: layout[0].midY))
                check(host.wait { searchValue().isEmpty && host.frames[.transcriptSearchNext] == nil
                    && host.frames[.sidebarSearchSnippet(meeting.id)] != nil },
                      "clearing transcript search keeps the result snippet in the sidebar")
                check(state.search == "релиз", "clearing transcript search keeps the library query")
                if let clearedSearch = host.frames[.transcriptSearch] {
                    equal(clearedSearch.minY, layout[0].minY, "the search field stays at the same height when navigation disappears")
                    equal(clearedSearch.width, layout[0].width, "the search field does not resize when navigation disappears")
                }
            }
        }
    }

    func checkSettingsWindowLifecycle(state: AppState) {
        scenario = "settings window lifecycle"
        let previousOpen = state.onOpenSettings
        let previousClose = state.onCloseSettings
        let previousSection = state.settingsSection
        let delegate = PisaDelegate()
        delegate.connectSettings(state)
        defer {
            state.closeSettings()
            state.onOpenSettings = previousOpen
            state.onCloseSettings = previousClose
            state.settingsSection = previousSection
        }

        // Regression test: opening Settings through AppState + PisaDelegate must not recurse via showingSettings.
        state.openSettings()
        let openedWindows = NSApp.windows.filter { $0.identifier == SettingsWindowController.windowIdentifier && $0.isVisible }
        check(state.showingSettings && openedWindows.count == 1,
              "openSettings opens a single visible Settings window and sets showingSettings")

        state.openSettings(.dictionary)
        let afterSectionSwitch = NSApp.windows.filter { $0.identifier == SettingsWindowController.windowIdentifier && $0.isVisible }
        check(state.settingsSection == .dictionary && afterSectionSwitch.count == 1,
              "opening a specific section reuses the existing Settings window")

        state.closeSettings()
        check(!state.showingSettings && !NSApp.windows.contains { $0.identifier == SettingsWindowController.windowIdentifier && $0.isVisible },
              "closeSettings hides the Settings window and resets showingSettings")

        state.openSettings(.voices)
        let reopened = NSApp.windows.first { $0.identifier == SettingsWindowController.windowIdentifier && $0.isVisible }
        check(reopened != nil && state.settingsSection == .voices && state.showingSettings,
              "reopening Settings after close creates a fresh visible window")
        reopened?.close()
        check(!state.showingSettings, "closing the Settings window directly resets showingSettings without recursing")
    }

    func checkTranscriptPlayback(state: AppState) async throws {
        let file = "transcript-playback-mic.caf"
        let duration = 32.0
        try writeSyntheticAudio(to: state.library.audioURL(file), durationSeconds: duration)
        var meeting = Meeting(title: "Обсуждение макета", source: "Тестовое аудио")
        meeting.status = .ready
        meeting.audioFiles = [file]
        meeting.duration = duration
        let own = TranscriptSegment(start: 1, end: 4, speaker: "Я", text: "Посмотрим макет главного окна.")
        let other = TranscriptSegment(start: 7, end: 12, speaker: "Паша", text: "Проверим, как читается макет.")
        let later = (14..<30).map { start in
            TranscriptSegment(start: Double(start), end: Double(start) + 0.8, speaker: "Анна",
                              text: "Запишем результат обсуждения и проверим его на следующей встрече.")
        }
        meeting.segments = [own, other] + later
        state.update(meeting)
        state.select(meeting.id)
        state.modelSetup.phase = .ready
        state.savedAudioPlayer.isMuted = true
        defer { state.stopPlayback() }

        func wait(in host: LayoutHost, for condition: () -> Bool) async throws -> Bool {
            let deadline = ContinuousClock.now + .seconds(5)
            repeat {
                host.settle()
                if condition() { return true }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            return false
        }

        for appearance in [AppAppearance.light, .dark] {
            for (width, height, scale) in [(980, 660, 1.2), (1200, 800, 1.0)] {
                let suffix = "\(appearance.rawValue)-\(Int(scale * 100))"
                scenario = "transcript playback \(suffix)"
                let host = LayoutHost(MainView().environmentObject(state),
                                      size: CGSize(width: width, height: height), scale: scale, appearance: appearance)
                defer { host.close() }
                guard let play = frames([.transcriptPlaybackButton(other.id)], in: host)?.first else { continue }
                check(host.frames[.waveform] == nil, "the ready meeting starts with a collapsed player")
                host.click(play.center)
                let started = try await wait(in: host) {
                    host.frames[.transcriptPlaybackHighlight(other.id)] != nil &&
                        state.savedAudioPlayer.timeControlStatus == .playing
                }
                check(started, "a transcript timecode opens the meeting player and plays its turn")
                guard started,
                      let layout = frames([.waveform, .savedAudioFollow(true), .savedAudioTimecodes, .transcriptScroll,
                                          .transcriptPlaybackButton(other.id)], in: host) else { continue }
                let wave = layout[0], follow = layout[1], timecodes = layout[2], scroll = layout[3]
                check(host.bounds.contains(wave) && host.bounds.contains(follow) && host.bounds.contains(timecodes),
                      "the waveform and controls fit at the selected scale")
                check(wave.maxY <= follow.minY && follow.maxX <= timecodes.minX && timecodes.maxY <= scroll.minY,
                      "the follow control fits between the waveform, timecodes and transcript")

                host.click(layout[4].center)
                let pausedByTurn = try await wait(in: host) { state.savedAudioPlayer.timeControlStatus == .paused }
                check(pausedByTurn, "clicking the playing turn pauses the meeting player")
                state.savedAudioPlaybackTrigger &+= 1
                let resumedBySpace = try await wait(in: host) { state.savedAudioPlayer.timeControlStatus == .playing }
                check(resumedBySpace, "the Space shortcut trigger resumes the same player")
                state.savedAudioPlaybackTrigger &+= 1
                let pausedBySpace = try await wait(in: host) { state.savedAudioPlayer.timeControlStatus == .paused }
                check(pausedBySpace, "the Space shortcut trigger pauses the same player")

                host.click(follow.center)
                check(host.frames[.savedAudioFollow(false)] != nil, "the follow button shows its paused state")
                host.click(CGPoint(x: wave.minX + wave.width * 2.5 / duration, y: wave.midY))
                let scrubbed = try await wait(in: host) {
                    host.frames[.transcriptPlaybackHighlight(own.id)] != nil &&
                        host.frames[.transcriptPlaybackHighlight(other.id)] == nil &&
                        host.frames[.savedAudioFollow(true)] != nil
                }
                check(scrubbed, "scrubbing a paused recording changes the active turn and restores following")
                check(state.savedAudioPlayer.timeControlStatus == .paused, "scrubbing keeps the recording paused")

                if let last = later.last {
                    host.click(CGPoint(x: wave.minX + wave.width * (last.start + 0.3) / duration, y: wave.midY))
                    let followed = try await wait(in: host) {
                        guard let highlight = host.frames[.transcriptPlaybackHighlight(last.id)] else { return false }
                        return scroll.contains(highlight.center)
                    }
                    check(followed, "following brings an offscreen active turn into the transcript viewport")
                    host.click(CGPoint(x: wave.minX + wave.width * 2.5 / duration, y: wave.midY))
                    let followedBack = try await wait(in: host) {
                        guard let highlight = host.frames[.transcriptPlaybackHighlight(own.id)] else { return false }
                        return scroll.contains(highlight.center)
                    }
                    check(followedBack, "following also brings an earlier turn back into view")
                }

                if let search = frames([.transcriptSearch], in: host)?.first, let field = host.field(in: search) {
                    check(host.type("макет", into: field), "the transcript search accepts a query")
                    host.blur()
                } else {
                    check(false, "the transcript search field is available")
                }
                var environment = EnvironmentValues()
                environment.colorScheme = appearance.colorScheme ?? .light
                check(host.containsColor(PisaDesign.Colors.warningStatusInk.resolve(in: environment), in: wave),
                      "search matches render as contrasting markers on the waveform")
                if let bitmap = host.snapshotBitmap() {
                    func trackColor(at time: TimeInterval) -> NSColor? {
                        host.pixelColor(at: CGPoint(x: wave.minX + wave.width * time / duration, y: wave.maxY - 1.5),
                                        in: bitmap)
                    }
                    func contrast(_ lhs: NSColor, _ rhs: NSColor) -> CGFloat {
                        max(abs(lhs.redComponent - rhs.redComponent), abs(lhs.greenComponent - rhs.greenComponent),
                            abs(lhs.blueComponent - rhs.blueComponent))
                    }
                    if let ownColor = trackColor(at: 3), let otherColor = trackColor(at: 9),
                       let silenceColor = trackColor(at: 5.5) {
                        check(contrast(ownColor, silenceColor) > 0.10 && contrast(otherColor, silenceColor) > 0.10 &&
                              contrast(ownColor, otherColor) > 0.10,
                              "both speaker bands differ from silence and from each other")
                    } else { check(false, "the raster shows the waveform speaker band") }
                } else { check(false, "the waveform can be rendered offscreen") }
                try saveScreenshot("transcript-playback-\(suffix)", in: host)

                for (edge, fraction, speaker) in [("left", 0.01, "Я"), ("right", 0.99, "Паша")] {
                    let hover = LayoutHost(WaveformHover(fraction: fraction, time: fraction * duration, speaker: speaker),
                                           size: wave.size, scale: scale, appearance: appearance)
                    defer { hover.close() }
                    if let tip = frames([.waveformHover], in: hover)?.first {
                        check(hover.bounds.contains(tip), "the hover tooltip fits inside the \(edge) edge")
                        equal(edge == "left" ? tip.minX : tip.maxX, edge == "left" ? 0 : hover.bounds.maxX,
                              "the tooltip clamps to the \(edge) edge")
                    }
                    try saveScreenshot("transcript-playback-hover-\(edge)-\(suffix)", in: hover)
                }
            }
        }
    }

    func checkAppearance(state: AppState) throws {
        checkDarkPalette()
        scenario = "appearance: native windows"
        check(AppAppearance.system.colorScheme == nil && AppAppearance.system.windowAppearance == nil,
              "system appearance leaves SwiftUI and AppKit appearance unset")

        let defaults = UserDefaults.standard
        let key = AppAppearance.preferenceKey
        let previous = defaults.object(forKey: key)
        let previousAppAppearance = NSApp.appearance
        defer {
            defaults.set(previous, forKey: key)
            NSApp.appearance = previousAppAppearance
        }

        NSApp.appearance = nil
        let isSystemDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let systemEffective: AppAppearance = isSystemDark ? .dark : .light
        let oppositeOfSystem: AppAppearance = isSystemDark ? .light : .dark

        let audioFile = "appearance-mic.caf"
        try writeSyntheticAudio(to: state.library.audioURL(audioFile), durationSeconds: 9)
        var meeting = Meeting(title: "План на декабрь", source: "Тестовое аудио")
        meeting.status = .ready
        meeting.duration = 9
        meeting.audioFiles = [audioFile]
        meeting.folderID = state.saveFolder("Рабочие встречи")
        let segment = TranscriptSegment(start: 3, end: 6, speaker: "Денис", text: "Добавлю в макет поиск и плеер.")
        meeting.segments = [
            .init(start: 0, end: 3, speaker: "Я", text: "Давайте посмотрим макет главного окна."),
            segment,
            .init(start: 6, end: 9, speaker: "Марина", text: "Проверим, как читаются реплики.")
        ]
        state.update(meeting)
        state.select(meeting.id)
        state.modelSetup.phase = .ready

        do {
            defaults.set(systemEffective.rawValue, forKey: key)
            AppAppearance.applyCurrent()

            let settingsController = SettingsWindowController()
            let aboutController = AboutWindowController()
            settingsController.show(state: state, section: .general)
            aboutController.show()
            defer {
                aboutController.close()
                settingsController.close()
            }
            let settingsWindow = NSApp.windows.first { $0.identifier == SettingsWindowController.windowIdentifier }
            let aboutWindow = NSApp.windows.first { $0.identifier == AboutWindowController.windowIdentifier }

            let settings = LayoutHost(SettingsWindowRoot(state: state, initialSection: .general),
                                      size: SettingsWindowController.defaultSize, scale: 1, appearance: nil)
            let main = LayoutHost(MainView().environmentObject(state).pisaAppearance(),
                                  size: CGSize(width: 1200, height: 800), scale: 1, appearance: nil)
            defer {
                main.close()
                settings.close()
            }

            for appearance in [systemEffective, oppositeOfSystem, .system] {
                scenario = "appearance: settings picker \(appearance.rawValue)"
                guard let option = frames([.settingsAppearanceOption(appearance)], in: settings)?.first else { continue }
                settings.click(option.center)
                check(defaults.string(forKey: key) == appearance.rawValue, "the picker persists the selected appearance")

                let expectedWindowName = appearance.windowAppearance?.name
                let expectedEffectiveAppearance = appearance == .system ? systemEffective : appearance
                let expectedEffectiveName = expectedEffectiveAppearance.windowAppearance?.name
                check(settings.wait {
                    guard let settingsWindow, let aboutWindow else { return false }
                    return NSApp.appearance?.name == expectedWindowName
                        && settingsWindow.appearance?.name == expectedWindowName
                        && aboutWindow.appearance?.name == expectedWindowName
                        && settings.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == expectedEffectiveName
                }, "AppKit windows and Settings follow \(appearance.rawValue)")
                check(main.wait {
                    main.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == expectedEffectiveName
                }, "MainView window follows \(appearance.rawValue)")

                checkPaper(in: settings, appearance: expectedEffectiveAppearance)
                checkPaper(in: main, appearance: expectedEffectiveAppearance)
                try saveScreenshot("appearance-settings-\(appearance.rawValue)", in: settings)
                if appearance == .system {
                    try saveScreenshot("appearance-meeting-system", in: main)
                }
            }
        }

        for appearance in [AppAppearance.light, .dark] {
            let suffix = appearance.rawValue
            scenario = "appearance: meeting \(suffix)"
            let main = LayoutHost(MainView().environmentObject(state),
                                  size: CGSize(width: 1200, height: 800), scale: 1, appearance: appearance)
            defer { main.close() }
            if let toggle = frames([.audioToggle], in: main)?.first {
                main.click(toggle.center)
            }
            if let search = frames([.transcriptSearch, .waveform, .firstMeetingAction], in: main)?.first,
               let field = main.field(in: search) {
                check(main.type("макет", into: field), "the transcript search accepts text in this appearance")
                main.blur()
                if let transcript = frames([.transcriptScroll], in: main)?.first {
                    var environment = EnvironmentValues()
                    environment.colorScheme = appearance.colorScheme ?? .light
                    let highlight = PisaDesign.Colors.searchMatch.resolve(in: environment)
                    check(main.containsColor(highlight, in: transcript), "the transcript renders the search highlight")
                }
            } else {
                check(false, "the meeting shows its search field, waveform and actions")
            }
            checkPaper(in: main, appearance: appearance)
            try saveScreenshot("appearance-meeting-\(suffix)", in: main)

            scenario = "appearance: MCP \(suffix)"
            state.preferences.mcpEnabled = false
            let mcp = LayoutHost(SettingsView(initialSection: .exportAndMCP).environmentObject(state),
                                 size: SettingsWindowController.defaultSize, scale: 1, appearance: appearance)
            defer { mcp.close() }
            _ = mcp.scrollToBottom()
            _ = frames([.mcpDisabledBanner, .mcpCopyAndEnable], in: mcp)
            try saveScreenshot("appearance-mcp-\(suffix)", in: mcp)

            scenario = "appearance: voices \(suffix)"
            let voices = LayoutHost(VoiceManager(meetingID: meeting.id).environmentObject(state),
                                    size: CGSize(width: 940, height: 660), scale: 1, appearance: appearance)
            defer {
                state.stopPlayback()
                voices.close()
            }
            if let row = frames([.voiceSample(segment.id)], in: voices)?.first {
                checkPaper(in: voices, appearance: appearance)
                try saveScreenshot("appearance-voices-empty-\(suffix)", in: voices)
                voices.click(row.center)
                _ = frames([.voiceName, .voiceRememberSample], in: voices)
                try saveScreenshot("appearance-voices-selected-\(suffix)", in: voices)
            }
        }
    }

    private func checkDarkPalette() {
        scenario = "appearance: dark palette"
        var environment = EnvironmentValues()
        environment.colorScheme = .light
        let lightPaper = PisaDesign.Colors.paper.resolve(in: environment)
        check([lightPaper.red, lightPaper.green, lightPaper.blue].allSatisfy { abs($0 - 1) < 0.001 },
              "light paper remains white")
        environment.colorScheme = .dark
        if let appearance = AppAppearance.dark.windowAppearance {
            appearance.performAsCurrentDrawingAppearance {
                let ink = PisaDesign.Colors.nativeInk.usingColorSpace(.sRGB)
                let mutedInk = PisaDesign.Colors.nativeMutedInk.usingColorSpace(.sRGB)
                check((ink?.redComponent ?? 0) > 0.9, "AppKit fields resolve the dark text color")
                check((mutedInk?.redComponent ?? 0) > 0.65, "AppKit placeholders resolve the dark muted color")
                for (name, color, expected) in [
                    ("nativePaper", PisaDesign.Colors.nativePaper, [0x16, 0x1B, 0x21]),
                    ("nativeBrandMarkTile", PisaDesign.Colors.nativeBrandMarkTile, [0x25, 0x2C, 0x33]),
                    ("nativeBrandMarkBorder", PisaDesign.Colors.nativeBrandMarkBorder, [0x3C, 0x42, 0x48]),
                ] {
                    let srgb = color.usingColorSpace(.sRGB)
                    let actual = srgb.map { [Int(($0.redComponent * 255).rounded()),
                                             Int(($0.greenComponent * 255).rounded()),
                                             Int(($0.blueComponent * 255).rounded())] }
                    check(actual == expected, "AppKit \(name) resolves to Graphite RGB \(expected), got \(String(describing: actual))")
                }
            }
        }

        typealias Colors = PisaDesign.Colors
        for (name, color, expected) in [
            ("paper", Colors.paper, [0x16, 0x1B, 0x21]),
            ("sidebar", Colors.sidebar, [0x1D, 0x23, 0x2A]),
            ("secondary", Colors.secondary, [0x25, 0x2C, 0x33]),
            ("secondaryAction", Colors.secondaryAction, [0x2C, 0x35, 0x3D]),
            ("sidebarHover", Colors.sidebarHover, [0x2C, 0x35, 0x3D]),
            ("secondaryHover", Colors.secondaryHover, [0x36, 0x3F, 0x49]),
            ("secondaryPressed", Colors.secondaryPressed, [0x41, 0x4B, 0x55]),
            ("selection", Colors.selection, [0x39, 0x49, 0x59]),
            ("segmentedSelection", Colors.segmentedSelection, [0x39, 0x49, 0x59]),
            ("disabledSurface", Colors.disabledSurface, [0x1C, 0x20, 0x24]),
            ("separator", Colors.separator, [0x2B, 0x31, 0x37]),
            ("border", Colors.border, [0x3C, 0x42, 0x48]),
            ("codeSurface", Colors.codeSurface, [0x10, 0x15, 0x1B]),
            ("searchMatch", Colors.searchMatch, [0x62, 0x44, 0x1E]),
        ] {
            let rgb = color.resolve(in: environment)
            let actual = [rgb.red, rgb.green, rgb.blue].map { Int(($0 * 255).rounded()) }
            check(actual == expected, "dark \(name) resolves to Graphite RGB \(expected), got \(actual)")
        }

        func luminance(_ color: Color) -> Float {
            let rgb = color.resolve(in: environment)
            return 0.2126 * rgb.linearRed + 0.7152 * rgb.linearGreen + 0.0722 * rgb.linearBlue
        }
        func checkContrast(_ fg: Color, _ bg: Color, minimum: Float, label: String) {
            let a = luminance(fg)
            let b = luminance(bg)
            let ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
            check(ratio >= minimum, "\(label): contrast \(ratio) is at least \(minimum)")
        }
        for surface in [Colors.paper, Colors.sidebar, Colors.secondary, Colors.selection, Colors.secondaryPressed] {
            checkContrast(Colors.ink, surface, minimum: 4.5, label: "ink on content surface")
            checkContrast(Colors.mutedInk, surface, minimum: 4.5, label: "muted ink on content surface")
            checkContrast(Colors.actionInk, surface, minimum: 4.5, label: "moss on content surface")
        }
        for background in [Colors.brandAccent, Colors.primaryHover, Colors.primaryPressed] {
            checkContrast(Colors.brandAccentInk, background, minimum: 4.5, label: "primary button")
        }
        for background in [Colors.recording, Colors.recordingHover, Colors.recordingPressed] {
            checkContrast(Colors.recordingInk, background, minimum: 4.5, label: "recording button")
        }
        checkContrast(Colors.disabledInk, Colors.disabledSurface, minimum: 4.5, label: "disabled button")
        checkContrast(Colors.searchInk, Colors.searchMatch, minimum: 4.5, label: "search match")
        checkContrast(Colors.codeInk, Colors.codeSurface, minimum: 4.5, label: "MCP code")
        checkContrast(Colors.waveformRemaining, Colors.paper, minimum: 3, label: "unplayed audio")
        checkContrast(Colors.waveformLoading, Colors.paper, minimum: 3, label: "loading waveform")
        checkContrast(Colors.paper, Colors.actionInk, minimum: 3, label: "active playback indicator")
        for tone in [SettingsStatusTone.positive, .warning, .error, .neutral] {
            checkContrast(tone.foreground, tone.background, minimum: 4.5, label: "\(tone) status")
        }
    }

    private func checkPaper(in host: LayoutHost, appearance: AppAppearance) {
        let point = CGPoint(x: host.bounds.maxX - 6, y: host.bounds.midY)
        guard let snapshot = host.snapshotBitmap(), let pixel = host.pixelColor(at: point, in: snapshot) else {
            check(false, "offscreen renderer reads the rendered paper")
            return
        }
        let expected: (r: CGFloat, g: CGFloat, b: CGFloat) = appearance == .dark
            ? (CGFloat(0x16) / 255, CGFloat(0x1B) / 255, CGFloat(0x21) / 255)
            : (1, 1, 1)
        let tolerance: CGFloat = 0.015
        check(abs(pixel.redComponent - expected.r) < tolerance
              && abs(pixel.greenComponent - expected.g) < tolerance
              && abs(pixel.blueComponent - expected.b) < tolerance,
              "paper renders in the selected appearance")
    }

    func checkTextScaleLiveUpdate(state: AppState) throws {
        scenario = "settings live text scale"
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "appTextSize")
        defer {
            if let previous { defaults.set(previous, forKey: "appTextSize") }
            else { defaults.removeObject(forKey: "appTextSize") }
        }
        defaults.set(AppTextSize.normal, forKey: "appTextSize")

        let host = LayoutHost(SettingsWindowRoot(state: state, initialSection: .general),
                              size: SettingsWindowController.defaultSize, scale: nil)
        defer { host.close() }

        guard let initial = frames([.settingsPanelHeading, .settingsTextScaleOption(80), .settingsTextScaleOption(120)], in: host) else {
            return
        }
        let normalHeight = initial[0].height

        host.click(initial[1].center)
        check(defaults.integer(forKey: "appTextSize") == 80, "clicking 80% updates appTextSize in UserDefaults")
        check(host.wait { (host.frames[.settingsPanelHeading]?.height ?? normalHeight) < normalHeight - 1 },
              "clicking 80% shrinks settings text immediately without reopening the window")
        try saveScreenshot("settings-live-scale-80", in: host)

        if let option120 = frames([.settingsTextScaleOption(120)], in: host)?.first {
            host.click(option120.center)
            check(defaults.integer(forKey: "appTextSize") == 120, "clicking 120% updates appTextSize in UserDefaults")
            check(host.wait { (host.frames[.settingsPanelHeading]?.height ?? normalHeight) > normalHeight + 1 },
                  "clicking 120% enlarges settings text immediately without reopening the window")
            try saveScreenshot("settings-live-scale-120", in: host)
        }
    }

    func checkIntegrationSettings(state: AppState, scale: CGFloat) throws {
        let size = SettingsWindowController.defaultSize
        let exportFolder = state.library.root.appendingPathComponent("Расшифровки тестовых встреч", isDirectory: true)
        try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
        let host = LayoutHost(SettingsView(initialSection: .exportAndMCP).environmentObject(state), size: size, scale: scale)
        defer { host.close() }

        func checkExport(_ name: String, hasFolder: Bool, unavailable: Bool = false) throws {
            scenario = "export \(name), \(Int(scale * 100))%"
            guard let toggle = frames([.settingsCheckbox(.autoExport)], in: host)?.first else { return }
            checkCheckbox(.autoExport, in: host)
            check(host.bounds.contains(toggle), "export checkbox fits in the window")
            if hasFolder {
                guard let measured = frames([.exportPath, .exportChooseFolder, .exportCloudNotice], in: host) else { return }
                let (path, choose, notice) = (measured[0], measured[1], measured[2])
                check(measured.allSatisfy { host.bounds.contains($0) }, "folder controls and cloud notice fit in the window")
                equal(toggle.minX, path.minX, "checkbox and path share a left edge")
                equal(path.minY - toggle.maxY, 8, "saved path starts after the standard checkbox gap")
                check(path.maxY <= choose.minY, "saved path is shown before the folder action")
                equal(choose.minX, notice.minX, "cloud sync notice is aligned below the folder action")
                equal(notice.minY - choose.maxY, PisaDesign.Spacing.inline, "cloud sync notice is directly below the folder action")
            } else {
                check(host.frames[.exportPath] == nil && host.frames[.exportChooseFolder] == nil && host.frames[.exportCloudNotice] == nil,
                      "folder controls are hidden when auto-export is off")
            }
            check((host.frames[.exportUnavailableNotice] != nil) == unavailable, "an unavailable folder has a recovery notice")
            try saveScreenshot("export-\(name)-\(Int(scale * 100))", in: host)
        }

        try checkExport("off", hasFolder: false)
        if scale == 1, let toggle = frames([.settingsCheckbox(.autoExport)], in: host)?.first {
            defer { state.pickExportFolder = nil }
            var pickerCalled = false
            state.pickExportFolder = {
                pickerCalled = true
                return nil
            }
            host.click(toggle.center)
            check(pickerCalled, "checking auto-export invokes the folder picker")
            check(state.preferences.exportBookmark == nil && host.frames[.exportPath] == nil,
                  "canceling the folder picker leaves auto-export off")

            state.preferences.exportDisplayPath = exportFolder.path
            state.preferences.exportBookmark = Data("unavailable fixture bookmark".utf8)
            state.refreshExportFolderAccess()
            try checkExport("paused", hasFolder: true, unavailable: true)

            pickerCalled = false
            state.pickExportFolder = {
                pickerCalled = true
                return exportFolder
            }
            if let choose = frames([.exportChooseFolder], in: host)?.first {
                host.click(choose.center)
            }
            check(pickerCalled, "clicking Choose Folder invokes the folder picker")
            try checkExport("on", hasFolder: true)
            if let activeToggle = frames([.settingsCheckbox(.autoExport)], in: host)?.first {
                host.click(activeToggle.center)
                let saved = try state.library.preferences()
                check(saved.exportBookmark == nil && saved.exportDisplayPath == nil, "unchecking auto-export clears the saved folder")
                try checkExport("off", hasFolder: false)
            }
        } else {
            state.preferences.exportDisplayPath = exportFolder.path
            state.preferences.exportBookmark = Data("unavailable fixture bookmark".utf8)
            state.refreshExportFolderAccess()
            try checkExport("paused", hasFolder: true, unavailable: true)

            try state.setExportFolder(exportFolder)
            try checkExport("on", hasFolder: true)
            try state.setExportFolder(nil)
        }

        scenario = "MCP access, \(Int(scale * 100))%"
        state.preferences.mcpEnabled = false
        host.settle()
        _ = host.scrollToBottom()
        guard let measured = frames([.settingsCheckbox(.mcpAccess), .mcpAccessNotice, .mcpDisabledBanner, .mcpCopyAndEnable, .mcpCopyConfiguration], in: host) else { return }
        let (toggle, notice, banner, copyAndEnable, copy) = (measured[0], measured[1], measured[2], measured[3], measured[4])
        check(host.bounds.contains(copyAndEnable) && host.bounds.contains(copy), "MCP configuration actions fit in the window")
        equal(notice.minY - toggle.maxY, 8, "MCP data access notice has an 8-point gap below the checkbox")
        equal(notice.minX, toggle.minX, "MCP data access notice and checkbox share a left edge")
        check(!copyAndEnable.intersects(copy), "MCP copy actions do not overlap")
        check(banner.height > 0, "MCP disabled warning banner is visible when access is off")
        try saveScreenshot("mcp-off-\(Int(scale * 100))", in: host)

        if scale == 1 {
            host.click(copyAndEnable.center)
            let enabledViaCopy = try state.library.preferences().mcpEnabled
            check(enabledViaCopy, "Copy and enable button enables MCP access in the saved library settings")
            check(host.wait { host.frames[.mcpDisabledBanner] == nil && host.frames[.mcpCopyFeedback] != nil },
                  "enabling MCP hides the warning banner and shows copy confirmation")
            try saveScreenshot("mcp-on-\(Int(scale * 100))", in: host)

            if let refreshedToggle = frames([.settingsCheckbox(.mcpAccess)], in: host)?.first {
                host.click(refreshedToggle.center)
                let disabled = try !state.library.preferences().mcpEnabled
                check(disabled, "MCP checkbox disables access in the saved library settings")
                check(host.wait { host.frames[.mcpAccessNotice] != nil && host.frames[.mcpDisabledBanner] != nil },
                      "MCP data access notice stays visible and warning banner returns when disabling access")
            }
        }
    }

    private func checkMainHeader(in host: LayoutHost, showsBrandMood: Bool = true) {
        guard let measured = frames([.sidebarFolders, .sidebarAllRecordings, .librarySearch, .sidebarTrash, .mainToolbar, .mainToolbarLeading, .mainToolbarActions], in: host) else { return }
        let (folders, allRecordings, search, trash, toolbar, leading, actions) = (measured[0], measured[1], measured[2], measured[3], measured[4], measured[5], measured[6])
        equal(folders.minY, 8, "sidebar folders start eight points below the content edge")
        check(search.minY > folders.maxY, "library search sits below the folder list")
        check(trash.minY > search.maxY && host.bounds.contains(trash), "trash stays pinned at the bottom of the sidebar")
        equal(allRecordings.minX, PisaDesign.Spacing.content, "folder selection starts at the sidebar content inset")
        equal(allRecordings.minX, search.minX, "folder selection matches the library search left edge")
        equal(allRecordings.maxX, search.maxX, "folder selection matches the library search right edge")
        equal(trash.minX, search.minX, "trash selection matches the library search left edge")
        equal(trash.maxX, search.maxX, "trash selection matches the library search right edge")
        check(host.bounds.contains(allRecordings) && host.bounds.contains(search), "sidebar folders and search fit inside the window")
        equal(actions.minY, allRecordings.minY, "main toolbar actions align with the top edge of the All Recordings sidebar pill")
        equal(leading.midY, actions.midY, "main toolbar brand or recording indicator stays centered with the toolbar actions")
        equal(actions.midY - toolbar.minY, 26, "main toolbar actions align with the sidebar top inset")
        equal(toolbar.height, 64, "the toolbar keeps spacing below its buttons while aligning with the sidebar")
        check(toolbar.contains(leading) && toolbar.contains(actions), "main toolbar controls fit inside the toolbar")
        if showsBrandMood, let brandMood = frames([.brandMood], in: host)?.first {
            check(leading.contains(brandMood), "brand mood button fits inside the leading toolbar area")
            check(brandMood.width > 0 && brandMood.height > 0 && host.bounds.contains(brandMood), "brand mood button is fully visible without clipping")
        }
    }

    private func checkWelcome(in host: LayoutHost) {
        guard let measured = frames([.welcomeContent, .welcomeTitle, .welcomeDescription, .welcomeAction], in: host) else { return }
        for element in measured.dropFirst() {
            equal(element.midX, measured[0].midX, "welcome heading, description and action share the content center")
            check(element.minX >= measured[0].minX && element.maxX <= measured[0].maxX, "welcome content fits at this window size")
        }
        equal(measured[2].minY - measured[1].maxY, 16, "welcome title-to-description gap")
        equal(measured[3].minY - measured[2].maxY, 24, "welcome description-to-action gap")
    }

    private func checkMeetingHeader(in host: LayoutHost, titleGap: CGFloat = 16) -> CGRect? {
        if let header = frames([.mainToolbar, .meetingMetadata], in: host) {
            equal(header[1].minY - header[0].maxY, 12, "meeting metadata starts just below the main toolbar")
        }
        guard let measured = frames([.meetingTitle, .meetingContent], in: host) else { return nil }
        equal(measured[1].minY - measured[0].maxY, titleGap, "single gap below the meeting title")
        equal(measured[0].minX, measured[1].minX, "title and meeting content have the same left edge")
        return measured[0]
    }

    private func checkTranscriptionProgress(in host: LayoutHost, stopping: Bool = false) -> (heading: CGRect, action: CGRect, progress: CGRect)? {
        let actionElement: InterfaceLayoutElement = stopping ? .transcriptionStoppingAction : .transcriptionStatusAction
        let elements: [InterfaceLayoutElement] = [.transcriptionStatusHeading, actionElement,
                                                   .transcriptionProgressCaption, .transcriptionProgressRow]
        guard let measured = frames(elements, in: host) else { return nil }
        let (heading, action, caption, progress) = (measured[0], measured[1], measured[2], measured[3])
        equal(caption.minY - max(heading.maxY, action.maxY), 8, "progress group starts below the status and actions")
        equal(progress.minY - caption.maxY, 4, "progress caption sits directly above its bar")
        equal(progress.minX, caption.minX, "progress caption and bar align")
        return (heading, action, progress)
    }

    private func checkTranscript(in host: LayoutHost, wide: Bool) {
        let action: InterfaceLayoutElement = wide ? .firstMeetingAction : .detailsButton
        guard let collapsed = frames([.transcriptSearch, action, .meetingContent, .audioToggle], in: host) else { return }
        checkSavedAudioAlignment(in: host, state: "closed")
        equal(collapsed[0].minY, collapsed[1].minY, "search and meeting actions start on the same horizontal line")
        equal(collapsed[0].minY, collapsed[2].minY, "search starts directly below the title gap when the player is closed")
        check(host.frames[.waveform] == nil, "saved player starts closed")
        check(host.frames[wide ? .detailsButton : .firstMeetingAction] == nil, "details switch between column and button at this width")

        host.click(collapsed[3].center)
        if let expanded = frames([.transcriptSearch, action, .meetingContent, .waveform], in: host) {
            checkSavedAudioAlignment(in: host, state: "open")
            equal(expanded[0].minY, expanded[1].minY, "opening the player moves search and actions together")
            equal(expanded[3].minX, expanded[2].minX, "inline waveform starts at the content's left edge")
            equal(expanded[3].maxX, expanded[2].maxX, "inline waveform reaches the right edge, including above the actions column")
            check(expanded[0].minY > collapsed[0].minY, "player pushes the transcript down instead of covering it")
        }
        host.click(collapsed[3].center)
        check(host.wait { host.frames[.waveform] == nil }, "second press closes the player")
        if let restored = host.frames[.transcriptSearch] {
            equal(restored.minY, collapsed[0].minY, "closing the player restores the transcript layout")
        }
    }

    private func checkSavedAudioAlignment(in host: LayoutHost, state: String) {
        guard let measured = frames([.audioToggle, .audioToggleLabel], in: host) else { return }
        guard let difference = host.savedAudioInkOffset(toggle: measured[0], label: measured[1]) else {
            check(false, "saved audio label and chevron are visible with the player \(state)")
            return
        }
        check(abs(difference) <= 1.25,
              "saved audio chevron is visually centered with the label when the player is \(state) (offset \(difference) pt)")
    }

    func checkSetup(_ setup: ModelSetup, scale: CGFloat) {
        defer { setup.phase = .ready; setup.upgradeDownloadBytes = nil }
        for upgrade in [false, true] {
            setup.upgradeDownloadBytes = upgrade ? 2_509_042_622 : nil
            for phase in [ModelSetup.Phase.available, .ready] {
                scenario = "model \(upgrade ? "upgrade" : "setup") \(phase), \(Int(scale * 100))%"
                setup.phase = phase
                let host = LayoutHost(ModelSetupView(setup: setup, onReady: {}), size: CGSize(width: 600, height: 660), scale: scale)
                defer { host.close() }
                if let measured = frames([.setupStatus, .setupAction], in: host) {
                    equal(measured[1].minY - measured[0].maxY, 24, "setup status has one section gap before the primary button")
                    check(measured[1].maxY <= host.bounds.maxY, "primary action remains inside the window")
                }
            }
        }
    }

    func checkRecordingLevels(_ monitor: RecordingMonitor, scale: CGFloat) {
        scenario = "recording levels, \(Int(scale * 100))%"
        monitor.reset()
        monitor.setMicrophoneNameForInterfaceTest("AirPods Pro")
        let now = monitor.now + 5
        monitor.now = now
        monitor.microphone.update(peak: 0.05, seconds: 5, lastWrite: now, now: now)
        let host = LayoutHost(RecordingWaveformView(monitor: monitor), size: CGSize(width: 500, height: 220), scale: scale)
        defer { host.close() }
        if let measured = frames([.microphoneLabel, .microphoneDeviceName, .systemAudioLabel, .systemAudioWarning], in: host) {
            equal(measured[0].minX, measured[1].minX, "microphone and system audio labels share a left edge")
            equal(measured[1].minX, measured[2].minX, "microphone device and system audio labels share a left edge")
            check(measured[1].maxY < measured[2].minY, "microphone name and system audio lane do not overlap")
            check(host.frames[.microphoneWarning] == nil, "a warning is shown only for the missing signal")
            try? saveScreenshot("recording-levels-name-\(Int(scale * 100))", in: host)
        }

        monitor.setMicrophoneNameForInterfaceTest("AirPods Pro (Максим) — беспроводные наушники с очень длинным названием")
        monitor.microphone = AudioMeterTrack()
        monitor.system = AudioMeterTrack()
        monitor.now = monitor.began + 5
        scenario = "recording levels missing signal, \(Int(scale * 100))%"
        let warningHost = LayoutHost(RecordingWaveformView(monitor: monitor), size: CGSize(width: 500, height: 220), scale: scale)
        defer { warningHost.close() }
        if let measured = frames([.microphoneLabel, .microphoneDeviceName, .microphoneWarning, .systemAudioLabel], in: warningHost) {
            check(measured[1].maxY <= measured[2].minY, "microphone warning is below the device name")
            check(measured[2].maxY < measured[3].minY, "microphone warning stays clear of the system lane")
            try? saveScreenshot("recording-levels-warning-\(Int(scale * 100))", in: warningHost)
        }
    }

    private func checkCheckbox(_ id: SettingsCheckbox, in host: LayoutHost) {
        guard let measured = frames([.settingsCheckbox(id), .settingsCheckboxDetails(id)], in: host) else { return }
        let (checkbox, details) = (measured[0], measured[1])
        equal(details.minY - checkbox.maxY, 8, "checkbox and details have an 8-point gap")
        equal(details.minX, checkbox.minX, "checkbox and details share a left edge")
        check(host.bounds.contains(checkbox), "checkbox fits in the window")
    }

    func checkForms(state: AppState, meeting: Meeting, scale: CGFloat, sections targetSections: Set<SettingsSection>? = nil) throws {
        let percent = Int((scale * 100).rounded())
        let activeSections = targetSections ?? Set(SettingsSection.allCases)
        let initialSection = SettingsSection.allCases.first { activeSections.contains($0) } ?? .general
        scenario = "settings sidebar and sections, \(percent)%"
        do {
            let host = LayoutHost(SettingsView(initialSection: initialSection).environmentObject(state),
                                  size: SettingsWindowController.defaultSize, scale: scale)
            defer { host.close() }
            let sections = SettingsSection.allCases
            let tabs = sections.map(\.rawValue)
            guard let tabFrames = frames(tabs.map(InterfaceLayoutElement.settingsTab), in: host),
                  let labelFrames = frames(tabs.map(InterfaceLayoutElement.settingsTabLabel), in: host),
                  let sidebar = frames([.settingsSidebar], in: host)?.first else { return }

            check(zip(tabFrames, tabFrames.dropFirst()).allSatisfy { upper, lower in upper.maxY <= lower.minY + 0.5 },
                  "settings sidebar items appear in vertical order without overlapping")
            check(tabFrames.allSatisfy { sidebar.contains($0) && host.bounds.contains($0) },
                  "all settings sidebar items fit inside the sidebar and window")
            for (index, section) in sections.enumerated() {
                let rowFrame = tabFrames[index]
                let labelFrame = labelFrames[index]
                check(labelFrame.minX >= rowFrame.minX && labelFrame.maxX <= rowFrame.maxX - PisaDesign.Spacing.inline + 0.5,
                      "sidebar item «\(section.rawValue)» label fits without clipping or truncation at \(percent)%")
                if section.isListSection, let countFrame = host.frames[.settingsTabCount(section.rawValue)] {
                    check(labelFrame.maxX < countFrame.minX && countFrame.maxX <= rowFrame.maxX,
                          "sidebar item «\(section.rawValue)» counter does not overlap its label at \(percent)%")
                }
            }
            for (index, section) in sections.enumerated() where activeSections.contains(section) {
                let tab = section.rawValue
                scenario = "settings \(tab), \(percent)%"
                host.click(tabFrames[index].center)
                guard let content = frames([.settingsContent(tab)], in: host)?.first else { continue }
                check(content.minX >= sidebar.maxX, "settings content sits to the right of the sidebar")
                if section.isListSection {
                    equal(content.minX - sidebar.maxX, PisaDesign.Spacing.section + 1,
                          "settings section «\(tab)» starts one divider plus one section inset right of the sidebar")
                    equal(host.bounds.maxX - content.maxX, PisaDesign.Spacing.section,
                          "settings section «\(tab)» reaches the right window inset without extra trailing gap")
                    check(content.width > SettingsView.systemContentMaxWidth,
                          "settings section «\(tab)» uses the full detail width (\(content.width))")
                } else {
                    check(content.width <= SettingsView.systemContentMaxWidth + 0.5,
                          "settings section «\(tab)» keeps its single-column max width (\(content.width) <= \(SettingsView.systemContentMaxWidth))")
                }
                check(content.maxX <= host.bounds.maxX, "settings section «\(tab)» fits horizontally in the window")

                switch section {
                case .general:
                    checkCheckbox(.launchAtLogin, in: host)
                    if let picker = frames([.settingsTextScalePicker], in: host)?.first {
                        check(content.contains(picker), "text scale picker fits inside the single column")
                    }
                    if percent == 100, let toggle = frames([.settingsCheckbox(.launchAtLogin)], in: host)?.first {
                        for enabled in [true, false] {
                            let start = ContinuousClock.now
                            host.click(toggle.center)
                            let elapsed = start.duration(to: .now)
                            print("LOGIN_SETTINGS_CLICK scale=\(percent) enabled=\(enabled) \(elapsed)")
                            check(elapsed < .milliseconds(200) && state.launchAtLogin.isEnabled == enabled,
                                  "the login checkbox changes without waiting for macOS")
                            if enabled { try saveScreenshot("settings-launch-at-login-on-\(percent)", in: host) }
                            let expected: SMAppService.Status = enabled ? .enabled : .notRegistered
                            check(host.wait { state.launchAtLogin.status == expected },
                                  "macOS confirms the login checkbox change")
                        }
                    }
                    _ = host.scrollToBottom()
                    checkCheckbox(.automaticUpdates, in: host)
                    checkCheckbox(.usageAnalytics, in: host)
                    check(host.frames[.updateFooterLink] == nil, "settings never show the install link")
                case .recording:
                    if let permissions = frames([.settingsMicrophonePermission, .settingsSystemAudioPermission], in: host) {
                        check(permissions[0].maxY <= permissions[1].minY + 1, "permission rows stack cleanly without overlapping")
                        check(permissions.allSatisfy { content.minX <= $0.minX + 0.5 && $0.maxX <= content.maxX + 0.5 },
                              "permission rows fit inside the recording column")
                    }
                    checkCheckbox(.automaticRecording, in: host)
                    check(host.frames[.settingsRecordingDetails] == nil, "auto-recording details start collapsed")
                    if percent == 100, let disclosure = frames([.settingsRecordingDisclosure], in: host)?.first {
                        host.click(disclosure.center)
                        if let expanded = frames([.settingsRecordingDisclosure, .settingsRecordingDetails], in: host) {
                            equal(expanded[1].minY - expanded[0].maxY, PisaDesign.Spacing.inline,
                                  "expanded auto-recording details are one inline gap below the disclosure")
                            try saveScreenshot("settings-recording-expanded-\(percent)", in: host)
                        }
                        if let disclosureAfter = frames([.settingsRecordingDisclosure], in: host)?.first {
                            host.click(disclosureAfter.center)
                            check(host.wait { host.frames[.settingsRecordingDetails] == nil },
                                  "auto-recording details collapse again")
                        }
                    }
                    _ = host.scrollToBottom()
                    checkCheckbox(.backgroundTranscription, in: host)
                    checkCheckbox(.quietProcessing, in: host)
                    try checkConstrainedRecordingSettings(scale: scale)
                case .storage:
                    if let modelFrames = frames([.settingsModelHeading, .settingsModelAction, .settingsModelFolder], in: host) {
                        check(modelFrames[0].maxY < modelFrames[1].minY && modelFrames[1].maxY < modelFrames[2].minY,
                              "model card sections stack without overlapping")
                    }
                    _ = host.scrollToBottom()
                    if let buttons = frames([.settingsStorageAge, .settingsStorageAction], in: host) {
                        check(buttons.allSatisfy { $0.maxX <= content.maxX + 0.5 }, "cleanup buttons fit inside the storage column")
                        check(!buttons[0].intersects(buttons[1]), "cleanup buttons do not overlap")
                        for button in buttons {
                            equal(button.height, PisaDesign.Metrics.smallHeight, "cleanup button labels stay on one line")
                        }
                    }
                    state.setAudioCleanupProgressForTest(
                        AudioCleanupProgress(
                            completedMeetings: 12,
                            totalMeetings: 30,
                            freedBytes: 1_800_000_000,
                            totalBytes: 4_700_000_000
                        )
                    )
                    defer {
                        state.setAudioCleanupProgressForTest(nil)
                        _ = host.wait { host.frames[.settingsStorageProgress] == nil }
                    }
                    check(host.wait { host.frames[.settingsStorageProgress] != nil && host.frames[.settingsStorageStatus] != nil },
                          "cleanup progress and status appear during active audio cleanup")
                    _ = host.scrollToBottom()
                    if let cleaning = frames([.settingsStorageAge, .settingsStorageAction, .settingsStorageProgress, .settingsStorageStatus], in: host) {
                        let (ageButton, actionButton, progressBar, statusLabel) = (cleaning[0], cleaning[1], cleaning[2], cleaning[3])
                        check([ageButton, actionButton].allSatisfy { $0.maxX <= content.maxX + 0.5 },
                              "cleanup buttons fit inside the storage column while cleaning")
                        check(!ageButton.intersects(actionButton), "cleanup buttons do not overlap while cleaning")
                        for button in [ageButton, actionButton] {
                            equal(button.height, PisaDesign.Metrics.smallHeight, "cleanup button labels stay on one line while cleaning")
                        }
                        check(progressBar.maxX <= content.maxX + 0.5 && statusLabel.maxX <= content.maxX + 0.5,
                              "cleanup progress and status fit inside the storage column")
                        check(progressBar.height > 0 && statusLabel.height > 0,
                              "cleanup progress and status have non-zero height")
                        check(max(ageButton.maxY, actionButton.maxY) < progressBar.minY && progressBar.maxY < statusLabel.minY,
                              "cleanup progress and status stack below the buttons without overlapping")
                    }
                    try saveScreenshot("settings-storage-cleaning-\(percent)", in: host)
                default:
                    break
                }
                try saveScreenshot("settings-\(index + 1)-\(percent)", in: host)
            }

            if activeSections.contains(.dictionary), let dictionaryIndex = sections.firstIndex(of: .dictionary) {
                scenario = "dictionary form, \(percent)%"
                host.click(tabFrames[dictionaryIndex].center)
                if let measured = frames([.dictionaryEntry, .dictionaryAdd, .dictionaryResult, .dictionaryListToggle], in: host) {
                    checkFormRow(measured.prefix(2))
                    equal(host.bounds.maxX - measured[3].maxX, PisaDesign.Spacing.section,
                          "dictionary mode toggle aligns with the right window inset")
                    equal(host.bounds.maxX - measured[1].maxX, PisaDesign.Spacing.section,
                          "dictionary Add button aligns with the right window inset")
                    let entries = VocabularyDictionary.entries(in: state.preferences.vocabulary)
                    let rows = entries.map { InterfaceLayoutElement.dictionaryRow($0.id) }
                    if let rowFrames = frames(rows, in: host) {
                        check(rowFrames.count == entries.count, "all dictionary terms render as table rows")
                        check(rowFrames.count >= 2, "at least two dictionary table rows render")
                        if rowFrames.count >= 2 {
                            equal(rowFrames[0].minX, rowFrames[1].minX, "dictionary table rows align on the left edge")
                            equal(rowFrames[0].width, rowFrames[1].width, "dictionary table rows share the same column width")
                            equal(host.bounds.maxX - rowFrames[0].maxX, PisaDesign.Spacing.section,
                                  "dictionary table rows extend to the right window inset")
                            check(rowFrames[1].minY >= rowFrames[0].maxY, "dictionary table rows stack vertically without overlapping")
                        }

                        // Clicking a dictionary chip enters in-place inline editing without opening a modal sheet.
                        let textPoint = CGPoint(x: measured[2].minX + 8, y: measured[2].midY)
                        host.click(textPoint)
                        check(!host.hasSheet, "clicking a dictionary chip uses inline editing instead of a modal sheet")
                        if let editFrame = frames([.dictionaryEdit], in: host)?.first,
                           let editField = host.field(in: editFrame) {
                            check(editField.stringValue == entries[0].text, "inline editor loads the selected dictionary entry")
                            try saveScreenshot("dictionary-inline-edit-\(percent)", in: host)
                            checkField(.dictionaryEdit, placeholder: false, in: host)
                            checkField(.dictionaryEdit, placeholder: true, clear: true, in: host)
                            check(host.focus(editField), "inline editor refocuses before Escape")
                            host.pressKey("\u{1b}", keyCode: 53)
                            check(host.wait { host.frames[.dictionaryEdit] == nil }, "Escape cancels inline dictionary editing")
                        } else {
                            check(false, "clicking dictionary chip opens the inline editor")
                        }

                        if percent == 100 {
                            // One-click row deletion and Undo without vertical jump of remaining rows.
                            let firstRowMinY = rowFrames[0].minY
                            if let deleteFrame = frames([.dictionaryDelete(entries[0].id)], in: host)?.first {
                                host.click(deleteFrame.center)
                                check(host.wait { host.frames[.dictionaryRow(entries[0].id)] == nil && host.frames[.dictionaryUndo] != nil },
                                      "clicking x on a row removes it immediately and offers Undo")
                                if let remainingEntry = VocabularyDictionary.entries(in: state.preferences.vocabulary).first,
                                   let shiftedRow = frames([.dictionaryRow(remainingEntry.id)], in: host)?.first {
                                    equal(shiftedRow.minY, firstRowMinY,
                                          "floating Undo overlay keeps the top of the dictionary list stationary without shifting rows down")
                                } else {
                                    check(false, "remaining dictionary entry stays visible while Undo is shown")
                                }
                                if let undoFrame = host.frames[.dictionaryUndo] {
                                    try saveScreenshot("dictionary-undo-100", in: host)
                                    host.click(undoFrame.center)
                                    check(host.wait { host.frames[.dictionaryRow(entries[0].id)] != nil },
                                          "clicking Undo restores the removed dictionary term")
                                }
                                if let restoredDelete = frames([.dictionaryDelete(entries[0].id)], in: host)?.first {
                                    let savedVocabulary = state.preferences.vocabulary
                                    host.click(restoredDelete.center)
                                    check(host.wait { host.frames[.dictionaryUndo] != nil },
                                          "deleting a dictionary term shows the floating Undo banner")
                                    if let searchFrame = frames([.dictionarySearch], in: host)?.first,
                                       let searchField = host.field(in: searchFrame) {
                                        _ = host.focus(searchField)
                                    }
                                    host.pressKey("\u{1b}", keyCode: 53)
                                    check(host.wait { host.frames[.dictionaryUndo] == nil },
                                          "pressing Escape dismisses the dictionary Undo banner immediately")
                                    try? state.saveVocabulary(savedVocabulary)
                                    if let secondDelete = frames([.dictionaryDelete(entries[0].id)], in: host)?.first {
                                        let previousDuration = VocabularyDictionaryView.removalBannerDuration
                                        VocabularyDictionaryView.removalBannerDuration = .milliseconds(150)
                                        defer { VocabularyDictionaryView.removalBannerDuration = previousDuration }
                                        host.click(secondDelete.center)
                                        check(host.wait { host.frames[.dictionaryUndo] != nil },
                                              "deleting a dictionary term again shows the floating Undo banner before auto-dismiss")
                                        check(host.wait(seconds: 1.5) { host.frames[.dictionaryUndo] == nil },
                                              "dictionary Undo banner auto-dismisses promptly after removalBannerDuration")
                                        try? state.saveVocabulary(savedVocabulary)
                                        _ = host.wait { host.frames[.dictionaryRow(entries[0].id)] != nil }
                                    }
                                }
                            }
                        }
                    }

                    if percent == 100 {
                        // Switch to bulk list mode and back to chips.
                        host.click(measured[3].center)
                        check(host.wait { host.frames[.dictionaryListEditor] != nil && host.frames[.dictionaryListSave] != nil },
                              "toggling list mode opens the multiline dictionary editor")
                        if let listFrames = frames([.dictionaryListToggle, .dictionaryListEditor, .dictionaryListSave], in: host) {
                            let labels = ["dictionary list mode toggle", "dictionary list editor", "dictionary list save button"]
                            for (label, frame) in zip(labels, listFrames) {
                                equal(host.bounds.maxX - frame.maxX, PisaDesign.Spacing.section,
                                      "\(label) aligns with the right window inset")
                            }
                        }
                        try saveScreenshot("dictionary-list-mode-\(percent)", in: host)
                        if let backToggle = frames([.dictionaryListToggle], in: host)?.first {
                            host.click(backToggle.center)
                            check(host.wait { host.frames[.dictionaryListEditor] == nil && host.frames[.dictionaryEntry] != nil },
                                  "toggling back returns to the chip cloud")
                        }
                    }

                    // Unified smart field: check focus stability and yellow highlight when filtering.
                    checkField(.dictionarySearch, placeholder: true, value: "ПППППП", in: host)
                    if let searchFrame = frames([.dictionarySearch], in: host)?.first,
                       let searchField = host.field(in: searchFrame) {
                        equal(searchField.font?.pointSize ?? 0, 16 * scale, "dictionary smart field uses the body font")
                        if percent == 100 {
                            check(host.type("Pis", into: searchField), "dictionary smart field accepts native text input")
                            if let result = frames([.dictionaryResult], in: host)?.first {
                                check(host.wait { host.hasYellowHighlight(in: result) },
                                      "matching dictionary chip is rendered with a yellow highlight")
                            }
                        }
                        _ = host.type("", into: searchField)
                        host.blur()
                    } else {
                        check(false, "dictionary smart field exposes a native text field")
                    }
                }
                try checkDictionaryCrossScriptAndDuplicateHint(state: state, host: host, percent: percent)
            }
        }

        if activeSections.contains(.dictionary) && percent == 100 {
            scenario = "dictionary wide window, 100%"
            let wideHost = LayoutHost(SettingsView(initialSection: .dictionary).environmentObject(state),
                                      size: CGSize(width: 1120, height: 700), scale: scale)
            defer { wideHost.close() }
            let firstEntryID = VocabularyDictionary.entries(in: state.preferences.vocabulary)
                .sorted { $0.text.localizedStandardCompare($1.text) == .orderedAscending }
                .first?.id
            var wideElements: [InterfaceLayoutElement] = [
                .settingsContent(SettingsSection.dictionary.rawValue),
                .dictionaryListToggle,
                .dictionaryAdd,
            ]
            if let firstEntryID {
                wideElements.append(.dictionaryRow(firstEntryID))
            }
            if let wideFrames = frames(wideElements, in: wideHost) {
                let wideLabels = [
                    "dictionary content",
                    "dictionary mode toggle",
                    "dictionary Add button",
                    "dictionary table row",
                ]
                for (label, frame) in zip(wideLabels, wideFrames) {
                    equal(wideHost.bounds.maxX - frame.maxX, PisaDesign.Spacing.section,
                          "\(label) aligns with the right window inset at 1120pt")
                }
            }
            try saveScreenshot("dictionary-wide-100", in: wideHost)
        }
    }

    private func checkConstrainedRecordingSettings(scale: CGFloat) throws {
        let percent = Int((scale * 100).rounded())
        scenario = "settings recording 8 GB, \(percent)%"
        let constrainedRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("Pisa-Settings-8GB-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: constrainedRoot) }
        let constrainedState = AppState(
            rootURL: constrainedRoot,
            memoryPolicy: SystemMemoryPolicy(physicalMemoryBytes: 8 * 1024 * 1024 * 1024)
        )
        constrainedState.preferences.backgroundTranscription = true
        let constrainedHost = LayoutHost(
            SettingsView(initialSection: .recording).environmentObject(constrainedState),
            size: SettingsWindowController.defaultSize,
            scale: scale
        )
        defer { constrainedHost.close() }

        _ = constrainedHost.scrollToBottom()
        check(constrainedHost.frames[.settingsCheckbox(.backgroundTranscription)] == nil,
              "8 GB Mac hides background transcription checkbox at \(percent)%")
        if let measured = frames(
            [.settingsContent(SettingsSection.recording.rawValue), .settingsConstrainedMemoryNote, .settingsCheckbox(.quietProcessing)],
            in: constrainedHost
        ) {
            let (constrainedContent, note, quietCheckbox) = (measured[0], measured[1], measured[2])
            check(constrainedContent.minX <= note.minX + 0.5 &&
                  note.maxX <= constrainedContent.maxX + 0.5 &&
                  constrainedHost.bounds.contains(note),
                  "8 GB constrained memory note fits inside the recording column without clipping at \(percent)%")
            check(note.height > 0, "8 GB constrained memory note has positive height at \(percent)%")
            equal(quietCheckbox.minY - note.maxY, PisaDesign.Spacing.content,
                  "quiet processing checkbox sits one content gap below the 8 GB memory note at \(percent)%")
        }
        checkCheckbox(.quietProcessing, in: constrainedHost)
        try saveScreenshot("settings-recording-8gb-\(percent)", in: constrainedHost)
    }

    private func checkDictionaryCrossScriptAndDuplicateHint(state: AppState, host: LayoutHost, percent: Int) throws {
        scenario = "dictionary cross-script and duplicate hint, \(percent)%"
        let savedVocabulary = state.preferences.vocabulary
        let fixtureVocabulary = "2ГИС\n2GIS Pro"
        let fixtureEntries = VocabularyDictionary.entries(in: fixtureVocabulary)
        guard fixtureEntries.count == 2 else { return }
        let twoGisEntry = fixtureEntries[0]
        let twoGisProEntry = fixtureEntries[1]
        var searchFieldForCleanup: NSTextField?
        defer {
            if let searchFieldForCleanup {
                _ = host.type("", into: searchFieldForCleanup)
            }
            host.blur()
            try? state.saveVocabulary(savedVocabulary)
            host.settle()
        }
        try state.saveVocabulary(fixtureVocabulary)
        host.settle()
        guard let ready = frames([.dictionaryRow(twoGisEntry.id), .dictionaryRow(twoGisProEntry.id),
                                  .dictionarySearch, .dictionaryAdd], in: host),
              let searchField = host.field(in: ready[2]) else {
            check(false, "dictionary cross-script fixture rendered at \(percent)%")
            return
        }
        searchFieldForCleanup = searchField

        check(host.type("2ГИС'ом", into: searchField),
              "dictionary search accepts inflected duplicate 2ГИС'ом at \(percent)%")
        let duplicateHint = InterfaceLayoutElement.dictionaryHint("Уже есть в словаре: «2ГИС»")
        check(host.wait {
            host.frames[duplicateHint] != nil &&
            host.frames[.dictionaryRow(twoGisEntry.id)] != nil &&
            host.frames[.dictionaryEmptySearch] == nil
        }, "inflected duplicate shows existing 2ГИС row and duplicate hint without empty-search card at \(percent)%")
        if let hintFrame = host.frames[duplicateHint] {
            check(host.bounds.contains(hintFrame), "duplicate hint fits in window at \(percent)%")
        }
        if let addFrame = frames([.dictionaryAdd], in: host)?.first {
            if let bitmap = host.snapshotBitmap(),
               let fill = host.pixelColor(at: CGPoint(x: addFrame.minX + 4, y: addFrame.midY), in: bitmap) {
                check(fill.redComponent > 0.9 && fill.greenComponent > 0.9 && fill.blueComponent > 0.9 &&
                      abs(fill.greenComponent - fill.redComponent) < 0.05,
                      "Add button is disabled for duplicate 2ГИС'ом at \(percent)%")
            } else {
                check(false, "Add button bitmap was readable for duplicate 2ГИС'ом at \(percent)%")
            }
            host.click(addFrame.center)
            check(state.preferences.vocabulary == fixtureVocabulary,
                  "clicking disabled Add button for 2ГИС'ом leaves vocabulary unchanged at \(percent)%")
        }
        try saveScreenshot("dictionary-duplicate-hint-\(percent)", in: host)

        check(host.type("2GIS", into: searchField),
              "dictionary search accepts cross-script 2GIS at \(percent)%")
        check(host.wait {
            host.frames[.dictionaryRow(twoGisProEntry.id)] != nil &&
            host.frames[.dictionaryRow(twoGisEntry.id)] == nil
        }, "typing 2GIS filters to 2GIS Pro while 2ГИС is omitted at \(percent)%")
        if let addFrame = frames([.dictionaryAdd], in: host)?.first {
            if let bitmap = host.snapshotBitmap(),
               let fill = host.pixelColor(at: CGPoint(x: addFrame.minX + 4, y: addFrame.midY), in: bitmap) {
                check(fill.greenComponent > fill.redComponent + 0.3,
                      "Add button is enabled for cross-script 2GIS at \(percent)%")
            } else {
                check(false, "Add button bitmap was readable for 2GIS at \(percent)%")
            }
            try saveScreenshot("dictionary-add-2gis-\(percent)", in: host)
            host.click(addFrame.center)
            check(host.wait {
                VocabularyDictionary.entries(in: state.preferences.vocabulary).contains { $0.text == "2GIS" }
            }, "clicking Add saves 2GIS alongside 2ГИС at \(percent)%")
        }
    }

    func checkAboutWindow() throws {
        func captureAboutWindow(_ name: String, window: NSWindow) throws {
            let env = ProcessInfo.processInfo.environment
            guard let path = (env["PISA_ABOUT_SCREENSHOTS"].flatMap { $0.isEmpty ? nil : $0 })
                ?? (env["PISA_LAYOUT_SCREENSHOTS"].flatMap { $0.isEmpty ? nil : $0 }) else { return }
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let previousResponder = window.firstResponder
            window.orderBack(nil)
            if let previousResponder, previousResponder !== window, window.firstResponder !== previousResponder {
                window.makeFirstResponder(previousResponder)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            window.displayIfNeeded()

            guard let targetView = window.contentView?.superview ?? window.contentView else {
                throw PisaError.message("Окно «О программе» не содержит view для снимка")
            }
            let bounds = targetView.bounds
            let padding: CGFloat = 20
            let canvasSize = NSSize(width: bounds.width + padding * 2, height: bounds.height + padding * 2)
            let radius: CGFloat = 10.5

            func makeRetinaBitmap(size: NSSize) -> NSBitmapImageRep? {
                guard let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: max(1, Int((size.width * 2).rounded())),
                    pixelsHigh: max(1, Int((size.height * 2).rounded())),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ) else { return nil }
                rep.size = size
                return rep
            }

            guard let raw = makeRetinaBitmap(size: bounds.size),
                  let canvas = makeRetinaBitmap(size: canvasSize) else {
                throw PisaError.message("Не удалось выделить Retina-буфер для снимка окна")
            }
            targetView.cacheDisplay(in: bounds, to: raw)

            NSGraphicsContext.saveGraphicsState()
            if let context = NSGraphicsContext(bitmapImageRep: canvas) {
                NSGraphicsContext.current = context
                let canvasRect = NSRect(origin: .zero, size: canvasSize)
                let windowRect = NSRect(origin: NSPoint(x: padding, y: padding), size: bounds.size)

                NSColor(srgbRed: 0.961, green: 0.969, blue: 0.976, alpha: 1.0).setFill()
                canvasRect.fill()

                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowBlurRadius = 18
                shadow.shadowOffset = NSSize(width: 0, height: -5)
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.12)
                shadow.set()
                NSColor(Color.paper).setFill()
                NSBezierPath(roundedRect: windowRect, xRadius: radius, yRadius: radius).fill()
                NSGraphicsContext.restoreGraphicsState()

                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: windowRect, xRadius: radius, yRadius: radius).addClip()
                raw.draw(in: windowRect)
                NSGraphicsContext.restoreGraphicsState()

                NSColor(srgbRed: 0.08, green: 0.12, blue: 0.16, alpha: 0.13).setStroke()
                let borderPath = NSBezierPath(
                    roundedRect: windowRect.insetBy(dx: 0.5, dy: 0.5),
                    xRadius: radius - 0.5,
                    yRadius: radius - 0.5
                )
                borderPath.lineWidth = 1
                borderPath.stroke()

                context.flushGraphics()
            }
            NSGraphicsContext.restoreGraphicsState()
            guard let data = canvas.representation(using: .png, properties: [:]) else {
                throw PisaError.message("Не удалось закодировать PNG снимка окна «О программе»")
            }
            try data.write(to: directory.appendingPathComponent("\(name).png"), options: .atomic)
        }

        func captureContentBitmap(of view: NSView) -> NSBitmapImageRep? {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: image)
            return image
        }

        func aboutFittingSize(scale: CGFloat, build: String = "46") -> CGSize {
            let probe = NSHostingView(
                rootView: AboutView(version: "0.4.6", build: build)
                    .environment(\.appTextScale, scale)
                    .environment(\.locale, Locale(identifier: "ru_RU"))
                    .preferredColorScheme(.light)
            )
            probe.sizingOptions = [.intrinsicContentSize]
            probe.layoutSubtreeIfNeeded()
            return probe.fittingSize
        }

        func singleLineHeight<Content: View>(_ content: Content, scale: CGFloat) -> CGFloat {
            let probe = NSHostingView(
                rootView: content
                    .fixedSize()
                    .environment(\.appTextScale, scale)
                    .environment(\.locale, Locale(identifier: "ru_RU"))
            )
            probe.sizingOptions = [.intrinsicContentSize]
            probe.layoutSubtreeIfNeeded()
            return probe.fittingSize.height
        }

        let expectedSecondary = NSColor(PisaDesign.Colors.secondary).usingColorSpace(.sRGB)
        var fittingHeights: [CGFloat] = []
        var fittingSize100: CGSize?
        var cardFrame100: CGRect?

        for scale: CGFloat in [0.8, 1.0, 1.2] {
            let percent = Int((scale * 100).rounded())
            scenario = "about view, \(percent)%"
            let fitting = aboutFittingSize(scale: scale)
            equal(fitting.width, AboutView.defaultWidth, "about window fitting width stays 360 pt at \(percent)%")
            fittingHeights.append(fitting.height)

            var authorClicks = 0
            let host = LayoutHost(
                AboutView(version: "0.4.6", build: "46", openAuthorURL: { authorClicks += 1 }),
                size: fitting,
                scale: scale
            )
            defer { host.close() }
            host.blur()

            guard let measured = frames(
                [.aboutBrandMark, .aboutHeading, .aboutTagline, .aboutVersionPill, .aboutSeparator, .aboutFooter, .aboutAuthorCard],
                in: host
            ) else { continue }

            let (brandMark, heading, tagline, versionPill, separator, footer, authorCard) = (
                measured[0], measured[1], measured[2], measured[3], measured[4], measured[5], measured[6]
            )
            if abs(scale - 1.0) < 0.01 {
                fittingSize100 = fitting
                cardFrame100 = authorCard
            }
            check(measured.allSatisfy { host.bounds.insetBy(dx: -0.5, dy: -0.5).contains($0) },
                  "all about elements fit inside bounds at \(percent)%")
            check(brandMark.maxY <= heading.minY + 0.5 &&
                  heading.maxY <= tagline.minY + 0.5 &&
                  tagline.maxY <= versionPill.minY + 0.5 &&
                  versionPill.maxY <= separator.minY + 0.5 &&
                  separator.maxY <= footer.minY + 0.5 &&
                  footer.maxY <= authorCard.minY + 0.5,
                  "about elements appear strictly top-to-bottom without overlaps at \(percent)%")

            let expectedMidX = AboutView.defaultWidth / 2
            for (name, frame) in [
                ("brandMark", brandMark),
                ("heading", heading),
                ("tagline", tagline),
                ("versionPill", versionPill),
                ("separator", separator),
                ("footer", footer),
                ("authorLink", authorCard),
            ] {
                check(abs(frame.midX - expectedMidX) <= 1.0,
                      "\(name) is horizontally centered (actual \(frame.midX), expected \(expectedMidX) pt) at \(percent)%")
            }

            equal(brandMark.width, 88, "brand mark width is 88 pt at \(percent)%")
            equal(brandMark.height, 88, "brand mark height is 88 pt at \(percent)%")
            equal(brandMark.minY, PisaDesign.Spacing.page, "top spacing above brand mark matches spacing.page at \(percent)%")
            equal(heading.minY - brandMark.maxY, PisaDesign.Spacing.inline, "brand mark to heading gap is spacing.inline at \(percent)%")
            equal(tagline.minY - heading.maxY, PisaDesign.Spacing.compact, "heading to tagline gap is spacing.compact at \(percent)%")
            equal(versionPill.minY - tagline.maxY, PisaDesign.Spacing.related, "tagline to version pill gap is spacing.related at \(percent)%")
            equal(separator.minY - versionPill.maxY, PisaDesign.Spacing.section, "version pill to separator gap is spacing.section at \(percent)%")
            equal(separator.height, 1, "separator thickness is 1 pt at \(percent)%")
            equal(separator.minX, PisaDesign.Spacing.section, "separator has 24 pt left margin at \(percent)%")
            equal(host.bounds.width - separator.maxX, PisaDesign.Spacing.section, "separator has 24 pt right margin at \(percent)%")
            equal(footer.minY - separator.maxY, PisaDesign.Spacing.content, "separator to footer gap is spacing.content at \(percent)%")
            equal(authorCard.minY - footer.maxY, PisaDesign.Spacing.hairline, "footer to author link gap is spacing.hairline at \(percent)%")
            equal(host.bounds.height - authorCard.maxY, PisaDesign.Spacing.content, "author link has 16 pt bottom margin at \(percent)%")

            equal(heading.height, singleLineHeight(SectionHeading("Pisa", style: .page), scale: scale),
                  "heading stays on a single line without wrapping at \(percent)%")
            equal(tagline.height, singleLineHeight(SupportingText("Запись и расшифровка встреч на Mac", style: PisaDesign.Typography.detail), scale: scale),
                  "tagline remains on a single line without wrapping at \(percent)%")
            equal(versionPill.height, singleLineHeight(SettingsStatusPill(title: "Версия 0.4.6 (46)", tone: .neutral), scale: scale),
                  "version pill stays on a single line without wrapping at \(percent)%")
            equal(footer.height, singleLineHeight(HStack(spacing: PisaDesign.Spacing.compact) {
                screenText("For us by us").textStyle(PisaDesign.Typography.footnote)
                Image(systemName: "heart.fill").font(PisaDesign.Typography.Icon.small)
            }, scale: scale),
                  "footer stays on a single line without wrapping at \(percent)%")
            equal(authorCard.height, singleLineHeight(HStack(spacing: PisaDesign.Spacing.compact) {
                screenText("Максим Берёзкин").textStyle(PisaDesign.Typography.footnote)
                screenText(verbatim: "·").textStyle(PisaDesign.Typography.footnote)
                screenText(verbatim: "t.me/docomoz").textStyle(PisaDesign.Typography.footnote)
                Image(systemName: "arrow.up.right").font(PisaDesign.Typography.Icon.disclosure)
            }
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .padding(.vertical, PisaDesign.Spacing.compact), scale: scale),
                  "author link stays on a single line without wrapping at \(percent)%")

            let maxContentWidth = host.bounds.width - 2 * PisaDesign.Spacing.section + 0.5
            check(tagline.width <= maxContentWidth,
                  "tagline fits within horizontal margins without clipping at \(percent)%")
            check(footer.width <= maxContentWidth,
                  "footer fits within horizontal margins without clipping at \(percent)%")
            check(authorCard.width <= maxContentWidth,
                  "author link fits within horizontal margins without clipping at \(percent)%")

            if let bitmap = host.snapshotBitmap() {
                let topStrip = CGRect(
                    x: PisaDesign.Spacing.section,
                    y: 1,
                    width: host.bounds.width - 2 * PisaDesign.Spacing.section,
                    height: max(2, brandMark.minY - 2)
                )
                let topMargin = CGRect(x: 2, y: 2, width: PisaDesign.Spacing.section - 4, height: brandMark.maxY)
                let bottomStrip = CGRect(
                    x: PisaDesign.Spacing.section,
                    y: authorCard.maxY + 2,
                    width: host.bounds.width - 2 * PisaDesign.Spacing.section,
                    height: max(2, host.bounds.height - authorCard.maxY - 4)
                )
                let restingLeft = CGRect(
                    x: PisaDesign.Spacing.section,
                    y: authorCard.minY,
                    width: max(4, authorCard.minX - PisaDesign.Spacing.section - 2),
                    height: authorCard.height
                )
                let restingRight = CGRect(
                    x: authorCard.maxX + 2,
                    y: authorCard.minY,
                    width: max(4, host.bounds.width - PisaDesign.Spacing.section - authorCard.maxX - 2),
                    height: authorCard.height
                )
                check(host.isPaperColor(in: topStrip, of: bitmap),
                      "top area uses pure paper background without green gradient at \(percent)%")
                check(host.isPaperColor(in: topMargin, of: bitmap),
                      "top side margins use pure paper background without gradient at \(percent)%")
                check(host.isPaperColor(in: bottomStrip, of: bitmap),
                      "bottom area uses pure paper background without green footer banner at \(percent)%")
                check(host.isPaperColor(in: restingLeft, of: bitmap) &&
                      host.isPaperColor(in: restingRight, of: bitmap),
                      "resting colophon sides use pure paper background without full-width card at \(percent)%")

                if let restingCapsule = host.pixelColor(at: CGPoint(x: authorCard.minX + 4, y: authorCard.midY), in: bitmap) {
                    check(restingCapsule.redComponent > 0.99 &&
                          restingCapsule.greenComponent > 0.99 &&
                          restingCapsule.blueComponent > 0.99,
                          "author link has transparent Color.paper background in resting state at \(percent)%")
                } else {
                    check(false, "author link resting background pixel was readable at \(percent)%")
                }
            } else {
                check(false, "rendered bitmap was available at \(percent)%")
            }

            host.click(authorCard.center)
            check(authorClicks == 1, "clicking author link invokes openAuthorURL at \(percent)%")
        }

        check(fittingHeights.count == 3 && fittingHeights[0] < fittingHeights[1] && fittingHeights[1] < fittingHeights[2],
              "about window height grows monotonically from 80% to 100% to 120% (\(fittingHeights))")

        scenario = "about view without build number"
        let noBuildFitting = aboutFittingSize(scale: 1.0, build: "")
        let noBuildHost = LayoutHost(AboutView(version: "0.4.6", build: ""), size: noBuildFitting, scale: 1.0)
        defer { noBuildHost.close() }
        check(frames([.aboutVersionPill, .aboutSeparator, .aboutFooter, .aboutAuthorCard], in: noBuildHost) != nil,
              "about view renders version pill cleanly when build string is empty")

        let defaults = UserDefaults.standard
        let previousTextSize = defaults.object(forKey: "appTextSize")
        defer {
            if let previousTextSize { defaults.set(previousTextSize, forKey: "appTextSize") }
            else { defaults.removeObject(forKey: "appTextSize") }
        }

        scenario = "about window controller lifecycle"
        defaults.set(AppTextSize.normal, forKey: "appTextSize")
        var controllerClicks = 0
        let controller = AboutWindowController()
        controller.show(openAuthorURL: { controllerClicks += 1 })
        defer { controller.close() }

        func waitOnRunLoop(seconds: TimeInterval = 2, for condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                if condition() { return true }
            } while Date() < deadline
            return false
        }

        func sendKey(_ character: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], to window: NSWindow) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(
                    with: type,
                    location: .zero,
                    modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    characters: character,
                    charactersIgnoringModifiers: character,
                    isARepeat: false,
                    keyCode: keyCode
                ) {
                    window.sendEvent(event)
                }
            }
        }

        func clickAuthorCard(in window: NSWindow) {
            guard let cardFrame100, let contentView = window.contentView else { return }
            let titlebarOffset = max(0, contentView.bounds.height - (fittingSize100?.height ?? aboutFittingSize(scale: 1.0).height))
            let topY = titlebarOffset + cardFrame100.midY
            let local = CGPoint(x: cardFrame100.midX, y: contentView.isFlipped ? topY : contentView.bounds.height - topY)
            let location = contentView.convert(local, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(
                    with: type,
                    location: location,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0
                ) {
                    window.sendEvent(event)
                }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }

        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        let aboutWindow = NSApp.windows.first { $0.identifier == AboutWindowController.windowIdentifier && $0.isVisible }
        check(aboutWindow != nil, "AboutWindowController opens an offscreen panel")
        check(aboutWindow?.identifier == AboutWindowController.windowIdentifier,
              "About panel uses AboutWindowController.windowIdentifier")
        check(aboutWindow?.firstResponder === aboutWindow || aboutWindow?.firstResponder == nil,
              "About panel clears initial button focus on open")

        if let aboutWindow {
            equal(aboutWindow.frame.width, AboutView.defaultWidth, "About panel keeps 360 pt width")
            if let fittingSize100 {
                equal(aboutWindow.frame.height, fittingSize100.height,
                      "About panel opens at exact fitting height without safeArea top jump")
            }
            if let contentView = aboutWindow.contentView,
               let panelImage = captureContentBitmap(of: contentView) {
                let topTitlebarStrip = CGRect(x: 100, y: 2, width: 180, height: 12)
                check(LayoutHost.isPaperColor(in: topTitlebarStrip, of: panelImage, bounds: contentView.bounds),
                      "About panel transparent titlebar region has seamless Color.paper background")
            }
            try captureAboutWindow("about-window-normal", window: aboutWindow)

            let initialFrame = aboutWindow.frame
            defaults.set(120, forKey: "appTextSize")
            check(waitOnRunLoop { aboutWindow.frame.height > initialFrame.height + 1 },
                  "changing appTextSize to 120% grows the open About window height live")
            let frame120 = aboutWindow.frame
            check(abs(frame120.width - AboutView.defaultWidth) <= 0.5 &&
                  abs(frame120.minX - initialFrame.minX) <= 0.5 &&
                  abs(frame120.maxY - initialFrame.maxY) <= 0.5,
                  "live resize to 120% preserves width=360, minX, and top edge maxY")
            try captureAboutWindow("about-window-large", window: aboutWindow)

            defaults.set(80, forKey: "appTextSize")
            check(waitOnRunLoop { aboutWindow.frame.height < initialFrame.height - 1 },
                  "changing appTextSize to 80% shrinks the open About window height live")
            let frame80 = aboutWindow.frame
            check(abs(frame80.width - AboutView.defaultWidth) <= 0.5 &&
                  abs(frame80.minX - initialFrame.minX) <= 0.5 &&
                  abs(frame80.maxY - initialFrame.maxY) <= 0.5,
                  "live resize to 80% preserves width=360, minX, and top edge maxY")
            try captureAboutWindow("about-window-small", window: aboutWindow)

            defaults.set(AppTextSize.normal, forKey: "appTextSize")
            check(waitOnRunLoop { abs(aboutWindow.frame.height - initialFrame.height) <= 0.5 },
                  "returning appTextSize to 100% restores the original About window height")
            let restoredFrame = aboutWindow.frame
            check(abs(restoredFrame.width - AboutView.defaultWidth) <= 0.5 &&
                  abs(restoredFrame.minX - initialFrame.minX) <= 0.5 &&
                  abs(restoredFrame.maxY - initialFrame.maxY) <= 0.5,
                  "live resize back to 100% preserves width=360, minX, and top edge maxY")

            controller.show(openAuthorURL: { controllerClicks += 1 }, previewAuthorHovered: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            if let cardFrame100, let contentView = aboutWindow.contentView,
               let hoveredContent = captureContentBitmap(of: contentView) {
                let titlebarOffset = max(0, contentView.bounds.height - (fittingSize100?.height ?? aboutFittingSize(scale: 1.0).height))
                let hoveredFrame = cardFrame100.offsetBy(dx: 0, dy: titlebarOffset)
                let hoveredLeft = CGRect(
                    x: PisaDesign.Spacing.section,
                    y: hoveredFrame.minY,
                    width: max(4, hoveredFrame.minX - PisaDesign.Spacing.section - 2),
                    height: hoveredFrame.height
                )
                check(LayoutHost.isPaperColor(in: hoveredLeft, of: hoveredContent, bounds: contentView.bounds),
                      "hovering author link keeps surrounding area pure Color.paper")
                if let expectedSecondary,
                   let capsuleColor = LayoutHost.pixelColor(
                       at: CGPoint(x: hoveredFrame.minX + 4, y: hoveredFrame.midY),
                       in: hoveredContent,
                       bounds: contentView.bounds
                   ) {
                    check(capsuleColor.blueComponent > capsuleColor.redComponent &&
                          capsuleColor.redComponent < 0.98 &&
                          abs(capsuleColor.redComponent - expectedSecondary.redComponent) < 0.02 &&
                          abs(capsuleColor.greenComponent - expectedSecondary.greenComponent) < 0.02 &&
                          abs(capsuleColor.blueComponent - expectedSecondary.blueComponent) < 0.02,
                          "hovering author link paints slate PisaDesign.Colors.secondary capsule")
                } else {
                    check(false, "hovered author link capsule pixel was readable")
                }
            }
            try captureAboutWindow("about-window-hovered", window: aboutWindow)

            controller.show(openAuthorURL: { controllerClicks += 1 })
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            clickAuthorCard(in: aboutWindow)
            check(controllerClicks == 1, "clicking author link in AboutWindowController invokes openAuthorURL")

            var updatedClicks = 0
            controller.show(openAuthorURL: { updatedClicks += 1 })
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            clickAuthorCard(in: aboutWindow)
            check(updatedClicks == 1 && controllerClicks == 1,
                  "repeated show(openAuthorURL:) updates the action closure on an open About panel")

            scenario = "about panel Tab and Shift+Tab focus"
            aboutWindow.makeFirstResponder(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            check(aboutWindow.firstResponder === aboutWindow,
                  "About panel firstResponder is window before Tab")
            if let cardFrame100, let contentView = aboutWindow.contentView,
               let neutralContent = captureContentBitmap(of: contentView) {
                let titlebarOffset = max(0, contentView.bounds.height - (fittingSize100?.height ?? aboutFittingSize(scale: 1.0).height))
                let contentCardFrame = cardFrame100.offsetBy(dx: 0, dy: titlebarOffset)
                let samplePoint = CGPoint(x: contentCardFrame.minX + 4, y: contentCardFrame.midY)
                let neutralInside = LayoutHost.pixelColor(at: samplePoint, in: neutralContent, bounds: contentView.bounds)
                sendKey("\t", keyCode: 48, to: aboutWindow)
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                check(aboutWindow.firstResponder !== aboutWindow,
                      "Tab moves keyboard focus from window into AboutPanel author link")
                if let focusedContent = captureContentBitmap(of: contentView) {
                    check(LayoutHost.exteriorChanges(
                        between: neutralContent,
                        and: focusedContent,
                        around: contentCardFrame,
                        bounds: contentView.bounds
                    ) == 0, "Tab focus on AboutPanel paints no outer focus ring outside author link")
                    if let neutralInside,
                       let focusedInside = LayoutHost.pixelColor(at: samplePoint, in: focusedContent, bounds: contentView.bounds) {
                        let delta = abs(neutralInside.redComponent - focusedInside.redComponent)
                            + abs(neutralInside.greenComponent - focusedInside.greenComponent)
                            + abs(neutralInside.blueComponent - focusedInside.blueComponent)
                        check(delta > 0.02, "Tab focus on AboutPanel applies interior fill highlight (delta=\(delta))")
                    } else {
                        check(false, "AboutPanel author link interior focus pixels were readable")
                    }
                } else {
                    check(false, "AboutPanel focused bitmap was captured after Tab")
                }
                try captureAboutWindow("about-window-focused", window: aboutWindow)

                aboutWindow.makeFirstResponder(nil)
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                check(aboutWindow.firstResponder === aboutWindow,
                      "About panel firstResponder is window before Shift+Tab")
                sendKey("\u{19}", keyCode: 48, modifiers: .shift, to: aboutWindow)
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                check(aboutWindow.firstResponder !== aboutWindow,
                      "Shift+Tab moves keyboard focus from window into AboutPanel author link")

                sendKey("\u{1b}", keyCode: 53, to: aboutWindow)
                check(waitOnRunLoop {
                    !aboutWindow.isVisible &&
                    !NSApp.windows.contains { $0.identifier == AboutWindowController.windowIdentifier && $0.isVisible }
                }, "real Esc key event closes the About panel after focus moves to author link")
            }

            controller.show(openAuthorURL: { controllerClicks += 1 })
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            if let freshPanel = NSApp.windows.first(where: { $0.identifier == AboutWindowController.windowIdentifier && $0.isVisible }) {
                freshPanel.makeFirstResponder(nil)
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                check(freshPanel.firstResponder === freshPanel,
                      "firstResponder is the panel itself before pressing Esc")
                sendKey("\u{1b}", keyCode: 53, to: freshPanel)
                check(waitOnRunLoop {
                    !freshPanel.isVisible &&
                    !NSApp.windows.contains { $0.identifier == AboutWindowController.windowIdentifier && $0.isVisible }
                }, "real Esc key event closes the About panel when firstResponder === window")
            }

            controller.show(openAuthorURL: {})
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            let cancelPanel = NSApp.windows.first { $0.identifier == AboutWindowController.windowIdentifier && $0.isVisible }
            cancelPanel?.cancelOperation(nil)
            check(waitOnRunLoop {
                !NSApp.windows.contains { $0.identifier == AboutWindowController.windowIdentifier && $0.isVisible }
            }, "cancelOperation(nil) also closes the About panel")
        }
    }

    func checkTermSuggestions(state: AppState) throws {
        var meeting = Meeting(title: "Разметка терминов", source: "Тест интерфейса")
        meeting.status = .ready
        let original = "Обсудили справочник для команды."
        meeting.segments = [TranscriptSegment(start: 0, end: 3, speaker: "Анна", text: original)]
        state.update(meeting)
        let first = "База знаний"
        let second = "База звонков"
        let last = "База задач №6"
        let entries = [first, second] + (1...6).map { "База задач №\($0)" }
        state.preferences.vocabulary = (["Справочник"] + entries).joined(separator: "\n")
        let query = "З БА"
        let firstRow = InterfaceLayoutElement.termSuggestion(first)
        let lastRow = InterfaceLayoutElement.termSuggestion(last)

        for scale: CGFloat in [1, 1.2] {
            let percent = Int(scale * 100)
            scenario = "term suggestions, \(percent)%"
            let host = LayoutHost(TermReview(meeting: meeting).environmentObject(state),
                                  size: CGSize(width: 940, height: 660), scale: scale)
            defer { host.close() }
            if let searchRow = frames([.termSearch, .termFind], in: host) {
                checkFormRow(searchRow[...])
                checkField(.termSearch, placeholder: true, value: "Pisa", nativePlaceholder: "Слово или фраза", in: host)
            }
            guard let search = host.field(in: .zero, placeholder: "Слово или фраза"),
                  host.type("справочник", into: search) else {
                check(false, "the term search accepts a source word")
                continue
            }
            host.pressReturn()
            checkField(.termReplacement, placeholder: false, nativePlaceholder: "Слово", in: host)
            checkField(.termReplacement, placeholder: true, clear: true, nativePlaceholder: "Слово", in: host)
            guard let field = host.field(in: .zero, placeholder: "Слово"),
                  let closed = frames([.termReplacement, .termApply], in: host),
                  host.type(query, into: field),
                  let open = frames([.termApply, firstRow, lastRow], in: host) else {
                check(false, "word prefixes in a different order open the dictionary suggestions")
                continue
            }
            check(host.frames[.termSuggestion("Справочник")] == nil, "the dropdown omits unrelated dictionary entries")
            equal(open[0].minY, closed[1].minY, "opening suggestions leaves the form in place")
            check(open[1].minY >= closed[0].maxY, "suggestions appear beneath the correction field")
            check(open[1].intersects(open[0]), "suggestions cover the form")

            host.pressKey("\u{f701}", keyCode: 125)
            host.pressKey("\u{f701}", keyCode: 125)
            host.pressKey("\u{f700}", keyCode: 126)
            try saveScreenshot("term-suggestions-open-\(percent)", in: host)
            host.pressReturn()
            check(host.wait { field.currentEditor()?.string == first }, "Return inserts the highlighted suggestion")
            check(host.frames[firstRow] == nil && host.isEditing(field), "selection closes the dropdown and keeps focus")
            try saveScreenshot("term-suggestions-filled-\(percent)", in: host)

            check(host.type(query, into: field, settle: false), "the correction field accepts a fresh query")
            host.pressKey("\u{f701}", keyCode: 125, settle: false)
            host.pressKey("\u{f701}", keyCode: 125, settle: false)
            host.pressKey("\u{3}", keyCode: 76, modifiers: .numericPad)
            check(host.wait { field.currentEditor()?.string == second }, "quick typing, Down, Down and keypad Enter insert the second suggestion")
            checkTypingAfterSuggestion(second, in: field, host: host)

            check(host.type(query, into: field), "the dropdown reopens for a new query")
            for _ in entries { host.pressKey("\u{f701}", keyCode: 125) }
            check(host.wait { (host.frames[lastRow]?.minY ?? open[2].minY) < open[2].minY },
                  "arrow navigation scrolls the last suggestion into view")
            try saveScreenshot("term-suggestions-scrolled-\(percent)", in: host)
            host.pressKey("\u{1b}", keyCode: 53)
            check(host.frames[firstRow] == nil && host.isEditing(field), "Escape closes suggestions and keeps focus")

            check(host.type("аза з", into: field) && host.frames[firstRow] == nil,
                  "a fragment inside a word does not open suggestions")

            host.pressKey("\t", keyCode: 48)
            check(!host.isEditing(field), "Tab without suggestions follows the normal focus order")
            check(host.type("ба з", into: field) && host.frames[firstRow] != nil, "editing reopens the dropdown")
            host.pressKey("\t", keyCode: 48)
            check(host.frames[firstRow] != nil && !host.isEditing(field), "Tab transfers focus from the editor to the suggestions")
            try saveScreenshot("term-suggestions-tab-\(percent)", in: host)
            host.pressKey("\u{f701}", keyCode: 125)
            host.pressReturn()
            check(host.wait { field.currentEditor()?.string == second }, "Down and Return choose the second suggestion after Tab")
            checkTypingAfterSuggestion(second, in: field, host: host)

            check(host.type(query, into: field), "editing reopens suggestions after a keyboard selection")
            host.pressKey("\t", keyCode: 48)
            host.pressKey("\u{19}", keyCode: 48, modifiers: .shift)
            check(host.frames[firstRow] == nil && host.isEditing(field), "Shift-Tab from the suggestions returns to the field")

            check(host.type("ба з", into: field), "editing reopens suggestions before verifying Escape")
            host.pressKey("\t", keyCode: 48)
            host.pressKey("\u{1b}", keyCode: 53)
            check(host.frames[firstRow] == nil && host.isEditing(field), "Escape from the suggestions returns to the field")

            check(host.type(query, into: field), "editing reopens suggestions before verifying forward Tab")
            host.pressKey("\t", keyCode: 48)
            host.pressKey("\t", keyCode: 48)
            check(host.frames[firstRow] == nil && !host.isEditing(field), "a second Tab leaves and dismisses the suggestions")

            check(host.type("зна", into: field), "the dropdown reopens using the start of the second word")
            if let row = host.frames[firstRow], let anchor = host.frames[.termReplacement] {
                let center = host.center(of: field)
                host.blur()
                host.click(CGPoint(x: center.x + row.midX - anchor.midX, y: center.y + row.midY - anchor.midY))
                check(host.wait { field.currentEditor()?.string == first }, "clicking a suggestion fills the field")
                check(host.frames[firstRow] == nil, "clicking a suggestion closes the dropdown")
                checkTypingAfterSuggestion(first, in: field, host: host)
            } else {
                check(false, "the matching dictionary entry is available to click")
            }
            check(state.meetings.first(where: { $0.id == meeting.id })?.segments.first?.text == original &&
                  !state.canUndoTermReplacement(meetingID: meeting.id),
                  "choosing a suggestion leaves the transcript unchanged until applying the correction")
            checkSuggestionRefinement("ба з", adding: "н", keyCode: 16, keeping: firstRow,
                                      excluding: .termSuggestion(second), in: field, host: host)
            checkPerCharacterTypingWithSuggestions([("б", 11), ("а", 0), (" ", 49), ("з", 6), ("н", 45)],
                                                   opening: firstRow, in: field, host: host)

            check(host.type(query, into: field), "the correction field accepts a new draft")
            try checkSuggestionOutsideClicks(query, row: firstRow, in: field, host: host,
                                             screenshot: "term-suggestions-dismissed-\(percent)")
            host.click(host.center(of: search), throughApplication: true)
            check(host.frames[firstRow] == nil && host.isEditing(search) && field.stringValue == query,
                  "the first click on the search field moves focus and preserves the correction draft")
            search.currentEditor()?.insertText("x")
            host.settle()
            check((search.currentEditor()?.string ?? search.stringValue).contains("x"),
                  "the search editor accepts text after clicking out of suggestions")
        }
    }

    private var settingsSidebarFocusOrder: [InterfaceLayoutElement] {
        SettingsSection.allCases.map { .settingsTab($0.rawValue) } + [.settingsVersionButton]
    }

    func checkSettingsGeneralTabOrder(state: AppState) throws {
        let first = settingsSidebarFocusOrder[0]
        let updatesReady = AppUpdates.shared.isReady
        let canCheckUpdates = AppUpdates.shared.canCheck
        for scale: CGFloat in [1, 1.2] {
            let percent = Int((scale * 100).rounded())
            scenario = "settings general Tab order, \(percent)%"
            let host = LayoutHost(SettingsView(initialSection: .general).environmentObject(state),
                                  size: SettingsWindowController.defaultSize, scale: scale)
            defer { host.close() }
            if WindowTabOrder.disabledForTesting { continue }

            check(host.windowIsFirstResponder, "settings general opens with no highlighted control")
            host.blur()
            let neutral = host.snapshotBitmap()
            try host.assertTabSequence(settingsSidebarFocusOrder)
            try host.requireFocusFill(.settingsVersionButton, from: neutral)
            if percent == 100 { try host.saveSettingsFocusScreenshot("settings-version-focus-100") }

            try host.assertTabSequence([.settingsCheckbox(.launchAtLogin)])
            try host.requireBleedFocusPadding(.settingsCheckbox(.launchAtLogin))
            try host.requireFocusFill(.settingsCheckbox(.launchAtLogin), from: neutral)
            if percent == 100 { try host.saveSettingsFocusScreenshot("settings-checkbox-focus-100") }

            var detailControls: [InterfaceLayoutElement] = [
                .settingsAppearanceOption(.system),
                .settingsAppearanceOption(.light),
                .settingsAppearanceOption(.dark),
                .settingsTextScaleOption(80),
                .settingsTextScaleOption(90),
                .settingsTextScaleOption(100),
                .settingsTextScaleOption(110),
                .settingsTextScaleOption(120),
            ]
            if updatesReady { detailControls.append(.settingsCheckbox(.automaticUpdates)) }
            try host.assertTabSequence(detailControls)
            if canCheckUpdates { host.tab() }
            try host.assertTabSequence([.settingsCheckbox(.usageAnalytics), first])

            if !canCheckUpdates {
                let reversed: [InterfaceLayoutElement] = ([.settingsCheckbox(.launchAtLogin)] + detailControls + [.settingsCheckbox(.usageAnalytics)]).reversed()
                try host.assertTabSequence(reversed + [.settingsVersionButton], backwards: true)
            }
        }
    }

    func checkSettingsRecordingTabOrder(state: AppState) throws {
        let first = settingsSidebarFocusOrder[0]
        for scale: CGFloat in [1, 1.2] {
            let percent = Int((scale * 100).rounded())
            scenario = "settings recording Tab order, \(percent)%"
            let host = LayoutHost(SettingsView(initialSection: .recording).environmentObject(state),
                                  size: SettingsWindowController.defaultSize, scale: scale)
            defer { host.close() }
            if WindowTabOrder.disabledForTesting { continue }

            host.blur()
            let neutral = host.snapshotBitmap()
            try host.assertTabSequence(settingsSidebarFocusOrder)

            if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
                try host.assertTabSequence([.settingsMicrophonePermission])
            }
            switch state.systemAudioPermission {
            case .unknown:
                try host.assertTabSequence([.settingsSystemAudioPermission])
            case .denied:
                try host.assertTabSequence([.settingsSystemAudioPermission, .settingsSystemAudioPermission])
            case .granted:
                break
            }

            try host.assertTabSequence([.settingsCheckbox(.automaticRecording)])
            try host.requireBleedFocusPadding(.settingsCheckbox(.automaticRecording))
            try host.requireFocusFill(.settingsCheckbox(.automaticRecording), from: neutral)

            try host.assertTabSequence([.settingsRecordingDisclosure])
            try host.requireBleedFocusPadding(.settingsRecordingDisclosure)
            try host.requireFocusFill(.settingsRecordingDisclosure, from: neutral)
            if percent == 100 { try host.saveSettingsFocusScreenshot("settings-disclosure-focus-100") }

            try host.assertTabSequence([.settingsCheckbox(.backgroundTranscription), .settingsCheckbox(.quietProcessing), first])
            try host.assertTabSequence(
                [.settingsCheckbox(.quietProcessing), .settingsCheckbox(.backgroundTranscription),
                 .settingsRecordingDisclosure, .settingsCheckbox(.automaticRecording)],
                backwards: true
            )
        }
    }

    func checkSettingsRecordingConstrainedTabOrder(state: AppState) throws {
        let first = settingsSidebarFocusOrder[0]
        for scale: CGFloat in [1, 1.2] {
            let percent = Int((scale * 100).rounded())
            scenario = "settings recording 8 GB Tab order, \(percent)%"
            let host = LayoutHost(SettingsView(initialSection: .recording).environmentObject(state),
                                  size: SettingsWindowController.defaultSize, scale: scale)
            defer { host.close() }
            if WindowTabOrder.disabledForTesting { continue }

            check(host.frames[.settingsCheckbox(.backgroundTranscription)] == nil,
                  "8 GB Mac omits background transcription checkbox from layout at \(percent)%")
            host.blur()
            try host.assertTabSequence(settingsSidebarFocusOrder)

            if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
                try host.assertTabSequence([.settingsMicrophonePermission])
            }
            switch state.systemAudioPermission {
            case .unknown:
                try host.assertTabSequence([.settingsSystemAudioPermission])
            case .denied:
                try host.assertTabSequence([.settingsSystemAudioPermission, .settingsSystemAudioPermission])
            case .granted:
                break
            }

            try host.assertTabSequence([.settingsCheckbox(.automaticRecording), .settingsRecordingDisclosure])
            try host.assertTabSequence([.settingsCheckbox(.quietProcessing)])
            try host.requireBleedFocusPadding(.settingsCheckbox(.quietProcessing))
            try host.requireScrolledFocusFill(.settingsCheckbox(.quietProcessing))
            try host.assertTabSequence([first])
            try host.assertTabSequence(
                [.settingsCheckbox(.quietProcessing), .settingsRecordingDisclosure, .settingsCheckbox(.automaticRecording)],
                backwards: true
            )
        }
    }

    func checkSettingsExportTabOrder(state: AppState) throws {
        let first = settingsSidebarFocusOrder[0]
        let exportFolder = state.library.root.appendingPathComponent("Экспорт Tab", isDirectory: true)
        try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
        let previousMCP = state.preferences.mcpEnabled
        try state.setExportFolder(exportFolder)
        state.preferences.mcpEnabled = false
        defer {
            try? state.setExportFolder(nil)
            state.preferences.mcpEnabled = previousMCP
        }

        for scale: CGFloat in [1, 1.2] {
            let percent = Int((scale * 100).rounded())
            scenario = "settings export Tab order, \(percent)%"
            let host = LayoutHost(SettingsView(initialSection: .exportAndMCP).environmentObject(state),
                                  size: SettingsWindowController.defaultSize, scale: scale)
            defer { host.close() }
            if WindowTabOrder.disabledForTesting { continue }

            host.blur()
            let neutral = host.snapshotBitmap()
            try host.assertTabSequence(settingsSidebarFocusOrder)

            try host.assertTabSequence([.settingsCheckbox(.autoExport)])
            try host.requireBleedFocusPadding(.settingsCheckbox(.autoExport))
            try host.requireFocusFill(.settingsCheckbox(.autoExport), from: neutral)

            // Skip non-editable .textSelection(.enabled) exportPath and TOML configuration blocks.
            try host.assertTabSequence([.exportChooseFolder, .settingsCheckbox(.mcpAccess)])
            try host.requireBleedFocusPadding(.settingsCheckbox(.mcpAccess))
            try host.requireScrolledFocusFill(.settingsCheckbox(.mcpAccess))

            try host.assertTabSequence([.settingsMCPDisclosure])
            try host.requireBleedFocusPadding(.settingsMCPDisclosure)
            try host.requireScrolledFocusFill(.settingsMCPDisclosure)
            if percent == 100 { try host.saveSettingsFocusScreenshot("settings-export-mcp-disclosure-100") }

            try host.assertTabSequence([.mcpCopyAndEnable, .mcpCopyConfiguration, first])
            try host.assertTabSequence(
                [.mcpCopyConfiguration, .mcpCopyAndEnable, .settingsMCPDisclosure,
                 .settingsCheckbox(.mcpAccess), .exportChooseFolder, .settingsCheckbox(.autoExport),
                 .settingsVersionButton],
                backwards: true
            )
        }
    }

    func checkSettingsStorageTabOrder(state: AppState) throws {
        let previousPath = state.preferences.parakeetModelDisplayPath
        state.preferences.parakeetModelDisplayPath = "/Volumes/External Drive/Parakeet-TDT-v3"
        state.modelSetup.phase = .ready
        defer { state.preferences.parakeetModelDisplayPath = previousPath }

        for scale: CGFloat in [1, 1.2] {
            let percent = Int((scale * 100).rounded())
            scenario = "settings storage Tab order, \(percent)%"
            let host = LayoutHost(SettingsView(initialSection: .storage).environmentObject(state),
                                  size: SettingsWindowController.defaultSize, scale: scale)
            defer { host.close() }
            if WindowTabOrder.disabledForTesting { continue }

            host.blur()
            let neutral = host.snapshotBitmap()
            try host.assertTabSequence(settingsSidebarFocusOrder + [.settingsModelAction, .settingsModelFolder])
            try host.requireBleedFocusPadding(.settingsModelFolder)
            try host.requireFocusFill(.settingsModelFolder, from: neutral)
            if percent == 120 { try host.saveSettingsFocusScreenshot("settings-storage-disclosure-focus-120") }

            // Skip non-editable .textSelection(.enabled) model path.
            try host.assertTabSequence([.settingsModelChooseFolder])
            try host.assertTabSequence(
                [.settingsModelFolder, .settingsModelAction, .settingsVersionButton],
                backwards: true
            )
        }
    }

    func checkSettingsDictionaryTabOrder(state: AppState) throws {
        let vocabulary = "Альфа\nБаза звонков\nБаза знаний\nГамма"
        let entries = VocabularyDictionary.entries(in: vocabulary)
        let matching = entries.filter { $0.text.hasPrefix("База") }
        let first = settingsSidebarFocusOrder[0]
        let previousBannerDuration = VocabularyDictionaryView.removalBannerDuration
        VocabularyDictionaryView.removalBannerDuration = .seconds(60)
        defer { VocabularyDictionaryView.removalBannerDuration = previousBannerDuration }

        for scale: CGFloat in [1, 1.2] {
            let percent = Int((scale * 100).rounded())
            scenario = "settings dictionary Tab order, \(percent)%"
            state.preferences.vocabulary = vocabulary
            let host = LayoutHost(SettingsView(initialSection: .dictionary).environmentObject(state),
                                  size: SettingsWindowController.defaultSize, scale: scale)
            defer { host.close() }

            if WindowTabOrder.disabledForTesting {
                try host.clickElement(.dictionaryListToggle)
                let editor = try host.focusDictionaryListEditor()
                let before = editor.string
                host.pressKey("\t", keyCode: 48)
                guard editor.string == before else {
                    throw PisaError.message("Dictionary TextEditor inserted a literal Tab with the window tab order disabled")
                }
                try host.requireFocus(.dictionaryListCancel, line: #line)
                continue
            }

            check(host.windowIsFirstResponder, "settings opens with no highlighted control")
            host.blur()
            try host.assertTabSequence([.dictionaryDelete(entries[3].id)], backwards: true)
            host.blur()
            try host.assertTabSequence(settingsSidebarFocusOrder + [.dictionaryListToggle, .dictionarySearch])
            guard let search = host.field(in: .zero, placeholder: "Найти или добавить слово"),
                  host.isEditing(search) else {
                throw PisaError.message("Expected keyboard focus on the dictionary search field")
            }
            let termControls: [InterfaceLayoutElement] = entries.flatMap {
                [.dictionaryTerm($0.id), .dictionaryDelete($0.id)]
            }
            try host.assertTabSequence(termControls + [first])
            check(host.type("База", into: search), "the dictionary search accepts a partial match")
            try host.assertTabToSearchClear(.dictionarySearch)
            let matchingControls: [InterfaceLayoutElement] = matching.flatMap {
                [.dictionaryTerm($0.id), .dictionaryDelete($0.id)]
            }
            try host.assertTabSequence([.dictionaryAdd] + matchingControls + [first])
            check(host.focus(search), "the dictionary search can be refocused before arrow navigation")
            host.pressKey("\u{f701}", keyCode: 125)
            check(host.isSuggestionListFocused, "Down transfers focus into the dictionary results")
            try host.assertTabSequence([first])
            check(host.focus(search), "the query can be refocused before backwards navigation")
            host.pressKey("\u{f701}", keyCode: 125)
            try host.assertTabSequence([.dictionarySearch], backwards: true)
            check(host.isEditing(search), "backwards navigation from the results returns to the editor")

            host.pressKey("\u{f701}", keyCode: 125)
            host.pressKey("\u{7f}", keyCode: 51)
            guard host.wait(for: { host.frames[.dictionaryUndo] != nil }),
                  let remaining = VocabularyDictionary.entries(in: state.preferences.vocabulary)
                    .first(where: { $0.text == matching[1].text })?.id,
                  !state.preferences.vocabulary.contains(matching[0].text) else {
                throw PisaError.message("Deleting the first keyboard result did not leave the second result and undo banner")
            }

            host.blur()
            let neutral = host.snapshotBitmap()
            try host.assertTabSequence(settingsSidebarFocusOrder + [.dictionaryListToggle, .dictionarySearch])
            try host.assertTabToSearchClear(.dictionarySearch)
            try host.assertTabSequence([.dictionaryAdd, .dictionaryTerm(remaining)])
            try host.requireFocusFill(.dictionaryTerm(remaining), from: neutral)
            if let termFrame = host.frames[.dictionaryTerm(remaining)],
               let rowFrame = host.frames[.dictionaryRow(remaining)],
               let searchFrame = host.frames[.dictionarySearch] {
                equal(termFrame.minX, rowFrame.minX, "dictionary term button aligns with row left edge (\(percent)%)")
                equal(termFrame.minX, searchFrame.minX, "dictionary term button aligns with search field left edge (\(percent)%)")
                equal(termFrame.maxX, rowFrame.maxX, "dictionary term button spans to row right edge (\(percent)%)")
                equal(termFrame.height, rowFrame.height, "dictionary term button matches row height (\(percent)%)")
                if let neutral, let focused = host.snapshotBitmap(),
                   let before = host.pixelColor(at: CGPoint(x: termFrame.minX + 4, y: termFrame.midY), in: neutral),
                   let after = host.pixelColor(at: CGPoint(x: termFrame.minX + 4, y: termFrame.midY), in: focused) {
                    let delta = abs(before.redComponent - after.redComponent)
                        + abs(before.greenComponent - after.greenComponent)
                        + abs(before.blueComponent - after.blueComponent)
                    check(delta > 0.02 && after.greenComponent > after.redComponent + 0.01,
                          "dictionary term focus fills left padding inset at \(percent)%")
                } else {
                    check(false, "could not sample dictionary term left padding fill at \(percent)%")
                }
            } else {
                check(false, "missing dictionary term, row, or search frames at \(percent)%")
            }
            try host.saveFocusScreenshot("dict-term-focus-\(percent)")
            try host.assertTabSequence([.dictionaryDelete(remaining)])
            try host.requireFocusFill(.dictionaryDelete(remaining), from: neutral)
            try host.requireDeleteGlyph(.dictionaryDelete(remaining), from: neutral)
            if percent == 100 { try host.saveSettingsFocusScreenshot("dict-row-delete-focus-100") }
            try host.assertTabSequence([.dictionaryUndo])
            try host.requireFocusFill(.dictionaryUndo, from: neutral)
            try host.assertTabSequence([first])
            try host.assertTabSequence([.dictionaryUndo, .dictionaryDelete(remaining), .dictionaryTerm(remaining), .dictionaryAdd],
                                       backwards: true)
            try host.assertTabToSearchClear(.dictionarySearch, backwards: true)
            try host.assertTabSequence([.dictionarySearch, .dictionaryListToggle] + settingsSidebarFocusOrder.reversed(),
                                       backwards: true)

            check(host.focus(search), "the filtered search keeps its query")
            host.pressKey("\u{f701}", keyCode: 125)
            try host.assertTabSequence([.dictionaryUndo])

            try host.clickElement(.dictionaryTerm(remaining))
            guard let editFrame = host.frames[.dictionaryEdit],
                  let edit = host.field(in: editFrame), host.type("База встреч", into: edit) else {
                throw PisaError.message("The inline dictionary editor did not open")
            }
            try host.assertTabSequence([.dictionaryEditSave, .dictionaryEditCancel])
            try host.assertTabSequence([.dictionaryEditSave, .dictionaryEdit], backwards: true)

            try host.clickElement(.dictionaryEditCancel)
            try host.clickElement(.dictionaryListToggle)
            let editor = try host.focusDictionaryListEditor()
            editor.insertText("Новый термин\n", replacementRange: NSRange(location: 0, length: 0))
            guard host.wait(for: { host.hasKeyView(for: .dictionaryListSave) }) else {
                throw PisaError.message("Dictionary draft changes did not enable Save list")
            }
            let draft = editor.string
            try host.assertTabSequence([.dictionaryListCancel, .dictionaryListSave])
            check(editor.string == draft, "forward Tab leaves dictionary draft text unchanged")
            if percent == 120 { try host.saveSettingsFocusScreenshot("dict-list-save-focus-120") }
            try host.assertTabSequence([.dictionaryListCancel, .dictionaryListEditor, .dictionaryListToggle], backwards: true)
            check(editor.string == draft, "backwards Tab leaves dictionary draft text unchanged")
        }
    }

    func checkDictionarySearchNavigation(state: AppState) throws {
        let names = (1...30).map { "Термин \($0)" }
        let vocabulary = (["Другая запись"] + names).joined(separator: "\n")
        state.preferences.vocabulary = vocabulary
        guard let last = VocabularyDictionary.entries(in: vocabulary).last else {
            throw PisaError.message("The dictionary search fixture is empty")
        }
        for scale: CGFloat in [1, 1.2] {
            let percent = Int(scale * 100)
            scenario = "dictionary result navigation, \(percent)%"
            let host = LayoutHost(SettingsView(initialSection: .dictionary).environmentObject(state),
                                  size: SettingsWindowController.defaultSize, scale: scale)
            defer { host.close() }
            guard let search = host.field(in: .zero, placeholder: "Найти или добавить слово"),
                  host.type("Термин", into: search) else {
                check(false, "the dictionary search accepts a query")
                continue
            }
            try saveScreenshot("dictionary-search-field-\(percent)", in: host)
            host.pressKey("\u{f701}", keyCode: 125)
            check(!host.isEditing(search), "Down arrow moves from the search field into results")
            try saveScreenshot("dictionary-search-results-\(percent)", in: host)
            host.pressKey("\u{19}", keyCode: 48, modifiers: .shift)
            check(host.wait { host.isEditing(search) && search.currentEditor()?.string == "Термин" },
                  "Shift-Tab from results returns to the current query")

            host.pressKey("\t", keyCode: 48)
            check(!host.isEditing(search), "Tab advances past the search field without trapping focus")
            check(host.focus(search), "search field can be refocused before arrow navigation")
            host.pressKey("\u{f701}", keyCode: 125)
            for _ in names { host.pressKey("\u{f701}", keyCode: 125) }
            check(host.wait { host.frames[.dictionaryRow(last.id)] != nil }, "Down scrolls to the last search result")
            try saveScreenshot("dictionary-search-scrolled-\(percent)", in: host)
            host.pressKey("\u{f700}", keyCode: 126)
            host.pressReturn()
            if let editFrame = frames([.dictionaryEdit], in: host)?.first,
               let editField = host.field(in: editFrame) {
                check(!host.hasSheet && editField.stringValue == "Термин 29",
                      "Return opens inline editing for the result selected with the arrow keys")
                equal(editField.font?.pointSize ?? 0, 14 * scale,
                      "dictionary inline edit preserves the table detail font size without jumping")
            } else {
                check(false, "Return opens inline editing for the selected result")
            }
            check(state.preferences.vocabulary == vocabulary,
                  "selecting a search result leaves the dictionary unchanged")
        }
    }

    func checkModelSettings(state: AppState, scale: CGFloat) async throws {
        scenario = "model settings, \(Int(scale * 100))%"
        let previousPath = state.preferences.parakeetModelDisplayPath
        state.preferences.parakeetModelDisplayPath = "/Volumes/External Drive/" +
            String(repeating: "Long folder name/", count: 5) + "Parakeet-TDT-v3"
        state.modelSetup.phase = .ready
        let host = LayoutHost(SettingsView(initialSection: .storage).environmentObject(state),
                              size: SettingsWindowController.defaultSize, scale: scale)
        defer {
            host.close()
            state.preferences.parakeetModelDisplayPath = previousPath
            state.modelSetup.phase = .ready
        }
        func capture(_ name: String) throws {
            guard let path = ProcessInfo.processInfo.environment["PISA_MODEL_SETTINGS_SCREENSHOTS"] else { return }
            let file = "model-\(name)-\(Int(scale * 100)).png"
            try host.savePNG(to: URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(file))
        }
        guard let measured = frames([.settingsContent(SettingsSection.storage.rawValue), .settingsModelHeading,
                                     .settingsModelAction, .settingsModelFolder], in: host) else { return }
        let (content, heading, action, folder) = (measured[0], measured[1], measured[2], measured[3])
        check(heading.maxY < action.minY, "model action follows the status")
        check(host.frames[.settingsModelDownloadSize] == nil, "installed models have no download size")
        check(action.maxY < folder.minY, "the folder disclosure follows the model action")
        if let visibleFolder = frames([.settingsModelPath, .settingsModelChooseFolder], in: host) {
            equal(visibleFolder[0].minY - folder.maxY, PisaDesign.Spacing.related, "path is visible below the folder disclosure when a custom folder is set")
            equal(visibleFolder[1].minY - visibleFolder[0].maxY, PisaDesign.Spacing.related, "picker sits below the complete path")
            check(visibleFolder.allSatisfy { host.bounds.contains($0) && $0.maxX <= content.maxX + 0.5 },
                  "the long path and picker fit the storage column")
        }
        try capture("ready")

        host.click(action.center)
        let checked = try await waitForModelSettings { state.modelSetup.phase == .available }
        check(checked, "checking models detects missing files from settings")
        check(!state.modelSetup.presented, "checking models keeps the result in settings")
        if let missing = frames([.settingsModelAction, .settingsModelDownloadSize, .settingsModelFolder], in: host) {
            equal(missing[1].minY - missing[0].maxY, PisaDesign.Spacing.inline, "size sits below the download action")
            check(missing[2].minY > missing[1].maxY, "size stays grouped with the download action")
        }
        state.preferences.parakeetModelDisplayPath = nil
        check(host.wait { host.frames[.settingsModelPath] == nil }, "there is no path when a model folder is unavailable")
        if let missingFolder = frames([.settingsModelFolder, .settingsModelChooseFolder], in: host) {
            equal(missingFolder[1].minY - missingFolder[0].maxY, PisaDesign.Spacing.related,
                  "the picker is visible below the disclosure without a selected model folder")
        }
        try capture("missing")
        if let download = host.frames[.settingsModelAction] {
            host.click(download.center)
            let opened = try await waitForModelSettings { state.modelSetup.presented && !state.modelSetup.busy }
            check(opened, "the download action opens the model setup flow")
            state.modelSetup.dismiss()
        }
    }

    private func waitForModelSettings(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    private func checkUpdateFooter(state: AppState, size: CGSize, scale: CGFloat) throws {
        scenario = "update footer \(Int(size.width))×\(Int(size.height)), \(Int(scale * 100))%"
        var clicks = 0
        let host = LayoutHost(MainView(installUpdate: { clicks += 1 }, canInstallUpdate: true).environmentObject(state),
                              size: size, scale: scale)
        defer { host.close() }
        if let measured = frames([.recognitionFooterLabel, .recognitionFooterIcon, .updateFooterLink, .updateFooterIcon, .sidebarTrashLabel, .sidebarRecordingsScroll], in: host) {
            let (label, recognitionIcon, link, icon, trashLabel, sidebarScroll) = (measured[0], measured[1], measured[2], measured[3], measured[4], measured[5])
            equal(label.midY, trashLabel.midY, "recognition footer shares the sidebar trash baseline")
            equal(label.maxY, trashLabel.maxY, "recognition footer matches the sidebar trash bottom edge")
            equal(label.height, trashLabel.height, "recognition footer matches the sidebar trash text height")
            equal(link.midY, label.midY, "update link shares the recognition footer's baseline")
            equal(link.height, label.height, "update link uses the recognition footer's text size")
            equal(link.maxX, size.width - PisaDesign.Spacing.page, "update link is aligned to the right content edge")
            equal(link.maxY, trashLabel.maxY, "update link shares the sidebar trash baseline at the bottom of the window")
            equal(link.minX - icon.maxX, label.minX - recognitionIcon.maxX, "both footer labels use the same icon-to-text spacing")
            check(abs(icon.midY - link.midY) <= 1, "update icon is centered beside the link text")
            if let transcriptScroll = host.frames[.transcriptScroll] {
                equal(transcriptScroll.maxY, sidebarScroll.maxY, "transcript bottom matches the sidebar list bottom")
            }
            host.click(link.center)
            check(clicks == 1, "clicking the link opens the update action")
            host.click(icon.center)
            check(clicks == 2, "clicking the icon also opens the update action")
            try saveScreenshot("update-footer-\(Int(size.width))-\(Int(scale * 100))", in: host)
        }

        state.showingSettings = true
        check(host.wait { host.frames[.updateFooterLink] == nil }, "the main window hides the update action while settings are open")
        state.showingSettings = false

        let selection = state.selected?.id
        state.select(nil)
        defer { state.select(selection) }
        if frames([.welcomeTitle, .updateFooterLink, .updateFooterIcon], in: host) != nil {
            try saveScreenshot("welcome-update-\(Int(size.width))-\(Int(scale * 100))", in: host)
        }
    }

    private func checkScreenFields(state: AppState, meeting: Meeting, voiceMeeting: Meeting,
                                   savedVoice: VoiceProfile, scale: CGFloat) throws {
        let percent = Int((scale * 100).rounded())

        scenario = "rename recording, \(percent)%"
        do {
            let host = LayoutHost(NameEditor(title: "Переименовать запись", initial: "ПППППП") { _ in },
                                  size: CGSize(width: 450, height: 240), scale: scale)
            defer { host.close() }
            checkInitialFocus(.renameField, in: host)
            checkField(.renameField, placeholder: false, in: host)
        }

        scenario = "new folder, \(percent)%"
        do {
            var saved: MeetingFolder?
            let host = LayoutHost(FolderEditor(folder: nil) { name, symbol in
                saved = MeetingFolder(name: name, symbol: symbol)
            },
                                  size: CGSize(width: 420, height: 500), scale: scale)
            defer { host.close() }
            checkInitialFocus(.folderName, in: host)
            try saveScreenshot("new-folder-\(percent)", in: host)
            checkField(.folderName, placeholder: true, value: "ПППППП", in: host)

            let icons = ["pisa.necktie", "pisa.gavel", "waveform.path.ecg", "safari", "heart",
                         "arrow.triangle.2.circlepath", "link", "mappin.and.ellipse"]
            let above = ["cart", "person.crop.rectangle", "headphones", "paintpalette",
                         "exclamationmark.triangle", "lock.shield", "ladybug", "arrow.triangle.branch"]
            if let measured = frames((icons + above).map(InterfaceLayoutElement.folderIcon) + [.folderSave], in: host),
               let save = measured.last {
                for (index, icon) in icons.enumerated() {
                    let cell = measured[index]
                    let upperCell = measured[index + icons.count]
                    equal(cell.midX, upperCell.midX, "\(icon) aligns with the column above")
                    equal(cell.minY - upperCell.maxY, PisaDesign.Spacing.inline, "\(icon) follows the row above")
                    check(cell.maxY < save.minY, "\(icon) fits above the save button")
                    check(host.textInk(in: cell.insetBy(dx: 3, dy: 3)) != nil, "\(icon) renders a visible glyph")
                    host.click(cell.center)
                    host.click(save.center)
                    check(saved?.name == "ПППППП" && saved?.iconName == icon, "saving a new folder preserves \(icon)")
                }
            }
        }

        scenario = "edit folder, \(percent)%"
        do {
            let folder = MeetingFolder(name: "Директорская планёрка", symbol: "pisa.necktie")
            var savedIcon: String?
            let host = LayoutHost(FolderEditor(folder: folder) { _, symbol in savedIcon = symbol },
                                  size: CGSize(width: 420, height: 500), scale: scale)
            defer { host.close() }
            try saveScreenshot("edit-folder-\(percent)", in: host)
            if let measured = frames([.folderSave, .folderIcon("pisa.gavel")], in: host) {
                host.click(measured[0].center)
                check(savedIcon == "pisa.necktie", "opening the editor preserves its saved icon")
                host.click(measured[1].center)
                host.click(measured[0].center)
                check(savedIcon == "pisa.gavel", "editing a folder saves the newly selected icon")
            }
        }

        try checkVoiceLabeling(state: state, meeting: voiceMeeting, savedVoice: savedVoice, scale: scale)
        try checkSavedVoicesSettings(state: state, meeting: meeting, scale: scale)
    }

    func checkSettingsVoicesTabOrder(state: AppState, meeting: Meeting) throws {
        var anna = VoiceProfile(name: "Анна", samples: [[1, 0], [0.8, 0.2]])
        var boris = VoiceProfile(name: "Борис", samples: [[0, 1]])
        let maria = VoiceProfile(name: "Мария", samples: [])
        guard let segmentID = meeting.segments.first?.id else { throw PisaError.message("Missing sample meeting segment") }
        let samples = (1...3).map {
            VoiceExample(file: "settings-focus-\($0).caf", meetingID: meeting.id,
                         segmentID: segmentID, embedding: [1, 0])
        }
        anna.examples = Array(samples.prefix(2))
        boris.examples = [samples[2]]
        state.meetings = [meeting]
        state.voiceProfiles = [anna, boris, maria]
        let audioDirectory = state.library.root.appendingPathComponent("VoiceSamples", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        for sample in samples {
            try writeSyntheticAudio(to: audioDirectory.appendingPathComponent(sample.file), durationSeconds: 1)
        }

        let sidebar = settingsSidebarFocusOrder
        let first = sidebar[0]
        let profiles: [InterfaceLayoutElement] = [anna, boris, maria].map { .savedVoiceRow($0.id) }
        let header: [InterfaceLayoutElement] = [.savedVoiceBatchMergeToggle, .savedVoiceSearch]
        let actions: [InterfaceLayoutElement] = [.savedVoiceRenameButton, .savedVoiceMeetings,
                                                 .savedVoiceQuickMergeButton, .savedVoiceForget]
        let sampleActions: [InterfaceLayoutElement] = samples.prefix(2).flatMap {
            [.savedVoiceSamplePlay($0.id), .savedVoiceSampleMeeting($0.id),
             .savedVoiceTransferSample($0.id), .savedVoiceDeleteSample($0.id)]
        }

        for scale: CGFloat in [1, 1.2] {
            let percent = Int((scale * 100).rounded())
            scenario = "settings saved voices Tab order, \(percent)%"
            let host = LayoutHost(SettingsView(initialSection: .voices).environmentObject(state),
                                  size: SettingsWindowController.defaultSize, scale: scale)
            defer { host.close() }
            host.blur()
            if WindowTabOrder.disabledForTesting {
                // Inspect AppKit's natural loop before the event test, where
                // an offscreen window without the monitor may have no focus.
                try host.assertTabSequence(sidebar + header, direct: true)
                try host.assertTabSequence([profiles[0]])
                try host.assertTabSequence(Array(profiles.dropFirst()) + actions + sampleActions + [first], direct: true)
                host.blur()
            }
            try host.assertTabSequence(sidebar + header)
            guard let search = host.field(in: .zero, placeholder: "Поиск по имени"), host.isEditing(search) else {
                throw PisaError.message("Expected keyboard focus on saved voices search")
            }
            try host.assertTabSequence([profiles[0]])
            if percent == 100 { try host.saveSettingsFocusScreenshot("voices-search-profile-focus-100") }
            try host.assertTabSequence(Array(profiles.dropFirst()) + actions + sampleActions + [first])
            try host.assertTabSequence(Array((Array(sidebar.dropFirst()) + header + profiles + actions + sampleActions).reversed()) + [first],
                                       backwards: true)

            guard host.type("Ан", into: search) else { throw PisaError.message("Could not filter saved voices") }
            try host.assertTabToSearchClear(.savedVoiceSearch)
            try host.assertTabSequence([profiles[0]])
            try host.assertTabToSearchClear(.savedVoiceSearch, backwards: true)
            try host.assertTabSequence([.savedVoiceSearch], backwards: true)
            check(host.isEditing(search) && host.type("", into: search), "saved voice search resets before rename")

            // The complete reverse loop scrolls the details back to the profile header before rename.
            try host.assertTabSequence(profiles + [.savedVoiceRenameButton])
            try host.clickElement(.savedVoiceRenameButton)
            guard let renameFrame = host.frames[.savedVoiceName], let rename = host.field(in: renameFrame),
                  host.type("Анна Смирнова", into: rename) else {
                throw PisaError.message("Expected the inline voice rename editor to accept a new name")
            }
            try host.assertTabSequence([.savedVoiceRenameSave])
            if percent == 120 { try host.saveSettingsFocusScreenshot("voices-rename-save-focus-120") }
            try host.assertTabSequence([.savedVoiceRenameCancel, .savedVoiceMeetings])
            try host.assertTabSequence([.savedVoiceRenameCancel, .savedVoiceRenameSave, .savedVoiceName], backwards: true)
            try host.clickElement(.savedVoiceRenameCancel)

            try host.clickElement(.savedVoiceBatchMergeToggle)
            try host.clickElement(profiles[1])
            let batchActions: [InterfaceLayoutElement] = [
                .savedVoiceBatchReset, .savedVoiceBatchTarget(anna.id), .savedVoiceBatchPlay(anna.id),
                .savedVoiceBatchTarget(boris.id), .savedVoiceBatchPlay(boris.id),
                .savedVoiceBatchConfirm, .savedVoiceBatchCancel,
            ]
            let batchLoop = sidebar + header + profiles + batchActions
            host.blur()
            try host.assertTabSequence(batchLoop + [first])
            try host.assertTabSequence(Array(batchLoop.dropFirst().reversed()) + [first], backwards: true)
        }
    }

    func checkSavedVoicesSettings(state: AppState, meeting: Meeting, scale: CGFloat) throws {
        let percent = Int((scale * 100).rounded())
        scenario = "saved voices master-detail, \(percent)%"
        do {
            var voiceWithSample = VoiceProfile(name: "Анна", samples: [[1, 0], [0.9, 0.1]])
            var excludedSample = VoiceExample(file: "sample-overlap.caf", meetingID: meeting.id,
                                              segmentID: meeting.segments.last?.id ?? UUID(), embedding: [0.9, 0.1])
            excludedSample.excludedFromRecognition = true
            excludedSample.exclusionReason = .overlappingSpeech
            let goodSample = VoiceExample(file: "sample.caf", meetingID: meeting.id,
                                          segmentID: meeting.segments.first?.id ?? UUID(), embedding: [1, 0])
            voiceWithSample.examples = [goodSample, excludedSample]
            let voiceSamplesDir = state.library.root.appendingPathComponent("VoiceSamples", isDirectory: true)
            try FileManager.default.createDirectory(at: voiceSamplesDir, withIntermediateDirectories: true)
            try writeSyntheticAudio(to: voiceSamplesDir.appendingPathComponent(goodSample.file), durationSeconds: 3)
            try writeSyntheticAudio(to: voiceSamplesDir.appendingPathComponent(excludedSample.file), durationSeconds: 3)
            let secondVoice = VoiceProfile(name: "Ярослав", samples: [])
            let previousProfiles = state.voiceProfiles
            state.voiceProfiles = [voiceWithSample, secondVoice]
            let host = LayoutHost(SettingsView(initialSection: .voices).environmentObject(state),
                                  size: SettingsWindowController.defaultSize, scale: scale)
            defer {
                state.stopPlayback()
                host.close()
                state.voiceProfiles = previousProfiles
            }
            if let measured = frames([.savedVoiceHeading, .savedVoiceSearch, .savedVoiceDetail,
                                      .savedVoiceRow(voiceWithSample.id), .savedVoiceRow(secondVoice.id),
                                      .savedVoiceSamplePlay(goodSample.id), .savedVoiceQualityBadge(excludedSample.id),
                                      .savedVoiceTransferSample(excludedSample.id), .savedVoiceRenameButton,
                                      .savedVoiceQuickMergeButton, .savedVoiceBatchMergeToggle], in: host) {
                let (heading, searchRect, detailRect, firstRow, secondRow) = (measured[0], measured[1], measured[2], measured[3], measured[4])
                check(detailRect.minX > firstRow.maxX, "voices detail panel sits to the right of the voices list")
                check(secondRow.minY >= firstRow.maxY, "voice rows stack vertically without overlapping")
                check(searchRect.minY > heading.maxY, "voice search starts below the heading")
                try saveScreenshot("saved-voices-master-detail-\(percent)", in: host)

                if percent == 100 {
                    if let sampleFrames = frames([
                        .savedVoiceSampleCard(goodSample.id),
                        .savedVoiceSampleQuote(goodSample.id),
                        .savedVoiceSampleMeeting(goodSample.id),
                        .savedVoiceTransferSample(goodSample.id),
                        .savedVoiceDeleteSample(goodSample.id),
                    ], in: host) {
                        let (goodCard, goodQuote, goodMeeting, goodTransfer, goodDelete) = (
                            sampleFrames[0], sampleFrames[1], sampleFrames[2], sampleFrames[3], sampleFrames[4]
                        )
                        let excludedBadge = measured[6]
                        let emptyBottomRight = CGPoint(x: goodCard.maxX - 16, y: goodCard.maxY - 12)

                        // Clicking empty bottom-right area of sample card toggles playback.
                        host.click(emptyBottomRight)
                        check(host.wait { state.playingSegmentID == goodSample.id },
                              "clicking the bottom-right surface of a saved voice sample card starts playback")
                        try saveScreenshot("saved-voices-sample-playing-\(percent)", in: host)
                        host.click(emptyBottomRight)
                        check(host.wait { state.playingSegmentID == nil },
                              "clicking the saved voice sample card surface again stops playback")

                        // Clicking the quote text also toggles playback.
                        host.click(goodQuote.center)
                        check(host.wait { state.playingSegmentID == goodSample.id },
                              "clicking the quote text on a saved voice sample card starts playback")
                        host.click(goodQuote.center)
                        check(host.wait { state.playingSegmentID == nil },
                              "clicking the quote text again stops playback")

                        // Clicking the quality badge toggles playback on that card.
                        host.click(excludedBadge.center)
                        check(host.wait { state.playingSegmentID == excludedSample.id },
                              "clicking the quality badge on a saved voice sample card starts playback")
                        host.click(excludedBadge.center)
                        check(host.wait { state.playingSegmentID == nil },
                              "clicking the quality badge again stops playback")

                        // Child buttons do not trigger playback.
                        host.click(goodMeeting.center)
                        check(state.sourceReveal?.segmentID == goodSample.segmentID,
                              "clicking the meeting button selects the source segment")
                        check(state.playingSegmentID == nil,
                              "clicking the meeting button inside a sample card does not start playback")
                        state.sourceReveal = nil

                        var openedTransferFor: UUID?
                        SavedVoicesSettings.interfaceTestTransferObserver = { openedTransferFor = $0 }
                        host.click(goodTransfer.center)
                        check(host.wait { openedTransferFor == goodSample.id },
                              "clicking Transfer inside a sample card opens the transfer popover")
                        check(state.playingSegmentID == nil,
                              "clicking Transfer inside a sample card does not start playback")
                        host.pressKey("\u{1b}", keyCode: 53)
                        SavedVoicesSettings.interfaceTestTransferObserver = nil

                        host.click(goodDelete.center)
                        check(state.playingSegmentID == nil,
                              "clicking Delete inside a sample card does not start playback")
                        host.click(goodDelete.center)
                        check(state.playingSegmentID == nil,
                              "toggling Delete confirmation closed does not start playback")
                    }

                    // Inline rename without modal sheet.
                    host.click(measured[8].center)
                    check(!host.hasSheet, "renaming a voice happens inline without a modal sheet")
                    if let nameFrame = frames([.savedVoiceName], in: host)?.first,
                       let nameField = host.field(in: nameFrame) {
                        check(nameField.stringValue == voiceWithSample.name, "inline rename loads the selected voice's name")
                        checkField(.savedVoiceName, placeholder: false, in: host)
                        check(host.focus(nameField), "inline rename field refocuses before Escape")
                        host.pressKey("\u{1b}", keyCode: 53)
                        check(host.wait { host.frames[.savedVoiceName] == nil }, "Escape cancels inline rename")
                    } else {
                        check(false, "clicking Rename opens the inline name field")
                    }

                    // Inline quick merge card without modal sheet.
                    host.click(measured[9].center)
                    check(!host.hasSheet, "quick merge opens inline without a modal sheet")
                    check(host.wait { host.frames[.voiceMergeCandidate(secondVoice.id)] != nil },
                          "quick merge lists other voices as merge targets")
                    try saveScreenshot("saved-voices-quick-merge-\(percent)", in: host)
                    host.click(measured[9].center)

                    // Batch merge mode toggle.
                    host.click(measured[10].center)
                    try saveScreenshot("saved-voices-batch-merge-\(percent)", in: host)
                    host.click(measured[10].center)

                    // Clicking "Перенести" triggers the transfer popover without opening a modal sheet.
                    if let transferFrame = frames([.savedVoiceTransferSample(excludedSample.id)], in: host)?.first {
                        var openedTransferFor: UUID?
                        SavedVoicesSettings.interfaceTestTransferObserver = { openedTransferFor = $0 }
                        defer { SavedVoicesSettings.interfaceTestTransferObserver = nil }
                        host.click(transferFrame.center)
                        check(!host.hasSheet, "sample transfer opens a popover without a modal sheet")
                        check(host.wait { openedTransferFor == excludedSample.id },
                              "clicking Transfer requests the compact popover for the clicked sample")
                        host.pressKey("\u{1b}", keyCode: 53)
                    }
                }
            }
            let fullHeading = host.frames[.savedVoiceHeading]
            try saveScreenshot("saved-voices-full-\(percent)", in: host)
            checkField(.savedVoiceSearch, placeholder: true, value: "ПППППП", in: host)
            if percent == 100,
               let heading = fullHeading, let searchFrame = host.frames[.savedVoiceSearch],
               let search = host.field(in: searchFrame, placeholder: "Поиск по имени") {
                check(host.frames[.savedVoiceHeading] == heading, "the first search preserves the saved voices heading")
                check(host.type(secondVoice.name, into: search), "search accepts a saved voice name")
                check(host.wait { host.frames[.savedVoiceRow(voiceWithSample.id)] == nil && host.frames[.savedVoiceRow(secondVoice.id)] != nil },
                      "search leaves only the matching voice visible")
                check(host.frames[.savedVoiceHeading] == heading, "search preserves the saved voices heading")
                try saveScreenshot("saved-voices-filtered-\(percent)", in: host)
                state.voiceProfiles = [secondVoice]
                check(host.wait { host.frames[.savedVoiceRow(secondVoice.id)] != nil },
                      "removing one profile keeps the remaining voice visible")
                try saveScreenshot("saved-voices-one-\(percent)", in: host)
                state.voiceProfiles = []
                check(host.wait { host.frames[.savedVoiceSearch] == nil }, "removing the last profile shows the empty state")
                try saveScreenshot("saved-voices-empty-\(percent)", in: host)
            } else if percent == 100 {
                check(false, "saved voices show the heading and search field")
            }
        }

        // Direct layout & interaction checks for VoiceSampleTransferPopover (3 voices and 40 voices).
        do {
            scenario = "voice transfer popover compact and large, \(percent)%"
            let smallTargets = [
                VoiceProfile(name: "Борис", samples: []),
                VoiceProfile(name: "Мария", samples: []),
                VoiceProfile(name: "Ярослав", samples: []),
            ]
            var pickedExisting: VoiceProfile?
            var createdNew: String?
            var showsFocus = false
            let smallHost = LayoutHost(
                VoiceSampleTransferPopover(
                    sourceName: "Анна",
                    otherProfiles: smallTargets,
                    willRemoveSourceProfile: true,
                    showsKeyboardFocus: Binding(get: { showsFocus }, set: { showsFocus = $0 }),
                    onSelectProfile: { pickedExisting = $0 },
                    onCreateNewProfile: { createdNew = $0 },
                    onDismiss: {}
                ),
                size: CGSize(width: 340, height: 360),
                scale: scale
            )
            defer { smallHost.close() }
            if let measured = frames([.savedVoiceTransferSearch, .savedVoiceTransferTarget(smallTargets[0].id),
                                      .savedVoiceTransferTarget(smallTargets[2].id)], in: smallHost) {
                check(measured[2].minY > measured[1].maxY, "transfer popover rows stack cleanly")
                try saveScreenshot("saved-voices-transfer-popover-small-\(percent)", in: smallHost)
                if let searchField = smallHost.field(in: measured[0], placeholder: "Имя участника") {
                    let targets: [InterfaceLayoutElement] = smallTargets.map { .savedVoiceTransferTarget($0.id) }
                    check(smallHost.focus(searchField), "transfer search can take keyboard focus")
                    smallHost.pressKey("\u{f701}", keyCode: 125)
                    check(smallHost.frames[.savedVoiceTransferHighlighted] != nil, "Down highlights a transfer target")
                    try smallHost.assertTabSequence([targets[0]])
                    check(smallHost.frames[.savedVoiceTransferHighlighted] == nil,
                          "Tab clears the arrow highlight before a transfer row receives keyboard focus")
                    try smallHost.assertTabSequence(Array(targets.dropFirst()) + [.savedVoiceTransferPromptNew], direct: true)
                    try smallHost.assertTabSequence(Array(targets.reversed()) + [.savedVoiceTransferSearch],
                                                    backwards: true, direct: true)
                    check(smallHost.type("Бори", into: searchField), "transfer search accepts a partial name")
                    smallHost.pressKey("\u{f701}", keyCode: 125)
                    check(smallHost.frames[.savedVoiceTransferHighlighted] != nil, "Down highlights a filtered transfer target")
                    try smallHost.assertTabToSearchClear(.savedVoiceTransferSearch)
                    check(smallHost.frames[.savedVoiceTransferHighlighted] == nil,
                          "Tab to the clear button also clears the arrow highlight")
                    try smallHost.assertTabSequence([targets[0], .savedVoiceTransferCreateNew], direct: true)
                    check(smallHost.type("", into: searchField), "transfer search can be reset")
                }
                if percent == 100, let searchField = smallHost.field(in: measured[0], placeholder: "Имя участника") {
                    check(smallHost.type("Ярослав", into: searchField), "transfer popover filters by name")
                    check(smallHost.wait {
                        smallHost.frames[.savedVoiceTransferTarget(smallTargets[0].id)] == nil
                            && smallHost.frames[.savedVoiceTransferTarget(smallTargets[2].id)] != nil
                    }, "filtering hides non-matching voices and keeps the match")
                    if let targetFrame = smallHost.frames[.savedVoiceTransferTarget(smallTargets[2].id)] {
                        smallHost.click(targetFrame.center)
                        check(pickedExisting?.id == smallTargets[2].id, "clicking a filtered target transfers the sample")
                    }
                    check(smallHost.type("Новый Спикер", into: searchField), "transfer popover accepts a brand-new name")
                    if let createFrame = frames([.savedVoiceTransferCreateNew], in: smallHost)?.first {
                        smallHost.click(createFrame.center)
                        check(createdNew == "Новый Спикер", "clicking New Voice creates a new profile and transfers the sample")
                    } else {
                        check(false, "typing an unknown name offers creating a new voice")
                    }
                }
            }

            let manyTargets = (1...40).map { VoiceProfile(name: String(format: "Участник %02d", $0), samples: []) }
            let largeHost = LayoutHost(
                VoiceSampleTransferPopover(
                    sourceName: "Анна",
                    otherProfiles: manyTargets,
                    willRemoveSourceProfile: false,
                    showsKeyboardFocus: Binding(get: { showsFocus }, set: { showsFocus = $0 }),
                    onSelectProfile: { _ in },
                    onCreateNewProfile: { _ in },
                    onDismiss: {}
                ),
                size: CGSize(width: 340, height: 360),
                scale: scale
            )
            defer { largeHost.close() }
            if let searchFrame = frames([.savedVoiceTransferSearch], in: largeHost)?.first {
                check(largeHost.bounds.contains(searchFrame), "large transfer popover keeps its search field visible and bounded")
                try saveScreenshot("saved-voices-transfer-popover-large-\(percent)", in: largeHost)
            }
        }
    }

    func checkVoiceSample(state: AppState) throws {
        let file = "voice-fixture-mic.caf"
        try writeSyntheticAudio(to: state.library.audioURL(file), durationSeconds: 9)

        var meeting = Meeting(title: "Планы на следующую встречу", source: "Тестовое аудио")
        meeting.status = .ready
        meeting.duration = 9
        meeting.audioFiles = [file]
        let reply = TranscriptSegment(start: 0, end: 3, speaker: "Анна", text: "Обсудим планы команды и уточним сроки")
        let sameSpeaker = TranscriptSegment(start: 3, end: 6, speaker: "Анна", text: "Сначала проверим расписание")
        let nextSpeaker = TranscriptSegment(start: 6, end: 9, speaker: "Спикер 2", text: "Я подготовлю материалы")
        meeting.segments = [reply, sameSpeaker, nextSpeaker]

        for (percent, scale) in [(100, 1.0), (120, 1.2)] {
            scenario = "voice sample, \(percent)%"
            state.update(meeting)
            let host = LayoutHost(VoiceManager(meetingID: meeting.id).environmentObject(state),
                                  size: CGSize(width: 940, height: 660), scale: scale)
            defer {
                state.stopPlayback()
                host.close()
            }
            guard let sample = frames([.voiceSample(reply.id)], in: host)?.first else { continue }
            host.click(sample.center)
            check(host.wait { state.playingSegmentID == reply.id }, "clicking voice fragment card starts playback")
            guard let form = frames([.voiceName, .voiceRememberSample, .voicePreviewSample], in: host) else { continue }
            guard let field = host.field(in: form[0], placeholder: "Имя участника") else {
                check(false, "voice name field is available")
                continue
            }
            try saveScreenshot("voice-sample-checked-\(percent)", in: host)
            let fieldCenter = host.center(of: field)
            // HSplitView reports these frames relative to the right pane.
            let previewBottomRight = CGPoint(x: fieldCenter.x + (form[2].maxX - 24) - form[0].midX,
                                             y: fieldCenter.y + (form[2].maxY - 14) - form[0].midY)
            host.click(previewBottomRight)
            check(host.wait { state.playingSegmentID != nil && state.playingSegmentID != reply.id },
                  "clicking the bottom-right area of voice sample preview card starts playback")
            try saveScreenshot("voice-sample-preview-playing-\(percent)", in: host)
            host.click(previewBottomRight)
            check(host.wait { state.playingSegmentID == nil },
                  "clicking the bottom-right area of voice sample preview card again stops playback")

            let draftName = "Анна Черновик"
            check(host.type(draftName, into: field), "voice name accepts a draft before toggling fragment playback")
            let fragmentRight = CGPoint(x: sample.maxX - 20, y: sample.maxY - 12)
            host.click(fragmentRight)
            check(host.wait { state.playingSegmentID == reply.id },
                  "clicking the right-bottom area of voice fragment card starts playback")
            check(field.stringValue == draftName,
                  "starting playback on the same voice fragment preserves the entered name draft")
            host.click(fragmentRight)
            check(host.wait { state.playingSegmentID == nil },
                  "clicking a playing voice fragment card again stops playback")
            check(field.stringValue == draftName,
                  "stopping playback on the same voice fragment preserves the entered name draft")
            state.stopPlayback()

            let toggle = CGPoint(x: fieldCenter.x + form[1].midX - form[0].midX,
                                  y: fieldCenter.y + form[1].midY - form[0].midY)
            host.click(toggle)
            check(host.wait { host.frames[.voicePreviewSample] == nil }, "clearing the checkbox hides the sample preview")
            try saveScreenshot("voice-sample-unchecked-\(percent)", in: host)
            host.click(toggle)
            check(host.wait { host.frames[.voicePreviewSample] != nil }, "checking the checkbox restores the sample preview")

            host.click(toggle)
            guard let secondReply = frames([.voiceSample(sameSpeaker.id)], in: host)?.first else { continue }
            host.click(secondReply.center)
            guard let nameFrame = frames([.voiceName], in: host)?.first,
                  let nameField = host.field(in: nameFrame, placeholder: "Имя участника") else {
                check(false, "voice name field is available for the second reply")
                continue
            }
            check(host.frames[.voicePreviewSample] == nil, "another reply from the same speaker keeps the checkbox cleared")
            check(host.type("Анна Крылова", into: nameField), "voice name accepts a new value")
            host.pressReturn()
            check(host.wait {
                state.meetings.first(where: { $0.id == meeting.id })?.segments.first?.speaker == "Анна Крылова"
            }, "applying the name with the checkbox cleared updates the transcript")
            check(state.voiceProfiles.isEmpty, "applying the name with the checkbox cleared does not save a voice profile")

            guard let otherReply = frames([.voiceSample(nextSpeaker.id)], in: host)?.first else { continue }
            host.click(otherReply.center)
            guard let nextNameFrame = frames([.voiceName], in: host)?.first,
                  let nextNameField = host.field(in: nextNameFrame, placeholder: "Имя участника") else {
                check(false, "voice name field is available for the next speaker")
                continue
            }
            check(host.type("Борис", into: nextNameField), "the next speaker accepts a name")
            check(host.wait { host.frames[.voicePreviewSample] != nil }, "a new speaker starts with the checkbox checked")
            try saveScreenshot("voice-sample-next-speaker-\(percent)", in: host)

            if ProcessInfo.processInfo.environment["PISA_LAYOUT_SCREENSHOTS"] != nil {
                let settings = LayoutHost(SettingsView(initialSection: .voices).environmentObject(state),
                                          size: SettingsWindowController.defaultSize, scale: scale)
                defer { settings.close() }
                try saveScreenshot("saved-voices-empty-\(percent)", in: settings)
            }
        }
    }

    func checkVoiceTabOrder(state: AppState) throws {
        let audioFile = "voice-tab-fixture.caf"
        try writeSyntheticAudio(to: state.library.audioURL(audioFile), durationSeconds: 18)
        var meeting = Meeting(title: "Проверка обхода голосов", source: "Тестовое аудио")
        meeting.status = .ready
        meeting.duration = 18
        meeting.audioFiles = [audioFile]
        for index in 0..<4 {
            let start = Double(index * 4)
            let speaker = index < 3 ? "Спикер 1" : "Алёна"
            meeting.segments.append(.init(start: start, end: start + 3, speaker: speaker,
                                          text: "Реплика \(index + 1). Обсудим расписание команды."))
        }
        state.update(meeting)
        state.voiceProfiles = [VoiceProfile(name: "Анна Ланская", samples: []),
                               VoiceProfile(name: "Анна Тихая", samples: [])]
        for (percent, scale) in [(100, 1.0), (120, 1.2)] {
            let host = LayoutHost(VoiceManager(meetingID: meeting.id).environmentObject(state),
                                  size: CGSize(width: 940, height: 660), scale: scale)
            defer { host.close(); state.stopPlayback() }
            let expand = InterfaceLayoutElement.voiceExpand("Спикер 1")
            let fragments = meeting.segments.map { InterfaceLayoutElement.voiceSample($0.id) }
            func tab(_ expected: InterfaceLayoutElement, backwards: Bool = false, line: UInt = #line) throws {
                host.tab(backwards: backwards)
                try host.requireFocus(expected, line: line)
            }

            host.blur()
            try tab(expand)
            for element in [fragments[0], fragments[1], fragments[3], .voiceDone, expand] { try tab(element) }
            guard let first = host.frames[fragments[0]] else { throw PisaError.message("Voice fixture missing first reply") }
            host.click(first.center)
            state.stopPlayback()
            guard let field = host.field(in: .zero, placeholder: "Имя участника"),
                  host.type("Спикер 1", into: field) else { throw PisaError.message("Voice fixture name editor is missing") }

            try tab(.voiceAllMatching)
            try tab(.voiceApply)
            try tab(.voiceAllMatching, backwards: true)
            try tab(.voiceName, backwards: true)

            _ = host.type("Зинаида Соколова", into: field)
            let beforeToggle = host.snapshotBitmap()
            try tab(.voiceAllMatching)
            try host.requireBleedFocusPadding(.voiceAllMatching)
            try host.requireFocusFill(.voiceAllMatching, from: beforeToggle)
            if percent == 100 { try host.saveFocusScreenshot("voice-all-matching-100") }
            try tab(.voiceRememberSample)
            try host.requireBleedFocusPadding(.voiceRememberSample)
            try host.requireFocusFill(.voiceRememberSample, from: beforeToggle)
            try tab(.voicePreviewSample)
            let beforeApply = host.snapshotBitmap()
            try tab(.voiceApply)
            guard host.focusedViewIsVisible else { throw PisaError.message("The focused Apply Name button is clipped") }
            try host.requireFocusFill(.voiceApply, from: beforeApply)
            if percent == 120 { try host.saveFocusScreenshot("voice-apply-120") }
            let beforeDone = host.snapshotBitmap()
            try tab(.voiceDone)
            try host.requireFocusFill(.voiceDone, from: beforeDone)
            for element in [InterfaceLayoutElement.voiceApply, .voicePreviewSample, .voiceRememberSample,
                            .voiceAllMatching, .voiceName, fragments[3]] {
                try tab(element, backwards: true)
            }

            _ = host.type("Анна", into: field)
            host.tab()
            guard host.wait(for: { host.isSuggestionListFocused }) else {
                throw PisaError.message("First Tab did not focus voice suggestions")
            }
            try tab(.voiceAllMatching)
            _ = host.type("Анн", into: field)
            host.tab()
            guard host.wait(for: { host.isSuggestionListFocused }) else {
                throw PisaError.message("First Tab did not focus voice suggestions again")
            }
            try tab(.voiceName, backwards: true)

            guard let expandFrame = host.frames[expand] else { throw PisaError.message("Voice group has no expand button") }
            host.click(expandFrame.center)
            guard host.frames[fragments[2]] != nil else { throw PisaError.message("Third reply not visible after expanding") }
            host.blur()
            try tab(.voiceDone, backwards: true)
            for element in [expand] + fragments + [.voiceName] { try tab(element) }
            for element in fragments.reversed() { try tab(element, backwards: true) }
            print("VOICE_TAB_ORDER_OK scale=\(percent)")
        }
    }

    func checkVoiceSuggestions(state: AppState) throws {
        var meeting = Meeting(title: "Проверка подсказок", source: "Тестовое аудио")
        meeting.status = .ready
        meeting.segments = [TranscriptSegment(start: 0, end: 3, speaker: "Спикер 1", text: "Обсудим планы на следующую встречу")]
        state.update(meeting)
        let savedVoice = VoiceProfile(name: "ПППППП", samples: [])
        state.voiceProfiles = [savedVoice]
        for scale: CGFloat in [1.0, 1.2] {
            try checkVoiceLabeling(state: state, meeting: meeting, savedVoice: savedVoice, scale: scale)
        }
    }

    private func checkVoiceLabeling(state: AppState, meeting: Meeting, savedVoice: VoiceProfile, scale: CGFloat) throws {
        let percent = Int((scale * 100).rounded())
        scenario = "voice labeling, \(percent)%"
        let secondSuggestion = VoiceProfile(name: "\(savedVoice.name) Ланской", samples: [])
        let originalProfiles = state.voiceProfiles
        state.voiceProfiles.append(secondSuggestion)
        let host = LayoutHost(VoiceManager(meetingID: meeting.id).environmentObject(state),
                              size: CGSize(width: 940, height: 660), scale: scale)
        defer {
            host.close()
            state.voiceProfiles = originalProfiles
            state.update(meeting)
        }
        if let segment = meeting.segments.first, let sample = frames([.voiceSample(segment.id)], in: host)?.first {
            host.click(sample.center)
            checkField(.voiceName, placeholder: false, nativePlaceholder: "Имя участника", in: host)
            checkField(.voiceName, placeholder: true, clear: true, nativePlaceholder: "Имя участника", in: host)
            if let frame = host.frames[.voiceName], let name = host.field(in: frame, placeholder: "Имя участника") {
                let prefix = String(savedVoice.name.prefix(3))
                let suggestion = InterfaceLayoutElement.voiceSuggestion(savedVoice.name)
                let closedToggle = frames([.voiceAllMatching], in: host)?.first
                check(host.type(prefix, into: name), "voice name accepts a suggestion prefix")
                try checkSuggestionOutsideClicks(prefix, row: suggestion, in: name, host: host,
                                                 screenshot: "voice-suggestions-dismissed-\(percent)")
                if let open = frames([.voiceAllMatching, suggestion], in: host), let closedToggle {
                    equal(open[0].minY, closedToggle.minY, "opening suggestions leaves the form in place")
                    check(open[1].minY >= frame.maxY, "suggestion appears below the name field")
                    check(open[1].intersects(open[0]), "suggestion covers the form")
                    let fieldCenter = host.center(of: name)
                    // HSplitView reports these frames in the right pane's coordinate space.
                    host.blur()
                    host.click(CGPoint(x: fieldCenter.x + open[1].midX - frame.midX,
                                       y: fieldCenter.y + open[1].midY - frame.midY))
                    check(host.wait { name.currentEditor()?.string == savedVoice.name }, "clicking the overlay fills the name")
                    check(host.frames[suggestion] == nil, "clicking a suggestion closes the overlay")
                    checkTypingAfterSuggestion(savedVoice.name, in: name, host: host)
                    check(host.type(prefix, into: name), "editing the chosen name opens suggestions again")
                }
                host.pressKey("\u{1b}", keyCode: 53)
                check(host.frames[suggestion] == nil, "Escape closes the overlay")
                check(host.isEditing(name), "Escape leaves the name field focused")
                if let closedToggle, let restored = host.frames[.voiceAllMatching] {
                    equal(restored.minY, closedToggle.minY, "closing suggestions leaves the form in place")
                }
                check(host.type(prefix + "П", into: name), "typing again reopens suggestions")
                host.pressKey("\t", keyCode: 48)
                check(host.frames[suggestion] != nil && host.isSuggestionListFocused,
                      "Tab moves focus from the name field to the open suggestions")
                try saveScreenshot("voice-suggestions-tab-\(percent)", in: host)
                host.pressKey("\u{f701}", keyCode: 125)
                host.pressReturn()
                check(host.wait { name.currentEditor()?.string == secondSuggestion.name && host.isEditing(name) },
                      "Down and Return fill the second suggestion and return focus to the name field")
                checkTypingAfterSuggestion(secondSuggestion.name, in: name, host: host)

                check(host.type(prefix, into: name), "editing reopens suggestions after a keyboard selection")
                host.pressKey("\t", keyCode: 48)
                host.pressKey("\u{19}", keyCode: 48, modifiers: .shift)
                check(host.frames[suggestion] == nil && host.isEditing(name), "Shift-Tab returns from suggestions to the name field")

                check(host.type(prefix + "П", into: name), "editing reopens suggestions before verifying Escape")
                host.pressKey("\t", keyCode: 48)
                host.pressKey("\u{1b}", keyCode: 53)
                check(host.frames[suggestion] == nil && host.isEditing(name), "Escape returns from suggestions to the name field")

                check(host.type(prefix, into: name), "editing reopens suggestions before verifying forward Tab")
                host.pressKey("\t", keyCode: 48)
                host.pressKey("\t", keyCode: 48)
                check(host.frames[suggestion] == nil && !host.isEditing(name) && !host.isSuggestionListFocused,
                      "a second Tab dismisses suggestions and continues through the form")

                check(host.type("Без совпадений", into: name), "the name field accepts a query without suggestions")
                host.pressKey("\t", keyCode: 48)
                check(!host.isEditing(name) && !host.isSuggestionListFocused, "Tab without suggestions follows the normal focus order")

                check(host.type(prefix, into: name), "returning to the field allows suggestions again")
                host.pressKey("\u{19}", keyCode: 48, modifiers: .shift)
                check(host.frames[suggestion] == nil, "Shift-Tab closes suggestions before moving to the previous control")
                check(!host.isEditing(name), "Shift-Tab moves focus away from the name field")
                check(host.type(prefix + "П", into: name), "typing again reopens suggestions")
                host.pressKey("\u{f701}", keyCode: 125)
                host.pressKey("\u{f701}", keyCode: 125)
                host.pressKey("\u{f700}", keyCode: 126)
                try saveScreenshot("voice-suggestions-open-\(percent)", in: host)
                host.pressReturn()
                check(host.wait { name.currentEditor()?.string == savedVoice.name }, "Return fills the saved name highlighted with the arrow keys")
                check(host.frames[suggestion] == nil, "Return closes the suggestions after filling the name")
                check(host.isEditing(name), "selecting a suggestion keeps the name field focused")
                try saveScreenshot("voice-suggestions-filled-\(percent)", in: host)

                check(host.type(prefix, into: name, settle: false), "the name field accepts a new prefix")
                // AppKit can deliver arrow keys and Return before SwiftUI refreshes the view.
                host.pressKey("\u{f701}", keyCode: 125, settle: false)
                host.pressKey("\u{f701}", keyCode: 125, settle: false)
                host.pressKey("\u{3}", keyCode: 76, modifiers: .numericPad)
                check(host.wait { name.currentEditor()?.string == secondSuggestion.name },
                      "quick typing, Down, Down and keypad Enter fill the second suggestion")
                checkTypingAfterSuggestion(secondSuggestion.name, in: name, host: host)
                checkSuggestionRefinement(prefix + " ", adding: "л", keyCode: 40, keeping: .voiceSuggestion(secondSuggestion.name),
                                          excluding: suggestion, in: name, host: host)
                checkPerCharacterTypingWithSuggestions(Array(savedVoice.name.prefix(4)).map { (String($0), 0) },
                                                       opening: suggestion, in: name, host: host)
                check(state.meetings.first(where: { $0.id == meeting.id })?.segments.first?.speaker == segment.speaker,
                      "choosing a suggestion leaves the transcript speaker unchanged until applying the name")
            } else {
                check(false, "voice name is available for keyboard suggestion selection")
            }
        }
    }

    private func checkSuggestionOutsideClicks(_ query: String, row: InterfaceLayoutElement, in field: NSTextField,
                                              host: LayoutHost, screenshot: String) throws {
        check(host.frames[row] != nil, "the dropdown is open before clicking the input")
        host.pressKey("\u{f701}", keyCode: 125)
        host.click(host.center(of: field), throughApplication: true)
        check(host.frames[row] == nil && host.isEditing(field) && field.currentEditor()?.string == query,
              "clicking the input dismisses the highlighted suggestion and keeps the draft editable")

        check(host.type(query + " ", into: field) && host.frames[row] != nil,
              "editing the draft reopens suggestions after an outside click")
        host.pressKey("\t", keyCode: 48)
        check(host.isSuggestionListFocused, "the list has keyboard focus before clicking the background")
        host.click(CGPoint(x: host.bounds.midX, y: 5), throughApplication: true)
        check(host.frames[row] == nil && !host.isSuggestionListFocused && field.stringValue == query + " ",
              "clicking the form background dismisses suggestions and keeps the exact draft")
        try saveScreenshot(screenshot, in: host)
        check(host.type(query, into: field) && host.frames[row] != nil,
              "the field can reopen suggestions after clicking the background")
    }

    private func checkTypingAfterSuggestion(_ suggestion: String, in field: NSTextField, host: LayoutHost) {
        host.pressKey("x", keyCode: 7)
        check(host.wait { field.currentEditor()?.string == suggestion + "x" },
              "typing after accepting \(suggestion) appends to the filled text")
    }

    private func checkPerCharacterTypingWithSuggestions(_ keys: [(String, UInt16)], opening row: InterfaceLayoutElement,
                                                        in field: NSTextField, host: LayoutHost) {
        check(host.type("", into: field), "field clears cleanly before per-character typing check")
        var typed = ""
        for (character, keyCode) in keys {
            typed += character
            host.pressKey(character, keyCode: keyCode)
            let expectedLength = (typed as NSString).length
            check(host.wait {
                guard let editor = field.currentEditor() as? NSTextView else { return false }
                return editor.string == typed && editor.selectedRange() == NSRange(location: expectedLength, length: 0)
            }, "typing '\(character)' keeps caret at end \(expectedLength) while suggestions update")
        }
        check(host.frames[row] != nil, "per-character typing opens \(row) suggestions")
    }

    private func checkSuggestionRefinement(_ query: String, adding character: String, keyCode: UInt16,
                                           keeping match: InterfaceLayoutElement, excluding other: InterfaceLayoutElement,
                                           in field: NSTextField, host: LayoutHost) {
        for useTab in [false, true] {
            let route = useTab ? "after Tab and arrows" : "after arrows in the field"
            check(host.type(query, into: field) && host.frames[match] != nil && host.frames[other] != nil,
                  "the prefix shows multiple suggestions \(route)")
            if useTab { host.pressKey("\t", keyCode: 48) }
            host.pressKey("\u{f701}", keyCode: 125)
            host.pressKey("\u{f700}", keyCode: 126)
            check(useTab ? host.isSuggestionListFocused : host.isEditing(field), "arrows preserve keyboard focus \(route)")
            host.pressKey(character, keyCode: keyCode)
            check(host.wait {
                host.isEditing(field) && field.currentEditor()?.string == query + character &&
                    host.frames[match] != nil && host.frames[other] == nil
            }, "typing narrows the open suggestions \(route)")

            if useTab { host.pressKey("\t", keyCode: 48) }
            host.pressKey("\u{7f}", keyCode: 51)
            check(host.wait {
                host.isEditing(field) && field.currentEditor()?.string == query &&
                    host.frames[match] != nil && host.frames[other] != nil
            }, "Backspace broadens the open suggestions \(route)")

            if useTab {
                host.pressKey("\t", keyCode: 48, settle: false)
                host.pressKey(character, keyCode: keyCode)
                check(host.wait { host.isEditing(field) && field.currentEditor()?.string == query + character },
                      "typing immediately after Tab keeps the editor available")
            }
        }
    }

    private func checkInitialFocus(_ element: InterfaceLayoutElement, in host: LayoutHost) {
        guard let frame = frames([element], in: host)?.first, let field = host.field(in: frame) else {
            check(false, "\(element): rename or creation dialog exposes its input field")
            return
        }
        check(host.wait { host.isEditing(field) }, "\(element): opening the dialog focuses the field")
    }

    private func checkField(_ element: InterfaceLayoutElement, placeholder: Bool, value: String? = nil,
                            clear: Bool = false, nativePlaceholder: String? = nil, in host: LayoutHost) {
        guard let frame = frames([element], in: host)?.first,
              let field = host.field(in: frame, placeholder: nativePlaceholder) else {
            check(false, "\(element): the production screen exposes an editable field")
            return
        }
        if clear { check(host.type("", into: field), "\(element): native editing clears the field") }
        checkFieldOrigin(element, placeholder: placeholder, field: field, host: host)
        if let value {
            check(host.type(value, into: field), "\(element): native editing sets the fixture text")
            checkFieldOrigin(element, placeholder: false, field: field, host: host)
        }
    }

    private func checkFieldOrigin(_ element: InterfaceLayoutElement, placeholder: Bool, field: NSTextField, host: LayoutHost) {
        let label = "\(element) \(placeholder ? "placeholder" : "value")"
        host.blur()
        let hasExpectedText = placeholder == field.stringValue.isEmpty
        check(hasExpectedText, "\(label): field is in the expected state")
        guard hasExpectedText else { return }
        guard let region = host.glyphRegion(for: field), let blurred = host.textInk(in: region) else {
            check(false, "\(label): text is rendered before focus")
            return
        }
        check(host.focus(field), "\(label): native field editor receives focus")
        guard let focused = host.textInk(in: region) else {
            check(false, "\(label): text remains visible when focused")
            return
        }
        let difference = CGPoint(x: focused.origin.x - blurred.origin.x, y: focused.origin.y - blurred.origin.y)
        check(abs(difference.x) <= blurred.tolerance && abs(difference.y) <= blurred.tolerance,
              "\(label): focusing keeps the text in place (delta x=\(difference.x), y=\(difference.y) pt)")
        host.blur()
        guard let restored = host.textInk(in: region) else {
            check(false, "\(label): text remains visible after blur")
            return
        }
        check(abs(restored.origin.x - blurred.origin.x) <= blurred.tolerance &&
              abs(restored.origin.y - blurred.origin.y) <= blurred.tolerance,
              "\(label): blurring restores the original text position")
    }

    private func checkFormRow(_ row: ArraySlice<CGRect>) {
        guard let first = row.first else { return }
        for frame in row {
            equal(frame.height, 36, "ordinary form control has the standard height")
            equal(frame.midY, first.midY, "fields and actions are vertically aligned within the form")
        }
    }

    func checkFocusNotStolen(frontmostBefore: String?, app: NSApplication) {
        scenario = "offscreen focus safety"
        let frontmostAfter = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        check(frontmostAfter == frontmostBefore && !app.isActive,
              "offscreen interface tests never steal focus (before=\(frontmostBefore ?? "nil"), after=\(frontmostAfter ?? "nil"), isActive=\(app.isActive))")
    }
}

private final class SpeakerFilterTestViewport: ObservableObject {
    @Published var width: CGFloat = 1200
}

private struct SpeakerFilterTestWindow: View {
    @ObservedObject var viewport: SpeakerFilterTestViewport

    var body: some View {
        MainView(installUpdate: {}, canInstallUpdate: false)
            .frame(width: viewport.width)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
private final class DismissProbeState: ObservableObject {
    @Published var path = [0]
    var dismissCount = 0
}

private final class AsyncMarkGate: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<(released: Bool, continuation: CheckedContinuation<Void, Never>?)>(
        initialState: (false, nil)
    )

    func wait() async {
        if state.withLock({ $0.released }) { return }
        await withCheckedContinuation { continuation in
            let shouldResume = state.withLock { state -> Bool in
                if state.released { return true }
                state.continuation = continuation
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func release() {
        let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.released = true
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume()
    }
}

private struct TermReviewDismissProbe: View {
    @ObservedObject var probe: DismissProbeState
    let meeting: Meeting
    let initialReviewMarks: [UUID: TranscriptReviewReport.Mark]?

    var body: some View {
        NavigationStack(path: $probe.path) {
            Color.clear
                .navigationDestination(for: Int.self) { _ in
                    TermReview(meeting: meeting, initialReviewMarks: initialReviewMarks)
                        .toolbar(.hidden)
                }
        }
        .onChange(of: probe.path) { _, newPath in
            if newPath.isEmpty {
                probe.dismissCount += 1
            }
        }
    }
}

private final class LayoutLoginItem: LoginItemRegistration {
    private let registration = OSAllocatedUnfairLock(initialState: SMAppService.Status.notRegistered)
    var status: SMAppService.Status { registration.withLock { $0 } }

    func register() throws {
        Thread.sleep(forTimeInterval: 0.06)
        registration.withLock { $0 = .enabled }
    }

    func unregister() throws {
        Thread.sleep(forTimeInterval: 0.06)
        registration.withLock { $0 = .notRegistered }
    }
}

private final class OffscreenLayoutWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
private final class LayoutHost {
    private let window: OffscreenLayoutWindow
    private let view: NSHostingView<AnyView>
    private(set) var frames: [InterfaceLayoutElement: CGRect] = [:]
    var bounds: CGRect { view.bounds }
    var effectiveAppearance: NSAppearance { window.effectiveAppearance }
    var hasSheet: Bool { window.attachedSheet != nil }
    var isSuggestionListFocused: Bool { window.firstResponder is ListKeyboardFocus.Target }

    init<Content: View>(_ content: Content, size: CGSize, scale: CGFloat?, appearance: AppAppearance? = .light) {
        let bounds = CGRect(x: -32_000, y: -32_000, width: size.width, height: size.height)
        view = NSHostingView(rootView: AnyView(EmptyView()))
        window = OffscreenLayoutWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = appearance?.windowAppearance
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.animationBehavior = .none
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.title = "Pisa · Тест интерфейса"
        view.sizingOptions = []
        let measured = content
            .frame(width: size.width, height: size.height)
            .coordinateSpace(name: "interface-layout-test")
            .environment(\.measuresInterfaceLayout, true)
            .environment(\.locale, Locale(identifier: "ru_RU"))
            .background(Color.paper)
            .onPreferenceChange(InterfaceFrames.self) { [weak self] in self?.frames = $0 }
        let themed = if let appearance {
            AnyView(measured.preferredColorScheme(appearance.colorScheme))
        } else {
            AnyView(measured)
        }
        view.rootView = if let scale {
            AnyView(themed.environment(\.appTextScale, scale))
        } else {
            themed
        }
        window.contentView = view
        window.orderBack(nil)
        settle()
    }

    var childWindowCount: Int { window.childWindows?.count ?? 0 }

    func close() { window.close(); settle() }

    func settle() {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.015))
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
    }

    func wait(seconds: TimeInterval = 2, for condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            settle()
            if condition() { return true }
        } while Date() < end
        return false
    }

    func click(_ point: CGPoint, throughApplication: Bool = false) {
        let local = CGPoint(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y)
        let location = view.convert(local, to: nil)
        func mouseEvent(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                               pressure: type == .leftMouseDown ? 1 : 0)
        }
        guard let down = mouseEvent(.leftMouseDown), let up = mouseEvent(.leftMouseUp) else { return }
        if throughApplication {
            // Exercise app-local event monitors and let native controls track the mouse release.
            NSApp.postEvent(up, atStart: true)
            NSApp.sendEvent(down)
            if NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: false) === up,
               let pending = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
                NSApp.sendEvent(pending)
            }
        } else {
            window.sendEvent(down)
            window.sendEvent(up)
        }
        settle()
    }

    func scrollToBottom(containing point: CGPoint? = nil) -> CGRect? {
        func findScrollView(in node: NSView) -> NSScrollView? {
            if let scroll = node as? NSScrollView {
                guard let point else { return scroll }
                let local = CGPoint(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y)
                if scroll.bounds.contains(scroll.convert(local, from: view)) { return scroll }
            }
            return node.subviews.lazy.compactMap { findScrollView(in: $0) }.first
        }
        guard let scroll = findScrollView(in: view), let document = scroll.documentView else { return nil }
        let clip = scroll.contentView
        let bottom = document.isFlipped ? max(document.frame.minY, document.frame.maxY - clip.bounds.height)
                                        : document.frame.minY
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: bottom))
        scroll.reflectScrolledClipView(clip)
        settle()
        let rect = view.convert(clip.bounds, from: clip)
        let y = view.isFlipped ? rect.minY : view.bounds.height - rect.maxY
        return CGRect(x: rect.minX, y: y, width: rect.width, height: rect.height)
    }

    func scroll(containing point: CGPoint, by deltaY: CGFloat) -> Bool {
        func findScrollView(in node: NSView) -> NSScrollView? {
            if let scroll = node as? NSScrollView {
                let local = CGPoint(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y)
                if scroll.bounds.contains(scroll.convert(local, from: view)) { return scroll }
            }
            return node.subviews.lazy.compactMap { findScrollView(in: $0) }.first
        }
        guard let scroll = findScrollView(in: view), let document = scroll.documentView else { return false }
        let clip = scroll.contentView
        let maxY = max(document.frame.minY, document.frame.maxY - clip.bounds.height)
        let targetY: CGFloat
        if document.isFlipped {
            targetY = min(maxY, max(document.frame.minY, clip.bounds.minY + deltaY))
        } else {
            targetY = max(document.frame.minY, min(maxY, clip.bounds.minY - deltaY))
        }
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: targetY))
        scroll.reflectScrolledClipView(clip)
        settle()
        return true
    }

    func hasHorizontalRule(in region: CGRect) -> Bool {
        guard let image = renderedHost() else { return false }
        let sx = CGFloat(image.pixelsWide) / bounds.width
        let sy = CGFloat(image.pixelsHigh) / bounds.height
        let left = max(0, Int(floor(region.minX * sx)))
        let right = min(image.pixelsWide, Int(ceil(region.maxX * sx)))
        let top = max(0, Int(floor(region.minY * sy)))
        let bottom = min(image.pixelsHigh, Int(ceil(region.maxY * sy)))
        guard right - left >= 20, top < bottom else { return false }
        for y in top..<bottom {
            var nonPaper = 0
            for x in left..<right {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.redComponent < 0.96 || color.greenComponent < 0.96 || color.blueComponent < 0.96 {
                    nonPaper += 1
                }
            }
            if Double(nonPaper) / Double(right - left) >= 0.7 { return true }
        }
        return false
    }

    func center(of field: NSTextField) -> CGPoint {
        let rect = field.convert(field.bounds, to: view)
        return CGPoint(x: rect.midX, y: view.isFlipped ? rect.midY : view.bounds.height - rect.midY)
    }

    func field(in frame: CGRect, placeholder: String? = nil) -> NSTextField? {
        func find(_ node: NSView) -> NSTextField? {
            if let field = node as? NSTextField, field.isEditable {
                // HSplitView hosts its panes in distinct SwiftUI coordinate
                // spaces. Match their unique field labels in the native tree.
                if let placeholder {
                    let actual = field.placeholderString ?? field.placeholderAttributedString?.string
                    if actual == placeholder || actual == typographicText(placeholder) { return field }
                } else {
                    if frame.contains(center(of: field)) { return field }
                }
            }
            return node.subviews.lazy.compactMap { find($0) }.first
        }
        return find(view)
    }

    var windowIsFirstResponder: Bool { window.firstResponder === window }
    var isFirstResponderTextView: Bool { window.firstResponder is NSTextView }

    var focusedViewIsVisible: Bool {
        guard let view = window.firstResponder as? NSView else { return false }
        return view.visibleRect.contains(view.bounds)
    }

    func tab(backwards: Bool = false) {
        // LayoutHost has no application key window. Deliver editing commands
        // to its field editor directly and exercise the local monitor at the
        // same points where a real window needs explicit navigation.
        let fieldEditor = (window.firstResponder as? NSTextView)?.isFieldEditor == true
        let usesMonitor = !fieldEditor && !isSuggestionListFocused
        pressKey(backwards ? "\u{19}" : "\t", keyCode: 48, modifiers: backwards ? .shift : [],
                 throughApplication: usesMonitor)
    }

    func assertTabSequence(_ expected: [InterfaceLayoutElement], backwards: Bool = false,
                           direct: Bool = false, line: UInt = #line) throws {
        for element in expected {
            if direct {
                if backwards { window.selectPreviousKeyView(nil) }
                else { window.selectNextKeyView(nil) }
                settle()
            } else {
                tab(backwards: backwards)
            }
            try requireFocus(element, line: line)
        }
    }

    func assertTabToSearchClear(_ search: InterfaceLayoutElement, backwards: Bool = false) throws {
        tab(backwards: backwards)
        guard let responder = window.firstResponder as? NSView,
              !(responder is NSTextView), !(responder is NSTextField),
              let frame = frames[search] else {
            throw PisaError.message("Expected the clear button in \(search), got \(String(describing: window.firstResponder))")
        }
        let clear = layoutRect(for: responder)
        guard clear.width <= 44, clear.midX > frame.midX, frame.contains(clear.center) else {
            throw PisaError.message("Expected the clear button in \(search) at its trailing edge, got \(clear)")
        }
    }

    func clickElement(_ element: InterfaceLayoutElement) throws {
        guard let frame = frames[element], bounds.contains(frame.center) else {
            throw PisaError.message("Cannot click \(element) in the offscreen fixture")
        }
        click(frame.center)
    }

    private func layoutRect(for control: NSView) -> CGRect {
        let rect = view.convert(control.bounds, from: control)
        return view.isFlipped ? rect : CGRect(x: rect.minX, y: view.bounds.maxY - rect.maxY,
                                             width: rect.width, height: rect.height)
    }

    private func findView(_ predicate: (NSView) -> Bool, in node: NSView) -> NSView? {
        if predicate(node) { return node }
        for child in node.subviews {
            if let result = findView(predicate, in: child) { return result }
        }
        return nil
    }

    func hasKeyView(for element: InterfaceLayoutElement) -> Bool {
        guard let frame = frames[element] else { return false }
        return findView({ $0.canBecomeKeyView && frame.contains(layoutRect(for: $0).center) }, in: view) != nil
    }

    func textEditor(for element: InterfaceLayoutElement) -> NSTextView? {
        guard let frame = frames[element] else { return nil }
        return findView({ node in
            guard let text = node as? NSTextView, text.isEditable, !text.isFieldEditor else { return false }
            return frame.intersects(layoutRect(for: text))
        }, in: view) as? NSTextView
    }

    func focusTextEditor(for element: InterfaceLayoutElement) throws -> NSTextView {
        guard let editor = textEditor(for: element),
              window.makeFirstResponder(editor), window.firstResponder === editor else {
            throw PisaError.message("Could not focus the native text editor for \(element)")
        }
        settle()
        return editor
    }

    func focusDictionaryListEditor() throws -> NSTextView {
        try focusTextEditor(for: .dictionaryListEditor)
    }

    func requireDeleteGlyph(_ element: InterfaceLayoutElement, from neutral: NSBitmapImageRep?) throws {
        guard let frame = frames[element], let neutral, let focused = snapshotBitmap() else {
            throw PisaError.message("Could not compare the dictionary delete icon before and after focus")
        }
        let glyph = frame.insetBy(dx: 4, dy: 4)
        var newInk = 0
        for y in stride(from: glyph.minY, to: glyph.maxY, by: 1) {
            for x in stride(from: glyph.minX, to: glyph.maxX, by: 1) {
                let point = CGPoint(x: x, y: y)
                if let before = pixelColor(at: point, in: neutral), let after = pixelColor(at: point, in: focused),
                   min(before.redComponent, before.greenComponent, before.blueComponent) > 0.8,
                   max(after.redComponent, after.greenComponent, after.blueComponent) < 0.7 {
                    newInk += 1
                }
            }
        }
        guard newInk >= 3 else { throw PisaError.message("The delete icon did not become visible on Tab focus") }
    }

    func saveSettingsFocusScreenshot(_ name: String) throws {
        let environment = ProcessInfo.processInfo.environment
        let root: URL
        if let directory = environment["PISA_SETTINGS_FOCUS_SCREENSHOTS"] {
            root = URL(fileURLWithPath: directory, isDirectory: true)
        } else if let directory = environment["PISA_LAYOUT_SCREENSHOTS"], !directory.isEmpty {
            root = URL(fileURLWithPath: directory, isDirectory: true)
        } else if let storage = environment["BB_THREAD_STORAGE"] {
            root = URL(fileURLWithPath: storage, isDirectory: true)
                .appendingPathComponent("screenshots-settings-focus", isDirectory: true)
        } else {
            return
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try savePNG(to: root.appendingPathComponent(name + ".png"))
    }

    func requireFocus(_ expected: InterfaceLayoutElement, line: UInt) throws {
        if let frame = frames[expected], let responder = window.firstResponder as? NSView {
            let edit = responder as? NSTextView
            let control = (edit?.isFieldEditor == true ? edit?.delegate as? NSTextField : nil) ?? responder
            let rect = layoutRect(for: control)
            let matches: Bool
            switch expected {
            case .dictionaryEntry, .dictionarySearch, .dictionaryEdit, .savedVoiceSearch, .savedVoiceName, .savedVoiceTransferSearch:
                matches = control is NSTextField && frame.contains(rect.center)
            case .dictionaryListEditor, .reviewSegmentEditor:
                matches = edit?.isEditable == true && edit?.isFieldEditor == false && frame.intersects(rect)
            case .settingsTab, .dictionaryTerm:
                // The focus proxy may also overlap the measured caption or carry a second measurement ID.
                matches = !(responder is NSTextView) && frame.contains(rect.center)
            default:
                matches = focusedElement == expected
            }
            if matches { return }
        }
        let responder = window.firstResponder
        let preceding = (responder as? NSView)?.previousValidKeyView
        throw PisaError.message("Expected Tab focus on \(expected) (fixture line \(line)), got \(String(describing: focusedElement)) (\(String(describing: responder))), previous key view: \(String(describing: preceding))")
    }

    func requireBleedFocusPadding(_ element: InterfaceLayoutElement, line: UInt = #line) throws {
        guard let layoutFrame = frames[element], let proxyFrame = focusedViewFrame else {
            throw PisaError.message("Missing layout or focused proxy frame for \(element) (line \(line))")
        }
        let extraWidth = proxyFrame.width - layoutFrame.width
        let extraHeight = proxyFrame.height - layoutFrame.height
        guard extraWidth >= 12, extraHeight >= 6 else {
            throw PisaError.message("Expected expanded focus fill bounds for \(element) (line \(line)), got extraWidth=\(extraWidth), extraHeight=\(extraHeight)")
        }
    }

    func requireScrolledFocusFill(_ element: InterfaceLayoutElement) throws {
        guard let responder = window.firstResponder as? NSView else {
            throw PisaError.message("Could not capture scrolled focus fill for \(element)")
        }
        blur()
        let neutral = snapshotBitmap()
        _ = window.makeFirstResponder(responder)
        settle()
        try requireFocusFill(element, from: neutral)
    }

    func requireFocusFill(_ element: InterfaceLayoutElement, from neutral: NSBitmapImageRep?) throws {
        guard let frame = frames[element], let neutral, let focused = snapshotBitmap() else {
            throw PisaError.message("Could not capture focus fill for \(element)")
        }
        let focusRect: CGRect
        if let proxyRect = focusedViewFrame, proxyRect.insetBy(dx: 0.5, dy: 0.5).contains(frame) {
            focusRect = proxyRect
        } else {
            focusRect = frame
        }
        let exterior = Self.exteriorChanges(between: neutral, and: focused, around: focusRect, bounds: bounds)
        let interior = focusRect.insetBy(dx: 4, dy: 3)
        var changed = 0
        for y in stride(from: interior.minY, to: interior.maxY, by: 3) {
            for x in stride(from: interior.minX, to: interior.maxX, by: 3) {
                let point = CGPoint(x: x, y: y)
                if let before = pixelColor(at: point, in: neutral), let after = pixelColor(at: point, in: focused),
                   abs(before.redComponent - after.redComponent) + abs(before.greenComponent - after.greenComponent) +
                   abs(before.blueComponent - after.blueComponent) > 0.02 {
                    changed += 1
                }
            }
        }
        guard exterior == 0, changed >= 8 else {
            throw PisaError.message("Expected an interior focus fill without a ring for \(element); exterior pixels: \(exterior)")
        }
    }

    func saveFocusScreenshot(_ name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["PISA_FOCUS_SCREENSHOTS"] else { return }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try savePNG(to: root.appendingPathComponent(name + ".png"))
    }

    var focusedViewFrame: CGRect? {
        guard let responder = window.firstResponder as? NSView, !(responder is NSScroller) else { return nil }
        let control = (responder as? NSTextView)?.delegate as? NSTextField ?? responder
        return layoutRect(for: control)
    }

    var focusedElement: InterfaceLayoutElement? {
        guard let responder = window.firstResponder as? NSView, !(responder is NSScroller) else { return nil }
        let control = (responder as? NSTextView)?.delegate as? NSTextField ?? responder
        let rect = view.convert(control.bounds, from: control)
        let point = CGPoint(x: rect.midX, y: view.isFlipped ? rect.midY : view.bounds.height - rect.midY)
        return frames.filter { element, frame in
            guard frame.contains(point) else { return false }
            switch element {
            case .dictionaryRow, .dictionaryResult, .savedVoiceSampleCard:
                return false
            default:
                return true
            }
        }
        .min { $0.value.width * $0.value.height < $1.value.width * $1.value.height }?.key
    }

    func pressReturn(settle: Bool = true) { pressKey("\r", keyCode: 36, settle: settle) }

    func pressKey(_ character: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
                  settle: Bool = true, throughApplication: Bool = false) {
        let target = window.attachedSheet ?? window
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: target.windowNumber, context: nil, characters: character,
                                            charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode) {
                if throughApplication { NSApp.sendEvent(event) }
                else { target.sendEvent(event) }
            }
        }
        if settle { self.settle() }
    }

    func sheetContainsField(value: String) -> Bool {
        func contains(_ view: NSView) -> Bool {
            if let field = view as? NSTextField, field.isEditable, field.stringValue == value { return true }
            return view.subviews.contains(where: contains)
        }
        guard let content = window.attachedSheet?.contentView else { return false }
        return contains(content)
    }

    func isEditing(_ field: NSTextField) -> Bool {
        guard let editor = field.currentEditor() else { return false }
        return window.firstResponder === editor
    }

    func focus(_ field: NSTextField) -> Bool {
        guard window.makeFirstResponder(field) else { return false }
        field.selectText(nil)
        settle()
        guard let editor = field.currentEditor() as? NSTextView, window.firstResponder === editor else { return false }
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        settle()
        return true
    }

    func blur() {
        window.makeFirstResponder(nil)
        settle()
    }

    func type(_ text: String, into field: NSTextField, settle: Bool = true) -> Bool {
        guard focus(field), let editor = field.currentEditor() else { return false }
        editor.selectAll(nil)
        editor.insertText(text)
        if settle { self.settle() }
        return field.stringValue == text || editor.string == text
    }

    func glyphRegion(for field: NSTextField) -> CGRect? {
        guard let font = field.font else { return nil }
        let rect = field.convert(field.bounds, to: view)
        let y = view.isFlipped ? rect.minY : view.bounds.height - rect.maxY
        let sample = field.stringValue.isEmpty ?
            (field.placeholderString ?? field.placeholderAttributedString?.string ?? "") : field.stringValue
        let textWidth = (sample as NSString).size(withAttributes: [.font: font]).width
        // The fixed crop omits the caret and the surrounding control chrome.
        let width = min(textWidth, rect.width, 180) - 8
        guard width > 0 else { return nil }
        return CGRect(x: rect.minX + 4, y: y - 3, width: width, height: rect.height + 6)
    }

    func textInk(in region: CGRect) -> (origin: CGPoint, tolerance: CGFloat)? {
        guard let image = renderedHost() else { return nil }
        let sx = CGFloat(image.pixelsWide) / view.bounds.width
        let sy = CGFloat(image.pixelsHigh) / view.bounds.height
        let left = max(0, Int(floor(region.minX * sx)))
        let right = min(image.pixelsWide, Int(ceil(region.maxX * sx)))
        let top = max(0, Int(floor(region.minY * sy)))
        let bottom = min(image.pixelsHigh, Int(ceil(region.maxY * sy)))
        guard left < right, top < bottom else { return nil }
        var minX = right, minY = bottom
        for y in top..<bottom {
            for x in left..<right {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      color.alphaComponent > 0.8,
                      max(color.redComponent, color.greenComponent, color.blueComponent) < 0.74 else { continue }
                minX = min(minX, x)
                minY = min(minY, y)
            }
        }
        guard minX < right, minY < bottom else { return nil }
        return (CGPoint(x: CGFloat(minX) / sx, y: CGFloat(minY) / sy), min(0.5, 1 / max(sx, sy)))
    }

    func savePNG(to url: URL) throws {
        settle()
        guard let image = renderedHost(), let data = image.representation(using: .png, properties: [:]) else {
            throw PisaError.message("Не удалось создать изображение интерфейса")
        }
        try data.write(to: url, options: .atomic)
    }

    // Read only pixels from the synthetic host, in memory. No desktop capture.
    private func renderedHost() -> NSBitmapImageRep? {
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: image)
        return image
    }

    func snapshotBitmap() -> NSBitmapImageRep? {
        settle()
        return renderedHost()
    }

    func containsColor(_ expected: Color.Resolved, in region: CGRect) -> Bool {
        guard let bitmap = snapshotBitmap() else { return false }
        let visible = region.intersection(bounds)
        guard !visible.isEmpty else { return false }
        for y in stride(from: visible.minY, to: visible.maxY, by: 2) {
            for x in stride(from: visible.minX, to: visible.maxX, by: 2) {
                guard let pixel = pixelColor(at: CGPoint(x: x, y: y), in: bitmap) else { continue }
                if max(abs(pixel.redComponent - CGFloat(expected.red)),
                       abs(pixel.greenComponent - CGFloat(expected.green)),
                       abs(pixel.blueComponent - CGFloat(expected.blue))) < 0.04 {
                    return true
                }
            }
        }
        return false
    }

    func pixelColor(at point: CGPoint, in image: NSBitmapImageRep) -> NSColor? {
        Self.pixelColor(at: point, in: image, bounds: bounds)
    }

    func isPaperColor(in region: CGRect, of image: NSBitmapImageRep) -> Bool {
        Self.isPaperColor(in: region, of: image, bounds: bounds)
    }

    static func pixelColor(at point: CGPoint, in image: NSBitmapImageRep, bounds: CGRect) -> NSColor? {
        let sx = CGFloat(image.pixelsWide) / bounds.width
        let sy = CGFloat(image.pixelsHigh) / bounds.height
        let x = min(image.pixelsWide - 1, max(0, Int((point.x * sx).rounded(.down))))
        let y = min(image.pixelsHigh - 1, max(0, Int((point.y * sy).rounded(.down))))
        return image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
    }

    static func isPaperColor(in region: CGRect, of image: NSBitmapImageRep, bounds: CGRect) -> Bool {
        let sx = CGFloat(image.pixelsWide) / bounds.width
        let sy = CGFloat(image.pixelsHigh) / bounds.height
        let left = max(0, Int(ceil(region.minX * sx)))
        let right = min(image.pixelsWide, Int(floor(region.maxX * sx)))
        let top = max(0, Int(ceil(region.minY * sy)))
        let bottom = min(image.pixelsHigh, Int(floor(region.maxY * sy)))
        guard left < right, top < bottom else { return false }
        let stepX = max(1, (right - left) / 16)
        let stepY = max(1, (bottom - top) / 8)
        for y in stride(from: top, to: bottom, by: stepY) {
            for x in stride(from: left, to: right, by: stepX) {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      color.redComponent > 0.99,
                      color.greenComponent > 0.99,
                      color.blueComponent > 0.99 else {
                    return false
                }
            }
        }
        return true
    }

    static func exteriorChanges(
        between before: NSBitmapImageRep,
        and after: NSBitmapImageRep,
        around frame: CGRect,
        bounds: CGRect
    ) -> Int {
        let sx = CGFloat(before.pixelsWide) / bounds.width
        let sy = CGFloat(before.pixelsHigh) / bounds.height
        let region = frame.insetBy(dx: -7, dy: -7)
        var changes = 0
        for y in max(0, Int(region.minY * sy))..<min(before.pixelsHigh, Int(region.maxY * sy)) {
            for x in max(0, Int(region.minX * sx))..<min(before.pixelsWide, Int(region.maxX * sx)) {
                let point = CGPoint(x: (CGFloat(x) + 0.5) / sx, y: (CGFloat(y) + 0.5) / sy)
                guard !frame.insetBy(dx: -0.6, dy: -0.6).contains(point),
                      let a = before.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      let b = after.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if max(abs(a.redComponent - b.redComponent),
                       abs(a.greenComponent - b.greenComponent),
                       abs(a.blueComponent - b.blueComponent)) > 0.05 {
                    changes += 1
                }
            }
        }
        return changes
    }

    func savedAudioInkOffset(toggle: CGRect, label: CGRect) -> CGFloat? {
        guard let image = renderedHost() else { return nil }
        let sx = CGFloat(image.pixelsWide) / bounds.width
        let sy = CGFloat(image.pixelsHigh) / bounds.height

        func inkCenter(in rect: CGRect) -> CGFloat? {
            let left = max(0, Int(floor(rect.minX * sx)))
            let right = min(image.pixelsWide, Int(ceil(rect.maxX * sx)))
            let top = max(0, Int(floor(rect.minY * sy)))
            let bottom = min(image.pixelsHigh, Int(ceil(rect.maxY * sy)))
            guard left < right, top < bottom else { return nil }
            var totalY = 0
            var count = 0
            for y in top..<bottom {
                for x in left..<right {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          color.greenComponent - color.redComponent > 0.12,
                          color.greenComponent - color.blueComponent > 0.10 else { continue }
                    totalY += y
                    count += 1
                }
            }
            return count > 0 ? CGFloat(totalY) / CGFloat(count) / sy : nil
        }

        let chevron = CGRect(x: label.maxX, y: toggle.minY, width: toggle.maxX - label.maxX, height: toggle.height)
        guard let labelCenter = inkCenter(in: label), let chevronCenter = inkCenter(in: chevron) else { return nil }
        return chevronCenter - labelCenter
    }

    func hasYellowHighlight(in frame: CGRect) -> Bool {
        guard let image = renderedHost() else { return false }
        let scale = CGFloat(image.pixelsWide) / view.bounds.width
        let x = Int(frame.minX * scale)..<min(image.pixelsWide, Int(frame.maxX * scale))
        let y = Int(frame.minY * scale)..<min(image.pixelsHigh, Int(frame.maxY * scale))
        var yellowPixels = 0
        for row in y {
            for column in x {
                guard let color = image.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { continue }
                if color.redComponent > 0.90, color.greenComponent > 0.78, color.greenComponent < 0.97,
                   color.blueComponent < 0.65 {
                    yellowPixels += 1
                    if yellowPixels >= 12 { return true }
                }
            }
        }
        return false
    }
}

private func writeSyntheticAudio(to url: URL, durationSeconds: Double) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let sampleRate: Double = 16_000
    let frameCount = AVAudioFrameCount((durationSeconds * sampleRate).rounded())
    guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
          let samples = buffer.floatChannelData?[0] else {
        throw PisaError.message("Could not create the synthetic audio fixture")
    }
    buffer.frameLength = frameCount
    samples.initialize(repeating: 0.05, count: Int(frameCount))
    let writer = try AVAudioFile(forWriting: url, settings: format.settings)
    try writer.write(from: buffer)
    writer.close()
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
