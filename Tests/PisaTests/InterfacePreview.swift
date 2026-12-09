import AppKit
import AVFoundation
import Combine
import SwiftUI

/// Opens the production views with disposable content. Never opens the user's library.
@MainActor
final class InterfacePreview: NSObject {
    private let state: AppState
    private let meeting: Meeting
    private let window: NSWindow
    private let aboutWindow = AboutWindowController()
    private let settingsWindow = SettingsWindowController()

    private init(root: URL) throws {
        state = AppState(rootURL: root)
        try VoiceProfileTests.seed(state, count: 12)
        state.modelSetup.phase = .ready
        var fixture = Meeting(title: "Обсуждение планов и результатов проверки интерфейса", source: "Тестовое аудио")
        fixture.status = .ready
        fixture.duration = 180
        if let example = state.voiceProfiles.first?.examples?.first {
            let file = "preview-mic.caf"
            try FileManager.default.copyItem(at: root.appendingPathComponent("VoiceSamples").appendingPathComponent(example.file), to: state.library.audioURL(file))
            fixture.audioFiles = [file]
        }
        fixture.segments = (0..<20).map { index in
            var segment = TranscriptSegment(start: Double(index * 8), end: Double(index * 8 + 3), speaker: index.isMultiple(of: 2) ? "Анна" : "Борис", text: "На следующей встрече обсудим планы команды и результаты проверки. Посмотрим, как читается длинный текст, где переносятся строки и достаточно ли расстояния между ними. После обсуждения сохраним решения и вернёмся к открытым вопросам.")
            segment.embedding = index.isMultiple(of: 2) ? [1, 0] : [0, 1]
            return segment
        }
        if CommandLine.arguments.contains("--unidentified-speakers-preview") {
            fixture.segments[1].speaker = TranscriptSegment.unidentifiedSpeaker
            var unidentifiedOnly = fixture
            unidentifiedOnly.id = UUID()
            unidentifiedOnly.title = "Встреча без различимых голосов"
            unidentifiedOnly.segments = [fixture.segments[1]]
            state.update(unidentifiedOnly)
        }
        if CommandLine.arguments.contains("--audio-saved-preview") {
            fixture.status = .recorded
            fixture.segments = []
            let mic = "waveform-mic.caf", remote = "waveform-remote.caf"
            try Self.writeAudio(to: state.library.audioURL(mic), duration: 42, frequency: 180)
            try Self.writeAudio(to: state.library.audioURL(remote), duration: 34, frequency: 260)
            fixture.audioFiles = [mic, remote]
            fixture.audioOffsets = [remote: 5]
            fixture.duration = 42
        }
        let recordingPreview = CommandLine.arguments.contains("--recording-transcription-preview")
        let interruptedPreview = CommandLine.arguments.contains("--interrupted-transcription-preview")
        if interruptedPreview {
            let file = "interrupted-preview-mic.caf"
            try Self.writeAudio(to: state.library.audioURL(file), duration: 60, frequency: 180)
            fixture.title = "Встреча с черновиком расшифровки"
            fixture.duration = 60
            fixture.audioFiles = [file]
            fixture.status = .failed
            fixture.error = "Обработка остановлена. Аудио сохранено."
            fixture.liveCommittedUntil = 12
            fixture.segments = Array(fixture.segments.prefix(2))
        } else if recordingPreview {
            fixture.status = .failed
            fixture.liveCommittedUntil = 160
        } else if CommandLine.arguments.contains("--processing-preview") {
            fixture.status = .processing
            if CommandLine.arguments.contains(where: { $0.hasPrefix("--progress-preview=") }) {
                fixture.segments = []
            }
        }
        if CommandLine.arguments.contains("--storage-preview") {
            var older = fixture
            older.id = UUID()
            older.date = Date.now.addingTimeInterval(-20 * 86_400)
            older.title = "Старая встреча с расшифровкой"
            let file = "old-preview-mic.caf"
            try Self.writeAudio(to: state.library.audioURL(file), duration: 30, frequency: 180)
            older.audioFiles = [file]
            state.update(older)
            fixture.date = Date.now.addingTimeInterval(-10 * 86_400)
        }
        if CommandLine.arguments.contains("--library-search-stress-preview") {
            for index in 0..<160 {
                var sample = Meeting(title: "Тестовая встреча \(index + 1)", source: "Тестовое аудио")
                sample.status = .ready
                let speaker = index == 159 ? "Уникальный участник" : "Анна"
                for segment in 0..<200 {
                    let text = index == 159 && segment == 199
                        ? "Ключевая фраза для проверки поиска"
                        : "Обсудили планы команды, результаты и следующие шаги. Проверили детали проекта и договорились продолжить работу."
                    let start = Double(segment * 4)
                    sample.segments.append(TranscriptSegment(start: start, end: start + 3, speaker: speaker, text: text))
                }
                state.update(sample)
            }
        }
        if CommandLine.arguments.contains("--trash-preview") { fixture.deletedAt = Date() }
        meeting = fixture
        state.update(fixture)
        if fixture.deletedAt != nil { state.openFolder(trash: true) }
        state.select(fixture.id)
        if interruptedPreview {
            try Self.prepareModelPath(for: state)
            var batch = fixture
            batch.id = UUID()
            batch.title = "Остановленная обработка аудиофайла"
            batch.segments = []
            batch.liveCommittedUntil = nil
            batch.interruptedBatchProgress = 0.36
            state.update(batch)

            var repeated = batch
            repeated.id = UUID()
            repeated.title = "Остановленная повторная расшифровка"
            repeated.segments = fixture.segments
            state.update(repeated)
            if CommandLine.arguments.contains("--interrupted-reprocessing-preview") { state.select(repeated.id) }

            var earlier = batch
            earlier.id = UUID()
            earlier.title = "Остановка без сохранённого прогресса"
            earlier.interruptedBatchProgress = nil
            state.update(earlier)
        } else if recordingPreview {
            try Self.prepareModelPath(for: state)
            _ = state.saveFolder("Работа")
            var saved = Meeting(title: "Сохранённое аудио", source: state.source)
            saved.audioFiles = fixture.audioFiles
            saved.duration = fixture.duration
            state.update(saved)
            let current = Meeting(title: "Текущая запись", source: state.source)
            state.update(current)
            state.beginRecordingSession(current, automatic: false)
        } else if CommandLine.arguments.contains("--processing-preview") {
            state.processingID = fixture.id
            if let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--progress-preview=") }),
               let fraction = Double(argument.dropFirst("--progress-preview=".count)) {
                state.phase = "Загружаю модель в память"
                state.progress = fraction
            } else {
                state.liveStatus = "Завершаю расшифровку"
            }
        }
        if CommandLine.arguments.contains("--queue-preview") {
            state.processingID = UUID()
            state.enqueue(fixture.id, reprocess: true)
        }
        if CommandLine.arguments.contains("--sidebar-date-preview") {
            try Self.seedSidebarDates(state)
            state.select(fixture.id)
        }
        state.preferences.vocabulary = Array(repeating: "2ГИС, Бронегис, Геопэй, названия проектов для проверки длинного словаря", count: 18).joined(separator: "\n")
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        state.onOpenSettings = { [weak self] section in
            guard let self else { return }
            self.settingsWindow.show(state: self.state, section: section)
        }
        state.onCloseSettings = { [weak self] in
            self?.settingsWindow.close()
        }
        state.onOpenAbout = { [weak self] in
            self?.aboutWindow.show()
        }
        state.onFocusMainWindow = { [weak self] in
            self?.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        window.title = "Pisa · Проверка интерфейса"
        window.minSize = NSSize(width: 980, height: 660)
        let hosting = NSHostingView(rootView: InterfacePreviewRoot(state: state, setup: state.modelSetup)
            .preferredColorScheme(.light).environment(\.locale, Locale(identifier: "ru_RU"))
            .environment(\.appTextScale, CommandLine.arguments.contains("--large-text-preview") ? 1.2 :
                CommandLine.arguments.contains("--medium-text-preview") ? 1.1 :
                CommandLine.arguments.contains("--small-text-preview") ? 0.8 : 1))
        // The review window owns its size, as SwiftUI's Window does in the app.
        // Content switches must not resize it to a view's unconstrained ideal size.
        hosting.sizingOptions = []
        window.contentView = hosting
        let menu = NSMenu()
        let appItem = NSMenuItem(title: "Pisa", action: nil, keyEquivalent: "")
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Завершить просмотр", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let editItem = NSMenuItem(title: "Правка", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Правка")
        editMenu.addItem(withTitle: "Скопировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Выделить всё", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        menu.addItem(editItem)
        let reviewItem = NSMenuItem(title: "Просмотр", action: nil, keyEquivalent: "")
        let reviewMenu = NSMenu()
        for (index, title) in ["Главный экран", "Расшифровка", "Настройки", "Пустой список голосов", "Список голосов", "Первая настройка", "Модели готовы", "Проверка моделей", "Загрузка моделей", "Ошибка загрузки", "Окно 1200 × 800", "Окно 980 × 660"].enumerated() {
            let item = reviewMenu.addItem(withTitle: title, action: #selector(show(_:)), keyEquivalent: "")
            item.target = self; item.tag = index
        }
        reviewItem.submenu = reviewMenu
        menu.addItem(reviewItem)
        NSApp.mainMenu = menu
    }

    private static func seedSidebarDates(_ state: AppState) throws {
        let calendar = Calendar.current
        let now = Date()
        let olderDay = calendar.date(byAdding: .day, value: -400, to: now) ?? now
        let older = calendar.date(bySettingHour: 12, minute: 7, second: 0, of: olderDay) ?? olderDay
        let folder = state.saveFolder("Документы и рабочие созвоны")

        func add(_ title: String, date: Date, duration: Double = 181, inFolder: Bool = false,
                 status: MeetingStatus = .recorded, automatic: Bool = false) -> Meeting {
            var meeting = Meeting(title: title, source: automatic ? "Аудиофайл" : "Тестовое аудио")
            meeting.date = date
            meeting.duration = duration
            meeting.folderID = inFolder ? folder : nil
            meeting.status = status
            if automatic { meeting.automaticTitle = title }
            state.update(meeting)
            return meeting
        }
        _ = add("Вчерашняя встреча", date: calendar.date(byAdding: .day, value: -1, to: now) ?? now, inFolder: true)
        _ = add("Встреча на неделе", date: calendar.date(byAdding: .day, value: -2, to: now) ?? now)
        _ = add("Встреча старше года", date: older)
        _ = add("Тестовая запись", date: older, duration: 3_670, inFolder: true, automatic: true)
        let processing = add("Расшифровывается", date: older, duration: 3_670, inFolder: true, status: .processing)
        let queued = add("В очереди", date: older, duration: 3_670, inFolder: true)
        try prepareModelPath(for: state)
        state.processingID = processing.id
        state.enqueue(queued.id)
        let recording = add("Текущая запись", date: now, inFolder: true)
        state.beginRecordingSession(recording, automatic: false)
    }

    private static func writeAudio(to url: URL, duration: Int, frequency: Double) throws {
        let rate = 16_000
        let frames = rate * duration
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.floatChannelData?[0] else { throw PisaError.message("Не удалось подготовить тестовое аудио") }
        buffer.frameLength = AVAudioFrameCount(frames)
        for frame in 0..<frames {
            let time = Double(frame) / Double(rate)
            let phrase = max(0, sin(time * 1.8 + frequency))
            let syllable = pow(sin(time * (8 + frequency / 100)), 4)
            samples[frame] = Float(0.04 * phrase * syllable * sin(time * frequency * 2 * .pi))
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    @objc private func show(_ sender: NSMenuItem) {
        switch sender.tag {
        case 0: state.select(nil)
        case 1: state.select(meeting.id)
        case 2: state.openSettings(.general)
        case 3: state.voiceProfiles = []; state.openSettings(.voices)
        case 4:
            state.voiceProfiles = (try? state.library.voices()) ?? []
            state.openSettings(.voices)
        case 10, 11:
            window.setContentSize(sender.tag == 10 ? NSSize(width: 1200, height: 800) : NSSize(width: 980, height: 660))
            window.center()
        default:
            let setup = state.modelSetup
            setup.upgradeDownloadBytes = CommandLine.arguments.contains("--model-upgrade-preview") ? 2_509_042_622 : nil
            setup.phase = sender.tag == 6 ? .ready : sender.tag == 7 ? .checking : sender.tag == 8 ? .downloading : sender.tag == 9 ? .failed : .available
            setup.error = sender.tag == 9 ? "Не удалось загрузить модель. Проверьте подключение к интернету и повторите попытку. Уже загруженные файлы сохранены." : nil
            setup.presented = true
        }
    }

    static func testTrashActions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Trash-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        var deleted = Meeting(title: "Удалённая", source: "Аудио")
        deleted.deletedAt = Date()
        var active = Meeting(title: "Сохранённая", source: "Аудио")
        state.update(deleted); state.update(active)
        state.openFolder(trash: true); state.select(deleted.id)
        let items = MeetingActionSet(state: state, meeting: deleted).contextMenuItems
        guard items.map(\.title) == ["Восстановить", "Удалить"], items.allSatisfy(\.isEnabled) else {
            throw PisaError.message("Неверное меню удалённой записи")
        }
        await state.deletePermanently(active)
        guard state.meetings.contains(where: { $0.id == active.id }) else { throw PisaError.message("Удалена запись вне корзины") }
        await state.deletePermanently(deleted)
        guard !state.meetings.contains(where: { $0.id == deleted.id }), state.selection != deleted.id else {
            throw PisaError.message("Удалённая запись осталась в библиотеке: \(state.message ?? "нет ошибки"), записей: \(state.meetings.count), выбрана: \(state.selection == deleted.id)")
        }
        guard (try? state.library.read(deleted.id)) == nil else { throw PisaError.message("Запись осталась на диске") }

        active.audioFiles = ["shared-active.caf"]
        state.update(active)
        var trashed1 = Meeting(title: "Удалённая 1", source: "Аудио")
        trashed1.deletedAt = Date()
        trashed1.audioFiles = ["only-one.caf", "shared-trash.caf", "shared-active.caf"]
        var trashed2 = Meeting(title: "Удалённая 2", source: "Аудио")
        trashed2.deletedAt = Date()
        trashed2.audioFiles = ["only-two.caf", "shared-trash.caf"]
        for name in ["only-one.caf", "only-two.caf", "shared-trash.caf", "shared-active.caf"] {
            try Data("audio".utf8).write(to: try state.library.audioURL(name))
        }
        state.update(trashed1)
        state.update(trashed2)
        state.openFolder(trash: true)
        state.select(trashed1.id)

        let revisionBefore = state.audioCleanupRevision
        let task = state.startEmptyTrash()
        guard task != nil,
              state.trashPurgeProgress == TrashPurgeProgress(completedMeetings: 0, totalMeetings: 2),
              !state.canEmptyTrash,
              !state.canModify(trashed1),
              !state.canTrash(trashed1),
              state.startEmptyTrash() == nil else {
            throw PisaError.message("Неверное начальное состояние асинхронной очистки корзины")
        }
        await task?.value

        guard state.trashPurgeProgress == nil,
              state.purgingMeetingIDs.isEmpty,
              state.audioCleanupRevision > revisionBefore,
              !state.meetings.contains(where: { $0.id == trashed1.id || $0.id == trashed2.id }),
              (try? state.library.read(trashed1.id)) == nil,
              (try? state.library.read(trashed2.id)) == nil else {
            throw PisaError.message("Удалённые записи остались после очистки корзины: \(state.message ?? "нет ошибки")")
        }
        let files = FileManager.default
        for removed in ["only-one.caf", "only-two.caf", "shared-trash.caf"] {
            if files.fileExists(atPath: try state.library.audioURL(removed).path) {
                throw PisaError.message("Неиспользуемый аудиофайл \(removed) остался на диске после очистки корзины")
            }
        }
        guard files.fileExists(atPath: try state.library.audioURL("shared-active.caf").path),
              state.meetings.contains(where: { $0.id == active.id }),
              (try? state.library.read(active.id)) != nil else {
            throw PisaError.message("Активная запись или её общее аудио были удалены при очистке корзины")
        }
    }

    static func testFolderMenuSelection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Folder-Menu-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        guard let work = state.saveFolder("Работа"), state.saveFolder("Планы") != nil else {
            throw PisaError.message("Не удалось создать папки для проверки меню")
        }
        var meeting = Meeting(title: "Проверка меню папок", source: "Аудио")
        meeting.status = .ready
        state.update(meeting)
        _ = NSApplication.shared

        func checkedMenus(marking title: String) throws -> (sidebar: NSMenu, details: NSMenu) {
            let saved = try state.library.read(meeting.id)
            let actions = MeetingActionSet(state: state, meeting: saved)
            guard let sidebar = actions.contextMenuItems.first(where: { $0.title == "Переместить в папку" })?.submenu else {
                throw PisaError.message("В контекстном меню нет списка папок")
            }
            let details = nativeActionMenu(items: actions.folderMenuItems(beforeNewFolder: {}))
            for (menu, location) in [(sidebar, "сайдбар"), (details, "детали встречи")] {
                let rows = menu.items.filter { !$0.isSeparatorItem }
                guard !menu.showsStateColumn,
                      rows.allSatisfy({ ($0.view as? IconActionMenuRowView)?.iconView.image != nil }),
                      menu.items.filter({ $0.state == .on }).map(\.title) == [title],
                      rows.filter({ row in
                          guard let view = row.view as? IconActionMenuRowView else { return false }
                          return !view.checkmarkView.isHidden && view.checkmarkView.image != nil
                      }).map(\.title) == [title] else {
                    throw PisaError.message("\(location): нужна иконка слева у всех строк и галочка справа только у пункта «\(title)»")
                }
            }
            return (sidebar, details)
        }

        let initial = try checkedMenus(marking: "Без папки")
        initial.sidebar.performActionForItem(at: initial.sidebar.indexOfItem(withTitle: "Работа"))
        guard try state.library.read(meeting.id).folderID == work else {
            throw PisaError.message("Контекстное меню не переместило встречу в папку")
        }
        let moved = try checkedMenus(marking: "Работа")
        moved.details.performActionForItem(at: moved.details.indexOfItem(withTitle: "Без папки"))
        _ = try checkedMenus(marking: "Без папки")
    }

    static func testContextMenuShareStructure() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Context-Menu-Share-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        let audioFile = "context-share-mic.caf"
        try writeAudio(to: state.library.audioURL(audioFile), duration: 2, frequency: 220)

        func describe(_ items: [NSMenuItem]) -> [String] {
            items.map { $0.isSeparatorItem ? "---" : $0.title }
        }

        var full = Meeting(title: "Готовая встреча", source: "Аудио")
        full.status = .ready
        full.audioFiles = [audioFile]
        full.segments = [.init(start: 0, end: 1, speaker: "Анна", text: "Привет")]
        state.update(full)
        let fullActions = MeetingActionSet(state: state, meeting: full)
        let fullItems = fullActions.contextMenuItems
        let expectedStructure = [
            "Переименовать…", "Переместить в папку", "---",
            "Поделиться", "---",
            "Расшифровать заново", "---",
            "В корзину"
        ]
        guard describe(fullItems) == expectedStructure else {
            throw PisaError.message("Неверная структура контекстного меню: \(describe(fullItems))")
        }
        guard !fullItems.contains(where: { $0.title == "Разметить голоса" }) else {
            throw PisaError.message("Пункт «Разметить голоса» остался в контекстном меню")
        }
        guard let shareItem = fullItems.first(where: { $0.title == "Поделиться" }),
              shareItem.isEnabled, let shareMenu = shareItem.submenu else {
            throw PisaError.message("В контекстном меню нет активного подменю «Поделиться»")
        }
        let detailShareItems = fullActions.shareMenuItems(beforeExport: {})
        let expectedShareTitles = ["Скопировать расшифровку", "Расшифровка в MD…", "Расшифровка в PDF…", "Аудио…"]
        guard shareMenu.items.map(\.title) == expectedShareTitles,
              shareMenu.items.map(\.title) == detailShareItems.map(\.title),
              shareMenu.items.map(\.isEnabled) == [true, true, true, true],
              detailShareItems.map(\.isEnabled) == [true, true, true, true],
              !shareMenu.showsStateColumn else {
            throw PisaError.message("Подменю «Поделиться» не совпадает с меню на странице записи")
        }

        var transcriptOnly = full
        transcriptOnly.id = UUID()
        transcriptOnly.audioFiles = []
        state.update(transcriptOnly)
        guard let transcriptShare = MeetingActionSet(state: state, meeting: transcriptOnly).contextMenuItems.first(where: { $0.title == "Поделиться" }),
              transcriptShare.isEnabled,
              transcriptShare.submenu?.items.map(\.isEnabled) == [true, true, true, false] else {
            throw PisaError.message("Для записи без аудио в «Поделиться» должна быть активна только расшифровка")
        }

        var audioOnly = Meeting(title: "Только аудио", source: "Аудио")
        audioOnly.audioFiles = [audioFile]
        state.update(audioOnly)
        guard let audioShare = MeetingActionSet(state: state, meeting: audioOnly).contextMenuItems.first(where: { $0.title == "Поделиться" }),
              audioShare.isEnabled,
              audioShare.submenu?.items.map(\.isEnabled) == [false, false, false, true] else {
            throw PisaError.message("Для нерасшифрованной записи в «Поделиться» должно быть активно только аудио")
        }

        let empty = Meeting(title: "Пустая запись", source: "Аудио")
        state.update(empty)
        guard let emptyShare = MeetingActionSet(state: state, meeting: empty).contextMenuItems.first(where: { $0.title == "Поделиться" }),
              !emptyShare.isEnabled,
              emptyShare.submenu?.items.map(\.isEnabled) == [false, false, false, false] else {
            throw PisaError.message("Для записи без текста и аудио пункт «Поделиться» должен быть неактивен")
        }

        state.processingID = full.id
        guard let busyShare = MeetingActionSet(state: state, meeting: full).contextMenuItems.first(where: { $0.title == "Поделиться" }),
              !busyShare.isEnabled else {
            throw PisaError.message("Во время обработки пункт «Поделиться» должен быть неактивен")
        }
    }

    static func testQueue() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Queue-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        state.modelSetup.phase = .ready
        let active = UUID()
        let first = Meeting(title: "Первая", source: "Аудио")
        let second = Meeting(title: "Вторая", source: "Аудио")
        state.update(first); state.update(second); state.processingID = active
        state.enqueue(first.id, reprocess: true); state.enqueue(second.id)
        guard state.isQueued(first.id), state.isQueued(second.id) else { throw PisaError.message("Записи не добавлены в очередь") }
        state.rename(first, to: "Название в очереди")
        guard try state.library.read(first.id).title == "Название в очереди" else { throw PisaError.message("Не удалось переименовать запись в очереди") }
        var processing = Meeting(title: "Исходное название", source: "Аудио")
        processing.status = .processing
        processing.segments = [.init(start: 0, end: 1, speaker: "Я", text: "Привет")]
        state.update(processing); state.processingID = processing.id
        state.rename(processing, to: "Название во время расшифровки")
        guard let folderID = state.saveFolder("Работа"),
              let moveItem = MeetingActionSet(state: state, meeting: processing).contextMenuItems.first(where: { $0.title == "Переместить в папку" }),
              moveItem.isEnabled, let submenu = moveItem.submenu,
              let destination = submenu.item(withTitle: "Работа") else {
            throw PisaError.message("Перемещение из контекстного меню недоступно во время расшифровки")
        }
        _ = NSApplication.shared
        submenu.performActionForItem(at: submenu.index(of: destination))
        guard try state.library.read(processing.id).folderID == folderID else {
            throw PisaError.message("Папка записи не сохранилась во время расшифровки")
        }
        state.moveToNewFolder(processing, name: "Планы", symbol: "folder")
        guard let newFolder = state.folders.first(where: { $0.name == "Планы" }),
              try state.library.read(processing.id).folderID == newFolder.id else {
            throw PisaError.message("Не удалось переместить запись в новую папку во время расшифровки")
        }
        var completed = try state.library.read(processing.id)
        guard completed.title == "Название во время расшифровки", completed.segments == processing.segments,
              completed.status == .processing, state.processingID == processing.id else {
            throw PisaError.message("Перемещение изменило название, текст или состояние расшифровки")
        }
        completed.status = .ready
        _ = completed.applyGeneratedTitle("Автоматическое название")
        try state.library.save(completed)
        let finished = try state.library.read(processing.id)
        guard finished.title == "Название во время расшифровки", finished.folderID == newFolder.id else {
            throw PisaError.message("Название или папка изменились после завершения расшифровки")
        }

        let queuedMenu = nativeActionMenu(items: MeetingActionSet(state: state, meeting: second).contextMenuItems)
        guard let queuedMove = queuedMenu.item(withTitle: "Переместить в папку"), queuedMove.isEnabled,
              let queuedSubmenu = queuedMove.submenu, let queuedDestination = queuedSubmenu.item(withTitle: "Работа"),
              queuedDestination.isEnabled else {
            throw PisaError.message("Перемещение из контекстного меню недоступно для записи в очереди")
        }
        queuedSubmenu.performActionForItem(at: queuedSubmenu.index(of: queuedDestination))
        let queuedMeeting = try state.library.read(second.id)
        guard queuedMeeting.folderID == folderID, queuedMeeting.status == second.status,
              state.isQueued(first.id), state.isQueued(second.id), state.processingID == processing.id else {
            throw PisaError.message("Перемещение не сохранило папку или изменило очередь расшифровки")
        }

        state.processingID = active
        state.cancelQueued(first.id)
        guard !state.isQueued(first.id), state.isQueued(second.id), state.processingID == active,
              try state.library.read(first.id).title == "Название в очереди" else { throw PisaError.message("Отмена изменила запись или другую задачу") }
        state.enqueue(first.id)
        guard state.isQueued(first.id) else { throw PisaError.message("Запись нельзя снова добавить в очередь") }
        state.cancelQueued(first.id); state.cancelQueued(second.id); state.cancelQueued(active)
        guard state.processingID == active else { throw PisaError.message("Отмена очереди остановила обработку") }

        state.processingID = processing.id
        let processingMenu = MeetingActionSet(state: state, meeting: processing).contextMenuItems
        guard let stopItem = processingMenu.first(where: { $0.title == "Остановить обработку" }),
              stopItem.isEnabled else {
            throw PisaError.message("В контекстном меню текущей обработки должен быть активный пункт «Остановить обработку»")
        }
        guard state.activeQuitBlocker() == .processing(meetingID: processing.id, title: "Название во время расшифровки", isStopping: false) else {
            throw PisaError.message("activeQuitBlocker должен возвращать активную обработку")
        }

        state.enqueue(second.id)
        let queuedActionMenu = MeetingActionSet(state: state, meeting: second).contextMenuItems
        guard let dequeueItem = queuedActionMenu.first(where: { $0.title == "Убрать из очереди" }),
              dequeueItem.isEnabled else {
            throw PisaError.message("В контекстном меню записи в очереди должен быть активный пункт «Убрать из очереди»")
        }
        state.cancelQueued(second.id)

        state.cancelProcessing(for: processing.id)
        let stoppingMenu = MeetingActionSet(state: state, meeting: processing).contextMenuItems
        guard let stoppingItem = stoppingMenu.first(where: { $0.title == "Останавливаю…" }),
              !stoppingItem.isEnabled else {
            throw PisaError.message("Во время остановки в контекстном меню должен быть неактивный пункт «Останавливаю…»")
        }
        guard state.activeQuitBlocker() == .processing(meetingID: processing.id, title: "Название во время расшифровки", isStopping: true) else {
            throw PisaError.message("activeQuitBlocker должен отражать состояние остановки")
        }

        state.processingID = nil
        state.processingID = processing.id
        state.enqueue(second.id)
        if let blocker = state.activeQuitBlocker() {
            state.presentQuitBlocker(blocker)
        }
        guard state.hasQueuedTranscriptions, state.quitBlocker != nil else {
            throw PisaError.message("Не удалось подготовить очередь и предупреждение выхода")
        }
        state.stopProcessingAndTerminate(for: processing.id)
        guard !state.hasQueuedTranscriptions,
              !state.isQueued(second.id),
              state.isStoppingProcessing,
              state.isStopAndQuitActiveForTest else {
            throw PisaError.message("stopProcessingAndTerminate должен очищать очередь и запускать ожидание остановки")
        }
        state.clearQuitBlockerPresentation()
        guard state.quitBlocker == nil, state.isStopAndQuitActiveForTest else {
            throw PisaError.message("Закрытие alert при «Остановить и выйти» не должно отменять ожидание выхода")
        }
        state.dismissQuitBlocker()
        guard !state.isStopAndQuitActiveForTest else {
            throw PisaError.message("Явная отмена должна останавливать ожидание выхода")
        }

        var finalized = try state.library.read(processing.id)
        finalized.status = .ready
        state.update(finalized)
        guard state.activeQuitBlocker() == nil else {
            throw PisaError.message("activeQuitBlocker должен возвращать nil для уже готовой встречи")
        }
        state.processingID = nil

        state.folderFilter = folderID
        state.unfiledOnly = true
        state.search = "несуществующий запрос"
        state.showingTrash = true
        state.select(nil)
        state.revealMeeting(second.id)
        guard state.folderFilter == nil,
              !state.unfiledOnly,
              state.search.isEmpty,
              !state.showingTrash,
              state.selection == second.id,
              state.revealMeetingID == second.id,
              state.isMeetingVisibleInCurrentScope(second.id) else {
            throw PisaError.message("revealMeeting должен сбрасывать фильтры и выбирать встречу")
        }
    }

    static func testMoveWhileReprocessing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Reprocessing-Move-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        try prepareModelPath(for: state)
        guard let folderID = state.saveFolder("Работа") else {
            throw PisaError.message("Не удалось создать папку")
        }
        var meeting = Meeting(title: "Готовая расшифровка", source: "Аудио")
        meeting.status = .ready
        meeting.segments = [.init(start: 0, end: 1, speaker: "Я", text: "Привет")]
        state.update(meeting)
        state.enqueue(meeting.id, reprocess: true)
        guard state.processingID == meeting.id, state.isReprocessing,
              let processing = state.meetings.first(where: { $0.id == meeting.id }) else {
            throw PisaError.message("Не запустилась повторная расшифровка")
        }

        _ = NSApplication.shared
        let menu = nativeActionMenu(items: MeetingActionSet(state: state, meeting: processing).contextMenuItems)
        guard let move = menu.item(withTitle: "Переместить в папку"), move.isEnabled,
              let submenu = move.submenu, let destination = submenu.item(withTitle: "Работа"),
              destination.isEnabled else {
            throw PisaError.message("Перемещение из контекстного меню недоступно при повторной расшифровке")
        }
        submenu.performActionForItem(at: submenu.index(of: destination))
        let moved = try state.library.read(meeting.id)
        guard moved.folderID == folderID, moved.segments == meeting.segments,
              moved.status == .processing, state.processingID == meeting.id else {
            throw PisaError.message("Перемещение не сохранилось или изменило повторную расшифровку")
        }

        state.cancelProcessing(for: meeting.id)
        try await waitForTranscriptionToStop(state)
        let stopped = try state.library.read(meeting.id)
        guard stopped.status == .failed, stopped.folderID == folderID, stopped.segments == meeting.segments else {
            throw PisaError.message("После остановки повторной расшифровки изменились папка или сохранённый текст")
        }
    }

    static func testTrashQueuedRecording() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Queued-Trash-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        state.modelSetup.phase = .ready

        var recording = Meeting(title: "Короткая запись", source: "Аудио")
        recording.duration = 3
        recording.audioFiles = ["short-mic.caf"]
        try writeAudio(to: state.library.audioURL("short-mic.caf"), duration: 3, frequency: 180)
        var processing = Meeting(title: "Текущая обработка", source: "Аудио")
        processing.status = .processing
        var finalized = Meeting(title: "Готовая расшифровка", source: "Аудио")
        finalized.status = .ready
        for meeting in [recording, processing, finalized] { state.update(meeting) }
        state.processingID = processing.id
        state.enqueue(recording.id)
        state.enqueue(finalized.id, reprocess: true)
        guard state.isQueued(recording.id), state.isQueued(finalized.id) else {
            throw PisaError.message("Тестовые записи не добавлены в очередь")
        }

        _ = NSApplication.shared
        let title = "В корзину"
        let menu = nativeActionMenu(items: MeetingActionSet(state: state, meeting: recording).contextMenuItems)
        guard let trash = menu.item(withTitle: title), trash.isEnabled else {
            throw PisaError.message("Команда «В корзину» недоступна для ожидающей записи")
        }
        for busy in [processing, finalized] {
            let items = MeetingActionSet(state: state, meeting: busy).contextMenuItems
            guard items.first(where: { $0.title == title })?.isEnabled == false else {
                throw PisaError.message("Команда «В корзину» доступна для занятой записи с готовой или текущей расшифровкой")
            }
        }
        menu.performActionForItem(at: menu.index(of: trash))
        let trashed = try state.library.read(recording.id)
        guard trashed.deletedAt != nil, !state.isQueued(recording.id),
              !state.filtered.contains(where: { $0.id == recording.id }), state.hasAudio(trashed),
              state.isQueued(finalized.id), state.processingID == processing.id else {
            throw PisaError.message("Перенос в корзину изменил аудио или другие задачи либо оставил запись в очереди")
        }
        state.enqueue(recording.id)
        guard !state.isQueued(recording.id) else {
            throw PisaError.message("Запись из корзины снова попала в очередь")
        }
        state.openFolder(trash: true)
        guard state.filtered.map(\.id) == [recording.id] else {
            throw PisaError.message("Запись не появилась в корзине")
        }
        state.trash(trashed, restore: true)
        let restored = try state.library.read(recording.id)
        guard restored.deletedAt == nil, !state.isQueued(recording.id), state.hasAudio(restored) else {
            throw PisaError.message("Не удалось восстановить запись с аудио из корзины")
        }
    }

    static func testQueuedTurboTranscription() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Queued-Turbo-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root, memoryPolicy: SystemMemoryPolicy(physicalMemoryBytes: 16 * 1024 * 1024 * 1024))
        state.preferences.quietProcessing = true
        try prepareModelPath(for: state)
        let blocker = Meeting(title: "Текущая обработка", source: state.source)
        let normal = Meeting(title: "Обычная обработка", source: state.source)
        let requeued = Meeting(title: "Повторно в очереди", source: state.source)
        let batch = Meeting(title: "Новая расшифровка", source: state.source)
        var resume = Meeting(title: "Продолжение черновика", source: state.source)
        resume.status = .failed
        resume.liveCommittedUntil = 3
        for meeting in [blocker, normal, requeued, batch, resume] { state.update(meeting) }
        state.enqueue(blocker.id)
        state.enqueue(normal.id)
        state.enqueue(requeued.id)
        state.enqueue(batch.id, reprocess: true)
        state.enqueue(resume.id)

        guard !state.canUseTurboTranscription(batch.id) else {
            throw PisaError.message("Турбо-режим доступен в очереди при тихой обработке")
        }
        state.preferences.quietProcessing = false
        guard state.canUseTurboTranscription(batch.id), state.canUseTurboTranscription(resume.id) else {
            throw PisaError.message("Турбо-режим недоступен для записей в очереди")
        }
        state.setTurboTranscription(true, for: normal.id)
        state.preferences.quietProcessing = true
        state.preferences.quietProcessing = false
        state.setTurboTranscription(true, for: requeued.id)
        state.cancelQueued(requeued.id)
        state.enqueue(requeued.id)
        state.setTurboTranscription(true, for: batch.id)
        state.setTurboTranscription(true, for: resume.id)
        guard state.processingID == blocker.id, !state.turboTranscriptionEnabled else {
            throw PisaError.message("Турбо-режим в очереди изменил текущую обработку")
        }

        var turboStarts: [UUID] = []
        let observation = state.$turboTranscriptionEnabled.sink { enabled in
            if enabled, let id = state.processingID { turboStarts.append(id) }
        }
        defer { observation.cancel() }
        state.cancelProcessing(for: batch.id)
        guard !state.isStoppingProcessing else {
            throw PisaError.message("Остановка записи в очереди повлияла на текущую обработку")
        }
        state.cancelProcessing(for: blocker.id)
        guard state.isStoppingProcessing, state.processingID == blocker.id, state.isQueued(normal.id) else {
            throw PisaError.message("Остановка не отобразилась до завершения обработки или изменила очередь")
        }
        try await waitForTranscriptionToStop(state)
        guard !state.isStoppingProcessing, turboStarts == [batch.id, resume.id], !state.turboTranscriptionEnabled,
              [normal, requeued, batch, resume].allSatisfy({ !state.isQueued($0.id) }) else {
            throw PisaError.message("Очередь запустила обработку с неверным турбо-режимом")
        }
    }

    static func testQueuedResumeWithProtectedMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Protected-Resume-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        try prepareModelPath(for: state)
        var resume = Meeting(title: "Продолжение черновика", source: state.source)
        resume.status = .failed
        resume.audioFiles = ["resume-mic.caf"]
        resume.duration = 3
        resume.liveCommittedUntil = 3
        resume.segments = [.init(start: 0, end: 2, speaker: "Я", text: "Сохранённая реплика")]
        resume.segments[0].audioFile = resume.audioFiles[0]
        var blocker = resume
        blocker.id = UUID()
        blocker.title = "Первая запись"
        var next = resume
        next.id = UUID()
        next.title = "Следующая запись"
        try writeAudio(to: state.library.audioURL(resume.audioFiles[0]), duration: 3, frequency: 180)
        for meeting in [blocker, resume, next] { state.update(meeting) }

        let metadata = state.library.meetingsDirectory.appendingPathComponent(resume.id.uuidString + ".json")
        let files = FileManager.default
        var accessWasDenied = false
        let observation = state.$processingID.sink { id in
            guard id == resume.id else { return }
            // Revoke reads after runNext has written the processing status.
            try? files.setAttributes([.posixPermissions: 0], ofItemAtPath: metadata.path)
            accessWasDenied = (try? state.library.read(resume.id)) == nil
        }
        defer { observation.cancel() }
        state.enqueue(blocker.id)
        state.enqueue(resume.id)
        state.enqueue(next.id)
        for _ in 0..<200 {
            if accessWasDenied && (state.liveStatus == "Жду доступа к записи" || state.processingID != resume.id) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard accessWasDenied, state.processingID == resume.id, state.isQueued(next.id),
              state.meetings.first(where: { $0.id == blocker.id })?.status == .ready,
              state.liveStatus == "Жду доступа к записи" else {
            throw PisaError.message("Продолжение черновика потеряло своё место в очереди при отказе чтения")
        }

        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadata.path)
        for _ in 0..<500 {
            if state.processingID == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let completed = try state.library.read(resume.id)
        guard state.processingID == nil, !state.isQueued(next.id), state.meetings.first(where: { $0.id == next.id })?.status == .ready,
              completed.status == .ready, completed.liveCommittedUntil == nil, completed.segments == resume.segments,
              state.canReviewTerms(completed) else {
            throw PisaError.message("После восстановления доступа черновик или очередь не завершились")
        }
    }

    static func testTranscriptionDuringRecording() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Recording-Queue-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root, memoryPolicy: SystemMemoryPolicy(physicalMemoryBytes: 16 * 1024 * 1024 * 1024))
        state.preferences.quietProcessing = true
        try prepareModelPath(for: state)
        var saved = Meeting(title: "Предыдущая встреча", source: state.source)
        saved.liveCommittedUntil = 3
        saved.audioFiles = ["saved-mic.caf"]
        saved.segments = [.init(start: 0, end: 2, speaker: "Я", text: "Сохранённая реплика")]
        try writeAudio(to: state.library.audioURL(saved.audioFiles[0]), duration: 6, frequency: 180)
        state.update(saved)
        state.enqueue(saved.id)
        guard state.processingID == saved.id else { throw PisaError.message("Не запустилась расшифровка предыдущей встречи") }

        guard !state.canUseTurboTranscription(saved.id) else {
            throw PisaError.message("Турбо-режим доступен при включённой тихой обработке")
        }
        state.preferences.quietProcessing = false
        state.setTurboTranscription(true, for: saved.id)
        guard state.turboTranscriptionEnabled else {
            throw PisaError.message("Турбо-режим не включился для сохранённого аудио")
        }

        let current = Meeting(title: "Текущая встреча", source: state.source)
        state.update(current)
        state.beginRecordingSession(current, automatic: false)
        guard let folderID = state.saveFolder("Работа"), state.canMove(current) else {
            throw PisaError.message("Перенос текущей записи в папку недоступен")
        }
        state.setTurboTranscription(false, for: current.id)
        guard state.canUseTurboTranscription(saved.id), state.turboTranscriptionEnabled else {
            throw PisaError.message("Текущая запись повлияла на турбо-режим предыдущей встречи")
        }
        state.preferences.quietProcessing = true
        guard !state.canUseTurboTranscription(saved.id), !state.turboTranscriptionEnabled else {
            throw PisaError.message("Тихая обработка не отключила турбо-режим")
        }
        state.preferences.quietProcessing = false
        guard !state.turboTranscriptionEnabled else {
            throw PisaError.message("Турбо-режим включился без запроса")
        }
        state.setTurboTranscription(true, for: saved.id)
        state.cancelProcessing(for: saved.id)
        guard state.isStoppingProcessing else { throw PisaError.message("Остановка черновика не отобразилась сразу") }
        try await waitForTranscriptionToStop(state)
        guard state.recordingMeetingID == current.id else { throw PisaError.message("Отмена расшифровки остановила запись") }

        state.enqueue(saved.id)
        let resumed = try state.library.read(saved.id)
        guard state.processingID == saved.id, resumed.liveCommittedUntil == 3, resumed.segments == saved.segments else {
            throw PisaError.message("Не удалось продолжить предыдущую расшифровку с сохранённого места во время записи")
        }
        guard state.canUseTurboTranscription(saved.id), !state.turboTranscriptionEnabled else {
            throw PisaError.message("Турбо-режим сохранился после остановки расшифровки")
        }
        state.cancelProcessing(for: saved.id)
        try await waitForTranscriptionToStop(state)

        state.enqueue(current.id)
        let live = try state.library.read(current.id)
        guard state.recordingMeetingID == current.id, state.processingID == current.id,
              live.status == .processing, live.liveCommittedUntil == 0 else {
            throw PisaError.message("Текущая запись не запустила черновик с начала записанного аудио")
        }
        guard let moveItem = MeetingActionSet(state: state, meeting: live).contextMenuItems.first(where: { $0.title == "Переместить в папку" }),
              moveItem.isEnabled, let submenu = moveItem.submenu,
              let destination = submenu.item(withTitle: "Работа") else {
            throw PisaError.message("Перенос в папку недоступен из меню текущей записи")
        }
        _ = NSApplication.shared
        submenu.performActionForItem(at: submenu.index(of: destination))
        let moved = try state.library.read(current.id)
        guard moved.folderID == folderID, moved.liveCommittedUntil == live.liveCommittedUntil,
              moved.status == live.status, state.recordingMeetingID == current.id, state.processingID == current.id else {
            throw PisaError.message("Перенос в папку изменил состояние текущей записи или не сохранился")
        }
        state.setTurboTranscription(true, for: current.id)
        guard !state.canUseTurboTranscription(current.id), !state.turboTranscriptionEnabled else {
            throw PisaError.message("Турбо-режим доступен при расшифровке текущей записи")
        }
        let journal = state.library.meetingsDirectory.appendingPathComponent(current.id.uuidString + ".json")
        // Exercise stop recovery when the recording journal cannot be read.
        try FileManager.default.removeItem(at: journal)
        await state.stopRecording(manual: true)
        try await waitForTranscriptionToStop(state)
        guard try state.library.read(current.id).folderID == folderID, state.recordingMeetingID == nil else {
            throw PisaError.message("Папка потерялась при восстановлении записи после остановки")
        }
        try await testConstrainedMemoryDisablesLiveAndTurbo()
    }

    static func testConstrainedMemoryDisablesLiveAndTurbo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Constrained-Memory-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root, memoryPolicy: SystemMemoryPolicy(physicalMemoryBytes: 8 * 1024 * 1024 * 1024))
        try prepareModelPath(for: state)
        state.preferences.backgroundTranscription = true
        state.preferences.quietProcessing = false

        guard !state.preferences.usesBackgroundTranscription(memoryPolicy: state.memoryPolicy) else {
            throw PisaError.message("На 8 ГБ памяти фоновая расшифровка должна быть выключена")
        }
        state.setBackgroundTranscription(true)
        guard !state.preferences.usesBackgroundTranscription(memoryPolicy: state.memoryPolicy),
              state.preferences.backgroundTranscription == false else {
            throw PisaError.message("setBackgroundTranscription(true) включил фоновую расшифровку на 8 ГБ памяти")
        }

        var saved = Meeting(title: "Сохранённая встреча", source: state.source)
        saved.liveCommittedUntil = 3
        saved.audioFiles = ["saved-constrained-mic.caf"]
        saved.segments = [.init(start: 0, end: 2, speaker: "Я", text: "Сохранённая реплика")]
        try writeAudio(to: state.library.audioURL(saved.audioFiles[0]), duration: 6, frequency: 180)
        state.update(saved)

        let blocker = Meeting(title: "Блокирующая встреча", source: state.source)
        state.update(blocker)
        state.enqueue(blocker.id)
        state.enqueue(saved.id)
        guard state.isQueued(saved.id), !state.canUseTurboTranscription(saved.id) else {
            throw PisaError.message("Турбо-режим доступен в очереди на 8 ГБ памяти")
        }
        state.setTurboTranscription(true, for: saved.id)
        guard !state.isTurboTranscriptionEnabled(for: saved.id), !state.turboTranscriptionEnabled else {
            throw PisaError.message("Турбо-режим включился для встречи в очереди на 8 ГБ памяти")
        }

        state.cancelQueued(saved.id)
        state.cancelProcessing(for: blocker.id)
        try await waitForTranscriptionToStop(state)

        state.enqueue(saved.id)
        guard state.processingID == saved.id, !state.canUseTurboTranscription(saved.id) else {
            throw PisaError.message("Турбо-режим доступен при обработке на 8 ГБ памяти")
        }
        state.setTurboTranscription(true, for: saved.id)
        guard !state.isTurboTranscriptionEnabled(for: saved.id), !state.turboTranscriptionEnabled else {
            throw PisaError.message("Турбо-режим включился при обработке на 8 ГБ памяти")
        }
        state.cancelProcessing(for: saved.id)
        try await waitForTranscriptionToStop(state)

        let current = Meeting(title: "Текущая запись", source: state.source)
        state.update(current)
        state.beginRecordingSession(current, automatic: false)
        guard !state.canStartLiveTranscription else {
            throw PisaError.message("Фоновая расшифровка во время записи доступна на 8 ГБ памяти")
        }
        state.enqueue(current.id)
        guard state.recordingMeetingID == current.id, state.processingID != current.id else {
            throw PisaError.message("enqueue запустил live-расшифровку текущей записи на 8 ГБ памяти")
        }

        await state.stopRecording(manual: true)
        try await waitForTranscriptionToStop(state)
    }

    static func testQueuedTranscriptionStartsWhenLivePaused() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Paused-Live-Queue-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root, memoryPolicy: SystemMemoryPolicy(physicalMemoryBytes: 16 * 1024 * 1024 * 1024))
        try prepareModelPath(for: state)
        state.batchTranscribeOverrideForTest = { _ in
            try await Task.sleep(for: .seconds(30))
            return []
        }

        let active = Meeting(title: "Активная запись", source: state.source)
        var queuedBatch = Meeting(title: "Встреча в очереди", source: state.source)
        queuedBatch.audioFiles = ["queued-batch-mic.caf"]
        queuedBatch.duration = 3
        try writeAudio(to: state.library.audioURL(queuedBatch.audioFiles[0]), duration: 3, frequency: 180)

        var queuedResume = Meeting(title: "Черновик в очереди", source: state.source)
        queuedResume.status = .failed
        queuedResume.liveCommittedUntil = 3
        queuedResume.audioFiles = ["queued-resume-mic.caf"]
        queuedResume.duration = 6
        queuedResume.segments = [.init(start: 0, end: 2, speaker: "Я", text: "Сохранённая реплика")]
        queuedResume.segments[0].audioFile = queuedResume.audioFiles[0]
        try writeAudio(to: state.library.audioURL(queuedResume.audioFiles[0]), duration: 6, frequency: 180)

        for meeting in [active, queuedBatch, queuedResume] { state.update(meeting) }
        state.beginRecordingSession(active, automatic: false)

        // 1. Live recording starts and another meeting enters the queue.
        state.enqueue(active.id)
        state.enqueue(queuedBatch.id)
        guard state.processingID == active.id, !state.livePaused,
              state.isQueued(queuedBatch.id) else {
            throw PisaError.message("Не удалось подготовить активную live-расшифровку и встречу в очереди")
        }

        // 2. Pausing live frees processingID and immediately starts the queued meeting.
        state.toggleLivePause()
        for _ in 0..<200 {
            if state.processingID == queuedBatch.id { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard state.processingID == queuedBatch.id,
              !state.isQueued(queuedBatch.id),
              state.livePaused,
              state.recordingMeetingID == active.id,
              state.isProgressActivelyAdvancing else {
            throw PisaError.message("Пауза активной live-расшифровки не запустила встречу из очереди")
        }

        // 3. Cancelling the queued batch meeting leaves live paused on the active recording.
        state.cancelProcessing(for: queuedBatch.id)
        try await waitForTranscriptionToStop(state)
        guard state.processingID == nil,
              state.livePaused,
              state.recordingMeetingID == active.id else {
            throw PisaError.message("Отмена встречи из очереди сбросила паузу активной записи")
        }

        // 4. Starting a saved meeting in .resume mode preserves livePaused on the active recording.
        state.enqueue(queuedResume.id)
        guard state.processingID == queuedResume.id, state.livePaused else {
            throw PisaError.message("Запуск .resume встречи сбросил паузу активной записи")
        }

        // 5. Resuming live while another meeting is processing queues the active recording.
        state.toggleLivePause()
        guard state.isQueued(active.id),
              !state.livePaused,
              state.processingID == queuedResume.id,
              !state.canUseTurboTranscription(active.id) else {
            throw PisaError.message("Снятие паузы во время обработки другой встречи не поставило активную запись в очередь")
        }

        // 6. Removing the active recording from the queue restores livePaused.
        state.cancelQueued(active.id)
        guard !state.isQueued(active.id), state.livePaused else {
            throw PisaError.message("Удаление активной записи из очереди не вернуло её на паузу")
        }

        // 7. Re-queueing the active recording and stopping the foreground job auto-resumes live.
        state.toggleLivePause()
        guard state.isQueued(active.id), !state.livePaused else {
            throw PisaError.message("Повторное снятие паузы не поставило активную запись в очередь")
        }
        state.cancelProcessing(for: queuedResume.id)
        for _ in 0..<200 {
            if state.processingID == active.id { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard state.processingID == active.id,
              !state.isQueued(active.id),
              !state.livePaused,
              state.recordingMeetingID == active.id else {
            throw PisaError.message("Активная запись не возобновила live-расшифровку после завершения другой встречи")
        }

        // 8. Pausing with an empty queue frees processingID, and unpausing resumes live immediately.
        state.toggleLivePause()
        try await waitForTranscriptionToStop(state)
        guard state.processingID == nil,
              state.livePaused,
              state.recordingMeetingID == active.id else {
            throw PisaError.message("Пауза при пустой очереди не освободила processingID")
        }
        state.toggleLivePause()
        guard state.processingID == active.id, !state.livePaused else {
            throw PisaError.message("Снятие паузы при пустой очереди не возобновило live-расшифровку сразу")
        }

        // 9. Stopping recording while paused clears livePaused and leaves nothing stuck in pending.
        state.toggleLivePause()
        try await waitForTranscriptionToStop(state)
        guard state.livePaused else {
            throw PisaError.message("Не удалось перевести запись на паузу перед остановкой")
        }
        await state.stopRecording(manual: true)
        guard !state.livePaused,
              state.recordingMeetingID == nil,
              !state.isQueued(active.id),
              !state.hasQueuedTranscriptions else {
            throw PisaError.message("Остановка записи на паузе оставила livePaused или задачу в очереди")
        }
    }

    static func testQueueClearsAndReportsWhenModelMissing() async throws {
        let directRoot = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Missing-Model-Direct-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directRoot) }
        let directState = AppState(rootURL: directRoot)
        directState.modelSetup.phase = .ready
        let single = Meeting(title: "Одиночная встреча", source: directState.source)
        directState.update(single)
        directState.enqueue(single.id)
        let savedSingle = try directState.library.read(single.id)
        guard !directState.hasQueuedTranscriptions,
              !directState.isQueued(single.id),
              directState.processingID == nil,
              directState.canModify(savedSingle),
              savedSingle.status == .failed,
              savedSingle.error != nil,
              directState.meetings.first(where: { $0.id == single.id })?.status == .failed,
              directState.message != nil,
              directState.modelSetup.presented,
              !directState.modelReady else {
            throw PisaError.message("Очередь с отсутствующей моделью потеряла встречу молча или оставила её в очереди")
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Missing-Model-Queue-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        try prepareModelPath(for: state)
        let blocker = Meeting(title: "Текущая", source: state.source)
        let first = Meeting(title: "Первая в очереди", source: state.source)
        let second = Meeting(title: "Вторая в очереди", source: state.source)
        var ready = Meeting(title: "Готовая в очереди", source: state.source)
        ready.status = .ready
        ready.segments = [.init(start: 0, end: 1, speaker: "Я", text: "Готово")]
        for meeting in [blocker, first, second, ready] { state.update(meeting) }

        state.enqueue(blocker.id)
        state.enqueue(first.id)
        state.enqueue(second.id)
        state.enqueue(ready.id, reprocess: true)
        guard state.processingID == blocker.id,
              state.isQueued(first.id), state.isQueued(second.id), state.isQueued(ready.id),
              !state.canModify(first), !state.canModify(second), !state.canModify(ready) else {
            throw PisaError.message("Не удалось подготовить очередь перед удалением модели")
        }

        let modelDirectory = root.appendingPathComponent("Models/" + SpeechModelFiles.primaryDirectoryName)
        try FileManager.default.removeItem(at: modelDirectory)
        state.cancelProcessing(for: blocker.id)
        try await waitForTranscriptionToStop(state)

        let updatedFirst = try state.library.read(first.id)
        let updatedSecond = try state.library.read(second.id)
        let updatedReady = try state.library.read(ready.id)
        guard !state.hasQueuedTranscriptions,
              !state.isQueued(first.id), !state.isQueued(second.id), !state.isQueued(ready.id),
              state.canModify(updatedFirst), state.canModify(updatedSecond), state.canModify(updatedReady),
              state.canTrash(updatedFirst), state.canTrash(updatedSecond), state.canTrash(updatedReady),
              updatedFirst.status == .failed, updatedFirst.error != nil,
              updatedSecond.status == .failed, updatedSecond.error != nil,
              state.meetings.first(where: { $0.id == first.id })?.status == .failed,
              state.meetings.first(where: { $0.id == second.id })?.status == .failed,
              updatedReady.status == .ready,
              state.message != nil,
              state.modelSetup.presented,
              !state.modelReady else {
            throw PisaError.message("runNext при отсутствии модели оставил хвост очереди заблокированным или не сообщил об ошибке")
        }
    }

    static func testSavingQuitBlockerClearsAfterStop() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Saving-QuitBlocker-Test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(rootURL: root)
        let meeting = Meeting(title: "Встреча для остановки", source: state.source)
        state.update(meeting)

        state.beginRecordingSession(meeting, automatic: false)
        guard case .recording(let recID, _) = state.activeQuitBlocker(), recID == meeting.id else {
            throw PisaError.message("activeQuitBlocker должен возвращать .recording во время записи")
        }
        if let blocker = state.activeQuitBlocker() {
            state.presentQuitBlocker(blocker)
        }
        guard case .recording = state.quitBlocker else {
            throw PisaError.message("Не удалось показать quitBlocker для записи")
        }

        state.recording = false
        state.starting = true
        guard state.quitBlocker == nil,
              case .saving(let savingID, _) = state.activeQuitBlocker(), savingID == meeting.id else {
            throw PisaError.message("Переход к сохранению не сбросил .recording или не вернул .saving")
        }
        if let savingBlocker = state.activeQuitBlocker() {
            state.presentQuitBlocker(savingBlocker)
        }
        guard case .saving = state.quitBlocker else {
            throw PisaError.message("Не удалось показать quitBlocker для сохранения")
        }
        state.starting = false
        guard state.quitBlocker == nil, state.activeQuitBlocker() == nil else {
            throw PisaError.message("quitBlocker .saving должен сбрасываться после завершения сохранения")
        }

        state.beginRecordingSession(meeting, automatic: false)
        if let blocker = state.activeQuitBlocker() {
            state.presentQuitBlocker(blocker)
        }
        await state.stopRecording(manual: true)
        guard !state.recording, !state.starting, state.quitBlocker == nil, state.activeQuitBlocker() == nil else {
            throw PisaError.message("stopRecording не сбросил quitBlocker после остановки записи")
        }
    }

    private static func prepareModelPath(for state: AppState) throws {
        // The test covers task selection before inference. A live task waits for capture boundaries.
        let model = state.library.root.appendingPathComponent("Models/" + SpeechModelFiles.primaryDirectoryName)
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: model.appendingPathComponent("config.json"))
        state.modelSetup.phase = .ready
    }

    private static func waitForTranscriptionToStop(_ state: AppState) async throws {
        for _ in 0..<200 {
            if state.processingID == nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PisaError.message("Обработка не остановилась")
    }

    static func run() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Interface-Preview-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let preview = try InterfacePreview(root: root)
        preview.window.center(); preview.window.makeKeyAndOrderFront(nil)
        preview.window.makeFirstResponder(nil)
        app.activate(ignoringOtherApps: true)
        withExtendedLifetime(preview) { app.run() }
    }
}

private struct InterfacePreviewRoot: View {
    @ObservedObject var state: AppState
    @ObservedObject var setup: ModelSetup
    var body: some View {
        MainView().environmentObject(state)
            .sheet(isPresented: $setup.presented) { ModelSetupView(setup: setup, onReady: {}) }
    }
}
