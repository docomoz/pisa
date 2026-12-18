import SwiftUI
import AppKit

extension AppState {
    /// Publish only after the complete current preferences have been written atomically.
    func saveVocabulary(_ vocabulary: String) throws {
        var updated = preferences
        updated.vocabulary = vocabulary
        updated.learnedTermHints = LearnedTermHints.pruned(updated.learnedTermHints, vocabulary: vocabulary)
        if !demo { try library.savePreferences(updated) }
        preferences = updated
    }
}

struct VocabularyDictionaryView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.windowTabOrder) private var tabOrder
    let escapeCoordinator: SettingsEscapeCoordinator?

    @State private var query = ""
    @State private var queryFocused = false
    @State private var listMode = false
    @State private var listDraft = ""
    @State private var confirmingDiscardList = false
    @State private var error: String?
    @State private var notice: String?
    @State private var noticeID = UUID()
    @State private var noticeQuery: String?
    @State private var revealText: String?
    @State private var highlighted: Int?
    @State private var scrollTarget: Int?
    @State private var editingEntry: VocabularyDictionary.Entry?
    @State private var confirmingSpelling = false
    @State private var pendingSingleTerm = ""
    @State private var removal: (change: VocabularyDictionary.Removal, text: String)?
    @State private var removalID = UUID()
    @State private var keyboardResult: Int?
    @State private var resultsFocused = false

    @State private var cache = ViewCache()
    @State private var listDraftAnalysis = VocabularyDictionary.ListDraftAnalysis(
        resolvedTerms: [],
        invalidTerms: [],
        added: 0,
        removed: 0,
        duplicates: 0,
        hasChanges: false
    )
    @State private var listDraftSnapshot: (vocabulary: String, draft: String)?
    @State private var listDraftAnalysisTask: Task<Void, Never>?

    init(escapeCoordinator: SettingsEscapeCoordinator? = nil) {
        self.escapeCoordinator = escapeCoordinator
    }

    fileprivate struct DisplayEntry: Identifiable, Equatable {
        let entry: VocabularyDictionary.Entry
        let displayText: String
        let deleteLabel: String

        var id: Int { entry.id }
    }

    private struct VocabularyCatalogCache {
        let vocabulary: String
        let sortedEntries: [DisplayEntry]

        init(vocabulary: String) {
            self.vocabulary = vocabulary
            self.sortedEntries = VocabularyDictionary.entries(in: vocabulary)
                .sorted { $0.text.localizedStandardCompare($1.text) == .orderedAscending }
                .map { entry in
                    DisplayEntry(
                        entry: entry,
                        displayText: typographicText(entry.text),
                        deleteLabel: typographicText(Lfmt("Удалить «%@»", entry.text))
                    )
                }
        }
    }

    private struct VocabularyQueryCache {
        let vocabulary: String
        let query: String
        let trimmedQuery: String
        let hasBatchSeparator: Bool
        let queryParts: [String]
        let preview: VocabularyDictionary.Batch
        let duplicateMatch: DisplayEntry?
        let filtered: [DisplayEntry]

        init(catalog: VocabularyCatalogCache, query: String) {
            self.vocabulary = catalog.vocabulary
            self.query = query
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasSeparator = query.rangeOfCharacter(from: VocabularyDictionaryView.batchSeparators) != nil
            self.trimmedQuery = trimmed
            self.hasBatchSeparator = hasSeparator
            let parts = query
                .components(separatedBy: VocabularyDictionaryView.batchSeparators)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            self.queryParts = parts
            let batch: VocabularyDictionary.Batch
            if trimmed.isEmpty {
                batch = VocabularyDictionary.Batch(
                    additions: [],
                    duplicates: [],
                    invalid: [],
                    emptyCount: 0,
                    vocabulary: catalog.vocabulary
                )
            } else {
                batch = VocabularyDictionary.preview(query, vocabulary: catalog.vocabulary)
            }
            self.preview = batch
            let matchedDuplicate: DisplayEntry?
            if !hasSeparator && !parts.isEmpty && batch.additions.isEmpty && !batch.duplicates.isEmpty,
               let entry = VocabularyDictionary.matchingEntry(for: parts[0], in: catalog.vocabulary) {
                matchedDuplicate = catalog.sortedEntries.first(where: { $0.id == entry.id })
                    ?? catalog.sortedEntries.first(where: { $0.entry.text == entry.text })
            } else {
                matchedDuplicate = nil
            }
            self.duplicateMatch = matchedDuplicate
            if trimmed.isEmpty || hasSeparator {
                self.filtered = catalog.sortedEntries
            } else {
                var matches = catalog.sortedEntries.filter {
                    $0.entry.text.localizedCaseInsensitiveContains(trimmed)
                }
                if let matchedDuplicate, !matches.contains(where: { $0.id == matchedDuplicate.id }) {
                    matches.insert(matchedDuplicate, at: 0)
                }
                self.filtered = matches
            }
        }
    }

    private final class ViewCache {
        var catalog: VocabularyCatalogCache?
        var query: VocabularyQueryCache?

        func catalog(for vocabulary: String) -> VocabularyCatalogCache {
            if let catalog, catalog.vocabulary == vocabulary {
                return catalog
            }
            let fresh = VocabularyCatalogCache(vocabulary: vocabulary)
            self.catalog = fresh
            return fresh
        }

        func query(for catalog: VocabularyCatalogCache, query: String) -> VocabularyQueryCache {
            if let cached = self.query, cached.vocabulary == catalog.vocabulary, cached.query == query {
                return cached
            }
            let fresh = VocabularyQueryCache(catalog: catalog, query: query)
            self.query = fresh
            return fresh
        }
    }

    private static let batchSeparators = CharacterSet(charactersIn: ",;\r\n")
    static var removalBannerDuration: Duration = .seconds(3)

    private var currentCatalog: VocabularyCatalogCache {
        cache.catalog(for: state.preferences.vocabulary)
    }

    private var currentDerived: VocabularyQueryCache {
        cache.query(for: currentCatalog, query: query)
    }

    private var hasFloatingBanner: Bool {
        removal != nil || notice != nil
    }

    private var hasUnsavedListChanges: Bool {
        guard listMode else { return false }
        if let snapshot = listDraftSnapshot,
           snapshot.vocabulary == state.preferences.vocabulary,
           snapshot.draft == listDraft {
            return listDraftAnalysis.hasChanges
        }
        let currentTerms = currentCatalog.sortedEntries.map(\.entry.text)
        return VocabularyDictionary.analyzeListDraft(current: currentTerms, draft: listDraft).hasChanges
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
            headerRow

            if listMode {
                listEditorView
            } else {
                let catalog = currentCatalog
                let derived = currentDerived
                tableModeView(catalog: catalog, derived: derived)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(DictionaryFindShortcut(onFind: focusUnifiedField).allowsHitTesting(false))
        .background(DictionaryUndoShortcut(isEnabled: removal != nil && !listMode, onUndo: undo).allowsHitTesting(false))
        .sheet(isPresented: $confirmingSpelling) {
            ConfirmationSheet(
                title: Lfmt("Добавить «%@»?", pendingSingleTerm),
                message: L("В словаре сохранится основная форма"),
                actionTitle: L("Добавить")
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
            if !Task.isCancelled { clearNotice() }
        }
        .task(id: removalID) {
            guard removal != nil else { return }
            try? await Task.sleep(for: Self.removalBannerDuration)
            if !Task.isCancelled { removal = nil }
        }
        .onAppear {
            registerEscapeHandler()
        }
        .onChange(of: state.preferences.vocabulary) { _, _ in
            if listMode {
                scheduleListDraftAnalysis()
            }
        }
        .onChange(of: query) { _, updated in
            if removal != nil { removal = nil }
            if editingEntry != nil { cancelInlineEdit() }
            if noticeQuery != updated { clearNotice() }
        }
        .onChange(of: editingEntry?.id) { _, _ in registerEscapeHandler() }
        .onChange(of: listMode) { _, _ in registerEscapeHandler() }
        .onChange(of: listDraft) { _, _ in
            confirmingDiscardList = false
            error = nil
            if listMode {
                scheduleListDraftAnalysis()
            }
        }
        .onDisappear {
            escapeCoordinator?.setCancelInlineEdit(for: .dictionary, handler: nil)
            escapeCoordinator?.setHasUnsavedChanges(for: .dictionary, check: nil)
            listDraftAnalysisTask?.cancel()
            listDraftAnalysisTask = nil
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(alignment: .top, spacing: PisaDesign.Spacing.related) {
            SectionHeading(
                L("Словарь"),
                subtitle: L("Нужное написание имён, названий и терминов в расшифровках"),
                style: .settingsPanel
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            if listMode {
                screenButton(L("Списком")) { requestExitListMode() }
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .measuredForInterfaceTest(.dictionaryListToggle)
            } else {
                screenButton(L("Текстом")) { enterListMode() }
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .screenHelp(L("Редактировать словарь как текстовый список"))
                    .measuredForInterfaceTest(.dictionaryListToggle)
            }
        }
    }

    // MARK: - List Mode (Default)

    @ViewBuilder
    private func tableModeView(catalog: VocabularyCatalogCache, derived: VocabularyQueryCache) -> some View {
        let canAdd = !derived.queryParts.isEmpty && !derived.preview.additions.isEmpty
        let addCount = derived.preview.additions.count
        let addButtonTitle = addCount > 1 ? Lfmt("Добавить (%lld)", Int64(addCount)) : L("Добавить")
        let results = derived.filtered
        let highlightQuery = derived.hasBatchSeparator ? "" : derived.trimmedQuery

        VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
            HStack(spacing: PisaDesign.Spacing.related) {
                SearchField(
                    title: L("Найти или добавить слово"),
                    text: $query,
                    isFocused: $queryFocused,
                    onCommand: handleQueryCommand
                )
                .measuredForInterfaceTest(.dictionarySearch)
                .measuredForInterfaceTest(.dictionaryEntry)

                screenButton(addButtonTitle) { addQuery() }
                    .actionButton(.primary)
                    .disabled(!canAdd)
                    .fixedSize(horizontal: true, vertical: false)
                    .measuredForInterfaceTest(.dictionaryAdd)
            }

            queryContextHint(derived: derived)
        }

        if let error {
            SupportingText(error, style: PisaDesign.Typography.caption)
                .foregroundStyle(Color.recordingRed)
        }

        Group {
            if catalog.sortedEntries.isEmpty {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.none) {
                    emptyDictionaryCard
                    Spacer(minLength: PisaDesign.Spacing.none)
                }
            } else if results.isEmpty {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.none) {
                    emptySearchCard(derived: derived, canAdd: canAdd)
                    Spacer(minLength: PisaDesign.Spacing.none)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                            ForEach(results) { item in
                                Group {
                                    if editingEntry?.id == item.id {
                                        InlineDictionaryEditRow(
                                            entry: item.entry,
                                            onSave: { draft in saveInlineEdit(entry: item.entry, draft: draft) },
                                            onCancel: cancelInlineEdit
                                        )
                                    } else {
                                        let isHighlighted = highlighted == item.id
                                            || (resultsFocused && keyboardResult == item.id)
                                        VocabularyTableRow(
                                            item: item,
                                            highlightQuery: highlightQuery,
                                            highlighted: isHighlighted,
                                            onEdit: { beginEditing(item.entry) },
                                            onDelete: { delete(item.entry) }
                                        )
                                    }
                                }
                                .measuredForInterfaceTest(.dictionaryRow(item.id))
                                .id(item.id)
                            }
                        }
                        .padding(.bottom, hasFloatingBanner ? (PisaDesign.Metrics.regularHeight + PisaDesign.Spacing.content) : PisaDesign.Spacing.compact)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollEdgeFade(.paper)
                    .background(
                        ListKeyboardFocus(
                            isFocused: $resultsFocused,
                            tabOrder: tabOrder,
                            onTabForward: { target in
                                tabOrder?.continueAfterResults(containing: target) == true
                            },
                            onCommand: handleResultCommand
                        )
                    )
                    .onChange(of: resultsFocused) { _, focused in
                        if focused, let id = keyboardResult ?? results.first?.id {
                            keyboardResult = id
                            proxy.scrollTo(id)
                        }
                    }
                    .onChange(of: keyboardResult) { _, id in
                        if resultsFocused, let id { proxy.scrollTo(id) }
                    }
                    .onChange(of: scrollTarget) { _, target in
                        if let target { withAnimation { proxy.scrollTo(target, anchor: .center) } }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottom) {
            floatingStatusOverlay
                .background(TabOrderRegion(order: tabOrder, role: .region(30)))
        }
    }

    @ViewBuilder
    private func queryContextHint(derived: VocabularyQueryCache) -> some View {
        if derived.hasBatchSeparator {
            let preview = derived.preview
            if preview.additions.isEmpty && preview.duplicates.isEmpty && !preview.invalid.isEmpty {
                let message = VocabularyDictionary.Failure.invalid.localizedDescription
                SupportingText(message, style: PisaDesign.Typography.caption)
                    .foregroundStyle(Color.recordingRed)
                    .measuredForInterfaceTest(.dictionaryHint(message))
            } else {
                let summary: String = {
                    if preview.additions.isEmpty {
                        return preview.duplicates.isEmpty
                            ? L("В начальной форме, можно несколько через запятую — падежи учтутся автоматически")
                            : L("Все указанные термины уже есть в словаре")
                    }
                    var parts = [Lfmt("Будет добавлено: %lld", Int64(preview.additions.count))]
                    if !preview.duplicates.isEmpty { parts.append(Lfmt("уже есть: %lld", Int64(preview.duplicates.count))) }
                    if !preview.invalid.isEmpty { parts.append(Lfmt("некорректных: %lld", Int64(preview.invalid.count))) }
                    return parts.joined(separator: "\u{00a0}· ")
                }()
                SupportingText(summary, style: PisaDesign.Typography.caption)
                    .measuredForInterfaceTest(.dictionaryHint(summary))
            }
        } else if !derived.queryParts.isEmpty && derived.preview.additions.isEmpty && !derived.preview.invalid.isEmpty {
            let message = VocabularyDictionary.Failure.invalid.localizedDescription
            SupportingText(message, style: PisaDesign.Typography.caption)
                .foregroundStyle(Color.recordingRed)
                .measuredForInterfaceTest(.dictionaryHint(message))
        } else if !derived.queryParts.isEmpty && derived.preview.additions.isEmpty && !derived.preview.duplicates.isEmpty {
            let message = derived.duplicateMatch.map { Lfmt("Уже есть в словаре: «%@»", $0.entry.text) }
                ?? VocabularyDictionary.Failure.duplicate.localizedDescription
            SupportingText(message, style: PisaDesign.Typography.caption)
                .measuredForInterfaceTest(.dictionaryHint(message))
        } else {
            let message = L("В начальной форме, можно несколько через запятую — падежи учтутся автоматически")
            SupportingText(message, style: PisaDesign.Typography.caption)
                .measuredForInterfaceTest(.dictionaryHint(message))
        }
    }

    @ViewBuilder
    private var floatingStatusOverlay: some View {
        if let removal {
            HStack(spacing: PisaDesign.Spacing.related) {
                screenText(Lfmt("Удалено «%@»", removal.text))
                    .textStyle(PisaDesign.Typography.caption)
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                Spacer(minLength: PisaDesign.Spacing.inline)
                screenButton(L("Отменить"), action: undo)
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .measuredForInterfaceTest(.dictionaryUndo)
            }
            .padding(.horizontal, PisaDesign.Spacing.related)
            .padding(.vertical, PisaDesign.Spacing.inline)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                    .strokeBorder(PisaDesign.Colors.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: Color.ink.opacity(0.08), radius: PisaDesign.Spacing.inline, y: PisaDesign.Spacing.hairline)
            .padding(.bottom, PisaDesign.Spacing.related)
        } else if let notice {
            HStack(spacing: PisaDesign.Spacing.related) {
                screenText(notice)
                    .textStyle(PisaDesign.Typography.caption)
                    .foregroundStyle(Color.moss)
                    .lineLimit(1)
                if let revealText {
                    Spacer(minLength: PisaDesign.Spacing.inline)
                    screenButton(L("Показать")) { reveal(revealText) }
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, PisaDesign.Spacing.related)
            .padding(.vertical, PisaDesign.Spacing.inline)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                    .strokeBorder(PisaDesign.Colors.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: Color.ink.opacity(0.08), radius: PisaDesign.Spacing.inline, y: PisaDesign.Spacing.hairline)
            .measuredForInterfaceTest(.dictionaryNotice)
            .padding(.bottom, PisaDesign.Spacing.related)
        }
    }

    private var emptyDictionaryCard: some View {
        SectionHeading(
            L("Словарь пока пуст"),
            subtitle: L("Добавьте имена, названия проектов и термины, например ClickHouse, ЛПР или идея-фикс"),
            style: .settingsSection
        )
        .padding(PisaDesign.Spacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainSurface()
        .measuredForInterfaceTest(.dictionaryEmptySearch)
    }

    private func emptySearchCard(derived: VocabularyQueryCache, canAdd: Bool) -> some View {
        let candidate = derived.queryParts.first ?? derived.trimmedQuery
        return HStack(spacing: PisaDesign.Spacing.related) {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                screenText(canAdd ? Lfmt("«%@» нет в словаре", candidate) : L("Совпадений не найдено"))
                    .textStyle(PisaDesign.Typography.detailStrong)
                if canAdd {
                    SupportingText(L("Нажмите «Добавить», чтобы сохранить термин"), style: PisaDesign.Typography.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            screenButton(L("Очистить")) { query = "" }
                .actionButton(size: .small)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(PisaDesign.Spacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainSurface()
        .measuredForInterfaceTest(.dictionaryEmptySearch)
    }

    // MARK: - Text Mode (Bulk Text Editor)

    private var listEditorView: some View {
        let diff = listDraftAnalysis
        return VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
            SupportingText(
                L("По одному термину на строку или через запятую. Удобно вставить список целиком или быстро почистить лишнее."),
                style: PisaDesign.Typography.caption
            )

            TextEditor(text: $listDraft)
                .textStyle(PisaDesign.Typography.detail)
                .scrollContentBackground(.hidden)
                .background(TabOrderRegion(order: tabOrder, role: .tabExitsTextEditor))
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

            if confirmingDiscardList {
                HStack(spacing: PisaDesign.Spacing.related) {
                    screenText(L("Есть несохранённые изменения. Сбросить черновик?"))
                        .textStyle(PisaDesign.Typography.caption)
                        .foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    screenButton(L("Сбросить")) { exitListMode() }
                        .actionButton(.recording, size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                        .measuredForInterfaceTest(.dictionaryDiscard)
                    screenButton(L("Остаться")) { confirmingDiscardList = false }
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                        .measuredForInterfaceTest(.dictionaryKeepEditing)
                }
                .padding(.horizontal, PisaDesign.Spacing.related)
                .padding(.vertical, PisaDesign.Spacing.inline)
                .background(SettingsStatusTone.warning.background, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
            }

            HStack(spacing: PisaDesign.Spacing.related) {
                SupportingText(diff.summaryText, style: PisaDesign.Typography.caption)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)

                screenButton(L("Отмена")) { requestExitListMode() }
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .measuredForInterfaceTest(.dictionaryListCancel)

                screenButton(L("Сохранить список")) { saveListDraft() }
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
        removal = nil
        clearNotice()
        error = nil
        confirmingDiscardList = false
        let terms = currentCatalog.sortedEntries.map(\.entry.text)
        let initialDraft = terms.joined(separator: "\n")
        listDraftAnalysisTask?.cancel()
        listDraftAnalysisTask = nil
        listDraft = initialDraft
        listDraftAnalysis = VocabularyDictionary.analyzeListDraft(current: terms, draft: initialDraft)
        listDraftSnapshot = (state.preferences.vocabulary, initialDraft)
        listMode = true
    }

    private func scheduleListDraftAnalysis() {
        let vocabularySnapshot = state.preferences.vocabulary
        let draftSnapshot = listDraft
        if let snapshot = listDraftSnapshot,
           snapshot.vocabulary == vocabularySnapshot,
           snapshot.draft == draftSnapshot {
            return
        }
        listDraftAnalysisTask?.cancel()
        let currentTerms = currentCatalog.sortedEntries.map(\.entry.text)
        listDraftAnalysisTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let analysis = await Task.detached(priority: .userInitiated) {
                VocabularyDictionary.analyzeListDraft(current: currentTerms, draft: draftSnapshot)
            }.value
            guard !Task.isCancelled, listMode,
                  listDraft == draftSnapshot,
                  state.preferences.vocabulary == vocabularySnapshot else { return }
            listDraftAnalysis = analysis
            listDraftSnapshot = (vocabularySnapshot, draftSnapshot)
        }
    }

    private func requestExitListMode() {
        let currentTerms = currentCatalog.sortedEntries.map(\.entry.text)
        let diff = VocabularyDictionary.analyzeListDraft(current: currentTerms, draft: listDraft)
        listDraftAnalysisTask?.cancel()
        listDraftAnalysisTask = nil
        listDraftAnalysis = diff
        listDraftSnapshot = (state.preferences.vocabulary, listDraft)
        if diff.hasChanges && !confirmingDiscardList {
            confirmingDiscardList = true
            return
        }
        exitListMode()
    }

    private func exitListMode() {
        listDraftAnalysisTask?.cancel()
        listDraftAnalysisTask = nil
        listDraftSnapshot = nil
        listMode = false
        confirmingDiscardList = false
        error = nil
    }

    private func saveListDraft() {
        let currentTerms = currentCatalog.sortedEntries.map(\.entry.text)
        let diff = VocabularyDictionary.analyzeListDraft(current: currentTerms, draft: listDraft)
        listDraftAnalysisTask?.cancel()
        listDraftAnalysisTask = nil
        listDraftAnalysis = diff
        listDraftSnapshot = (state.preferences.vocabulary, listDraft)
        if !diff.invalidTerms.isEmpty {
            let examples = diff.invalidTerms.prefix(3).map {
                PisaL10n.currentLanguage == .english ? "“\($0)”" : "«\($0)»"
            }.joined(separator: ", ")
            error = diff.invalidTerms.count > 3
                ? Lfmt("Исправьте или удалите некорректные строки: %@ и ещё %lld. Запись должна содержать буквы.", examples, Int64(diff.invalidTerms.count - 3))
                : Lfmt("Исправьте или удалите некорректные строки: %@. Запись должна содержать буквы.", examples)
            return
        }
        perform {
            let previousCount = currentTerms.count
            let nextVocabulary = diff.resolvedTerms.joined(separator: "\n")
            try state.saveVocabulary(nextVocabulary)
            if !state.demo {
                if diff.added > 0 {
                    Analytics.dictionaryTermAdded(source: .settings)
                } else if diff.hasChanges {
                    Analytics.feature(.dictionaryUpdated)
                }
            }
            listDraftSnapshot = nil
            listMode = false
            confirmingDiscardList = false
            removal = nil
            query = ""
            let delta = diff.resolvedTerms.count - previousCount
            var parts = [L("Список сохранён")]
            if delta > 0 {
                parts.append(addedTermsCaption(delta))
            } else {
                parts.append(dictionaryCountCaption(diff.resolvedTerms.count))
            }
            if diff.duplicates > 0 {
                parts.append(Lfmt("пропущено дублей: %lld", Int64(diff.duplicates)))
            }
            showNotice(parts.joined(separator: "\u{00a0}· "))
        }
    }

    private func registerEscapeHandler() {
        escapeCoordinator?.setCancelInlineEdit(for: .dictionary) {
            if editingEntry != nil {
                cancelInlineEdit()
                return true
            }
            if listMode {
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    return true
                }
                requestExitListMode()
                return true
            }
            if !query.isEmpty {
                query = ""
                return true
            }
            if removal != nil {
                removal = nil
                return true
            }
            return false
        }
        escapeCoordinator?.setHasUnsavedChanges(for: .dictionary) {
            hasUnsavedListChanges
        }
    }

    private func focusUnifiedField() {
        if listMode { return }
        queryFocused = true
    }

    private func beginEditing(_ entry: VocabularyDictionary.Entry) {
        editingEntry = entry
        removal = nil
        resultsFocused = false
    }

    private func cancelInlineEdit() {
        editingEntry = nil
    }

    private func saveInlineEdit(entry: VocabularyDictionary.Entry, draft: String) -> String? {
        do {
            let validated = try VocabularyDictionary.validatedText(draft)
            if validated == entry.text {
                cancelInlineEdit()
                return nil
            }
            let updated = try VocabularyDictionary.replacing(entry, with: draft, in: state.preferences.vocabulary)
            try state.saveVocabulary(updated)
            if !state.demo { Analytics.feature(.dictionaryUpdated) }
            editingEntry = nil
            removal = nil
            clearNotice()
            reveal(validated, clearSearch: false)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func handleQueryCommand(_ command: Selector) -> Bool {
        let derived = currentDerived
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            guard !derived.queryParts.isEmpty && !derived.preview.additions.isEmpty else { return false }
            addQuery()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if !query.isEmpty {
                query = ""
                return true
            }
            if removal != nil {
                removal = nil
                return true
            }
            return false
        case #selector(NSResponder.moveDown(_:)):
            guard let first = derived.filtered.first else { return false }
            keyboardResult = first.id
            resultsFocused = true
            return true
        default:
            tabOrder?.update(for: command)
            return false
        }
    }

    private func handleResultCommand(_ command: Selector) -> Bool {
        let results = currentDerived.filtered
        guard !results.isEmpty else { return false }
        let index = results.firstIndex { $0.id == keyboardResult } ?? 0
        switch command {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            let step = command == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            let next = min(results.count - 1, max(0, index + step))
            keyboardResult = results[next].id
        case #selector(NSResponder.insertNewline(_:)):
            beginEditing(results[index].entry)
        case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)):
            delete(results[index].entry)
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.insertBacktab(_:)):
            resultsFocused = false
            queryFocused = true
        case #selector(NSResponder.insertTab(_:)):
            resultsFocused = false
            return false
        default:
            return false
        }
        return true
    }

    private func perform(_ operation: () throws -> Void) {
        do { try operation(); error = nil }
        catch { self.error = Lfmt("Не удалось сохранить словарь: %@", error.localizedDescription) }
    }

    private func clearNotice() {
        notice = nil
        revealText = nil
        noticeQuery = nil
    }

    private func showNotice(_ text: String, reveal: String? = nil) {
        notice = text
        revealText = reveal
        noticeQuery = query
        noticeID = UUID()
    }

    private func addQuery(confirmSpelling: Bool = false) {
        perform {
            let derived = currentDerived
            let parts = derived.queryParts
            guard !parts.isEmpty else { throw VocabularyDictionary.Failure.empty }

            let preview = derived.preview

            if parts.count == 1 {
                let literal = try VocabularyDictionary.validatedText(parts[0])
                guard let canonical = preview.additions.first else {
                    if let existing = existingEntry(matching: literal) {
                        showNotice(Lfmt("Уже есть в словаре: «%@»", existing), reveal: existing)
                    } else {
                        showNotice(L("Уже есть в словаре"))
                    }
                    return
                }
                if canonical != literal && !confirmSpelling {
                    pendingSingleTerm = canonical
                    confirmingSpelling = true
                    return
                }
                try state.saveVocabulary(preview.vocabulary)
                if !state.demo { Analytics.dictionaryTermAdded(source: .settings) }
                query = ""
                queryFocused = true
                removal = nil
                showNotice(Lfmt("Добавлено: %@", canonical))
                reveal(canonical, clearSearch: false)
                return
            }

            guard !preview.additions.isEmpty else {
                if let firstDuplicate = preview.duplicates.first {
                    let existing = existingEntry(matching: firstDuplicate)
                    let message = preview.duplicates.count == 1 && existing != nil
                        ? Lfmt("Уже есть в словаре: «%@»", existing!)
                        : L("Все указанные термины уже есть в словаре")
                    showNotice(message, reveal: existing)
                    return
                }
                throw VocabularyDictionary.Failure.invalid
            }

            try state.saveVocabulary(preview.vocabulary)
            if !state.demo { Analytics.dictionaryTermAdded(source: .settings) }
            query = ""
            queryFocused = true
            removal = nil
            var partsSummary = [addedTermsCaption(preview.additions.count)]
            if !preview.duplicates.isEmpty {
                partsSummary.append(Lfmt("пропущено дублей: %lld", Int64(preview.duplicates.count)))
            }
            showNotice(partsSummary.joined(separator: "\u{00a0}· "))
            if let lastAdded = preview.additions.last {
                reveal(lastAdded, clearSearch: false)
            }
        }
    }

    private func existingEntry(matching term: String) -> String? {
        VocabularyDictionary.matchingEntry(for: term, in: currentCatalog.vocabulary)?.text
    }

    private func reveal(_ text: String, clearSearch: Bool = true) {
        if clearSearch {
            query = ""
            clearNotice()
        } else {
            revealText = nil
        }
        let freshEntries = VocabularyDictionary.entries(in: state.preferences.vocabulary)
        guard let entry = freshEntries.last(where: { $0.text == text }) else { return }
        highlighted = entry.id
        scrollTarget = nil
        DispatchQueue.main.async { scrollTarget = entry.id }
    }

    private func delete(_ entry: VocabularyDictionary.Entry) {
        if editingEntry?.id == entry.id { cancelInlineEdit() }
        perform {
            let change = try VocabularyDictionary.removing(entry, from: state.preferences.vocabulary)
            try state.saveVocabulary(change.vocabulary)
            if !state.demo { Analytics.feature(.dictionaryUpdated) }
            removal = (change, entry.text)
            removalID = UUID()
            clearNotice()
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

private struct InlineDictionaryEditRow: View {
    @Environment(\.windowTabOrder) private var tabOrder
    let entry: VocabularyDictionary.Entry
    let onSave: (String) -> String?
    let onCancel: () -> Void

    @State private var draft: String
    @State private var fieldFocused = true
    @State private var error: String?

    init(
        entry: VocabularyDictionary.Entry,
        onSave: @escaping (String) -> String?,
        onCancel: @escaping () -> Void
    ) {
        self.entry = entry
        self.onSave = onSave
        self.onCancel = onCancel
        _draft = State(initialValue: entry.text)
    }

    private var canSave: Bool {
        guard let validated = try? VocabularyDictionary.validatedText(draft) else { return false }
        return validated != entry.text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                SingleLineTextField(
                    title: L("Слово или название"),
                    text: $draft,
                    fontStyle: PisaDesign.Typography.detail,
                    isFocused: $fieldFocused,
                    accessibilityTitle: L("Изменить запись словаря"),
                    onSubmit: submit,
                    onCommand: { command in
                        if command == #selector(NSResponder.cancelOperation(_:)) {
                            onCancel()
                            return true
                        }
                        tabOrder?.update(for: command)
                        return false
                    }
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .measuredForInterfaceTest(.dictionaryEdit)

                Button(action: submit) {
                    Image(systemName: "checkmark")
                        .font(PisaDesign.Typography.Icon.small)
                        .foregroundStyle(canSave ? Color.moss : Color.disabledInk)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .shapeAwarePlainButton()
                .disabled(!canSave)
                .screenHelp(L("Сохранить изменение"))
                .accessibilityLabel(L("Сохранить изменение"))
                .measuredForInterfaceTest(.dictionaryEditSave)

                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(PisaDesign.Typography.Icon.small)
                        .foregroundStyle(Color.mutedInk)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .shapeAwarePlainButton()
                .screenHelp(L("Отменить"))
                .accessibilityLabel(L("Отменить редактирование"))
                .measuredForInterfaceTest(.dictionaryEditCancel)
            }
            .padding(.horizontal, PisaDesign.Spacing.related)
            .padding(.vertical, PisaDesign.Spacing.compact)
            .frame(minHeight: PisaDesign.Metrics.regularHeight)
            .background(PisaDesign.Colors.secondary, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                    .strokeBorder(Color.brandAccent.opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
            }

            if let error {
                SupportingText(error, style: PisaDesign.Typography.caption)
                    .foregroundStyle(Color.recordingRed)
                    .padding(.horizontal, PisaDesign.Spacing.related)
            }
        }
        .onChange(of: draft) { _, _ in error = nil }
    }

    private func submit() {
        error = onSave(draft)
    }
}

private struct VocabularyTableRow: View {
    private static var deleteHelp: String { typographicText(L("Удалить")) }

    let item: VocabularyDictionaryView.DisplayEntry
    let highlightQuery: String
    let highlighted: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var hovered = false

    private var rowBackground: Color {
        if highlighted { return Color.moss.opacity(0.12) }
        return hovered ? PisaDesign.Colors.secondary : .clear
    }

    @ViewBuilder
    private var termLabel: some View {
        if highlightQuery.isEmpty {
            Text(verbatim: item.displayText)
        } else {
            screenText(verbatim: item.displayText, highlighting: highlightQuery)
        }
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            Button(action: onEdit) {
                HStack(spacing: PisaDesign.Spacing.inline) {
                    termLabel
                        .textStyle(PisaDesign.Typography.detail)
                        .foregroundStyle(Color.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .padding(.vertical, PisaDesign.Spacing.inline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, PisaDesign.Spacing.related)
                .frame(maxWidth: .infinity, minHeight: PisaDesign.Metrics.regularHeight, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
            }
            .shapeAwarePlainButton()
            .accessibilityLabel(item.displayText)
            .accessibilityAddTraits(highlighted ? .isSelected : [])
            .measuredForInterfaceTest(.dictionaryResult)
            .measuredForInterfaceTest(.dictionaryTerm(item.id))

            Button(action: onDelete) {
                VocabularyDeleteIcon(hovered: hovered, highlighted: highlighted)
            }
            .shapeAwarePlainButton(Circle())
            .help(Self.deleteHelp)
            .accessibilityLabel(item.deleteLabel)
            .measuredForInterfaceTest(.dictionaryDelete(item.id))
            .padding(.trailing, PisaDesign.Spacing.related)
        }
        .frame(minHeight: PisaDesign.Metrics.regularHeight)
        .background(rowBackground, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
        .onHover { hovered = $0 }
        .pointingHandCursor()
    }
}

private struct VocabularyDeleteIcon: View {
    @Environment(\.controlFocused) private var focused
    let hovered: Bool
    let highlighted: Bool

    var body: some View {
        Image(systemName: "xmark")
            .font(PisaDesign.Typography.Icon.small)
            .foregroundStyle(hovered ? Color.ink : Color.mutedInk)
            .opacity(hovered || highlighted || focused ? 1 : 0)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
    }
}

private extension VocabularyDictionary.ListDraftAnalysis {
    var summaryText: String {
        if !hasChanges && duplicates == 0 {
            return "\(L("Без изменений"))\u{00a0}· \(dictionaryCountCaption(resolvedTerms.count))"
        }
        var parts: [String] = []
        if added > 0 { parts.append(Lfmt("добавлено: %lld", Int64(added))) }
        if removed > 0 { parts.append(Lfmt("удалено: %lld", Int64(removed))) }
        if parts.isEmpty { parts.append(dictionaryCountCaption(resolvedTerms.count)) }
        if duplicates > 0 { parts.append(Lfmt("дублей: %lld", Int64(duplicates))) }
        if !invalidTerms.isEmpty { parts.append(Lfmt("некорректных: %lld", Int64(invalidTerms.count))) }
        return parts.joined(separator: "\u{00a0}· ")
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

private struct DictionaryUndoShortcut: NSViewRepresentable {
    let isEnabled: Bool
    let onUndo: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) {
        view.isEnabled = isEnabled
        view.onUndo = onUndo
    }

    final class MonitorView: NSView {
        var isEnabled = false
        var onUndo: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.attachedSheet == nil, self.isEnabled else { return event }
                if window.firstResponder is NSTextView { return event }
                let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
                let key = event.charactersIgnoringModifiers?.lowercased()
                guard modifiers == .command,
                      key == "z" || (key == "я" && event.keyCode == 6) else { return event }
                self.onUndo?()
                return nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

private func dictionaryCountCaption(_ count: Int) -> String {
    if PisaL10n.currentLanguage == .english {
        return "\(count)\u{00a0}\(abs(count) == 1 ? "term" : "terms")"
    }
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
    if PisaL10n.currentLanguage == .english {
        return "Added \(count)\u{00a0}\(abs(count) == 1 ? "term" : "terms")"
    }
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
