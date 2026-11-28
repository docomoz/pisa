import SwiftUI
import AppKit

extension AppState {
    /// Publish only after the complete current preferences have been written atomically.
    func saveVocabulary(_ vocabulary: String) throws {
        var updated = preferences
        updated.vocabulary = vocabulary
        if !demo { try library.savePreferences(updated) }
        preferences = updated
    }
}

struct VocabularyDictionaryView: View {
    @EnvironmentObject private var state: AppState
    let escapeCoordinator: SettingsEscapeCoordinator?

    @State private var search = ""
    @State private var searchRevealed = false
    @State private var input = ""
    @State private var error: String?
    @State private var notice: String?
    @State private var revealText: String?
    @State private var highlighted: Int?
    @State private var scrollTarget: Int?
    @State private var editingEntry: VocabularyDictionary.Entry?
    @State private var editText = ""
    @State private var editError: String?
    @State private var editFocused = false
    @State private var confirmingSpelling = false
    @State private var pendingSingleTerm = ""
    @State private var removal: VocabularyDictionary.Removal?
    @State private var inputFocused = false
    @State private var searchFocused = false
    @State private var keyboardResult: Int?
    @State private var resultsFocused = false
    @FocusState private var focusedRowControl: RowControl?

    init(escapeCoordinator: SettingsEscapeCoordinator? = nil) {
        self.escapeCoordinator = escapeCoordinator
    }

    private enum RowControl: Hashable {
        case edit(Int), menu(Int)

        var entryID: Int {
            switch self {
            case .edit(let id), .menu(let id): id
            }
        }
    }

    private static let searchThreshold = 8
    private static let batchSeparators = CharacterSet(charactersIn: ",;\r\n")

    private var entries: [VocabularyDictionary.Entry] {
        VocabularyDictionary.entries(in: state.preferences.vocabulary)
    }

    private var showsSearchField: Bool {
        entries.count >= Self.searchThreshold || !search.isEmpty || searchRevealed
    }

    private var filtered: [VocabularyDictionary.Entry] {
        entries.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) }
            .sorted { $0.text.localizedStandardCompare($1.text) == .orderedAscending }
    }

    private var canSaveInlineEdit: Bool {
        guard let editingEntry,
              let validated = try? VocabularyDictionary.validatedText(editText) else { return false }
        return validated != editingEntry.text
    }

    var body: some View {
        let results = filtered
        let trimmedSearch = search.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
            SectionHeading(
                "Словарь распознавания",
                subtitle: "Нужное написание имён, названий и специальных слов ·\u{00a0}\(dictionaryCountCaption(entries.count))",
                style: .settingsPanel
            )
            .monospacedDigit()
            .measuredForInterfaceTest(.dictionaryHeading)

            VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                HStack(spacing: PisaDesign.Spacing.related) {
                    FormTextField(
                        title: "Слово или список через запятую",
                        text: $input,
                        isFocused: $inputFocused,
                        onSubmit: { add() }
                    )
                    .measuredForInterfaceTest(.dictionaryEntry)
                    screenButton("Добавить") { add() }
                        .actionButton(.primary)
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .fixedSize(horizontal: true, vertical: false)
                        .measuredForInterfaceTest(.dictionaryAdd)
                }
                SupportingText(
                    "В начальной форме: 2ГИС, Parakeet, идея-фикс — падежи учтутся автоматически",
                    style: PisaDesign.Typography.caption
                )
            }

            if let error {
                SupportingText(error, style: PisaDesign.Typography.caption).foregroundStyle(Color.recordingRed)
            }

            if let notice {
                HStack(spacing: PisaDesign.Spacing.related) {
                    SupportingText(notice, style: PisaDesign.Typography.caption)
                    if let revealText {
                        screenButton("Показать запись") { reveal(revealText) }
                            .actionButton(size: .small)
                    }
                }
            }

            if removal != nil {
                HStack(spacing: PisaDesign.Spacing.related) {
                    SupportingText("Запись удалена", style: PisaDesign.Typography.caption)
                    screenButton("Отменить удаление", action: undo)
                        .actionButton(size: .small)
                }
            }

            if showsSearchField {
                SearchField(
                    title: typographicText("Поиск по словарю"),
                    text: $search,
                    isFocused: $searchFocused,
                    onCommand: handleSearchCommand
                )
                .measuredForInterfaceTest(.dictionarySearch)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                        if entries.isEmpty {
                            SupportingText("Добавьте имена и названия, которые Pisa записывает неточно", style: PisaDesign.Typography.caption)
                        } else if results.isEmpty {
                            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                                SectionHeading("Ничего не найдено", style: .settingsSection)
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: PisaDesign.Spacing.related) {
                                        emptySearchActions(trimmedSearch: trimmedSearch)
                                    }
                                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                                        emptySearchActions(trimmedSearch: trimmedSearch)
                                    }
                                }
                            }
                            .padding(PisaDesign.Spacing.content)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .plainSurface()
                        }
                        ForEach(results) { entry in
                            Group {
                                if editingEntry?.id == entry.id {
                                    inlineEditorRow(for: entry)
                                } else {
                                    normalRow(for: entry)
                                }
                            }
                            .measuredForInterfaceTest(.dictionaryRow(entry.id))
                            .id(entry.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, PisaDesign.Spacing.compact)
                }
                .scrollEdgeFade(.paper)
                .background(ListKeyboardFocus(isFocused: $resultsFocused, onCommand: handleResultCommand))
                .onChange(of: resultsFocused) { _, focused in
                    if focused, let id = keyboardResult ?? results.first?.id {
                        keyboardResult = id
                        proxy.scrollTo(id)
                    }
                }
                .onChange(of: keyboardResult) { _, id in
                    if resultsFocused, let id { proxy.scrollTo(id) }
                }
                .onChange(of: focusedRowControl) { _, control in
                    if let control { proxy.scrollTo(control.entryID) }
                }
                .onChange(of: scrollTarget) { _, target in
                    if let target { withAnimation { proxy.scrollTo(target, anchor: .center) } }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(DictionaryFindShortcut(onFind: openAndFocusSearch).allowsHitTesting(false))
        .sheet(isPresented: $confirmingSpelling) {
            ConfirmationSheet(
                title: "Добавить «\(pendingSingleTerm)»?",
                message: "В словаре сохранится основная форма",
                actionTitle: "Добавить"
            ) { add(confirmSpelling: true) }
        }
        .task(id: highlighted) {
            guard highlighted != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { highlighted = nil }
        }
        .onAppear { registerEscapeHandler() }
        .onChange(of: editingEntry?.id) { _, _ in registerEscapeHandler() }
        .onChange(of: editText) { _, _ in editError = nil }
        .onDisappear { escapeCoordinator?.cancelInlineEdit = nil }
    }

    @ViewBuilder
    private func emptySearchActions(trimmedSearch: String) -> some View {
        screenButton("Очистить поиск") { search = "" }
            .actionButton(size: .small)
            .fixedSize(horizontal: true, vertical: false)
        if !trimmedSearch.isEmpty, (try? VocabularyDictionary.validatedText(trimmedSearch)) != nil {
            screenButton("Добавить «\(trimmedSearch)» в словарь") {
                addFromSearch(trimmedSearch)
            }
            .actionButton(.primary, size: .small)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func normalRow(for entry: VocabularyDictionary.Entry) -> some View {
        let isKeyboardResult = resultsFocused && keyboardResult == entry.id
        return HStack(spacing: PisaDesign.Spacing.none) {
            Button { beginEditing(entry) } label: {
                screenText(entry.text, highlighting: search)
                    .textStyle(PisaDesign.Typography.detail)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .measuredForInterfaceTest(.dictionaryResult)
                    .padding(.horizontal, PisaDesign.Spacing.related)
                    .padding(.vertical, PisaDesign.Spacing.compact)
                    .frame(minHeight: PisaDesign.Metrics.smallHeight + 2 * PisaDesign.Spacing.compact)
                    .contentShape(Rectangle())
            }
            .shapeAwarePlainButton()
            .focused($focusedRowControl, equals: .edit(entry.id))
            .accessibilityLabel(typographicText("Изменить «\(entry.text)»"))
            .accessibilityAddTraits(isKeyboardResult ? .isSelected : [])

            SettingsRowMenu(help: "Действия с записью словаря", accessibilityTitle: "Действия с записью «\(entry.text)»") {
                [
                    NativeActionMenuItem("Изменить") { beginEditing(entry) },
                    NativeActionMenuItem("Удалить") { delete(entry) },
                ]
            }
            .focused($focusedRowControl, equals: .menu(entry.id))
            .padding(.trailing, PisaDesign.Spacing.related)
        }
        .settingsRowHighlight(highlighted == entry.id || isKeyboardResult)
    }

    private func inlineEditorRow(for entry: VocabularyDictionary.Entry) -> some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                FormTextField(
                    title: "Слово или название",
                    text: $editText,
                    isFocused: $editFocused,
                    accessibilityTitle: "Изменить запись словаря",
                    onSubmit: saveInlineEdit,
                    onCommand: { command in
                        if command == #selector(NSResponder.cancelOperation(_:)) {
                            cancelInlineEdit()
                            return true
                        }
                        return false
                    }
                )
                .measuredForInterfaceTest(.dictionaryEdit)

                screenButton("Сохранить", action: saveInlineEdit)
                    .actionButton(.primary)
                    .disabled(!canSaveInlineEdit)
                    .fixedSize(horizontal: true, vertical: false)

                screenButton("Отмена", action: cancelInlineEdit)
                    .actionButton()
                    .fixedSize(horizontal: true, vertical: false)
            }
            if let editError {
                SupportingText(editError, style: PisaDesign.Typography.caption)
                    .foregroundStyle(Color.recordingRed)
            }
        }
        .padding(PisaDesign.Spacing.inline)
        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
    }

    private func registerEscapeHandler() {
        escapeCoordinator?.cancelInlineEdit = {
            guard editingEntry != nil else { return false }
            cancelInlineEdit()
            return true
        }
    }

    private func openAndFocusSearch() {
        searchRevealed = true
        searchFocused = true
    }

    private func beginEditing(_ entry: VocabularyDictionary.Entry) {
        editingEntry = entry
        editText = entry.text
        editError = nil
        resultsFocused = false
        editFocused = true
    }

    private func cancelInlineEdit() {
        editingEntry = nil
        editText = ""
        editError = nil
        editFocused = false
    }

    private func saveInlineEdit() {
        guard let entry = editingEntry else { return }
        do {
            let validated = try VocabularyDictionary.validatedText(editText)
            if validated == entry.text {
                cancelInlineEdit()
                return
            }
            let updated = try VocabularyDictionary.replacing(entry, with: editText, in: state.preferences.vocabulary)
            try state.saveVocabulary(updated)
            editingEntry = nil
            editError = nil
            editFocused = false
            notice = nil
            revealText = nil
            reveal(validated, clearSearch: false)
        } catch {
            editError = error.localizedDescription
        }
    }

    private func handleSearchCommand(_ command: Selector) -> Bool {
        guard command == #selector(NSResponder.insertTab(_:)), !search.isEmpty, let first = filtered.first else { return false }
        keyboardResult = first.id
        resultsFocused = true
        return true
    }

    private func handleResultCommand(_ command: Selector) -> Bool {
        let results = filtered
        guard !results.isEmpty else { return false }
        let index = results.firstIndex { $0.id == keyboardResult } ?? 0
        switch command {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            let step = command == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            let next = min(results.count - 1, max(0, index + step))
            keyboardResult = results[next].id
        case #selector(NSResponder.insertNewline(_:)):
            beginEditing(results[index])
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.insertBacktab(_:)):
            resultsFocused = false
            if showsSearchField { searchFocused = true } else { inputFocused = true }
        case #selector(NSResponder.insertTab(_:)):
            resultsFocused = false
            inputFocused = true
        default:
            return false
        }
        return true
    }

    private func perform(_ operation: () throws -> Void) {
        do { try operation(); error = nil }
        catch { self.error = "Не удалось сохранить словарь: " + error.localizedDescription }
    }

    private func add(confirmSpelling: Bool = false) {
        addRawInput(input, confirmSpelling: confirmSpelling, clearInputOnSuccess: true)
    }

    private func addFromSearch(_ term: String) {
        search = ""
        addRawInput(term, confirmSpelling: false, clearInputOnSuccess: false)
    }

    private func addRawInput(_ raw: String, confirmSpelling: Bool, clearInputOnSuccess: Bool) {
        perform {
            let parts = raw
                .components(separatedBy: Self.batchSeparators)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !parts.isEmpty else { throw VocabularyDictionary.Failure.empty }

            let current = state.preferences.vocabulary
            let preview = VocabularyDictionary.preview(raw, vocabulary: current)

            if parts.count == 1 {
                let literal = try VocabularyDictionary.validatedText(parts[0])
                guard let canonical = preview.additions.first else {
                    let existing = existingEntry(matching: literal)
                    if let existing {
                        notice = "Уже есть в словаре: «\(existing)»"
                        revealText = existing
                    } else {
                        notice = "Уже есть в словаре"
                        revealText = nil
                    }
                    return
                }
                if canonical != literal && !confirmSpelling {
                    pendingSingleTerm = canonical
                    confirmingSpelling = true
                    return
                }
                try state.saveVocabulary(preview.vocabulary)
                if clearInputOnSuccess {
                    input = ""
                    inputFocused = true
                }
                addedSingle(canonical)
                return
            }

            guard !preview.additions.isEmpty else {
                if let firstDuplicate = preview.duplicates.first {
                    let existing = existingEntry(matching: firstDuplicate)
                    if preview.duplicates.count == 1, let existing {
                        notice = "Уже есть в словаре: «\(existing)»"
                    } else {
                        notice = "Все указанные термины уже есть в словаре"
                    }
                    revealText = existing
                    return
                }
                throw VocabularyDictionary.Failure.invalid
            }

            try state.saveVocabulary(preview.vocabulary)
            if clearInputOnSuccess {
                input = ""
                inputFocused = true
            }
            var message = addedTermsCaption(preview.additions.count)
            if !preview.duplicates.isEmpty {
                message += ". Пропущено дублей: \(preview.duplicates.count)."
            }
            notice = message
            revealText = nil
            if let lastAdded = preview.additions.last {
                if !search.isEmpty && !lastAdded.localizedCaseInsensitiveContains(search) {
                    revealText = lastAdded
                } else {
                    reveal(lastAdded, clearSearch: false)
                }
            }
        }
    }

    private func existingEntry(matching term: String) -> String? {
        entries.first { VocabularyDictionary.preview(term, vocabulary: $0.text).additions.isEmpty }?.text
    }

    private func addedSingle(_ text: String) {
        notice = "Добавлено: \(text)"
        revealText = nil
        if !search.isEmpty && !text.localizedCaseInsensitiveContains(search) {
            revealText = text
        } else {
            reveal(text, clearSearch: false)
        }
    }

    private func reveal(_ text: String, clearSearch: Bool = true) {
        if clearSearch { search = "" }
        guard let entry = entries.last(where: { $0.text == text }) else { return }
        highlighted = entry.id
        scrollTarget = nil
        DispatchQueue.main.async { scrollTarget = entry.id }
        revealText = nil
    }

    private func delete(_ entry: VocabularyDictionary.Entry) {
        if editingEntry?.id == entry.id { cancelInlineEdit() }
        perform {
            let change = try VocabularyDictionary.removing(entry, from: state.preferences.vocabulary)
            try state.saveVocabulary(change.vocabulary)
            removal = change
            notice = nil
            revealText = nil
        }
    }

    private func undo() {
        guard let removal else { return }
        perform {
            try state.saveVocabulary(removal.restoring(in: state.preferences.vocabulary))
            self.removal = nil
        }
    }
}

private struct DictionaryFindShortcut: NSViewRepresentable {
    let onFind: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.onFind = onFind }

    final class MonitorView: NSView {
        var onFind: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.attachedSheet == nil else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                // Physical keyCode 3 is 'F' across Latin and Cyrillic layouts.
                if flags == .command && event.keyCode == 3 {
                    self.onFind?()
                    return nil
                }
                return event
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

private func dictionaryCountCaption(_ count: Int) -> String {
    let noun: String
    switch (count % 100, count % 10) {
    case (11...14, _): noun = "терминов"
    case (_, 1): noun = "термин"
    case (_, 2...4): noun = "термина"
    default: noun = "терминов"
    }
    return "\(count)\u{00a0}\(noun)"
}

private func addedTermsCaption(_ count: Int) -> String {
    switch (count % 100, count % 10) {
    case (11...14, _):
        return "Добавлено \(count)\u{00a0}терминов"
    case (_, 1):
        return "Добавлен \(count)\u{00a0}термин"
    case (_, 2...4):
        return "Добавлено \(count)\u{00a0}термина"
    default:
        return "Добавлено \(count)\u{00a0}терминов"
    }
}
