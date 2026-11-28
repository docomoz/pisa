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

    @State private var query = ""
    @State private var queryFocused = false
    @State private var listMode = false
    @State private var listDraft = ""
    @State private var error: String?
    @State private var notice: String?
    @State private var noticeID = UUID()
    @State private var revealText: String?
    @State private var highlighted: Int?
    @State private var scrollTarget: Int?
    @State private var editingEntry: VocabularyDictionary.Entry?
    @State private var editText = ""
    @State private var editError: String?
    @State private var editFocused = false
    @State private var confirmingSpelling = false
    @State private var pendingSingleTerm = ""
    @State private var removal: (change: VocabularyDictionary.Removal, text: String)?
    @State private var keyboardResult: Int?
    @State private var resultsFocused = false
    @FocusState private var focusedChipControl: ChipControl?

    init(escapeCoordinator: SettingsEscapeCoordinator? = nil) {
        self.escapeCoordinator = escapeCoordinator
    }

    fileprivate enum ChipControl: Hashable {
        case edit(Int), remove(Int)

        var entryID: Int {
            switch self {
            case .edit(let id), .remove(let id): id
            }
        }
    }

    private static let batchSeparators = CharacterSet(charactersIn: ",;\r\n")

    private var entries: [VocabularyDictionary.Entry] {
        VocabularyDictionary.entries(in: state.preferences.vocabulary)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var queryParts: [String] {
        query
            .components(separatedBy: Self.batchSeparators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var queryPreview: VocabularyDictionary.Batch {
        VocabularyDictionary.preview(query, vocabulary: state.preferences.vocabulary)
    }

    private var filtered: [VocabularyDictionary.Entry] {
        let sorted = entries.sorted { $0.text.localizedStandardCompare($1.text) == .orderedAscending }
        guard !trimmedQuery.isEmpty, queryParts.count <= 1 else { return sorted }
        return sorted.filter { $0.text.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    private var canAddQuery: Bool {
        guard !queryParts.isEmpty else { return false }
        return !queryPreview.additions.isEmpty
    }

    private var addButtonTitle: String {
        let count = queryPreview.additions.count
        return count > 1 ? "Добавить (\(count))" : "Добавить"
    }

    private var canSaveInlineEdit: Bool {
        guard let editingEntry,
              let validated = try? VocabularyDictionary.validatedText(editText) else { return false }
        return validated != editingEntry.text
    }

    private var listDraftSummary: ListDraftDiff {
        ListDraftDiff(current: entries.map(\.text), draft: listDraft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
            headerRow

            if listMode {
                listEditorView
            } else {
                chipsModeView
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(DictionaryFindShortcut(onFind: focusUnifiedField).allowsHitTesting(false))
        .sheet(isPresented: $confirmingSpelling) {
            ConfirmationSheet(
                title: "Добавить «\(pendingSingleTerm)»?",
                message: "В словаре сохранится основная форма",
                actionTitle: "Добавить"
            ) { addQuery(confirmSpelling: true) }
        }
        .task(id: highlighted) {
            guard highlighted != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { highlighted = nil }
        }
        .task(id: noticeID) {
            guard notice != nil, revealText == nil else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { notice = nil }
        }
        .onAppear { registerEscapeHandler() }
        .onChange(of: editingEntry?.id) { _, _ in registerEscapeHandler() }
        .onChange(of: listMode) { _, _ in registerEscapeHandler() }
        .onChange(of: editText) { _, _ in editError = nil }
        .onDisappear { escapeCoordinator?.cancelInlineEdit = nil }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(alignment: .top, spacing: PisaDesign.Spacing.related) {
            SectionHeading(
                "Словарь распознавания",
                subtitle: "Нужное написание имён, названий и терминов ·\u{00a0}\(dictionaryCountCaption(entries.count))",
                style: .settingsPanel
            )
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
            .measuredForInterfaceTest(.dictionaryHeading)

            if listMode {
                screenButton("Таблицей") { exitListMode() }
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .measuredForInterfaceTest(.dictionaryListToggle)
            } else {
                screenButton("Текстом") { enterListMode() }
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .screenHelp("Редактировать словарь как текстовый список")
                    .measuredForInterfaceTest(.dictionaryListToggle)
            }
        }
    }

    // MARK: - Chips Mode

    @ViewBuilder
    private var chipsModeView: some View {
        let results = filtered
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
            HStack(spacing: PisaDesign.Spacing.related) {
                SearchField(
                    title: "Найти или добавить слово",
                    text: $query,
                    isFocused: $queryFocused,
                    onCommand: handleQueryCommand
                )
                .measuredForInterfaceTest(.dictionarySearch)
                .measuredForInterfaceTest(.dictionaryEntry)

                screenButton(addButtonTitle) { addQuery() }
                    .actionButton(.primary)
                    .disabled(!canAddQuery)
                    .fixedSize(horizontal: true, vertical: false)
                    .measuredForInterfaceTest(.dictionaryAdd)
            }

            queryContextHint
        }

        statusBar

        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                    if entries.isEmpty {
                        emptyDictionaryCard
                    } else if results.isEmpty {
                        emptySearchCard
                    } else {
                        VStack(spacing: PisaDesign.Spacing.none) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, entry in
                                Group {
                                    if editingEntry?.id == entry.id {
                                        inlineEditRow(for: entry)
                                    } else {
                                        termTableRow(for: entry)
                                    }
                                }
                                .measuredForInterfaceTest(.dictionaryRow(entry.id))
                                .id(entry.id)

                                if index < results.count - 1 {
                                    Divider()
                                        .padding(.leading, PisaDesign.Spacing.related)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.paper, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                                .strokeBorder(Color.black.opacity(0.09), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, PisaDesign.Spacing.content)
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
            .onChange(of: focusedChipControl) { _, control in
                if let control { proxy.scrollTo(control.entryID) }
            }
            .onChange(of: scrollTarget) { _, target in
                if let target { withAnimation { proxy.scrollTo(target, anchor: .center) } }
            }
        }
    }

    @ViewBuilder
    private var queryContextHint: some View {
        if queryParts.isEmpty {
            SupportingText(
                "В начальной форме, можно списком через запятую — падежи учтутся автоматически",
                style: PisaDesign.Typography.caption
            )
        } else if queryParts.count > 1 {
            let preview = queryPreview
            let summary: String = {
                if preview.additions.isEmpty {
                    return "Все указанные термины уже есть в словаре"
                }
                var parts = ["Будет добавлено: \(preview.additions.count)"]
                if !preview.duplicates.isEmpty { parts.append("дублей: \(preview.duplicates.count)") }
                if !preview.invalid.isEmpty { parts.append("пропущено некорректных: \(preview.invalid.count)") }
                return parts.joined(separator: " · ")
            }()
            SupportingText(summary, style: PisaDesign.Typography.caption)
        } else {
            let preview = queryPreview
            if preview.additions.isEmpty {
                if !preview.invalid.isEmpty {
                    SupportingText(VocabularyDictionary.Failure.invalid.localizedDescription, style: PisaDesign.Typography.caption)
                        .foregroundStyle(Color.recordingRed)
                } else {
                    SupportingText("Уже есть в словаре — нажмите на строку, чтобы изменить", style: PisaDesign.Typography.caption)
                }
            } else {
                SupportingText("Нажмите Enter или «Добавить», чтобы сохранить «\(trimmedQuery)»", style: PisaDesign.Typography.caption)
            }
        }
    }

    @ViewBuilder
    private var statusBar: some View {
        if let error {
            SupportingText(error, style: PisaDesign.Typography.caption)
                .foregroundStyle(Color.recordingRed)
        }

        if let editError, editingEntry != nil {
            SupportingText(editError, style: PisaDesign.Typography.caption)
                .foregroundStyle(Color.recordingRed)
        }

        if let removal {
            HStack(spacing: PisaDesign.Spacing.related) {
                screenText("Удалено «\(removal.text)»")
                    .textStyle(PisaDesign.Typography.caption)
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                Spacer(minLength: PisaDesign.Spacing.inline)
                screenButton("Отменить", action: undo)
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .measuredForInterfaceTest(.dictionaryUndo)
            }
            .padding(.horizontal, PisaDesign.Spacing.related)
            .padding(.vertical, PisaDesign.Spacing.inline)
            .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
        }

        if let notice {
            HStack(spacing: PisaDesign.Spacing.related) {
                SupportingText(notice, style: PisaDesign.Typography.caption)
                    .foregroundStyle(Color.moss)
                if let revealText {
                    screenButton("Показать") { reveal(revealText) }
                        .actionButton(size: .small)
                }
            }
        }
    }

    private var emptyDictionaryCard: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
            SectionHeading(
                "Словарь пока пуст",
                subtitle: "Добавьте имена, названия проектов и термины, которые Pisa записывает неточно",
                style: .settingsSection
            )
            SupportingText("Например: 2ГИС, Parakeet, идея-фикс", style: PisaDesign.Typography.caption)
        }
        .padding(PisaDesign.Spacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainSurface()
    }

    private var emptySearchCard: some View {
        HStack(spacing: PisaDesign.Spacing.related) {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                screenText("«\(trimmedQuery)» нет в словаре")
                    .textStyle(PisaDesign.Typography.detailStrong)
                SupportingText("Нажмите «Добавить», чтобы сохранить термин", style: PisaDesign.Typography.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            screenButton("Очистить") { query = "" }
                .actionButton(size: .small)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(PisaDesign.Spacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainSurface()
    }

    private func termTableRow(for entry: VocabularyDictionary.Entry) -> some View {
        let isKeyboardResult = resultsFocused && keyboardResult == entry.id
        let isHighlighted = highlighted == entry.id || isKeyboardResult
        let highlightQuery = queryParts.count <= 1 ? trimmedQuery : ""
        return VocabularyTableRow(
            entry: entry,
            highlightQuery: highlightQuery,
            highlighted: isHighlighted,
            focusedControl: $focusedChipControl,
            onEdit: { beginEditing(entry) },
            onDelete: { delete(entry) }
        )
    }

    private func inlineEditRow(for entry: VocabularyDictionary.Entry) -> some View {
        HStack(spacing: PisaDesign.Spacing.inline) {
            SingleLineTextField(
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .measuredForInterfaceTest(.dictionaryEdit)

            Button(action: saveInlineEdit) {
                Image(systemName: "checkmark")
                    .font(PisaDesign.Typography.Icon.small)
                    .foregroundStyle(canSaveInlineEdit ? Color.moss : Color.disabledInk)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .shapeAwarePlainButton()
            .disabled(!canSaveInlineEdit)
            .screenHelp("Сохранить изменение")
            .accessibilityLabel("Сохранить изменение")

            Button(action: cancelInlineEdit) {
                Image(systemName: "xmark")
                    .font(PisaDesign.Typography.Icon.small)
                    .foregroundStyle(Color.mutedInk)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .shapeAwarePlainButton()
            .screenHelp("Отменить")
            .accessibilityLabel("Отменить редактирование")
        }
        .padding(.horizontal, PisaDesign.Spacing.related)
        .padding(.vertical, PisaDesign.Spacing.compact)
        .frame(minHeight: PisaDesign.Metrics.regularHeight)
        .background(Color.moss.opacity(0.08))
    }

    // MARK: - List Mode (Bulk Text Editor)

    private var listEditorView: some View {
        let diff = listDraftSummary
        return VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
            SupportingText(
                "По одному термину на строку или через запятую. Удобно вставить список целиком или быстро почистить лишнее.",
                style: PisaDesign.Typography.caption
            )

            TextEditor(text: $listDraft)
                .textStyle(PisaDesign.Typography.detail)
                .scrollContentBackground(.hidden)
                .padding(PisaDesign.Spacing.related)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
                .overlay {
                    RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                        .strokeBorder(Color.mutedInk.opacity(0.22), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .measuredForInterfaceTest(.dictionaryListEditor)

            if let error {
                SupportingText(error, style: PisaDesign.Typography.caption)
                    .foregroundStyle(Color.recordingRed)
            }

            HStack(spacing: PisaDesign.Spacing.related) {
                SupportingText(diff.summaryText, style: PisaDesign.Typography.caption)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)

                screenButton("Отмена") { exitListMode() }
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)

                screenButton("Сохранить список") { saveListDraft() }
                    .actionButton(.primary, size: .small)
                    .disabled(!diff.hasChanges)
                    .fixedSize(horizontal: true, vertical: false)
                    .measuredForInterfaceTest(.dictionaryListSave)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Actions

    private func enterListMode() {
        cancelInlineEdit()
        error = nil
        listDraft = entries
            .sorted { $0.text.localizedStandardCompare($1.text) == .orderedAscending }
            .map(\.text)
            .joined(separator: "\n")
        listMode = true
    }

    private func exitListMode() {
        listMode = false
        error = nil
    }

    private func saveListDraft() {
        perform {
            let preview = VocabularyDictionary.preview(listDraft, vocabulary: "")
            let previousCount = entries.count
            let nextVocabulary = preview.additions.joined(separator: "\n")
            try state.saveVocabulary(nextVocabulary)
            listMode = false
            removal = nil
            query = ""
            let diff = preview.additions.count - previousCount
            if !preview.duplicates.isEmpty {
                showNotice("Список сохранён · \(dictionaryCountCaption(preview.additions.count)) (пропущено дублей: \(preview.duplicates.count))")
            } else if diff > 0 {
                showNotice("Список сохранён · \(addedTermsCaption(diff))")
            } else {
                showNotice("Список сохранён · \(dictionaryCountCaption(preview.additions.count))")
            }
        }
    }

    private func registerEscapeHandler() {
        escapeCoordinator?.cancelInlineEdit = {
            if editingEntry != nil {
                cancelInlineEdit()
                return true
            }
            if listMode {
                exitListMode()
                return true
            }
            if !query.isEmpty {
                query = ""
                return true
            }
            return false
        }
    }

    private func focusUnifiedField() {
        if listMode { return }
        queryFocused = true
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

    private func handleQueryCommand(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            guard canAddQuery else { return false }
            addQuery()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            guard !query.isEmpty else { return false }
            query = ""
            return true
        case #selector(NSResponder.insertTab(_:)):
            guard !trimmedQuery.isEmpty, let first = filtered.first else { return false }
            keyboardResult = first.id
            resultsFocused = true
            return true
        default:
            return false
        }
    }

    private func handleResultCommand(_ command: Selector) -> Bool {
        let results = filtered
        guard !results.isEmpty else { return false }
        let index = results.firstIndex { $0.id == keyboardResult } ?? 0
        switch command {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)),
             #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:)):
            let step = (command == #selector(NSResponder.moveDown(_:)) || command == #selector(NSResponder.moveRight(_:))) ? 1 : -1
            let next = min(results.count - 1, max(0, index + step))
            keyboardResult = results[next].id
        case #selector(NSResponder.insertNewline(_:)):
            beginEditing(results[index])
        case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)):
            delete(results[index])
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.insertBacktab(_:)),
             #selector(NSResponder.insertTab(_:)):
            resultsFocused = false
            queryFocused = true
        default:
            return false
        }
        return true
    }

    private func perform(_ operation: () throws -> Void) {
        do { try operation(); error = nil }
        catch { self.error = "Не удалось сохранить словарь: " + error.localizedDescription }
    }

    private func showNotice(_ text: String, reveal: String? = nil) {
        notice = text
        revealText = reveal
        noticeID = UUID()
    }

    private func addQuery(confirmSpelling: Bool = false) {
        perform {
            let parts = queryParts
            guard !parts.isEmpty else { throw VocabularyDictionary.Failure.empty }

            let current = state.preferences.vocabulary
            let preview = VocabularyDictionary.preview(query, vocabulary: current)

            if parts.count == 1 {
                let literal = try VocabularyDictionary.validatedText(parts[0])
                guard let canonical = preview.additions.first else {
                    if let existing = existingEntry(matching: literal) {
                        showNotice("Уже есть в словаре: «\(existing)»", reveal: existing)
                    } else {
                        showNotice("Уже есть в словаре")
                    }
                    return
                }
                if canonical != literal && !confirmSpelling {
                    pendingSingleTerm = canonical
                    confirmingSpelling = true
                    return
                }
                try state.saveVocabulary(preview.vocabulary)
                query = ""
                queryFocused = true
                removal = nil
                showNotice("Добавлено: \(canonical)")
                reveal(canonical, clearSearch: false)
                return
            }

            guard !preview.additions.isEmpty else {
                if let firstDuplicate = preview.duplicates.first {
                    let existing = existingEntry(matching: firstDuplicate)
                    let message = preview.duplicates.count == 1 && existing != nil
                        ? "Уже есть в словаре: «\(existing!)»"
                        : "Все указанные термины уже есть в словаре"
                    showNotice(message, reveal: existing)
                    return
                }
                throw VocabularyDictionary.Failure.invalid
            }

            try state.saveVocabulary(preview.vocabulary)
            query = ""
            queryFocused = true
            removal = nil
            var message = addedTermsCaption(preview.additions.count)
            if !preview.duplicates.isEmpty {
                message += ". Пропущено дублей: \(preview.duplicates.count)."
            }
            showNotice(message)
            if let lastAdded = preview.additions.last {
                reveal(lastAdded, clearSearch: false)
            }
        }
    }

    private func existingEntry(matching term: String) -> String? {
        entries.first { VocabularyDictionary.preview(term, vocabulary: $0.text).additions.isEmpty }?.text
    }

    private func reveal(_ text: String, clearSearch: Bool = true) {
        if clearSearch { query = "" }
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
            removal = (change, entry.text)
            notice = nil
            revealText = nil
        }
    }

    private func undo() {
        guard let removal else { return }
        perform {
            try state.saveVocabulary(removal.change.restoring(in: state.preferences.vocabulary))
            self.removal = nil
        }
    }
}

private struct VocabularyTableRow: View {
    let entry: VocabularyDictionary.Entry
    let highlightQuery: String
    let highlighted: Bool
    var focusedControl: FocusState<VocabularyDictionaryView.ChipControl?>.Binding
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var hovered = false

    private var showsActionsClearly: Bool {
        hovered || highlighted
            || focusedControl.wrappedValue == .edit(entry.id)
            || focusedControl.wrappedValue == .remove(entry.id)
    }

    private var rowBackground: Color {
        if highlighted { return Color.moss.opacity(0.12) }
        return hovered ? PisaDesign.Colors.secondary : .clear
    }

    var body: some View {
        HStack(spacing: PisaDesign.Spacing.inline) {
            Button(action: onEdit) {
                screenText(entry.text, highlighting: highlightQuery)
                    .textStyle(PisaDesign.Typography.detail)
                    .foregroundStyle(Color.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, PisaDesign.Spacing.inline)
                    .contentShape(Rectangle())
            }
            .shapeAwarePlainButton()
            .focused(focusedControl, equals: .edit(entry.id))
            .accessibilityLabel(typographicText("Изменить «\(entry.text)»"))
            .accessibilityAddTraits(highlighted ? .isSelected : [])
            .measuredForInterfaceTest(.dictionaryResult)

            HStack(spacing: PisaDesign.Spacing.hairline) {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(PisaDesign.Typography.Icon.small)
                        .foregroundStyle(Color.mutedInk)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .shapeAwarePlainButton()
                .screenHelp("Изменить «\(entry.text)»")
                .accessibilityHidden(true)

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(PisaDesign.Typography.Icon.small)
                        .foregroundStyle(hovered ? Color.ink : Color.mutedInk)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .shapeAwarePlainButton()
                .focused(focusedControl, equals: .remove(entry.id))
                .screenHelp("Удалить «\(entry.text)»")
                .accessibilityLabel(typographicText("Удалить «\(entry.text)»"))
                .measuredForInterfaceTest(.dictionaryDelete(entry.id))
            }
            .opacity(showsActionsClearly ? 1 : 0.25)
        }
        .padding(.horizontal, PisaDesign.Spacing.related)
        .frame(minHeight: PisaDesign.Metrics.regularHeight)
        .background(rowBackground)
        .onHover { hovered = $0 }
    }
}

private struct ListDraftDiff {
    let added: Int
    let removed: Int
    let duplicates: Int
    let invalid: Int
    let total: Int
    let hasChanges: Bool

    init(current: [String], draft: String) {
        let parsed = VocabularyDictionary.preview(draft, vocabulary: "")
        let currentKeys = Set(current.map { $0.lowercased() })
        let nextKeys = Set(parsed.additions.map { $0.lowercased() })
        added = nextKeys.subtracting(currentKeys).count
        removed = currentKeys.subtracting(nextKeys).count
        duplicates = parsed.duplicates.count
        invalid = parsed.invalid.count
        total = parsed.additions.count
        hasChanges = Set(current) != Set(parsed.additions)
    }

    var summaryText: String {
        if !hasChanges && duplicates == 0 && invalid == 0 {
            return "Без изменений · \(dictionaryCountCaption(total))"
        }
        var parts: [String] = []
        if added > 0 { parts.append("+\(added) новых") }
        if removed > 0 { parts.append("−\(removed) удалено") }
        if parts.isEmpty { parts.append(dictionaryCountCaption(total)) }
        if duplicates > 0 { parts.append("дублей: \(duplicates)") }
        if invalid > 0 { parts.append("пропущено: \(invalid)") }
        return parts.joined(separator: " · ")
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
