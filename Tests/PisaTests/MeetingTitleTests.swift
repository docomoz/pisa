import AppKit
import SwiftUI
import MLX

@MainActor
enum MeetingTitleTests {
    private static func argument(_ flag: String) -> String? {
        guard let index = CommandLine.arguments.firstIndex(of: flag), CommandLine.arguments.indices.contains(index + 1) else { return nil }
        return CommandLine.arguments[index + 1]
    }
    static func smoke() async throws {
        guard let path = argument("--title-model-directory") else { throw PisaError.message("Provide the local title model directory") }
        let root = URL(fileURLWithPath: path).deletingLastPathComponent()
        let model = MeetingTitleModel()
        let texts = [
            "Сегодня обсуждаем запуск нового поиска в приложении. Исправили ошибки поиска организаций и подсказок. Анна завершит тесты, Борис проверит аналитику. Договорились выпустить новый поиск в декабре.",
            "We reviewed the marketing budget for next quarter. The advertising budget will increase by twenty percent. We agreed to spend more on search ads and reduce spending on social media campaigns.",
            Array(repeating: "Обсуждаем запуск нового поиска. Нужно исправить ошибки поиска организаций, проверить качество подсказок и метрики. Перед запуском поиска проверим поиск по адресу и названию, соберём обратную связь от пользователей.", count: 40).joined(separator: " ") + " Решили перенести запуск поиска на декабрь."
        ]
        for (index, text) in texts.enumerated() {
            let segment = TranscriptSegment(start: 0, end: 60, speaker: index == 1 ? "Alice" : "Анна", text: text)
            let title = try await model.title(for: [segment], root: root) { _ in }
            guard let title, title.localizedCaseInsensitiveContains(index == 1 ? "budget" : "поиск") else {
                throw PisaError.message("Missing expected topic in title: \(title ?? "nil")")
            }
            print("TITLE_MODEL_SAMPLE", index, title)
        }
        let previousCacheLimit = Memory.cacheLimit
        let cancellation = TitleCancellationTrigger()
        let cancelled = Task {
            try await model.title(for: [.init(start: 0, end: 60, speaker: "Анна", text: texts[2])], root: root) { phase in
                if phase == "Кратко пересказываю встречу" { await cancellation.schedule() }
            }
        }
        await cancellation.track(cancelled)
        do { _ = try await cancelled.value; throw PisaError.message("Title generation ignored cancellation") }
        catch is CancellationError {}
        guard Memory.cacheLimit == previousCacheLimit else { throw PisaError.message("Title cancellation did not restore memory policy") }
        let resumed = try await model.title(for: [.init(start: 0, end: 60, speaker: "Анна", text: texts[0])], root: root) { _ in }
        guard resumed?.localizedCaseInsensitiveContains("поиск") == true else { throw PisaError.message("Title model did not recover after cancellation") }
        print("TITLE_INFERENCE_SMOKE_OK russian english long_transcript cancellation recovery memory_policy")
    }
    private static func linkModel(from directory: URL, into root: URL) throws {
        let modelRoot = root.appendingPathComponent("Models").appendingPathComponent(MeetingTitleModel.directoryName)
        try FileManager.default.createDirectory(at: modelRoot, withIntermediateDirectories: true)
        for name in ["config.json", "model.safetensors", "tokenizer.json", "tokenizer_config.json", "chat_template.jinja"] {
            let target = modelRoot.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.linkItem(at: directory.appendingPathComponent(name), to: target)
            }
        }
    }

    static func run() async throws {
        func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
            guard try value() else { throw PisaError.message(message) }
        }
        guard let path = argument("--title-model-directory") else { throw PisaError.message("Provide the local title model directory") }
        let root = argument("--title-fixture-root").map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Titles-" + UUID().uuidString)
        let keep = argument("--title-fixture-root") != nil
        defer { if !keep { try? FileManager.default.removeItem(at: root) } }
        let state = AppState(rootURL: root)
        try linkModel(from: URL(fileURLWithPath: path), into: root)
        func fixture(_ text: [String]) -> Meeting {
            var meeting = Meeting(title: "", source: "Аудиофайл")
            meeting.title = meeting.defaultTitle; meeting.automaticTitle = meeting.title
            meeting.status = .ready
            meeting.segments = text.enumerated().map { .init(start: Double($0.offset * 20), end: Double($0.offset * 20 + 18), speaker: $0.offset.isMultiple(of: 2) ? "Анна" : "Борис", text: $0.element) }
            meeting.duration = Double(text.count * 20)
            return meeting
        }
        let russian = fixture([
            "Сегодня обсуждаем запуск нового поиска в приложении. Проверили качество поиска организаций и исправили ошибки в подсказках.",
            "Для запуска поиска осталось завершить тестирование на небольшой группе пользователей. Анна отвечает за тесты, Борис за аналитику.",
            "Договорились выпустить новый поиск в декабре. До пятницы проверим метрики, после запуска сравним успешность поиска с прежней версией."
        ])
        state.update(russian)
        await state.nameCompletedMeeting(russian.id)
        let named = try state.library.read(russian.id)
        try check(named.titleOrigin == .generated && named.title.localizedCaseInsensitiveContains("поиск"), "Russian topic missing: \(named.title); \(state.message ?? "")")
        try check(named.status == .ready && named.segments == russian.segments, "Naming changed transcript")
        print("TITLE_RUSSIAN", named.title)

        var english = fixture(["We reviewed the marketing budget for next quarter. The advertising budget will increase by twenty percent. We agreed to spend more on search ads and reduce spending on social media campaigns."])
        english.segments[0].speaker = "Alice"
        state.update(english); await state.nameCompletedMeeting(english.id)
        let englishNamed = try state.library.read(english.id)
        try check(englishNamed.titleOrigin == .generated && englishNamed.title.localizedCaseInsensitiveContains("budget"), "English topic missing: \(englishNamed.title)")
        print("TITLE_ENGLISH", englishNamed.title)

        let long = fixture((0..<36).map { index in
            index == 35 ? "В итоге решили перенести запуск поиска на декабрь, сначала исправить ошибки и проверить метрики. Ответственные за запуск поиска — Анна и Борис." : "Обсуждаем запуск нового поиска. Проверяем качество поиска организаций, подсказки и метрики успешности. В тестовой группе ещё встречаются ошибки. Нужно проверить сценарии поиска по адресу и по названию, собрать обратную связь и исправить найденные проблемы перед запуском."
        })
        state.update(long); await state.nameCompletedMeeting(long.id)
        let longNamed = try state.library.read(long.id)
        try check(longNamed.titleOrigin == .generated && longNamed.title.localizedCaseInsensitiveContains("поиск"), "Long transcript topic missing: \(longNamed.title)")
        print("TITLE_LONG", longNamed.title)

        state.rename(named, to: "Мой обзор запуска")
        await state.nameCompletedMeeting(named.id)
        let reopened = AppState(rootURL: root)
        try check(reopened.meetings.first(where: { $0.id == named.id })?.title == "Мой обзор запуска", "Manual title changed on restart")
        try check(reopened.meetings.first(where: { $0.id == english.id })?.title == englishNamed.title, "Generated title changed on restart")
        state.search = "Мой обзор запуска"
        for _ in 0..<500 {
            if !state.searchInProgress { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try check(!state.searchInProgress, "Search did not finish")
        try check(state.filtered.contains(where: { $0.id == named.id }) && !state.filtered.contains(where: { $0.id == english.id || $0.id == long.id }), "Search did not use title")
        let exports = root.appendingPathComponent("Exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        let exported = try MarkdownExporter.export(longNamed, to: exports)
        try check(try String(contentsOf: exported, encoding: .utf8).contains("# " + longNamed.title), "Export title missing")

        let failingRoot = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Title-Failure-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: failingRoot) }
        let failing = AppState(rootURL: failingRoot)
        try Data("blocked".utf8).write(to: failingRoot.appendingPathComponent("Models"))
        let failed = fixture(["Обсудили запуск нового поиска."])
        failing.update(failed); await failing.nameCompletedMeeting(failed.id)
        try check(try failing.library.read(failed.id) == failed, "Title error changed successful transcript")
        try check(failing.message?.hasPrefix("Расшифровка сохранена.") == true, "Missing recoverable title error")
        print("MEETING_TITLES_TEST_OK local_inference russian english full_transcript manual_rename restart search export failure_preserves_transcript")
    }

    static func preview() throws {
        guard let path = argument("--title-fixture-root") else { throw PisaError.message("Provide the disposable fixture root") }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let state = AppState(rootURL: URL(fileURLWithPath: path))
        state.modelSetup.phase = .ready
        state.select(state.meetings.first(where: { $0.titleOrigin == .generated })?.id)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Pisa · Названия встреч"
        window.contentView = NSHostingView(rootView: MainView().environmentObject(state).preferredColorScheme(.light).environment(\.locale, Locale(identifier: "ru_RU")))
        window.center(); window.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true)
        withExtendedLifetime((state, window)) { app.run() }
    }

    static func backgroundNamingLifecycle() async throws {
        func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
            guard try value() else { throw PisaError.message(message) }
        }
        func waitUntil(timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool) async throws {
            let deadline = ContinuousClock.now + timeout
            while !condition() {
                guard ContinuousClock.now < deadline else {
                    throw PisaError.message("Timed out waiting for background title condition")
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        func fixture(_ text: String) -> Meeting {
            var meeting = Meeting(title: "", source: "Аудиофайл")
            meeting.title = meeting.defaultTitle
            meeting.automaticTitle = meeting.title
            meeting.status = .ready
            meeting.duration = 60
            meeting.segments = [.init(start: 0, end: 15, speaker: "Анна", text: text)]
            return meeting
        }
        func exportedMarkdowns(in folder: URL) throws -> [String] {
            let paths = try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }
            return try paths.map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Title-Background-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let exports = root.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)

        let state = AppState(rootURL: root)
        try state.setExportFolder(exports)

        let gate = TitleOverrideGate()
        var generatedSegmentTexts: [UUID: [[String]]] = [:]
        state.titleGeneratorOverride = { id, segments in
            generatedSegmentTexts[id, default: []].append(segments.map(\.text))
            return try await gate.generate(id: id)
        }

        // 1. Negative control: while processingID == meeting.id, modification and sharing are blocked.
        let m1 = fixture("Сегодня обсуждаем запуск нового поиска в приложении и проверяем метрики.")
        state.update(m1)
        state.processingID = m1.id
        try check(!state.canModify(m1), "Negative control failed: canModify should be false while processingID == m1.id")
        try check(!MeetingActionSet(state: state, meeting: m1).canShare, "Negative control failed: canShare should be false while processingID == m1.id")
        state.processingID = nil

        state.setAudioExportingForTest(m1.id, active: true)
        try check(!state.canModify(m1), "canModify should be false while audio export is active")
        try check(!state.canTrash(m1), "canTrash should be false while audio export is active")
        try check(!state.canExport(m1), "canExport should be false while audio export is active")
        state.setAudioExportingForTest(m1.id, active: false)

        state.setVoiceAssignmentRequestForTest(m1.id, active: true)
        try check(!state.canModify(m1), "canModify should be false while voice assignment is active")
        try check(!state.canTrash(m1), "canTrash should be false while voice assignment is active")
        try check(state.canModify(m1, allowActiveVoiceAssignment: true), "assignVoice's own in-flight check should allow active voice assignment")
        state.setVoiceAssignmentRequestForTest(m1.id, active: false)

        // 2. Background naming leaves the meeting fully interactive and re-exports once named.
        let initialExports = try exportedMarkdowns(in: exports)
        try check(initialExports.count == 1 && initialExports[0].contains("# " + m1.title), "Initial export missing before background naming")

        state.enqueueTitleGenerationForTest(m1.id)
        await gate.waitUntilStarted(m1.id)

        let presentation = MeetingPresentation(
            meeting: m1,
            recordingID: state.recordingMeetingID,
            savingID: state.savingMeetingID,
            processingID: state.processingID,
            isQueued: state.isQueued(m1.id)
        )
        try check(state.processingID == nil, "processingID must be nil during background naming")
        try check(state.titleGenerationMeetingID == m1.id, "titleGenerationMeetingID was not set to active meeting")
        try check(state.canModify(m1), "canModify was blocked during background naming")
        try check(state.canReviewTerms(m1), "canReviewTerms was blocked during background naming")
        try check(state.canExport(m1), "canExport was blocked during background naming")
        try check(MeetingActionSet(state: state, meeting: m1).canShare, "Share action was blocked during background naming")
        try check(presentation.showsTranscriptTools, "Transcript tools were hidden during background naming")

        let folderID = state.saveFolder("Проекты")!
        state.move(m1, to: folderID)
        try check(try state.library.read(m1.id).folderID == folderID, "Move failed during background naming")

        gate.finish(m1.id, result: .success("Итоги запуска поиска"))
        try await waitUntil { !state.isTitleGenerationActiveForTest && state.titleGenerationMeetingID == nil }
        let named = try state.library.read(m1.id)
        try check(named.titleOrigin == .generated && named.title == "Итоги запуска поиска", "Generated title was not applied: \(named.title)")
        try check(named.folderID == folderID, "Folder move during background naming was lost")
        let updatedExports = try exportedMarkdowns(in: exports)
        try check(updatedExports.count == 1 && updatedExports[0].contains("# Итоги запуска поиска"), "Generated title was not re-exported")

        // Editing transcript text on the active meeting works immediately without waiting for naming,
        // and triggers a fresh title generation for the updated text.
        let mEdit = fixture("Черновой текст реплики до правки.")
        state.update(mEdit)
        state.enqueueTitleGenerationForTest(mEdit.id)
        await gate.waitUntilStarted(mEdit.id)
        state.editSegmentText("Отредактированный текст реплики.", from: mEdit.segments[0], meetingID: mEdit.id)
        try check(try state.library.read(mEdit.id).segments[0].text == "Отредактированный текст реплики.", "editSegmentText was blocked during background naming")
        gate.finish(mEdit.id, result: .success("Название по старому тексту"))
        await gate.waitUntilStarted(mEdit.id)
        try check(gate.startedCount(for: mEdit.id) == 2, "Editing segment text during background naming did not re-enqueue title generation")
        gate.finish(mEdit.id, result: .success("Название по новому тексту"))
        try await waitUntil { !state.isTitleGenerationActiveForTest && state.titleGenerationMeetingID == nil }
        let editedNamed = try state.library.read(mEdit.id)
        try check(editedNamed.segments[0].text == "Отредактированный текст реплики.", "Background naming overwrote edited segment text")
        try check(editedNamed.title == "Название по новому тексту" && editedNamed.titleOrigin == .generated,
                  "Re-enqueued title generation did not apply updated title: \(editedNamed.title)")
        try check(generatedSegmentTexts[mEdit.id] == [["Черновой текст реплики до правки."], ["Отредактированный текст реплики."]],
                  "Title generation did not receive updated segment texts")

        let mTerms = fixture("Обсудили запуск ЛПД на встрече.")
        state.update(mTerms)
        state.enqueueTitleGenerationForTest(mTerms.id)
        await gate.waitUntilStarted(mTerms.id)
        let termOccurrences = TranscriptTerms.matches("ЛПД", in: mTerms.segments, vocabulary: state.preferences.vocabulary)
        try state.replaceTerms(termOccurrences, with: "ЛПР", meetingID: mTerms.id)
        gate.finish(mTerms.id, result: .success("Заголовок со старым термином"))
        await gate.waitUntilStarted(mTerms.id)
        try check(gate.startedCount(for: mTerms.id) == 2, "Replacing terms during background naming did not re-enqueue title generation")
        gate.finish(mTerms.id, result: .success("Заголовок по ЛПР"))
        try await waitUntil { !state.isTitleGenerationActiveForTest && state.titleGenerationMeetingID == nil }
        let termsNamed = try state.library.read(mTerms.id)
        try check(termsNamed.title == "Заголовок по ЛПР" && termsNamed.titleOrigin == .generated,
                  "Term replacement did not trigger updated title: \(termsNamed.title)")
        try check(generatedSegmentTexts[mTerms.id] == [["Обсудили запуск ЛПД на встрече."], ["Обсудили запуск ЛПР на встрече."]],
                  "Term replacement re-queue used stale text")

        let mUnchanged = fixture("Стабильная реплика без изменений.")
        state.update(mUnchanged)
        state.enqueueTitleGenerationForTest(mUnchanged.id)
        await gate.waitUntilStarted(mUnchanged.id)
        gate.finish(mUnchanged.id, result: .success(nil))
        try await waitUntil { !state.isTitleGenerationActiveForTest && state.titleGenerationMeetingID == nil }
        try check(gate.startedCount(for: mUnchanged.id) == 1, "Unchanged meeting re-queued after nil title")

        // 3. Manual rename during active titleGenerationTask cancels naming and keeps the manual title.
        let m2 = fixture("Обсудили квартальный план и сроки релиза.")
        state.update(m2)
        state.enqueueTitleGenerationForTest(m2.id)
        await gate.waitUntilStarted(m2.id)
        state.rename(m2, to: "Ручное название")
        await gate.waitUntilCancelled(m2.id)
        try await waitUntil { !state.isTitleGenerationActiveForTest && state.titleGenerationMeetingID == nil }
        let renamed = try state.library.read(m2.id)
        try check(renamed.title == "Ручное название" && renamed.titleOrigin == .custom, "Manual rename did not persist")
        try check(!state.pendingTitleIDsForTest.contains(m2.id), "Manual rename left meeting in pendingTitleIDs")
        try check(state.message == nil, "Unexpected error on manual rename cancellation: \(state.message ?? "")")

        // 4. Trashing during active titleGenerationTask cancels naming and does not apply a title.
        let m3 = fixture("Лишняя запись, которую пользователь удаляет во время генерации.")
        state.update(m3)
        state.enqueueTitleGenerationForTest(m3.id)
        await gate.waitUntilStarted(m3.id)
        state.trash(m3)
        await gate.waitUntilCancelled(m3.id)
        try await waitUntil { !state.isTitleGenerationActiveForTest && state.titleGenerationMeetingID == nil }
        let trashed = try state.library.read(m3.id)
        try check(trashed.deletedAt != nil, "Meeting was not trashed")
        try check(trashed.titleOrigin == nil && trashed.title == m3.defaultTitle, "Trashed meeting received a generated title")
        try check(!state.pendingTitleIDsForTest.contains(m3.id), "Trashed meeting remained in pendingTitleIDs")
        try check(state.message == nil, "Unexpected error on trash cancellation: \(state.message ?? "")")

        // 5. Starting next MLX work cancels active title generation, waits for completion, and requeues the ID.
        let m4 = fixture("Встреча для проверки строгой сериализации с MLX.")
        state.update(m4)
        gate.deferCompletionOnCancel(for: m4.id)
        state.enqueueTitleGenerationForTest(m4.id)
        await gate.waitUntilStarted(m4.id)

        var waitCompleted = false
        let waitTask = Task { @MainActor in
            await state.cancelTitleGenerationAndWaitForTest(requeue: true)
            waitCompleted = true
        }
        await gate.waitUntilCancelled(m4.id)
        try await Task.sleep(for: .milliseconds(30))
        try check(!waitCompleted, "cancelTitleGenerationAndWait returned before active title task finished")
        try check(state.pendingTitleIDsForTest == [m4.id], "Requeued meeting ID missing from pendingTitleIDs")

        gate.finish(m4.id, result: .failure(CancellationError()))
        await waitTask.value
        try check(waitCompleted, "cancelTitleGenerationAndWait did not complete after task exited")
        try check(!state.isTitleGenerationActiveForTest && state.titleGenerationMeetingID == nil, "titleGenerationTask/ID not cleared after cancellation")
        try check(state.pendingTitleIDsForTest == [m4.id], "pendingTitleIDs did not preserve requeued ID")
        try check(state.message == nil, "Cancellation showed an error alert: \(state.message ?? "")")

        // Entering demo mode requeues and cancels; exiting demo mode resumes pending title generation.
        state.enqueueTitleGenerationForTest(m4.id)
        await gate.waitUntilStarted(m4.id)
        state.showDemo()
        try check(state.demo, "Failed to enter demo mode")
        await gate.waitUntilCancelled(m4.id)
        try await waitUntil { !state.isTitleGenerationActiveForTest && state.titleGenerationMeetingID == nil }
        try check(state.pendingTitleIDsForTest == [m4.id], "Demo mode did not requeue interrupted title")
        state.showDemo()
        try check(!state.demo, "Failed to exit demo mode")
        try await waitUntil { gate.startedCount(for: m4.id) == 3 }
        gate.finish(m4.id, result: .success("Сериализация MLX проверена"))
        try await waitUntil { !state.isTitleGenerationActiveForTest && state.titleGenerationMeetingID == nil }
        let resumed = try state.library.read(m4.id)
        try check(resumed.titleOrigin == .generated && resumed.title == "Сериализация MLX проверена", "Requeued title was not generated after resuming")

        // 6. Audio archiving waits for titleGenerationTask to finish and starts automatically afterward.
        var m5 = fixture("Проверяем порядок фонового названия и архивации аудио.")
        m5.audioArchive = .pending
        state.update(m5)
        state.enqueueTitleGenerationForTest(m5.id)
        await gate.waitUntilStarted(m5.id)
        state.triggerAudioArchiveForTest()
        try await Task.sleep(for: .milliseconds(50))
        try check(state.isTitleGenerationActiveForTest, "titleGenerationTask should remain active")
        try check(!state.isAudioArchiveActiveForTest, "audioArchiveTask started while titleGenerationTask was active")
        try check(try state.library.read(m5.id).audioArchive == .pending, "audioArchive progressed while titleGenerationTask was active")

        gate.finish(m5.id, result: .success("Порядок фоновых задач"))
        try await waitUntil {
            !state.isTitleGenerationActiveForTest
                && !state.isAudioArchiveActiveForTest
                && (try? state.library.read(m5.id).audioArchive) == .complete
        }
        let archived = try state.library.read(m5.id)
        try check(archived.title == "Порядок фоновых задач", "Generated title was not applied before audio archiving: \(archived.title)")
        try check(archived.audioArchive == .complete, "audioArchive did not complete automatically after title generation finished")

        // 7. Restarting AppState recovers pending automatic titles in freshness order and survives corrupt preferences/folders.
        let restartRoot = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Title-Restart-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: restartRoot) }
        let restartLibrary = try MeetingLibrary(root: restartRoot)

        var pendingOld = fixture("Старая встреча без сгенерированного названия.")
        pendingOld.date = Date(timeIntervalSince1970: 1_700_000_100)
        var pendingNew = fixture("Свежая встреча без сгенерированного названия.")
        pendingNew.date = Date(timeIntervalSince1970: 1_700_000_200)
        var alreadyGenerated = fixture("Встреча уже получила сгенерированное название.")
        alreadyGenerated.date = Date(timeIntervalSince1970: 1_700_000_300)
        _ = alreadyGenerated.applyGeneratedTitle("Готовое название")
        var manualTitle = fixture("Встреча с ручным названием.")
        manualTitle.date = Date(timeIntervalSince1970: 1_700_000_400)
        _ = manualTitle.rename(to: "Ручное название до перезапуска")
        var trashedPending = fixture("Удалённая встреча не должна получать название.")
        trashedPending.date = Date(timeIntervalSince1970: 1_700_000_500)
        trashedPending.deletedAt = Date()
        var interruptedProcessing = fixture("Прерванная обработка сбрасывается при старте.")
        interruptedProcessing.date = Date(timeIntervalSince1970: 1_700_000_050)
        interruptedProcessing.status = .processing

        for item in [pendingOld, pendingNew, alreadyGenerated, manualTitle, trashedPending, interruptedProcessing] {
            try restartLibrary.save(item)
        }
        try Data("{corrupt".utf8).write(to: restartRoot.appendingPathComponent("preferences.json"))
        let validFolderID = UUID()
        let partialFoldersJSON = """
        [
            { "id": "\(validFolderID.uuidString)", "name": "Рабочие" },
            { "id": "broken-uuid", "name": "Сломанная" }
        ]
        """
        try Data(partialFoldersJSON.utf8).write(to: restartRoot.appendingPathComponent("folders.json"))

        let restartGate = TitleOverrideGate()
        let restarted = AppState(rootURL: restartRoot)
        restarted.titleGeneratorOverride = { id, _ in
            try await restartGate.generate(id: id)
        }
        try check(restarted.message != nil, "Corrupt preferences.json did not surface init warning")
        try check(restarted.folders.map(\.name) == ["Рабочие"], "Corrupt folder entry was not isolated during AppState.init")
        try check(restarted.meetings.count == 6, "Corrupt preferences/folders broke loading meetings in AppState.init")
        try check(restarted.meetings.first(where: { $0.id == interruptedProcessing.id })?.status == .failed,
                  "Interrupted .processing meeting was not reset to .failed despite corrupt preferences")
        try check(restarted.titleGenerationMeetingID == pendingNew.id && restarted.pendingTitleIDsForTest == [pendingOld.id],
                  "Restart did not queue pending ready meetings in freshness order")

        restarted.search = "Свежая"
        try await waitUntil { !restarted.searchInProgress }
        try check(restarted.filtered.contains(where: { $0.id == pendingNew.id }),
                  "Search index was not populated when preferences/folders had errors")

        await restartGate.waitUntilStarted(pendingNew.id)
        restartGate.finish(pendingNew.id, result: .success("Свежая встреча после рестарта"))
        await restartGate.waitUntilStarted(pendingOld.id)
        restartGate.finish(pendingOld.id, result: .success("Старая встреча после рестарта"))
        try await waitUntil { !restarted.isTitleGenerationActiveForTest && restarted.titleGenerationMeetingID == nil }

        try check(try restarted.library.read(pendingNew.id).title == "Свежая встреча после рестарта",
                  "Restarted newest meeting did not receive generated title")
        try check(try restarted.library.read(pendingOld.id).title == "Старая встреча после рестарта",
                  "Restarted older meeting did not receive generated title")
        try check(try restarted.library.read(alreadyGenerated.id).title == "Готовое название",
                  "Already generated title was overwritten on restart")
        try check(try restarted.library.read(manualTitle.id).title == "Ручное название до перезапуска",
                  "Manual title was overwritten on restart")
        try check(try restarted.library.read(trashedPending.id).titleOrigin == nil,
                  "Trashed meeting received a title on restart")
        try check(restartGate.startedCount(for: alreadyGenerated.id) == 0
                  && restartGate.startedCount(for: manualTitle.id) == 0
                  && restartGate.startedCount(for: trashedPending.id) == 0,
                  "Unexpected title generation ran for already-named, manual, or trashed meetings")

        try Data("{corrupt".utf8).write(to: restartRoot.appendingPathComponent("folders.json"))
        let corruptFoldersState = AppState(rootURL: restartRoot)
        try check(corruptFoldersState.meetings.count == 6 && corruptFoldersState.folders.isEmpty && corruptFoldersState.message != nil,
                  "Top-level corrupt folders.json broke loading meetings in AppState.init")
        try check(!corruptFoldersState.isTitleGenerationActiveForTest,
                  "Unexpected title generation started after all ready meetings were named")

        try duplicateSegmentIDsAndStaleEditGuard()
    }

    static func duplicateSegmentIDsAndStaleEditGuard() throws {
        func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
            guard try value() else { throw PisaError.message(message) }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Edit-Segment-Guard-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)

        let duplicateID = UUID()
        var first = TranscriptSegment(start: 0, end: 4, speaker: "Я", text: "Первая реплика")
        first.id = duplicateID
        first.audioFile = "track-mic.caf"
        var second = TranscriptSegment(start: 5, end: 9, speaker: "Я", text: "Вторая реплика")
        second.id = duplicateID
        second.audioFile = "track-mic.caf"

        var meeting = Meeting(title: "Встреча с дубликатом ID", source: "Аудиофайл")
        meeting.status = .ready
        meeting.audioFiles = ["track-mic.caf"]
        meeting.segments = [first, second]
        state.update(meeting)

        var missingAudioCopy = meeting
        missingAudioCopy.segments[0].audioFile = nil
        missingAudioCopy.segments[1].audioFile = nil
        try check(state.update(missingAudioCopy), "update failed when state.meetings contained duplicate segment IDs")
        let updatedSegments = state.meetings.first(where: { $0.id == meeting.id })?.segments ?? []
        try check(updatedSegments.count == 2 && updatedSegments.allSatisfy { $0.audioFile == "track-mic.caf" },
                  "preservingAudioFiles did not retain audioFile when duplicate segment IDs were present")

        try check(state.editSegmentText("Обновлённая первая реплика", from: first, meetingID: meeting.id),
                  "editSegmentText failed on meeting with duplicate segment IDs")
        try check(try state.library.read(meeting.id).segments[0].text == "Обновлённая первая реплика",
                  "editSegmentText did not persist updated text")

        let staleResult = state.editSegmentText("Устаревшая перезапись", from: first, meetingID: meeting.id)
        try check(!staleResult, "editSegmentText returned true when original.text no longer matched")
        try check(try state.library.read(meeting.id).segments[0].text == "Обновлённая первая реплика",
                  "Stale editSegmentText overwrote current segment text")

        var uniqueMeeting = Meeting(title: "Встреча без дубликатов", source: "Аудиофайл")
        uniqueMeeting.status = .ready
        let originalUnique = TranscriptSegment(start: 0, end: 3, speaker: "Я", text: "Исходный текст")
        var currentUnique = originalUnique
        currentUnique.text = "Актуальный текст"
        uniqueMeeting.segments = [currentUnique]
        state.update(uniqueMeeting)
        let uniqueStaleResult = state.editSegmentText("Поздняя правка", from: originalUnique, meetingID: uniqueMeeting.id)
        try check(!uniqueStaleResult, "Stale editSegmentText returned true on unique segment")
        try check(try state.library.read(uniqueMeeting.id).segments[0].text == "Актуальный текст",
                  "Stale editSegmentText overwrote unique segment text")
    }
}

@MainActor
private final class TitleOverrideGate {
    private var startWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var cancelWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var releaseWaiters: [UUID: CheckedContinuation<String?, Error>] = [:]
    private var deferredCancelIDs: Set<UUID> = []
    private var startedCounts: [UUID: Int] = [:]
    private var cancelledIDs: Set<UUID> = []

    func deferCompletionOnCancel(for id: UUID) {
        deferredCancelIDs.insert(id)
    }

    func startedCount(for id: UUID) -> Int {
        startedCounts[id] ?? 0
    }

    func waitUntilStarted(_ id: UUID) async {
        if (startedCounts[id] ?? 0) > 0, releaseWaiters[id] != nil { return }
        await withCheckedContinuation { continuation in
            startWaiters[id] = continuation
        }
    }

    func waitUntilCancelled(_ id: UUID) async {
        if cancelledIDs.contains(id) { return }
        await withCheckedContinuation { continuation in
            cancelWaiters[id] = continuation
        }
    }

    func generate(id: UUID) async throws -> String? {
        startedCounts[id, default: 0] += 1
        cancelledIDs.remove(id)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    cancelledIDs.insert(id)
                    startWaiters.removeValue(forKey: id)?.resume()
                    cancelWaiters.removeValue(forKey: id)?.resume()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                releaseWaiters[id] = continuation
                startWaiters.removeValue(forKey: id)?.resume()
            }
        } onCancel: {
            Task { @MainActor in
                self.cancelledIDs.insert(id)
                self.cancelWaiters.removeValue(forKey: id)?.resume()
                if !self.deferredCancelIDs.contains(id) {
                    self.releaseWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
                }
            }
        }
    }

    func finish(_ id: UUID, result: Result<String?, Error>) {
        deferredCancelIDs.remove(id)
        releaseWaiters.removeValue(forKey: id)?.resume(with: result)
    }
}

private actor TitleCancellationTrigger {
    private var task: Task<String?, Error>?
    func track(_ task: Task<String?, Error>) { self.task = task }
    func schedule() {
        Task {
            // The phase fires immediately before respond; let its prefill/generation start.
            try? await Task.sleep(nanoseconds: 150_000_000)
            task?.cancel()
        }
    }
}
