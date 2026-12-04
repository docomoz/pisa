import Observation
import SwiftUI

struct TermReview: View {
    enum ReviewTab: Hashable {
        case segments
        case terms
    }

    fileprivate struct ReviewSegmentItem: Identifiable {
        let segment: TranscriptSegment
        let mark: TranscriptReviewReport.Mark
        let segmentIndex: Int
        var id: UUID { segment.id }
    }

    private struct SegmentDraft: Equatable {
        let baseText: String
        var text: String
    }

    private enum SegmentUndoAction {
        case edit(segmentID: UUID, previousRawText: String, previousDisplayText: String, updatedRawText: String)
        case dismiss(segmentID: UUID, originalText: String, mark: TranscriptReviewReport.Mark)
    }

    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTextScale) private var textScale
    let meeting: Meeting
    private let loadReviewMarks: (@Sendable (UUID) async -> [UUID: TranscriptReviewReport.Mark])?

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
        let spellingSamples: [TermOccurrence]
        let confirmed: Bool

        init(request: MatchRequest, occurrences: [TermOccurrence], segmentsByID: [UUID: TranscriptSegment],
             confirmed: Bool = true) {
            self.request = request
            self.occurrences = occurrences
            self.segmentsByID = segmentsByID
            self.confirmed = confirmed
            spellingSamples = confirmed ? TranscriptTerms.distinctSpellings(in: occurrences) : []
        }
    }

    @State private var candidateList: CandidateList
    @State private var matchResult: Matches?
    @State private var selectionID = UUID()
    @State private var query = ""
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
    @State private var dictionaryTerms: [String] = []
    @State private var reviewMarks: [UUID: TranscriptReviewReport.Mark]
    @State private var activeTab: ReviewTab
    @State private var selectedSegmentID: UUID?
    @State private var segmentDraftText: String
    @State private var segmentDrafts: [UUID: SegmentDraft] = [:]
    @State private var showingDiscardDraftConfirmation = false
    @State private var segmentNotice: String?
    @State private var segmentNoticeIsError = false
    @State private var lastSegmentUndo: SegmentUndoAction?
    @State private var hadReviewItemsInSession: Bool
    @State private var userSwitchedTab = false
    @State private var userInteractedWithTerms = false
    @State private var handledInitialAsyncTab: Bool
    @FocusState private var focusedTab: ReviewTab?
    @FocusState private var stayInReviewFocused: Bool

    init(
        meeting: Meeting,
        candidateList: CandidateList? = nil,
        initialReviewMarks: [UUID: TranscriptReviewReport.Mark]? = nil,
        loadReviewMarks: (@Sendable (UUID) async -> [UUID: TranscriptReviewReport.Mark])? = nil
    ) {
        self.meeting = meeting
        self.loadReviewMarks = loadReviewMarks
        _candidateList = State(initialValue: candidateList ?? CandidateList())
        let seededMarks = initialReviewMarks ?? [:]
        let initialItems = Self.reviewItems(in: meeting.segments, marks: seededMarks)
        let startsOnSegments = !initialItems.isEmpty
        _reviewMarks = State(initialValue: seededMarks)
        _activeTab = State(initialValue: startsOnSegments ? .segments : .terms)
        _selectedSegmentID = State(initialValue: initialItems.first?.id)
        _segmentDraftText = State(initialValue: initialItems.first?.segment.displayText ?? "")
        _hadReviewItemsInSession = State(initialValue: startsOnSegments)
        _handledInitialAsyncTab = State(initialValue: startsOnSegments)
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
    private var suggestions: [String] {
        let term = self.term
        guard suggestionSelection.isOpen, let query = WordPrefixQuery(term) else { return [] }
        return dictionaryTerms.filter { $0 != term && query.matches($0) }
    }

    private func canReplace(_ occurrences: [TermOccurrence], with term: String) -> Bool {
        guard !term.isEmpty else { return false }
        var hasChanges = false
        for occurrence in occurrences {
            guard let replacement = TranscriptTerms.replacement(for: occurrence, with: term) else { return false }
            hasChanges = hasChanges || replacement != occurrence.text
        }
        return hasChanges
    }

    private var candidateColumnWidth: CGFloat {
        280 * max(1, min(textScale, 1.15))
    }

    private var canUndoSegmentAction: Bool {
        guard let action = lastSegmentUndo, let segments = currentMeeting?.segments else { return false }
        switch action {
        case let .edit(segmentID, previousRawText, _, updatedRawText):
            guard let segment = segments.first(where: { $0.id == segmentID }) else { return false }
            return segment.text == updatedRawText && previousRawText != segment.text
        case let .dismiss(segmentID, _, mark):
            guard let segment = segments.first(where: { $0.id == segmentID }) else { return false }
            return mark.matches(segment)
        }
    }

    private static func reviewItems(
        in segments: [TranscriptSegment],
        marks: [UUID: TranscriptReviewReport.Mark]
    ) -> [ReviewSegmentItem] {
        segments.enumerated().compactMap { index, segment in
            guard let mark = marks[segment.id], mark.matches(segment) else { return nil }
            return ReviewSegmentItem(segment: segment, mark: mark, segmentIndex: index)
        }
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
        let reviewItems = Self.reviewItems(in: currentMeeting?.segments ?? [], marks: reviewMarks)
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
            HStack(alignment: .top, spacing: PisaDesign.Spacing.related) {
                SectionHeading(
                    "Проверка расшифровки",
                    subtitle: "Исправьте сомнительные реплики, термины и сохраните нужные слова в словарь",
                    style: .settingsPanel
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                screenButton("Готово") { requestDismiss(items: reviewItems) }
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .keyboardShortcut(showingDiscardDraftConfirmation ? nil : .cancelAction)
                    .background(TabOrderRegion(order: tabOrder, role: .region(4)))
                    .measuredForInterfaceTest(.termDone)
            }
            if showingDiscardDraftConfirmation {
                discardDraftConfirmationBanner(items: reviewItems)
                    .background(TabOrderRegion(order: tabOrder, role: .region(4)))
            }
            if let currentMeeting {
                reviewTabPicker(
                    segmentsCount: reviewItems.count,
                    termsCount: candidateSnapshot?.candidates.count ?? 0
                )
                .background(TabOrderRegion(order: tabOrder, role: .region(0)))

                Rectangle()
                    .fill(PisaDesign.Colors.separator)
                    .frame(height: 1)

                switch activeTab {
                case .segments:
                    HStack(alignment: .top, spacing: PisaDesign.Spacing.none) {
                        segmentsListPane(items: reviewItems)
                            .frame(width: candidateColumnWidth, alignment: .topLeading)
                            .frame(maxHeight: .infinity, alignment: .topLeading)
                            .background(TabOrderRegion(order: tabOrder, role: .region(1)))

                        Rectangle()
                            .fill(PisaDesign.Colors.separator)
                            .frame(width: 1)
                            .padding(.horizontal, PisaDesign.Spacing.content)

                        segmentsDetailPane(items: reviewItems, in: currentMeeting)
                            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(TabOrderRegion(order: tabOrder, role: .region(2)))
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                case .terms:
                    HStack(alignment: .top, spacing: PisaDesign.Spacing.none) {
                        candidatePane(candidateSnapshot, input: input)
                            .frame(width: candidateColumnWidth, alignment: .topLeading)
                            .frame(maxHeight: .infinity, alignment: .topLeading)
                            .background(TabOrderRegion(order: tabOrder, role: .region(1)))

                        Rectangle()
                            .fill(PisaDesign.Colors.separator)
                            .frame(width: 1)
                            .padding(.horizontal, PisaDesign.Spacing.content)

                        reviewPane(in: currentMeeting, matches: matches, displayedMatches: displayedMatches)
                            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                SupportingText("Готовая расшифровка недоступна", style: PisaDesign.Typography.caption)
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
        .background(ClickToUnfocus(onEscape: {
            guard activeTab == .terms, replacementFocused else { return false }
            return suggestionSelection.dismiss(matches: suggestions)
        }))
        .background(TermReviewUndoShortcut(
            isEnabled: !showingDiscardDraftConfirmation && (
                activeTab == .segments
                    ? canUndoSegmentAction
                    : (currentMeeting.map { state.canUndoTermReplacement(meetingID: $0.id) } ?? false)
            ),
            onUndo: {
                if activeTab == .segments {
                    undoSegmentAction()
                } else {
                    undo()
                }
            }
        ))
        .onChange(of: input, initial: true) { _, input in candidateList.prepare(input) }
        .onChange(of: input.vocabulary, initial: true) { _, vocabulary in
            dictionary = TranscriptTerms.DictionaryAdditions(vocabulary)
            var seen: Set<String> = []
            dictionaryTerms = VocabularyDictionary.entries(in: vocabulary).map(\.text).filter { seen.insert($0).inserted }
            suggestionSelection.close()
        }
        .onChange(of: currentMeeting?.segments) { oldSegments, newSegments in
            let segments = newSegments ?? []
            let newSegmentsByID = Dictionary(segments.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let oldSegmentsByID = Dictionary((oldSegments ?? []).lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for (id, draft) in segmentDrafts where newSegmentsByID[id]?.text != draft.baseText {
                segmentDrafts.removeValue(forKey: id)
            }
            if lastSegmentUndo != nil && !canUndoSegmentAction {
                lastSegmentUndo = nil
                if !segmentNoticeIsError {
                    segmentNotice = nil
                }
            }
            if let selectedSegmentID,
               let currentSegment = newSegmentsByID[selectedSegmentID],
               let oldSegment = oldSegmentsByID[selectedSegmentID],
               oldSegment.text != currentSegment.text {
                segmentDraftText = currentSegment.displayText
            }
            let items = Self.reviewItems(in: segments, marks: reviewMarks)
            if !items.isEmpty { hadReviewItemsInSession = true }
            syncSegmentSelection(with: items)
            if showingDiscardDraftConfirmation && !hasUnsavedSegmentDrafts(in: items) {
                showingDiscardDraftConfirmation = false
            }
        }
        .task(id: state.transcriptReviewRevision) {
            let id = meeting.id, library = state.library, loader = loadReviewMarks
            let marks: [UUID: TranscriptReviewReport.Mark]
            if let loader {
                marks = await loader(id)
            } else {
                marks = await Task.detached(priority: .utility) { library.transcriptReviewMarks(for: id) }.value
            }
            guard !Task.isCancelled else { return }
            reviewMarks = marks
            let items = Self.reviewItems(in: currentMeeting?.segments ?? meeting.segments, marks: marks)
            if !items.isEmpty { hadReviewItemsInSession = true }
            let shouldAutoSwitch = !handledInitialAsyncTab && !userSwitchedTab && !userInteractedWithTerms
            handledInitialAsyncTab = true
            if shouldAutoSwitch, let first = items.first {
                activeTab = .segments
                selectedSegmentID = first.id
                segmentDraftText = restoredDraftText(for: first.segment)
            } else {
                syncSegmentSelection(with: items)
            }
            if showingDiscardDraftConfirmation && !hasUnsavedSegmentDrafts(in: items) {
                showingDiscardDraftConfirmation = false
            }
        }
        .task(id: request) { await refreshMatches(request) }
        .onDisappear { state.stopPlayback() }
    }

    private func reviewTabPicker(segmentsCount: Int, termsCount: Int) -> some View {
        let tabs: [ReviewTab] = [.segments, .terms]
        return HStack(spacing: PisaDesign.Spacing.compact) {
            ForEach(tabs, id: \.self) { tab in
                let isSelected = activeTab == tab
                Button {
                    switchToTab(tab)
                } label: {
                    HStack(spacing: PisaDesign.Spacing.inline) {
                        if tab == .segments {
                            HStack(spacing: PisaDesign.Spacing.compact) {
                                Image(systemName: "flag")
                                    .font(PisaDesign.Typography.Icon.small)
                                    .foregroundStyle(Color.moss)
                                    .accessibilityHidden(true)
                                tabTitle("Реплики", isSelected: isSelected)
                            }
                            if segmentsCount > 0 {
                                screenText(verbatim: String(segmentsCount))
                                    .textStyle(PisaDesign.Typography.footnoteMedium)
                                    .monospacedDigit()
                                    .foregroundStyle(PisaDesign.Colors.positiveStatusInk)
                                    .padding(.horizontal, PisaDesign.Spacing.inline)
                                    .padding(.vertical, PisaDesign.Spacing.hairline)
                                    .background(PisaDesign.Colors.positiveStatusSurface, in: Capsule())
                                    .fixedSize()
                            }
                        } else {
                            tabTitle("Термины и словарь", isSelected: isSelected)
                            if termsCount > 0 {
                                screenText(verbatim: String(termsCount))
                                    .textStyle(PisaDesign.Typography.footnote)
                                    .monospacedDigit()
                                    .foregroundStyle(Color.mutedInk)
                                    .fixedSize()
                            }
                        }
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, PisaDesign.Spacing.related)
                    .frame(minHeight: PisaDesign.Metrics.smallHeight)
                    .foregroundStyle(Color.ink)
                    .background(isSelected ? PisaDesign.Colors.segmentedSelection : .clear,
                                in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                                .strokeBorder(PisaDesign.Colors.border, lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                    }
                    .shadow(color: isSelected ? PisaDesign.Colors.ink.opacity(0.06) : .clear, radius: 1, y: 1)
                    .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                }
                .shapeAwarePlainButton()
                .focused($focusedTab, equals: tab)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .measuredForInterfaceTest(tab == .segments ? .reviewTabSegments : .reviewTabTerms)
                .onMoveCommand { direction in
                    guard direction == .left || direction == .right,
                          let index = tabs.firstIndex(of: tab) else { return }
                    let next = min(tabs.count - 1, max(0, index + (direction == .right ? 1 : -1)))
                    switchToTab(tabs[next])
                    focusedTab = tabs[next]
                }
            }
        }
        .padding(PisaDesign.Spacing.compact)
        .background(PisaDesign.Colors.secondary, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.surfaceRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(typographicText("Раздел проверки"))
    }

    private func tabTitle(_ title: String, isSelected: Bool) -> some View {
        ZStack {
            screenText(title)
                .textStyle(PisaDesign.Typography.captionMedium)
                .opacity(isSelected ? 0 : 1)
                .accessibilityHidden(isSelected)
            screenText(title)
                .textStyle(PisaDesign.Typography.captionStrong)
                .opacity(isSelected ? 1 : 0)
                .accessibilityHidden(!isSelected)
        }
    }

    private func switchToTab(_ tab: ReviewTab) {
        userSwitchedTab = true
        guard tab != activeTab else { return }
        if activeTab == .segments {
            persistCurrentSegmentDraft()
        }
        state.stopPlayback()
        if tab != .terms {
            suggestionSelection.close()
            replacementFocused = false
        }
        activeTab = tab
    }

    @ViewBuilder
    private func segmentsListPane(items: [ReviewSegmentItem]) -> some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
            HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.inline) {
                screenText("На проверку")
                    .textStyle(PisaDesign.Typography.detailStrong)
                Spacer(minLength: PisaDesign.Spacing.none)
                screenText(verbatim: String(items.count))
                    .textStyle(PisaDesign.Typography.footnote)
                    .monospacedDigit()
                    .foregroundStyle(Color.mutedInk)
            }

            if !items.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                        ForEach(items) { item in
                            ReviewSegmentRow(
                                item: item,
                                isSelected: selectedSegmentID == item.id
                            ) {
                                selectSegment(item)
                            }
                        }
                    }
                    .padding(.bottom, PisaDesign.Spacing.compact)
                }
                .scrollEdgeFade(.paper)
            } else {
                screenText("Нет реплик для проверки")
                    .textStyle(PisaDesign.Typography.caption)
                    .foregroundStyle(Color.mutedInk)
                    .padding(PisaDesign.Spacing.related)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func segmentsDetailPane(items: [ReviewSegmentItem], in meeting: Meeting) -> some View {
        let hasBanner = segmentNotice != nil || canUndoSegmentAction
        let selectedItem = items.first(where: { $0.id == selectedSegmentID }) ?? items.first
        return Group {
            if let item = selectedItem {
                let reading = item.mark.reading?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let evidence = item.mark.evidence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let previousSegment = item.segmentIndex > 0 ? meeting.segments[item.segmentIndex - 1] : nil
                let nextSegment = item.segmentIndex + 1 < meeting.segments.count ? meeting.segments[item.segmentIndex + 1] : nil

                ScrollView {
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
                        if !meeting.audioFiles.isEmpty {
                            SegmentAudioPlayer(segment: item.segment, meeting: meeting)
                                .id(item.segment.id)
                        }

                        VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                            screenLabel("Проверить реплику", systemImage: "flag")
                                .textStyle(PisaDesign.Typography.captionStrong)
                                .foregroundStyle(Color.moss)
                            screenText(item.mark.reason)
                                .textStyle(PisaDesign.Typography.detail)
                                .foregroundStyle(Color.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            if !reading.isEmpty {
                                screenText("По аудио: \(reading)")
                                    .textStyle(PisaDesign.Typography.caption)
                                    .foregroundStyle(Color.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if !evidence.isEmpty {
                                screenText(evidence)
                                    .textStyle(PisaDesign.Typography.caption)
                                    .foregroundStyle(Color.mutedInk)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(PisaDesign.Spacing.related)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .plainSurface()

                        if previousSegment != nil || nextSegment != nil {
                            HStack(alignment: .top, spacing: PisaDesign.Spacing.related) {
                                Rectangle()
                                    .fill(PisaDesign.Colors.separator)
                                    .frame(width: 2)
                                VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                                    if let previousSegment {
                                        segmentContextLine(prefix: "До", segment: previousSegment)
                                    }
                                    if let nextSegment {
                                        segmentContextLine(prefix: "После", segment: nextSegment)
                                    }
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }

                        VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                            screenText("Текст реплики")
                                .textStyle(PisaDesign.Typography.detailStrong)
                            FormTextEditor(text: segmentDraftBinding, height: PisaDesign.Metrics.compactEditorHeight)
                                .background(TabOrderRegion(order: tabOrder, role: .tabExitsTextEditor))
                                .accessibilityLabel("Текст реплики")
                                .measuredForInterfaceTest(.reviewSegmentEditor)
                        }

                        HStack(spacing: PisaDesign.Spacing.inline) {
                            screenButton("Сохранить правку") {
                                saveSegmentEdit(item, in: items)
                            }
                            .actionButton(.primary, size: .regular)
                            .fixedSize(horizontal: true, vertical: false)
                            .disabled(!canSaveSegmentEdit(for: item.segment))
                            .measuredForInterfaceTest(.reviewSegmentSave)

                            screenButton("Оставить как есть") {
                                dismissSegmentMark(item, in: items)
                            }
                            .actionButton(.secondary, size: .regular)
                            .fixedSize(horizontal: true, vertical: false)
                            .disabled(state.demo)
                            .measuredForInterfaceTest(.reviewSegmentDismiss)
                        }
                    }
                    .padding(.bottom, hasBanner ? (PisaDesign.Metrics.regularHeight + PisaDesign.Spacing.content) : PisaDesign.Spacing.compact)
                }
                .scrollEdgeFade(.paper)
            } else {
                VStack(spacing: PisaDesign.Spacing.content) {
                    Spacer(minLength: PisaDesign.Spacing.none)
                    VStack(spacing: PisaDesign.Spacing.related) {
                        Image(systemName: "checkmark.circle")
                            .font(PisaDesign.Typography.Icon.emptyState)
                            .foregroundStyle(Color.moss)
                            .accessibilityHidden(true)
                        VStack(spacing: PisaDesign.Spacing.inline) {
                            screenText(hadReviewItemsInSession ? "Все реплики проверены" : "Сомнительных реплик нет")
                                .textStyle(PisaDesign.Typography.sectionTitle)
                                .foregroundStyle(Color.ink)
                            SupportingText("Можно перейти к терминам и словарю или закрыть окно", style: PisaDesign.Typography.secondary)
                        }
                        .multilineTextAlignment(.center)
                        screenButton("Перейти к терминам") {
                            switchToTab(.terms)
                        }
                        .actionButton(.secondary, size: .regular)
                        .fixedSize(horizontal: true, vertical: false)
                        .measuredForInterfaceTest(.reviewGoToTerms)
                        .padding(.top, PisaDesign.Spacing.compact)
                    }
                    .frame(maxWidth: 420)
                    Spacer(minLength: PisaDesign.Spacing.none)
                }
                .padding(.bottom, hasBanner ? (PisaDesign.Metrics.regularHeight + PisaDesign.Spacing.content) : PisaDesign.Spacing.none)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottom) {
            segmentFloatingStatusBanner
        }
    }

    private func segmentContextLine(prefix: String, segment: TranscriptSegment) -> some View {
        screenText("\(prefix) (\(segment.speaker)): \(segment.displayText)")
            .textStyle(PisaDesign.Typography.caption)
            .foregroundStyle(Color.mutedInk)
            .lineLimit(2)
            .truncationMode(.tail)
    }

    @ViewBuilder
    private var segmentFloatingStatusBanner: some View {
        let canUndo = canUndoSegmentAction
        if segmentNotice != nil || canUndo {
            HStack(spacing: PisaDesign.Spacing.related) {
                if let segmentNotice {
                    screenText(segmentNotice)
                        .textStyle(PisaDesign.Typography.caption)
                        .foregroundStyle(segmentNoticeIsError ? SettingsStatusTone.error.foreground : Color.moss)
                        .lineLimit(2)
                } else {
                    screenText("Последнее действие можно отменить")
                        .textStyle(PisaDesign.Typography.caption)
                        .foregroundStyle(Color.mutedInk)
                        .lineLimit(1)
                }
                Spacer(minLength: PisaDesign.Spacing.none)
                if canUndo {
                    screenButton("Отменить", action: undoSegmentAction)
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                        .background(TabOrderRegion(order: tabOrder, role: .region(3)))
                        .measuredForInterfaceTest(.reviewSegmentUndo)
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

    private func discardDraftConfirmationBanner(items: [ReviewSegmentItem]) -> some View {
        HStack(spacing: PisaDesign.Spacing.related) {
            screenText("Есть несохранённые правки реплик. Закрыть без сохранения?")
                .textStyle(PisaDesign.Typography.caption)
                .foregroundStyle(Color.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            screenButton("Остаться") {
                stayAndReviewUnsavedDrafts(in: items)
            }
            .actionButton(size: .small)
            .fixedSize(horizontal: true, vertical: false)
            .focused($stayInReviewFocused)
            .keyboardShortcut(.cancelAction)
            .onAppear { stayInReviewFocused = true }
            .measuredForInterfaceTest(.reviewStayButton)
            screenButton("Закрыть без сохранения") {
                discardDraftsAndDismiss()
            }
            .actionButton(.recording, size: .small)
            .fixedSize(horizontal: true, vertical: false)
            .measuredForInterfaceTest(.reviewDiscardConfirmButton)
        }
        .padding(.horizontal, PisaDesign.Spacing.related)
        .padding(.vertical, PisaDesign.Spacing.inline)
        .background(SettingsStatusTone.warning.background, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
        .measuredForInterfaceTest(.reviewDiscardConfirmationBanner)
    }

    private var segmentDraftBinding: Binding<String> {
        Binding(
            get: { segmentDraftText },
            set: { newValue in
                segmentDraftText = newValue
                if let selectedSegmentID,
                   let segment = currentMeeting?.segments.first(where: { $0.id == selectedSegmentID }) {
                    if hasUnsavedSegmentDraft(for: segment, draft: newValue) {
                        segmentDrafts[segment.id] = SegmentDraft(baseText: segment.text, text: newValue)
                    } else {
                        segmentDrafts.removeValue(forKey: segment.id)
                    }
                }
                if showingDiscardDraftConfirmation {
                    let items = Self.reviewItems(in: currentMeeting?.segments ?? [], marks: reviewMarks)
                    if !hasUnsavedSegmentDrafts(in: items) {
                        showingDiscardDraftConfirmation = false
                    }
                }
            }
        )
    }

    private func hasUnsavedSegmentDraft(for segment: TranscriptSegment, draft: String) -> Bool {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed != segment.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
            && trimmed != segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func restoredDraftText(for segment: TranscriptSegment) -> String {
        if let draft = segmentDrafts[segment.id] {
            if draft.baseText == segment.text {
                return draft.text
            }
            segmentDrafts.removeValue(forKey: segment.id)
        }
        return segment.displayText
    }

    private func persistCurrentSegmentDraft() {
        guard let selectedSegmentID,
              let segment = currentMeeting?.segments.first(where: { $0.id == selectedSegmentID }) else { return }
        if hasUnsavedSegmentDraft(for: segment, draft: segmentDraftText) {
            segmentDrafts[segment.id] = SegmentDraft(baseText: segment.text, text: segmentDraftText)
        } else {
            segmentDrafts.removeValue(forKey: segment.id)
        }
    }

    private func unsavedDraftSegmentIDs(in items: [ReviewSegmentItem]) -> [UUID] {
        var ids: [UUID] = []
        for item in items {
            if item.id == selectedSegmentID {
                if hasUnsavedSegmentDraft(for: item.segment, draft: segmentDraftText) {
                    ids.append(item.id)
                }
            } else if let draft = segmentDrafts[item.id],
                      draft.baseText == item.segment.text,
                      hasUnsavedSegmentDraft(for: item.segment, draft: draft.text) {
                ids.append(item.id)
            }
        }
        return ids
    }

    private func hasUnsavedSegmentDrafts(in items: [ReviewSegmentItem]) -> Bool {
        !unsavedDraftSegmentIDs(in: items).isEmpty
    }

    private func requestDismiss(items: [ReviewSegmentItem]) {
        guard hasUnsavedSegmentDrafts(in: items) else {
            dismiss()
            return
        }
        showingDiscardDraftConfirmation = true
        stayInReviewFocused = true
    }

    private func stayAndReviewUnsavedDrafts(in items: [ReviewSegmentItem]) {
        showingDiscardDraftConfirmation = false
        if activeTab == .terms {
            if let firstDirtyID = unsavedDraftSegmentIDs(in: items).first,
               let targetItem = items.first(where: { $0.id == firstDirtyID }) {
                selectSegment(targetItem)
            }
            switchToTab(.segments)
        }
    }

    private func discardDraftsAndDismiss() {
        showingDiscardDraftConfirmation = false
        segmentDrafts.removeAll()
        dismiss()
    }

    private func selectSegment(_ item: ReviewSegmentItem) {
        guard selectedSegmentID != item.id else { return }
        persistCurrentSegmentDraft()
        state.stopPlayback()
        selectedSegmentID = item.id
        segmentDraftText = restoredDraftText(for: item.segment)
    }

    private func syncSegmentSelection(with items: [ReviewSegmentItem]) {
        if let selectedSegmentID, items.contains(where: { $0.id == selectedSegmentID }) {
            return
        }
        if let first = items.first {
            selectedSegmentID = first.id
            segmentDraftText = restoredDraftText(for: first.segment)
        } else {
            selectedSegmentID = nil
            segmentDraftText = ""
        }
    }

    private func advanceSelectionAfterRemoving(segmentID: UUID, from items: [ReviewSegmentItem]) {
        let currentIndex = items.firstIndex(where: { $0.id == segmentID }) ?? 0
        let remaining = items.filter { $0.id != segmentID }
        if remaining.isEmpty {
            selectedSegmentID = nil
            segmentDraftText = ""
        } else {
            let nextItem = remaining[min(currentIndex, remaining.count - 1)]
            selectedSegmentID = nextItem.id
            segmentDraftText = restoredDraftText(for: nextItem.segment)
        }
    }

    private func canSaveSegmentEdit(for segment: TranscriptSegment) -> Bool {
        !segmentDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && hasUnsavedSegmentDraft(for: segment, draft: segmentDraftText)
    }

    private func saveSegmentEdit(_ item: ReviewSegmentItem, in items: [ReviewSegmentItem]) {
        guard canSaveSegmentEdit(for: item.segment) else { return }
        let trimmed = segmentDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let previousRawText = item.segment.text
        let previousDisplayText = item.segment.displayText
        state.stopPlayback()
        guard state.editSegmentText(trimmed, from: item.segment, meetingID: meeting.id) else {
            if state.message == nil {
                segmentNoticeIsError = true
                segmentNotice = "Реплика уже изменилась — обновите текст перед сохранением"
            } else {
                segmentNotice = nil
                segmentNoticeIsError = false
            }
            return
        }
        segmentDrafts.removeValue(forKey: item.id)
        advanceSelectionAfterRemoving(segmentID: item.id, from: items)
        lastSegmentUndo = .edit(segmentID: item.id, previousRawText: previousRawText,
                                previousDisplayText: previousDisplayText, updatedRawText: trimmed)
        segmentNoticeIsError = false
        segmentNotice = "Реплика исправлена"
    }

    private func dismissSegmentMark(_ item: ReviewSegmentItem, in items: [ReviewSegmentItem]) {
        guard !state.demo else { return }
        state.stopPlayback()
        guard state.dismissTranscriptReviewMark(segmentID: item.segment.id,
                                                originalText: item.segment.text,
                                                meetingID: meeting.id) else {
            if state.message == nil {
                segmentNoticeIsError = true
                segmentNotice = "Не удалось снять метку проверки"
            } else {
                segmentNotice = nil
                segmentNoticeIsError = false
            }
            return
        }
        reviewMarks.removeValue(forKey: item.segment.id)
        segmentDrafts.removeValue(forKey: item.segment.id)
        advanceSelectionAfterRemoving(segmentID: item.id, from: items)
        lastSegmentUndo = .dismiss(segmentID: item.segment.id, originalText: item.segment.text, mark: item.mark)
        segmentNoticeIsError = false
        segmentNotice = "Метка снята"
    }

    private func undoSegmentAction() {
        guard canUndoSegmentAction, let action = lastSegmentUndo else {
            if lastSegmentUndo != nil {
                lastSegmentUndo = nil
                if !segmentNoticeIsError {
                    segmentNotice = nil
                }
            }
            return
        }
        state.stopPlayback()
        switch action {
        case let .edit(segmentID, previousRawText, previousDisplayText, updatedRawText):
            guard let segment = currentMeeting?.segments.first(where: { $0.id == segmentID }),
                  segment.text == updatedRawText else {
                lastSegmentUndo = nil
                if !segmentNoticeIsError { segmentNotice = nil }
                return
            }
            guard state.editSegmentText(previousRawText, from: segment, meetingID: meeting.id) else {
                if state.message == nil {
                    segmentNoticeIsError = true
                    segmentNotice = "Реплика уже изменилась — отменить правку нельзя"
                } else {
                    segmentNotice = nil
                    segmentNoticeIsError = false
                }
                return
            }
            persistCurrentSegmentDraft()
            segmentDrafts.removeValue(forKey: segmentID)
            selectedSegmentID = segmentID
            segmentDraftText = previousDisplayText
            lastSegmentUndo = nil
            segmentNoticeIsError = false
            segmentNotice = "Исправление отменено"
        case let .dismiss(segmentID, originalText, mark):
            guard state.restoreTranscriptReviewMark(segmentID: segmentID,
                                                    originalText: originalText,
                                                    meetingID: meeting.id) else {
                if state.message == nil {
                    segmentNoticeIsError = true
                    segmentNotice = "Не удалось вернуть метку проверки"
                } else {
                    segmentNotice = nil
                    segmentNoticeIsError = false
                }
                return
            }
            persistCurrentSegmentDraft()
            segmentDrafts.removeValue(forKey: segmentID)
            var restored = mark
            restored.dismissed = false
            reviewMarks[segmentID] = restored
            selectedSegmentID = segmentID
            if let segment = currentMeeting?.segments.first(where: { $0.id == segmentID }) {
                segmentDraftText = segment.displayText
            }
            lastSegmentUndo = nil
            segmentNoticeIsError = false
            segmentNotice = "Метка возвращена"
        }
    }

    @ViewBuilder private func candidatePane(_ snapshot: CandidateList.Snapshot?, input: ReviewInput) -> some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                SearchField(title: "Слово или фраза", text: Binding(get: { query }, set: { text in
                    userInteractedWithTerms = true
                    query = text
                }), onSubmit: search, onCommand: { command in
                    tabOrder.update(for: command)
                    return false
                })
                    .measuredForInterfaceTest(.termSearch)
                screenButton("Найти", action: search)
                    .actionButton()
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(searchTerm.isEmpty)
                    .measuredForInterfaceTest(.termFind)
            }

            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                SectionHeading("Кандидаты", subtitle: "Названия и необычные слова из этой расшифровки", style: .settingsSection)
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
                    SupportingText("Ищем кандидатов…", style: PisaDesign.Typography.caption)
                        .padding(PisaDesign.Spacing.related)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
                } else {
                    SupportingText("Кандидаты не найдены. Нужное слово можно найти по тексту выше.", style: PisaDesign.Typography.caption)
                        .padding(PisaDesign.Spacing.related)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func candidateRow(_ candidate: TermCandidate, snapshot: CandidateList.Snapshot, input: ReviewInput) -> some View {
        let isSelected = source == candidate.text
        return Button {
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

        return Group {
            if let source {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                        SectionHeading(
                            "Правильное написание",
                            subtitle: "В тексте: «\(sourceLabel ?? source)». При замене основы аббревиатуры окончания сохраняются.",
                            style: .settingsSection
                        )
                        replacementEditor
                        HStack(spacing: PisaDesign.Spacing.inline) {
                            screenButton("Исправить все", action: replace)
                                .actionButton(.primary)
                                .fixedSize(horizontal: true, vertical: false)
                                .disabled(!canReplace(matches?.spellingSamples ?? [], with: term))
                                .measuredForInterfaceTest(.termApply)
                            screenButton("Добавить в словарь", action: addTerm)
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
                            SectionHeading("Вхождения", style: .settingsSection)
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
                                                           showsReplacement: matches.confirmed)
                                        }
                                    }
                                }
                                .padding(.bottom, hasStatusBanner ? (PisaDesign.Metrics.regularHeight + PisaDesign.Spacing.content) : PisaDesign.Spacing.compact)
                            }
                            .scrollEdgeFade(.paper)
                            .id(selectionID)
                        } else if matches == nil {
                            SupportingText("Ищем вхождения…", style: PisaDesign.Typography.caption)
                                .padding(PisaDesign.Spacing.related)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
                        } else {
                            SupportingText("В расшифровке нет точных совпадений", style: PisaDesign.Typography.caption)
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
                        "Выберите слово для проверки",
                        subtitle: "Откройте кандидата слева или найдите слово в расшифровке",
                        style: .settingsSection
                    )
                }
                .padding(PisaDesign.Spacing.content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .plainSurface()
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TabOrderRegion(order: tabOrder, role: .region(2)))
        .overlay(alignment: .bottom) {
            floatingStatusBanner(canUndo: canUndo)
        }
        .overlayPreferenceValue(FormSuggestionFieldBounds.self, alignment: .topLeading) { anchor in
            FormSuggestionOverlay(anchor: anchor, matches: suggestions, selection: $suggestionSelection,
                                  element: InterfaceLayoutElement.termSuggestion, choose: chooseSuggestion,
                                  keyboardFocus: $suggestionListFocused, onListCommand: handleSuggestionCommand,
                                  tabOrder: tabOrder)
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
                    screenText("Последнюю замену можно отменить")
                        .textStyle(PisaDesign.Typography.caption)
                        .foregroundStyle(Color.mutedInk)
                        .lineLimit(1)
                }
                Spacer(minLength: PisaDesign.Spacing.none)
                if canUndo {
                    screenButton("Отменить исправление", action: undo)
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                        .background(TabOrderRegion(order: tabOrder, role: .region(3)))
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
        FormTextField(title: "Слово", text: Binding(get: { replacement }, set: { text in
            userInteractedWithTerms = true
            replacement = text
            suggestionListFocused = false
            suggestionSelection.open()
        }), isFocused: $replacementFocused, accessibilityTitle: "Правильное написание",
                      onSubmit: submitReplacement, onCommand: handleReplacementCommand, caretEndRequest: caretEndRequest)
            .anchorPreference(key: FormSuggestionFieldBounds.self, value: .bounds) { $0 }
            .measuredForInterfaceTest(.termReplacement)
    }

    private func handleReplacementCommand(_ command: Selector) -> Bool {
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
        userInteractedWithTerms = true
        replacement = suggestion
        suggestionSelection.close()
        suggestionListFocused = false
        caretEndRequest = UUID()
        replacementFocused = true
    }

    private func occurrenceCard(_ occurrence: TermOccurrence, segment: TranscriptSegment, meeting: Meeting,
                                showsReplacement: Bool) -> some View {
        let hasAudio = !meeting.audioFiles.isEmpty
        let canPlay = hasAudio && !state.recording && !state.demo
        let isPlaying = state.playingSegmentID == segment.id
        return TermOccurrenceCard(
            hasAudio: hasAudio,
            canPlay: canPlay,
            isPlaying: isPlaying,
            help: isPlaying ? "Остановить фрагмент" : "Послушать фрагмент",
            accessibilityLabel: "\(isPlaying ? "Остановить" : "Послушать") фрагмент \(timecode(segment.start)), \(segment.speaker)",
            action: {
                userInteractedWithTerms = true
                state.play(segment, in: meeting)
            }
        ) {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                context(occurrence, segment: segment)
                    .textStyle(PisaDesign.Typography.detail)
                    .foregroundStyle(Color.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if showsReplacement, !term.isEmpty {
                    if let preview = TranscriptTerms.replacement(for: occurrence, with: term) {
                        if occurrence.text != preview {
                            screenText("«\(occurrence.text)» → «\(preview)»")
                                .textStyle(PisaDesign.Typography.footnoteMedium)
                                .foregroundStyle(Color.moss)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        SupportingText("Для «\(occurrence.text)» нельзя сохранить окончание с этой заменой",
                                       style: PisaDesign.Typography.footnote)
                    }
                }
                HStack(spacing: PisaDesign.Spacing.compact) {
                    screenText(timecode(segment.start))
                        .monospacedDigit()
                    screenText("·")
                    screenText(segment.speaker)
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

    private func search() {
        userInteractedWithTerms = true
        guard currentMeeting != nil, !searchTerm.isEmpty else { return }
        select(searchTerm)
    }

    private func select(_ text: String, label: String? = nil) {
        userInteractedWithTerms = true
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
        userInteractedWithTerms = true
        let corrected = term
        guard let matches = matchResult, matches.request == matchRequest, matches.confirmed,
              canReplace(matches.spellingSamples, with: corrected) else { return }
        let occurrences = matches.occurrences
        let chosen = occurrences.filter { TranscriptTerms.replacement(for: $0, with: corrected) != $0.text }
        do {
            let original = source
            let correctedSource = TranscriptTerms.replacementSearchTerm(for: occurrences, with: corrected)
            try state.replaceTerms(chosen, with: corrected, meetingID: meeting.id)
            let updated = input
            candidateList.apply(.replacement(occurrences, corrected), from: matches.request.input, to: updated)
            let segments = candidateList.snapshot(for: updated)?.segmentsByID ?? updated.indexSegments()
            let correctedSpans = TranscriptTerms.correctedOccurrences(occurrences, with: corrected, in: segments)
            matchResult = Matches(request: MatchRequest(input: updated, source: correctedSource, selectionID: selectionID),
                                  occurrences: correctedSpans, segmentsByID: segments, confirmed: false)
            if let original { lastReplacement = (original, sourceLabel, correctedSource) }
            source = correctedSource
            sourceLabel = nil
            replacement = corrected
            suggestionSelection.close()
            replacementFocused = false
            noticeIsError = false
            notice = "Исправлено: \(chosen.count)"
        } catch {
            noticeIsError = true
            notice = error.localizedDescription
        }
    }

    private func undo() {
        userInteractedWithTerms = true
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
            notice = "Исправление отменено"
        } catch {
            noticeIsError = true
            notice = error.localizedDescription
        }
    }

    private func addTerm() {
        userInteractedWithTerms = true
        do {
            let previous = input
            let added = TranscriptTerms.dictionaryTerm(term)
            try state.addRecognitionTerm(term)
            candidateList.apply(.dictionaryAddition(added), from: previous, to: input)
            noticeIsError = false
            notice = "«\(added)» добавлен в словарь"
        } catch {
            noticeIsError = true
            notice = error.localizedDescription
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

private struct ReviewSegmentRow: View {
    let item: TermReview.ReviewSegmentItem
    let isSelected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        Button(action: action) {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                HStack(spacing: PisaDesign.Spacing.compact) {
                    screenText(verbatim: timecode(item.segment.start))
                        .textStyle(PisaDesign.Typography.footnote)
                        .monospacedDigit()
                        .foregroundStyle(Color.mutedInk)
                    screenText("·")
                        .textStyle(PisaDesign.Typography.footnote)
                        .foregroundStyle(Color.mutedInk)
                    screenText(item.segment.speaker)
                        .textStyle(PisaDesign.Typography.footnoteMedium)
                        .foregroundStyle(item.segment.speaker == "Я" ? Color.moss : Color.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                ZStack(alignment: .leading) {
                    screenText(item.segment.displayText)
                        .textStyle(PisaDesign.Typography.detailStrong)
                        .opacity(isSelected ? 1 : 0)
                        .accessibilityHidden(!isSelected)
                    screenText(item.segment.displayText)
                        .textStyle(PisaDesign.Typography.detail)
                        .opacity(isSelected ? 0 : 1)
                        .accessibilityHidden(isSelected)
                }
                .foregroundStyle(Color.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)

                screenText(item.mark.reason)
                    .textStyle(PisaDesign.Typography.footnote)
                    .foregroundStyle(Color.mutedInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, PisaDesign.Spacing.related)
            .padding(.vertical, PisaDesign.Spacing.inline)
            .frame(maxWidth: .infinity, minHeight: PisaDesign.Metrics.regularHeight, alignment: .leading)
            .background(
                isSelected ? PisaDesign.Colors.selection : hovered ? PisaDesign.Colors.sidebarHover : .clear,
                in: shape
            )
            .contentShape(shape)
        }
        .onHover { hovered = $0 }
        .shapeAwarePlainButton(shape)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .measuredForInterfaceTest(.reviewSegmentItem(item.segment.id))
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
