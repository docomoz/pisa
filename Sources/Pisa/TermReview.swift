import Observation
import SwiftUI

struct TermReview: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTextScale) private var textScale
    let meeting: Meeting

    struct ReviewInput: Equatable, Sendable {
        let segments: [TranscriptSegment]
        let vocabulary: String

        func indexSegments() -> [UUID: TranscriptSegment] {
            Dictionary(segments.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    @MainActor
    @Observable
    final class CandidateList {
        struct Snapshot {
            let input: ReviewInput
            let candidates: [TermCandidate]
            let segmentsByID: [UUID: TranscriptSegment]
        }

        enum Change {
            case replacement([TermOccurrence], String)
            case dictionaryAddition(String)
            case undo
        }

        private(set) var snapshot: Snapshot?

        @ObservationIgnored private var requestedInput: ReviewInput?
        @ObservationIgnored private var worker: Task<Void, Never>?
        @ObservationIgnored private var pending: [(Change, ReviewInput)] = []
        @ObservationIgnored private var beforeReplacement: Snapshot?

        func snapshot(for input: ReviewInput) -> Snapshot? {
            guard snapshot?.input == input else { return nil }
            return snapshot
        }

        func apply(_ change: Change, from previous: ReviewInput, to input: ReviewInput) {
            guard previous != input else { return }
            guard requestedInput == previous else {
                prepare(input)
                return
            }
            if case .undo = change, beforeReplacement?.input != input,
               !pending.contains(where: { change, _ in
                   if case .replacement = change { return true }
                   return false
               }) {
                prepare(input)
                return
            }
            requestedInput = input
            if let snapshot {
                self.snapshot = updated(snapshot, applying: change, to: input)
            } else {
                // Manual search can finish while the first candidate scan is
                // still running. Apply the same edits before showing its result.
                pending.append((change, input))
            }
        }

        private func updated(_ snapshot: Snapshot, applying change: Change, to input: ReviewInput) -> Snapshot {
            switch change {
            case let .replacement(occurrences, spelling):
                beforeReplacement = snapshot
                let segments = input.indexSegments()
                let candidates = TranscriptTerms.retainingCandidates(snapshot.candidates, afterReplacing: occurrences,
                                                                    with: spelling, in: segments)
                return Snapshot(input: input, candidates: candidates, segmentsByID: segments)
            case let .dictionaryAddition(term):
                if let previous = beforeReplacement {
                    let previousInput = ReviewInput(segments: previous.input.segments, vocabulary: input.vocabulary)
                    beforeReplacement = removingKnownTerms(from: previous, added: term, input: previousInput)
                }
                return removingKnownTerms(from: snapshot, added: term, input: input)
            case .undo:
                defer { beforeReplacement = nil }
                if let beforeReplacement, beforeReplacement.input == input { return beforeReplacement }
                return snapshot
            }
        }

        private func removingKnownTerms(from snapshot: Snapshot, added term: String, input: ReviewInput) -> Snapshot {
            Snapshot(input: input, candidates: TranscriptTerms.retainingCandidates(snapshot.candidates, afterAdding: term),
                     segmentsByID: snapshot.segmentsByID)
        }

        func prepare(_ input: ReviewInput) {
            guard requestedInput != input else { return }
            requestedInput = input
            worker?.cancel()
            worker = nil
            pending.removeAll()
            beforeReplacement = nil
            snapshot = nil
            guard !input.segments.isEmpty else { return }

            worker = Task(priority: .utility) { [weak self] in
                guard let initial = await TermReview.analyze(priority: .utility, {
                    Snapshot(input: input,
                             candidates: TranscriptTerms.candidates(in: input.segments, vocabulary: input.vocabulary),
                             segmentsByID: input.indexSegments())
                }), let self else { return }
                var result = initial
                for (change, input) in pending {
                    result = updated(result, applying: change, to: input)
                }
                pending.removeAll()
                snapshot = result
                worker = nil
            }
        }

        deinit { worker?.cancel() }
    }

    private struct MatchRequest: Equatable, Sendable {
        let input: ReviewInput
        let source: String
        let selectionID: UUID
    }

    private struct Matches: Sendable {
        let request: MatchRequest
        let occurrences: [TermOccurrence]
        let segmentsByID: [UUID: TranscriptSegment]
        let spellingCounts: [(sample: TermOccurrence, count: Int)]
        let confirmed: Bool

        init(request: MatchRequest, occurrences: [TermOccurrence], segmentsByID: [UUID: TranscriptSegment],
             confirmed: Bool = true) {
            self.request = request
            self.occurrences = occurrences
            self.segmentsByID = segmentsByID
            self.confirmed = confirmed
            spellingCounts = confirmed ? TranscriptTerms.distinctSpellingCounts(in: occurrences) : []
        }
    }

    private struct DictionaryIndexInput: Equatable {
        let vocabulary: String
        let learnedHints: [String: [String]]
    }

    @State private var candidateList: CandidateList
    @State private var matchResult: Matches?
    @State private var selectionID = UUID()
    @State private var query = ""
    @State private var isSearchSelection = false
    @State private var source: String?
    @State private var sourceLabel: String?
    @State private var replacement = ""
    @State private var notice: String?
    @State private var noticeIsError = false
    @State private var replacementFocused = false
    @State private var suggestionSelection = FormSuggestionSelection()
    @State private var suggestionListFocused = false
    @State private var tabOrder = WindowTabOrder()
    @State private var caretEndRequest: UUID?
    @State private var lastReplacement: (source: String, label: String?, correctedSource: String)?
    @State private var dictionary: TranscriptTerms.DictionaryAdditions?
    @State private var dictionaryTermSet: Set<String> = []
    @State private var dictionaryIndex = TranscriptTerms.DictionarySuggestionIndex(vocabulary: "")

    init(meeting: Meeting, candidateList: CandidateList? = nil) {
        self.meeting = meeting
        _candidateList = State(initialValue: candidateList ?? CandidateList())
    }

    private var currentMeeting: Meeting? {
        state.meetings.first { $0.id == meeting.id && state.canReviewTerms($0) }
    }
    private var input: ReviewInput {
        ReviewInput(segments: currentMeeting?.segments ?? [], vocabulary: state.preferences.vocabulary)
    }
    private var matchRequest: MatchRequest? {
        source.map { MatchRequest(input: input, source: $0, selectionID: selectionID) }
    }
    private var term: String { replacement.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var matchingSuggestions: [String] {
        dictionaryIndex.suggestions(for: term)
    }
    private var isExactDictionaryMatch: Bool {
        let term = self.term
        return !term.isEmpty && replacement.last?.isWhitespace != true && dictionaryTermSet.contains(term)
    }
    private var bestDictionaryMatch: String? {
        let term = self.term
        guard !term.isEmpty, replacement.last?.isWhitespace != true, !isExactDictionaryMatch else { return nil }
        return dictionaryIndex.bestMatch(for: term)
    }
    private var hasCollapsedSuggestions: Bool {
        isExactDictionaryMatch && !matchingSuggestions.isEmpty && !suggestionSelection.isOpen
    }
    private var showsSuggestionToggle: Bool {
        isExactDictionaryMatch && !matchingSuggestions.isEmpty
    }
    private var showsQuickBind: Bool {
        !showsSuggestionToggle && !suggestionSelection.isOpen && bestDictionaryMatch != nil
    }
    private var suggestions: [String] {
        suggestionSelection.isOpen ? matchingSuggestions : []
    }

    private struct ReplacementPlan {
        let changedCount: Int
        let skippedCount: Int
        let totalCount: Int
        var canApply: Bool { changedCount > 0 }
        var canPartiallyApply: Bool { canApply && skippedCount > 0 }
    }

    private func replacementPlan(for spellingCounts: [(sample: TermOccurrence, count: Int)], with term: String) -> ReplacementPlan {
        guard !term.isEmpty, !spellingCounts.isEmpty else {
            return ReplacementPlan(changedCount: 0, skippedCount: 0, totalCount: 0)
        }
        let samples = spellingCounts.map(\.sample)
        var changedCount = 0
        var skippedCount = 0
        var totalCount = 0
        for (sample, count) in spellingCounts {
            totalCount += count
            guard let replacement = TranscriptTerms.replacement(for: sample, with: term, in: samples) else {
                skippedCount += count
                continue
            }
            if replacement != sample.text {
                changedCount += count
            }
        }
        return ReplacementPlan(changedCount: changedCount, skippedCount: skippedCount, totalCount: totalCount)
    }

    private var candidateColumnWidth: CGFloat {
        280 * max(1, min(textScale, 1.15))
    }

    var body: some View {
        let input = self.input
        let request = matchRequest
        let candidateSnapshot = candidateList.snapshot(for: input)
        let matches = matchResult?.request == request && matchResult?.confirmed == true ? matchResult : nil
        let displayedMatches = matchResult.flatMap { previous in
            previous.request.selectionID == request?.selectionID && previous.request.source == request?.source &&
                previous.request.input.segments == input.segments ? previous : nil
        }
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
            HStack(alignment: .top, spacing: PisaDesign.Spacing.related) {
                SectionHeading(
                    L("Разметка терминов"),
                    subtitle: L("Проверьте написание в расшифровке и сохраните нужные слова для будущих встреч"),
                    style: .settingsPanel
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                screenButton(L("Готово")) { dismiss() }
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .keyboardShortcut(.cancelAction)
                    .background(TabOrderRegion(order: tabOrder, role: .region(3)))
                    .measuredForInterfaceTest(.termDone)
            }
            if let currentMeeting {
                HStack(alignment: .top, spacing: PisaDesign.Spacing.none) {
                    candidatePane(candidateSnapshot, input: input)
                        .frame(width: candidateColumnWidth, alignment: .topLeading)
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                        .background(TabOrderRegion(order: tabOrder, role: .region(0)))

                    Rectangle()
                        .fill(PisaDesign.Colors.separator)
                        .frame(width: 1)
                        .padding(.horizontal, PisaDesign.Spacing.content)

                    reviewPane(in: currentMeeting, matches: matches, displayedMatches: displayedMatches)
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                SupportingText(L("Готовая расшифровка недоступна"), style: PisaDesign.Typography.caption)
                    .padding(PisaDesign.Spacing.content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .plainSurface()
                Spacer(minLength: PisaDesign.Spacing.none)
            }
        }
        .textStyle(PisaDesign.Typography.detail)
        .controlSize(.large)
        .actionControls()
        .padding(.horizontal, PisaDesign.Spacing.section)
        .padding(.top, PisaDesign.Spacing.section)
        .padding(.bottom, PisaDesign.Spacing.content)
        .popupCanvas()
        .frame(width: 940, height: 660)
        .background(TabOrderRegion(order: tabOrder, role: .installer))
        .backgroundPreferenceValue(FormSuggestionOverlayBounds.self) { bounds in
            GeometryReader { geometry in
                ClickToUnfocus(
                    excludedRect: bounds.dismissalExcluded.map { geometry[$0] },
                    onEscape: {
                        guard replacementFocused else { return false }
                        return suggestionSelection.dismiss(matches: suggestions)
                    }
                )
            }
        }
        .background(TermReviewUndoShortcut(
            isEnabled: currentMeeting.map { state.canUndoTermReplacement(meetingID: $0.id) } ?? false,
            onUndo: undo
        ))
        .onChange(of: input, initial: true) { _, input in candidateList.prepare(input) }
        .onChange(
            of: DictionaryIndexInput(vocabulary: input.vocabulary, learnedHints: state.preferences.learnedTermHints),
            initial: true
        ) { previous, current in
            dictionaryIndex = TranscriptTerms.DictionarySuggestionIndex(
                vocabulary: current.vocabulary,
                learnedHints: current.learnedHints
            )
            if dictionary == nil || previous.vocabulary != current.vocabulary {
                dictionary = TranscriptTerms.DictionaryAdditions(current.vocabulary)
                dictionaryTermSet = Set(VocabularyDictionary.entries(in: current.vocabulary).map(\.text))
                suggestionSelection.close()
            }
        }
        .task(id: request) { await refreshMatches(request) }
        .onChange(of: query) { updateLiveSearch() }
        .onDisappear { state.stopPlayback() }
    }

    @ViewBuilder private func candidatePane(_ snapshot: CandidateList.Snapshot?, input: ReviewInput) -> some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
            SearchField(title: L("Слово или фраза"), text: $query, onSubmit: submitSearch, onCommand: { command in
                tabOrder.update(for: command)
                return false
            })
                .measuredForInterfaceTest(.termSearch)

            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                SectionHeading(L("Кандидаты"), subtitle: L("Названия и необычные слова из этой расшифровки"), style: .settingsSection)
                if let snapshot, !snapshot.candidates.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                            ForEach(snapshot.candidates) { candidate in
                                candidateRow(candidate, snapshot: snapshot, input: input)
                            }
                        }
                        .padding(.bottom, PisaDesign.Spacing.compact)
                    }
                    .scrollEdgeFade(.paper)
                } else if snapshot == nil {
                    SupportingText(L("Ищем кандидатов…"), style: PisaDesign.Typography.caption)
                        .padding(PisaDesign.Spacing.related)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
                } else {
                    SupportingText(L("Кандидаты не найдены. Нужное слово можно найти по тексту выше."), style: PisaDesign.Typography.caption)
                        .padding(PisaDesign.Spacing.related)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func suggestedMatch(for candidate: TermCandidate) -> String? {
        dictionaryIndex.bestMatch(for: candidate.observedLabel)
            ?? (candidate.text != candidate.observedLabel ? dictionaryIndex.bestMatch(for: candidate.text) : nil)
    }

    private func candidateRow(_ candidate: TermCandidate, snapshot: CandidateList.Snapshot, input: ReviewInput) -> some View {
        let isSelected = source == candidate.text
        return Button {
            isSearchSelection = false
            query = ""
            select(candidate.text, label: candidate.observedLabel)
            guard input == self.input else { return }
            let request = MatchRequest(input: input, source: candidate.text, selectionID: selectionID)
            matchResult = Matches(request: request, occurrences: candidate.occurrences,
                                  segmentsByID: snapshot.segmentsByID)
        } label: {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.inline) {
                    ZStack(alignment: .leading) {
                        screenText(candidate.observedLabel)
                            .textStyle(PisaDesign.Typography.detailStrong)
                            .opacity(isSelected ? 1 : 0)
                            .accessibilityHidden(!isSelected)
                        screenText(candidate.observedLabel)
                            .textStyle(PisaDesign.Typography.detail)
                            .opacity(isSelected ? 0 : 1)
                            .accessibilityHidden(isSelected)
                    }
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                    Spacer(minLength: PisaDesign.Spacing.none)

                    screenText(verbatim: String(candidate.occurrences.count))
                        .textStyle(PisaDesign.Typography.footnote)
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.ink : Color.mutedInk)
                }
                if let alternatives = candidate.alternativeSpellings {
                    SupportingText(alternatives, style: PisaDesign.Typography.footnote)
                        .lineLimit(2)
                        .help(alternatives)
                }
                if let suggested = suggestedMatch(for: candidate) {
                    screenText("→ \(suggested)")
                        .textStyle(PisaDesign.Typography.footnoteMedium)
                        .foregroundStyle(Color.moss)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, PisaDesign.Spacing.related)
            .padding(.vertical, PisaDesign.Spacing.inline)
            .frame(maxWidth: .infinity, minHeight: PisaDesign.Metrics.regularHeight, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
        }
        .shapeAwarePlainButton()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .plainSelection(isSelected, radius: PisaDesign.Metrics.cornerRadius)
        .settingsRowHighlight(false)
        .measuredForInterfaceTest(.termCandidate(candidate.observedLabel))
    }

    private func reviewPane(in meeting: Meeting, matches: Matches?, displayedMatches: Matches?) -> some View {
        let canUndo = state.canUndoTermReplacement(meetingID: meeting.id)
        let hasStatusBanner = (notice != nil || canUndo)
        let plan = replacementPlan(for: matches?.spellingCounts ?? [], with: term)
        let displayedSamples = displayedMatches?.spellingCounts.map(\.sample) ?? []
        let applyTitle = plan.canPartiallyApply
            ? Lfmt("Исправить %lld из %lld", Int64(plan.changedCount), Int64(plan.totalCount))
            : L("Исправить все")

        return Group {
            if let source {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                        VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                            SectionHeading(L("Правильное написание"), style: .settingsSection)
                            ZStack(alignment: .leading) {
                                screenText("→")
                                    .textStyle(PisaDesign.Typography.caption)
                                    .padding(.vertical, PisaDesign.Spacing.hairline)
                                    .hidden()
                                    .accessibilityHidden(true)
                                HStack(alignment: .center, spacing: PisaDesign.Spacing.inline) {
                                    SupportingText(
                                        Lfmt("В тексте: «%@»", sourceLabel ?? source),
                                        style: PisaDesign.Typography.caption
                                    )
                                    .lineLimit(showsQuickBind ? 1 : nil)
                                    .truncationMode(.tail)
                                    if showsQuickBind, let quickMatch = bestDictionaryMatch {
                                        TermQuickBindButton(suggestion: quickMatch) {
                                            chooseSuggestion(quickMatch)
                                        }
                                        .anchorPreference(key: FormSuggestionOverlayBounds.self, value: .bounds) {
                                            FormSuggestionOverlayBounds.Value(dismissalExcluded: $0)
                                        }
                                        .measuredForInterfaceTest(.termQuickBind)
                                    }
                                }
                            }
                        }
                        replacementEditor
                        HStack(spacing: PisaDesign.Spacing.inline) {
                            screenButton(applyTitle, action: replace)
                                .actionButton(.primary)
                                .fixedSize(horizontal: true, vertical: false)
                                .disabled(!plan.canApply)
                                .measuredForInterfaceTest(.termApply)
                            screenButton(L("Добавить в словарь"), action: addTerm)
                                .actionButton()
                                .fixedSize(horizontal: true, vertical: false)
                                .disabled(dictionary?.termToAdd(term) == nil)
                                .measuredForInterfaceTest(.termAdd)
                        }
                    }

                    Rectangle()
                        .fill(PisaDesign.Colors.separator)
                        .frame(height: 1)

                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                        HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.inline) {
                            SectionHeading(L("Вхождения"), style: .settingsSection)
                            Spacer(minLength: PisaDesign.Spacing.none)
                            if let count = displayedMatches?.occurrences.count, count > 0 {
                                screenText(verbatim: String(count))
                                    .textStyle(PisaDesign.Typography.footnote)
                                    .monospacedDigit()
                                    .foregroundStyle(Color.mutedInk)
                            }
                        }

                        if let matches = displayedMatches, !matches.occurrences.isEmpty {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                                    ForEach(matches.occurrences) { occurrence in
                                        if let segment = matches.segmentsByID[occurrence.segmentID] {
                                            occurrenceCard(occurrence, segment: segment, meeting: meeting,
                                                           showsReplacement: matches.confirmed,
                                                           samples: displayedSamples,
                                                           canPartiallyApply: plan.canPartiallyApply)
                                        }
                                    }
                                }
                                .padding(.bottom, hasStatusBanner ? (PisaDesign.Metrics.regularHeight + PisaDesign.Spacing.content) : PisaDesign.Spacing.compact)
                            }
                            .scrollEdgeFade(.paper)
                            .id(selectionID)
                        } else if matches == nil {
                            SupportingText(L("Ищем вхождения…"), style: PisaDesign.Typography.caption)
                                .padding(PisaDesign.Spacing.related)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
                        } else {
                            SupportingText(L("В расшифровке нет точных совпадений"), style: PisaDesign.Typography.caption)
                                .padding(PisaDesign.Spacing.related)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                HStack(alignment: .top, spacing: PisaDesign.Spacing.content) {
                    Image(systemName: "character.textbox")
                        .font(PisaDesign.Typography.Icon.medium)
                        .foregroundStyle(Color.moss)
                        .frame(width: PisaDesign.Metrics.regularHeight, height: PisaDesign.Metrics.regularHeight)
                        .background(Color.paper, in: Circle())
                        .accessibilityHidden(true)
                    SectionHeading(
                        L("Выберите слово для проверки"),
                        subtitle: L("Откройте кандидата слева или найдите слово в расшифровке"),
                        style: .settingsSection
                    )
                }
                .padding(PisaDesign.Spacing.content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .plainSurface()
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TabOrderRegion(order: tabOrder, role: .region(1)))
        .overlay(alignment: .bottom) {
            floatingStatusBanner(canUndo: canUndo)
        }
        .overlayPreferenceValue(FormSuggestionOverlayBounds.self, alignment: .topLeading) { bounds in
            FormSuggestionOverlay(
                anchor: bounds.field,
                dismissalExcludedAnchor: bounds.dismissalExcluded,
                matches: suggestions,
                selection: $suggestionSelection,
                element: InterfaceLayoutElement.termSuggestion,
                choose: chooseSuggestion,
                keyboardFocus: $suggestionListFocused,
                onListCommand: handleSuggestionCommand,
                tabOrder: tabOrder
            )
        }
    }

    @ViewBuilder
    private func floatingStatusBanner(canUndo: Bool) -> some View {
        if notice != nil || canUndo {
            HStack(spacing: PisaDesign.Spacing.related) {
                if let notice {
                    screenText(notice)
                        .textStyle(PisaDesign.Typography.caption)
                        .foregroundStyle(noticeIsError ? SettingsStatusTone.error.foreground : Color.moss)
                        .lineLimit(2)
                } else {
                    screenText(L("Последнюю замену можно отменить"))
                        .textStyle(PisaDesign.Typography.caption)
                        .foregroundStyle(Color.mutedInk)
                        .lineLimit(1)
                }
                Spacer(minLength: PisaDesign.Spacing.none)
                if canUndo {
                    screenButton(L("Отменить исправление"), action: undo)
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                        .background(TabOrderRegion(order: tabOrder, role: .region(2)))
                        .measuredForInterfaceTest(.termUndo)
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
            .padding(.bottom, PisaDesign.Spacing.compact)
        }
    }

    private var replacementEditor: some View {
        // Update the suggestions in the native edit callback before any arrow or Return event.
        let text = Binding(get: { replacement }, set: { text in
            replacement = text
            suggestionListFocused = false
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let exact = !trimmed.isEmpty && text.last?.isWhitespace != true && dictionaryTermSet.contains(trimmed)
            if exact {
                suggestionSelection.close()
            } else {
                suggestionSelection.open()
            }
        })
        return HStack(spacing: PisaDesign.Spacing.inline) {
            SingleLineTextField(
                title: L("Слово"),
                text: text,
                isFocused: $replacementFocused,
                accessibilityTitle: L("Правильное написание"),
                onSubmit: submitReplacement,
                onCommand: handleReplacementCommand,
                caretEndRequest: caretEndRequest
            )
            if showsSuggestionToggle {
                TermSuggestionToggle(
                    count: matchingSuggestions.count,
                    isOpen: suggestionSelection.isOpen,
                    action: toggleSuggestions
                )
                .anchorPreference(key: FormSuggestionOverlayBounds.self, value: .bounds) {
                    FormSuggestionOverlayBounds.Value(dismissalExcluded: $0)
                }
                .measuredForInterfaceTest(.termSuggestionToggle)
            }
        }
        .padding(.horizontal, PisaDesign.Spacing.related)
        .frame(minHeight: PisaDesign.Metrics.regularHeight)
        .background(PisaDesign.Colors.secondary,
                    in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
        .transformAnchorPreference(key: FormSuggestionOverlayBounds.self, value: .bounds) { value, anchor in
            value.field = anchor
        }
        .measuredForInterfaceTest(.termReplacement)
    }

    private func toggleSuggestions() {
        if suggestionSelection.isOpen {
            suggestionSelection.close()
        } else {
            suggestionSelection.open()
        }
        suggestionListFocused = false
        caretEndRequest = UUID()
        replacementFocused = true
    }

    private func handleReplacementCommand(_ command: Selector) -> Bool {
        if command == #selector(NSResponder.moveDown(_:)), hasCollapsedSuggestions {
            suggestionSelection.open()
            _ = suggestionSelection.activate(matches: matchingSuggestions)
            return true
        }
        let matches = suggestions
        if command == #selector(NSResponder.insertTab(_:)), suggestionSelection.activate(matches: matches) {
            suggestionListFocused = true
            return true
        }
        tabOrder.update(for: command)
        return suggestionSelection.handle(command, matches: matches)
    }

    private func handleSuggestionCommand(_ command: Selector) -> Bool {
        let matches = suggestions
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            if let suggestion = suggestionSelection.selected(in: matches) { chooseSuggestion(suggestion) }
            return true
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.insertBacktab(_:)):
            suggestionSelection.close()
            suggestionListFocused = false
            replacementFocused = true
            return true
        default:
            return suggestionSelection.handle(command, matches: matches)
        }
    }

    private func submitReplacement() {
        if let suggestion = suggestionSelection.selected(in: suggestions) {
            chooseSuggestion(suggestion)
        } else {
            replace()
        }
    }

    private func chooseSuggestion(_ suggestion: String) {
        replacement = suggestion
        suggestionSelection.close()
        suggestionListFocused = false
        caretEndRequest = UUID()
        replacementFocused = true
    }

    private func occurrenceCard(_ occurrence: TermOccurrence, segment: TranscriptSegment, meeting: Meeting,
                                showsReplacement: Bool, samples: [TermOccurrence],
                                canPartiallyApply: Bool) -> some View {
        let hasAudio = !meeting.audioFiles.isEmpty
        let canPlay = hasAudio && !state.recording && !state.demo
        let isPlaying = state.playingSegmentID == segment.id
        let speakerLabel = displaySpeakerName(segment.speaker)
        return TermOccurrenceCard(
            hasAudio: hasAudio,
            canPlay: canPlay,
            isPlaying: isPlaying,
            help: isPlaying ? L("Остановить фрагмент") : L("Послушать фрагмент"),
            accessibilityLabel: isPlaying
                ? Lfmt("Остановить фрагмент %@, %@", timecode(segment.start), speakerLabel)
                : Lfmt("Послушать фрагмент %@, %@", timecode(segment.start), speakerLabel),
            action: { state.play(segment, in: meeting) }
        ) {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                context(occurrence, segment: segment)
                    .textStyle(PisaDesign.Typography.detail)
                    .foregroundStyle(Color.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if showsReplacement, !term.isEmpty {
                    if let preview = TranscriptTerms.replacement(for: occurrence, with: term, in: samples) {
                        if occurrence.text != preview {
                            screenText(Lfmt("«%@» → «%@»", occurrence.text, preview))
                                .textStyle(PisaDesign.Typography.footnoteMedium)
                                .foregroundStyle(Color.moss)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        SupportingText(
                            canPartiallyApply
                                ? Lfmt("Для «%@» нельзя сохранить окончание — останется без изменений", occurrence.text)
                                : Lfmt("Для «%@» нельзя сохранить окончание с этой заменой", occurrence.text),
                            style: PisaDesign.Typography.footnote
                        )
                    }
                }
                HStack(spacing: PisaDesign.Spacing.compact) {
                    screenText(timecode(segment.start))
                        .monospacedDigit()
                    screenText("·")
                    screenText(speakerLabel)
                        .lineLimit(1)
                }
                .textStyle(PisaDesign.Typography.footnote)
                .foregroundStyle(Color.mutedInk)
            }
        }
        .measuredForInterfaceTest(.termOccurrence(occurrence.id))
    }

    private func context(_ occurrence: TermOccurrence, segment: TranscriptSegment) -> Text {
        guard let range = Range(occurrence.range, in: segment.text) else { return screenText(segment.text) }
        let before = segment.text[..<range.lowerBound]
        let after = segment.text[range.upperBound...]
        let left = (before.count > 80 ? "…" : "") + before.suffix(80)
        let right = String(after.prefix(100)) + (after.count > 100 ? "…" : "")
        let word = screenText(searchMatch: String(segment.text[range]))
        return Text("\(screenText(left))\(word)\(screenText(right))")
    }

    private func updateLiveSearch() {
        guard currentMeeting != nil else { return }
        if searchTerm.isEmpty {
            if isSearchSelection {
                clearSelection()
            }
            return
        }
        if !isSearchSelection || source != searchTerm {
            isSearchSelection = true
            select(searchTerm)
        }
    }

    private func submitSearch() {
        guard currentMeeting != nil, !searchTerm.isEmpty else { return }
        if !isSearchSelection || source != searchTerm {
            isSearchSelection = true
            select(searchTerm)
        }
        replacementFocused = true
    }

    private func clearSelection() {
        isSearchSelection = false
        suggestionSelection.close()
        selectionID = UUID()
        source = nil
        sourceLabel = nil
        replacement = ""
        matchResult = nil
        notice = nil
        noticeIsError = false
    }

    private func select(_ text: String, label: String? = nil) {
        suggestionSelection.close()
        selectionID = UUID()
        source = text
        sourceLabel = label
        replacement = text
        notice = nil
        noticeIsError = false
    }

    private func refreshMatches(_ request: MatchRequest?) async {
        guard let request, !request.input.segments.isEmpty else { return }
        if matchResult?.request == request, matchResult?.confirmed == true { return }
        guard let matches = await Self.analyze({
            let input = request.input
            let occurrences = TranscriptTerms.matches(request.source, in: input.segments, vocabulary: input.vocabulary)
            return Matches(request: request, occurrences: occurrences, segmentsByID: input.indexSegments())
        }), request == matchRequest else { return }
        matchResult = matches
    }

    private nonisolated static func analyze<Result: Sendable>(
        priority: TaskPriority = .userInitiated,
        _ work: @escaping @Sendable () -> Result
    ) async -> Result? {
        guard !Task.isCancelled else { return nil }
        let worker = Task.detached(priority: priority, operation: work)
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        return Task.isCancelled ? nil : result
    }

    private func replace() {
        let corrected = term
        guard let matches = matchResult, matches.request == matchRequest, matches.confirmed else { return }
        let occurrences = matches.occurrences
        var resolved: [TermOccurrence] = []
        var chosen: [TermOccurrence] = []
        var skippedCount = 0
        for occurrence in occurrences {
            guard let rendered = TranscriptTerms.replacement(for: occurrence, with: corrected, in: occurrences) else {
                skippedCount += 1
                continue
            }
            resolved.append(occurrence)
            if rendered != occurrence.text {
                chosen.append(occurrence)
            }
        }
        guard !chosen.isEmpty else { return }
        do {
            let original = source
            let correctedSource = TranscriptTerms.replacementSearchTerm(for: resolved, with: corrected)
            try state.replaceTerms(chosen, with: corrected, meetingID: meeting.id)
            let updated = input
            candidateList.apply(.replacement(resolved, corrected), from: matches.request.input, to: updated)
            let segments = candidateList.snapshot(for: updated)?.segmentsByID ?? updated.indexSegments()
            let correctedSpans = TranscriptTerms.correctedOccurrences(resolved, with: corrected, in: segments)
            matchResult = Matches(request: MatchRequest(input: updated, source: correctedSource, selectionID: selectionID),
                                  occurrences: correctedSpans, segmentsByID: segments, confirmed: false)
            if let original { lastReplacement = (original, sourceLabel, correctedSource) }
            source = correctedSource
            sourceLabel = nil
            replacement = corrected
            isSearchSelection = false
            query = ""
            suggestionSelection.close()
            replacementFocused = false
            noticeIsError = false
            notice = skippedCount > 0
                ? Lfmt("Исправлено: %lld. Не затронуто: %lld.", Int64(chosen.count), Int64(skippedCount))
                : Lfmt("Исправлено: %lld", Int64(chosen.count))
        } catch {
            noticeIsError = true
            notice = error.localizedDescription
        }
    }

    private func undo() {
        do {
            let previous = input
            try state.undoTermReplacement(meetingID: meeting.id)
            suggestionSelection.close()
            candidateList.apply(.undo, from: previous, to: input)
            if let lastReplacement, source == lastReplacement.correctedSource {
                source = lastReplacement.source
                sourceLabel = lastReplacement.label
                replacement = lastReplacement.source
            }
            lastReplacement = nil
            noticeIsError = false
            notice = L("Исправление отменено")
        } catch {
            noticeIsError = true
            notice = error.localizedDescription
        }
    }

    private func addTerm() {
        do {
            let previous = input
            let added = TranscriptTerms.dictionaryTerm(term)
            try state.addRecognitionTerm(term)
            if let lastReplacement,
               TranscriptTerms.dictionaryTerm(lastReplacement.correctedSource).lowercased() == added.lowercased() {
                state.recordLearnedTermHint(observed: [lastReplacement.source], as: added)
            }
            candidateList.apply(.dictionaryAddition(added), from: previous, to: input)
            noticeIsError = false
            notice = Lfmt("«%@» добавлен в словарь", added)
        } catch {
            noticeIsError = true
            notice = error.localizedDescription
        }
    }
}

private struct TermSuggestionToggle: View {
    let count: Int
    let isOpen: Bool
    let action: () -> Void
    @State private var hovered = false

    private var fill: Color {
        if isOpen { return Color.moss.opacity(0.12) }
        return hovered ? PisaDesign.Colors.secondaryHover : .clear
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        Button(action: action) {
            HStack(spacing: PisaDesign.Spacing.compact) {
                screenText(Lfmt("В словаре · ещё %lld", Int64(count)))
                    .textStyle(PisaDesign.Typography.caption)
                    .lineLimit(1)
                Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                    .font(PisaDesign.Typography.Icon.disclosure)
            }
            .foregroundStyle((hovered || isOpen) ? Color.ink : Color.mutedInk)
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .padding(.vertical, PisaDesign.Spacing.compact)
            .background(fill, in: shape)
            .contentShape(shape)
        }
        .shapeAwarePlainButton(shape)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hovered = $0 }
        .screenHelp(L("Слово уже есть в словаре. Нажмите или используйте стрелку вниз, чтобы открыть похожие записи."))
        .accessibilityLabel(typographicText(
            isOpen
                ? Lfmt("Скрыть похожие записи словаря: ещё %lld", Int64(count))
                : Lfmt("Открыть похожие записи словаря: ещё %lld", Int64(count))
        ))
    }
}

private struct TermQuickBindButton: View {
    let suggestion: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        ClampedWidthLayout(maxWidth: 200) {
            Button(action: action) {
                screenText("→ \(suggestion)")
                    .textStyle(PisaDesign.Typography.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(hovered ? Color.ink : Color.moss)
                    .padding(.horizontal, PisaDesign.Spacing.inline)
                    .padding(.vertical, PisaDesign.Spacing.hairline)
                    .background(hovered ? Color.moss.opacity(0.16) : Color.moss.opacity(0.1), in: shape)
                    .contentShape(shape)
            }
            .shapeAwarePlainButton(shape)
            .onHover { hovered = $0 }
            .screenHelp(Lfmt("Подставить «%@» из словаря", suggestion))
            .accessibilityLabel(typographicText(Lfmt("Подставить из словаря: %@", suggestion)))
        }
        .layoutPriority(1)
    }
}

private struct ClampedWidthLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let clamped = proposal.width.map { min($0, maxWidth) } ?? maxWidth
        return subview.sizeThatFits(ProposedViewSize(width: clamped, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct TermOccurrenceCard<Details: View>: View {
    let hasAudio: Bool
    let canPlay: Bool
    let isPlaying: Bool
    let help: String
    let accessibilityLabel: String
    let action: () -> Void
    @ViewBuilder let details: () -> Details
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        if hasAudio {
            Button(action: action) {
                HStack(alignment: .top, spacing: PisaDesign.Spacing.related) {
                    AudioPlayIndicator(isPlaying: isPlaying, size: 30, isEnabled: canPlay)
                        .accessibilityHidden(true)
                    details()
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(PisaDesign.Spacing.related)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hovered && canPlay ? PisaDesign.Colors.secondaryAction : PisaDesign.Colors.secondary, in: shape)
                .contentShape(shape)
            }
            .onHover { hovered = $0 }
            .shapeAwarePlainButton(shape)
            .disabled(!canPlay)
            .screenHelp(help)
            .accessibilityLabel(typographicText(accessibilityLabel))
        } else {
            details()
                .textSelection(.enabled)
                .padding(PisaDesign.Spacing.related)
                .frame(maxWidth: .infinity, alignment: .leading)
                .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
        }
    }
}

private struct TermReviewUndoShortcut: NSViewRepresentable {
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
