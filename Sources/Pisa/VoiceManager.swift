import SwiftUI
import AppKit

struct VoiceMeetingRequest: Identifiable {
    typealias Target = VoiceSampleTarget

    enum Origin {
        case sidebar
        case transcript
        case segmentEditor
    }

    let id = UUID()
    let meetingID: UUID
    var target: Target = .automatic
    var origin: Origin = .sidebar
}

@MainActor
private final class VoiceManagerCache {
    struct LeftGroup: Identifiable {
        let id: UUID
        let speaker: String
        let replies: [TranscriptSegment]
        let previews: [TranscriptSegment]
    }

    struct LeftColumnData {
        let groups: [LeftGroup]
        let speakerNames: [String]
        let replyCounts: [String: Int]
    }

    private struct LeftKey: Equatable {
        let meetingID: UUID
        let meetingsGeneration: UInt64
    }

    private struct SegmentKey: Equatable {
        let meetingID: UUID
        let segmentID: UUID
        let meetingsGeneration: UInt64
    }

    private struct SampleKey: Equatable {
        let meetingID: UUID
        let segmentID: UUID
        let meetingsGeneration: UInt64
        let audioGeneration: UInt64
        let audioFiles: [String]
        let audioOffsets: [String: Double]
        let audioArchive: MeetingAudioArchiveState?
    }

    private var leftKey: LeftKey?
    private var leftMeetingID: UUID?
    private var leftSegments: [TranscriptSegment]?
    private var leftData = LeftColumnData(groups: [], speakerNames: [], replyCounts: [:])

    private var selectedKey: SegmentKey?
    private var selectedSegment: TranscriptSegment?

    private var sampleKey: SampleKey?
    private var sampleMeetingID: UUID?
    private var sampleSegmentID: UUID?
    private var sampleAudioGeneration: UInt64?
    private var sampleAudioFiles: [String]?
    private var sampleAudioOffsets: [String: Double]?
    private var sampleAudioArchive: MeetingAudioArchiveState?
    private var sampleSegments: [TranscriptSegment]?
    private var cachedSample: TranscriptSegment?

    private var savedNamesGeneration: UInt64?
    private var savedNames: [String] = []

    func leftColumnData(for meeting: Meeting, state: AppState) -> LeftColumnData {
        let key = LeftKey(meetingID: meeting.id, meetingsGeneration: state.meetingsGeneration)
        if leftKey == key {
            return leftData
        }
        if leftMeetingID == meeting.id, leftSegments == meeting.segments {
            leftKey = key
            return leftData
        }
        let grouped = Dictionary(grouping: meeting.segments, by: \.speaker)
        let anchors = voiceGroupAnchors(in: meeting.segments)
        let groups = anchors.map { anchor in
            let replies = grouped[anchor.speaker] ?? []
            return LeftGroup(
                id: anchor.id,
                speaker: anchor.speaker,
                replies: replies,
                previews: voiceSamples(for: anchor.speaker, in: replies)
            )
        }
        let data = LeftColumnData(groups: groups, speakerNames: anchors.map(\.speaker), replyCounts: grouped.mapValues(\.count))
        leftKey = key
        leftMeetingID = meeting.id
        leftSegments = meeting.segments
        leftData = data
        return data
    }

    func selectedSegment(for segmentID: UUID?, in meeting: Meeting?, state: AppState) -> TranscriptSegment? {
        guard let meeting, let segmentID else { return nil }
        let key = SegmentKey(meetingID: meeting.id, segmentID: segmentID, meetingsGeneration: state.meetingsGeneration)
        if selectedKey == key {
            return selectedSegment
        }
        let found = meeting.segments.first { $0.id == segmentID && $0.speaker != TranscriptSegment.unidentifiedSpeaker }
        selectedKey = key
        selectedSegment = found
        return found
    }

    func automaticSample(for segmentID: UUID?, in meeting: Meeting?, state: AppState) -> TranscriptSegment? {
        guard let meeting, let segmentID else { return nil }
        let audioGeneration = state.audioGeneration(for: meeting.id)
        let key = SampleKey(
            meetingID: meeting.id,
            segmentID: segmentID,
            meetingsGeneration: state.meetingsGeneration,
            audioGeneration: audioGeneration,
            audioFiles: meeting.audioFiles,
            audioOffsets: meeting.audioOffsets,
            audioArchive: meeting.audioArchive
        )
        if sampleKey == key {
            return cachedSample
        }
        if sampleMeetingID == meeting.id,
           sampleSegmentID == segmentID,
           sampleAudioGeneration == audioGeneration,
           sampleAudioFiles == meeting.audioFiles,
           sampleAudioOffsets == meeting.audioOffsets,
           sampleAudioArchive == meeting.audioArchive,
           sampleSegments == meeting.segments {
            sampleKey = key
            return cachedSample
        }
        let computed = state.voiceSample(for: segmentID, in: meeting)
        sampleKey = key
        sampleMeetingID = meeting.id
        sampleSegmentID = segmentID
        sampleAudioGeneration = audioGeneration
        sampleAudioFiles = meeting.audioFiles
        sampleAudioOffsets = meeting.audioOffsets
        sampleAudioArchive = meeting.audioArchive
        sampleSegments = meeting.segments
        cachedSample = computed
        return computed
    }

    func savedProfileNames(state: AppState) -> [String] {
        let generation = state.voiceProfilesGeneration
        if savedNamesGeneration == generation {
            return savedNames
        }
        let names = state.voiceProfiles.map(\.name)
        savedNamesGeneration = generation
        savedNames = names
        return names
    }
}

struct VoiceManager: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTextScale) private var textScale
    let request: VoiceMeetingRequest
    let onAssignment: (String, String, Bool) -> Void
    let onReturnToSegment: (UUID) -> Void
    @State private var selected: UUID?
    @State private var revealSelection: TranscriptSegment?
    @State private var didSelectInitially = false
    @State private var name = ""
    @State private var draftBaseline = ""
    @State private var showsDraftWarning = false
    @State private var nameFocused = false
    @State private var suggestionSelection = FormSuggestionSelection()
    @State private var suggestionListFocused = false
    @State private var tabOrder = WindowTabOrder()
    @State private var caretEndRequest: UUID?
    @State private var allMatching = true
    @State private var remember = true
    @State private var assignment: Task<Void, Never>?
    @State private var assignmentError: String?
    @State private var expandedGroups: Set<String> = []
    @State private var cache = VoiceManagerCache()
    private var meetingID: UUID { request.meetingID }
    private var isQuickEntry: Bool { request.origin != .sidebar }
    private var requestedSegmentID: UUID? {
        if case .segment(let id) = request.target { return id }
        return nil
    }

    init(request: VoiceMeetingRequest,
         onAssignment: @escaping (String, String, Bool) -> Void = { _, _, _ in },
         onReturnToSegment: @escaping (UUID) -> Void = { _ in }) {
        self.request = request
        self.onAssignment = onAssignment
        self.onReturnToSegment = onReturnToSegment
    }

    init(meetingID: UUID) {
        self.init(request: VoiceMeetingRequest(meetingID: meetingID))
    }

    private var meeting: Meeting? { state.meetings.first { $0.id == meetingID } }
    private var sample: TranscriptSegment? {
        cache.selectedSegment(for: selected, in: meeting, state: state)
    }
    private var canApplyName: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var automaticName: Bool { !canApplyName || isAutomaticSpeakerName(name) }
    private var suggestions: [String] {
        guard suggestionSelection.isOpen else { return [] }
        let meetingNames = meeting.map { cache.leftColumnData(for: $0, state: state).speakerNames } ?? []
        return voiceNameSuggestions(query: name, meetingNames: meetingNames, savedNames: cache.savedProfileNames(state: state))
    }
    private var automaticSample: TranscriptSegment? {
        cache.automaticSample(for: selected, in: meeting, state: state)
    }
    private func select(_ segment: TranscriptSegment, startsWithEmptyName: Bool = false) {
        assignmentError = nil
        suggestionSelection.close()
        suggestionListFocused = false
        let currentSpeaker = sample?.speaker
        if currentSpeaker != segment.speaker {
            remember = true
            showsDraftWarning = false
        }
        name = voiceNameForSelection(currentSpeaker: currentSpeaker, currentName: name, segment: segment)
        if currentSpeaker != segment.speaker {
            if startsWithEmptyName { name = "" }
            draftBaseline = name
        }
        selected = segment.id
    }

    private func selectInitially() {
        guard !didSelectInitially else { return }
        didSelectInitially = true
        guard let meeting, let segment = voiceInitialSelection(for: request.target, in: meeting.segments) else { return }
        select(segment, startsWithEmptyName: isAutomaticSpeakerName(segment.speaker))
        revealSelection = segment
        nameFocused = true
    }

    private func editName(_ newName: String) {
        name = newName
        if newName == draftBaseline { showsDraftWarning = false }
        assignmentError = nil
        suggestionListFocused = false
        suggestionSelection.open()
    }

    private func chooseSuggestion(_ suggestion: String) {
        name = suggestion
        assignmentError = nil
        suggestionSelection.close()
        suggestionListFocused = false
        caretEndRequest = UUID()
        nameFocused = true
    }

    private func dismissSuggestions() -> Bool {
        guard nameFocused else { return false }
        return suggestionSelection.dismiss(matches: suggestions)
    }

    private func requestClose() {
        guard assignment == nil else { return }
        if name != draftBaseline {
            suggestionSelection.close()
            suggestionListFocused = false
            showsDraftWarning = true
        } else {
            close()
        }
    }

    private func close() {
        if isQuickEntry, let requestedSegmentID { onReturnToSegment(requestedSegmentID) }
        dismiss()
    }

    private func applyName(rememberVoice: Bool) {
        guard assignment == nil, canApplyName, let sample else { return }
        suggestionSelection.close()
        suggestionListFocused = false
        assignmentError = nil
        showsDraftWarning = false
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let allMatching = allMatching
        let canRememberName = !automaticName
        let rememberVoice = rememberVoice && canRememberName
        assignment = Task {
            defer { assignment = nil }
            do {
                try await state.assignVoice(meetingID: meetingID, segmentID: sample.id, name: cleanName,
                                            allMatching: allMatching, remember: rememberVoice)
                name = cleanName
                draftBaseline = cleanName
                if !rememberVoice, canRememberName, automaticSample != nil { remember = false }
                onAssignment(sample.speaker, cleanName, allMatching)
                if isQuickEntry { close() }
            } catch is CancellationError {
                return
            } catch {
                assignmentError = error.localizedDescription
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
            HStack(alignment: .top, spacing: PisaDesign.Spacing.related) {
                SectionHeading(L("Голоса встречи"), subtitle: L("Послушайте реплики и назначьте имена участникам"), style: .settingsPanel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                screenButton(L("Готово"), action: requestClose)
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(assignment != nil)
                    .background(TabOrderRegion(order: tabOrder, role: .region(2)))
                    .measuredForInterfaceTest(.voiceDone)
            }

            if showsDraftWarning {
                HStack(alignment: .center, spacing: PisaDesign.Spacing.related) {
                    SupportingText(canApplyName
                        ? L("Имя ещё не применено. Нажмите «Применить имя», чтобы сохранить изменение.")
                        : L("Поле имени пустое. Введите имя, чтобы сохранить изменение."))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .measuredForInterfaceTest(.voiceDraftWarning)
                    screenButton(L("Закрыть без сохранения"), action: close)
                        .actionButton(size: .small)
                        .measuredForInterfaceTest(.voiceDiscardDraft)
                        .background(TabOrderRegion(order: tabOrder, role: .region(3)))
                }
            }

            HStack(alignment: .top, spacing: PisaDesign.Spacing.none) {
                leftColumn
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(TabOrderRegion(order: tabOrder, role: .region(0)))

                Rectangle()
                    .fill(PisaDesign.Colors.separator)
                    .frame(width: 1)
                    .padding(.horizontal, PisaDesign.Spacing.content)

                rightColumn
                    .frame(width: 340 * max(1, min(textScale, 1.15)), alignment: .topLeading)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .focusSection()
                    .background(TabOrderRegion(order: tabOrder, role: .region(1)))
                    .overlayPreferenceValue(FormSuggestionFieldBounds.self, alignment: .topLeading) { anchor in
                        FormSuggestionOverlay(
                            anchor: anchor,
                            matches: suggestions,
                            selection: $suggestionSelection,
                            element: InterfaceLayoutElement.voiceSuggestion,
                            choose: chooseSuggestion,
                            keyboardFocus: $suggestionListFocused,
                            onListCommand: handleSuggestionCommand,
                            tabOrder: tabOrder
                        )
                    }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .disabled(assignment != nil)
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
        .interactiveDismissDisabled(assignment != nil || name != draftBaseline)
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            selectInitially()
        }
        .onChange(of: allMatching) { assignmentError = nil }
        .onChange(of: remember) { assignmentError = nil }
        .onExitCommand(perform: requestClose)
        .background(ClickToUnfocus(onEscape: {
            if !dismissSuggestions() { requestClose() }
            return true
        }))
        .onDisappear { assignment?.cancel(); state.stopPlayback() }
    }

    private var leftColumn: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
                    if let meeting {
                        let data = cache.leftColumnData(for: meeting, state: state)
                        let savedNames = cache.savedProfileNames(state: state)
                        ForEach(data.groups) { group in
                            voiceGroup(group, savedNames: savedNames, in: meeting)
                                .id(group.id.uuidString)
                        }
                    }
                }
                .padding(.bottom, PisaDesign.Spacing.compact)
            }
            .scrollEdgeFade(.paper)
            .measuredForInterfaceTest(.voiceList)
            .task(id: revealSelection?.id) { @MainActor in
                guard let revealSelection, let meeting,
                      let group = cache.leftColumnData(for: meeting, state: state).groups.first(where: {
                          $0.speaker == revealSelection.speaker
                      }) else { return }
                // Materialize a distant group before locating its exact card.
                proxy.scrollTo(group.id.uuidString, anchor: .top)
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(revealSelection.id, anchor: .center)
            }
        }
    }

    @ViewBuilder
    private var rightColumn: some View {
        if let sample {
            ScrollView {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
                    let automaticSample = automaticSample
                    let timestamp = timecode(sample.start)
                    let count = meeting.map { cache.leftColumnData(for: $0, state: state).replyCounts[sample.speaker] ?? 0 } ?? 0
                    let speakerLabel = displaySpeakerName(sample.speaker)

                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                        SectionHeading(
                            L("Кто говорит?"),
                            subtitle: Lfmt("Фрагмент %@, сейчас «%@»", timestamp, speakerLabel),
                            style: .settingsSection
                        )
                        nameEditor
                    }

                    Rectangle()
                        .fill(PisaDesign.Colors.separator)
                        .frame(height: 1)

                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                        screenToggle(Lfmt("Все реплики «%@» (%lld)", speakerLabel, Int64(count)),
                                     isOn: $allMatching, alignment: .top)
                            .textStyle(PisaDesign.Typography.detail)
                            .measuredForInterfaceTest(.voiceAllMatching)
                        SupportingText(
                            allMatching ? L("Имя изменится во всех репликах с этой меткой") : Lfmt("Имя изменится только в реплике на %@", timestamp),
                            style: PisaDesign.Typography.caption
                        )
                        .measuredForInterfaceTest(.voiceScopeNote)

                        screenToggle(
                            L("Запомнить голос"),
                            isOn: Binding(get: { remember && !automaticName && automaticSample != nil }, set: { remember = $0 }),
                            alignment: .top
                        )
                        .textStyle(PisaDesign.Typography.detail)
                        .disabled(automaticSample == nil || automaticName)
                        .measuredForInterfaceTest(.voiceRememberSample)

                        if automaticName, automaticSample != nil {
                            SupportingText(L("Введите имя участника, чтобы сохранить образец голоса"), style: PisaDesign.Typography.caption)
                        } else if remember, automaticSample != nil {
                            SupportingText(
                                Lfmt("Образец из реплики на %@ сохранится в настройках и поможет узнавать участника на новых встречах", timestamp),
                                style: PisaDesign.Typography.caption
                            )
                            .measuredForInterfaceTest(.voiceRememberSampleNote)
                        } else if automaticSample == nil {
                            SupportingText(
                                L("В выбранной реплике нет 2 секунд доступного аудио без отмеченных наложений. Имя применится в этой встрече без сохранения образца."),
                                style: PisaDesign.Typography.caption
                            )
                            .measuredForInterfaceTest(.voiceUnavailableSampleNote)
                        }
                    }

                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                        screenButton(assignment == nil ? L("Применить имя") : L("Сохраняем…")) {
                            applyName(rememberVoice: remember && automaticSample != nil)
                        }
                        .actionButton(.primary)
                        .disabled(!canApplyName)
                        .measuredForInterfaceTest(.voiceApply)

                        if let assignmentError {
                            VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                                screenText(assignmentError)
                                    .textStyle(PisaDesign.Typography.caption)
                                    .foregroundStyle(SettingsStatusTone.error.foreground)
                                    .fixedSize(horizontal: false, vertical: true)
                                if remember, automaticSample != nil {
                                    screenButton(L("Применить только к этой встрече")) {
                                        applyName(rememberVoice: false)
                                    }
                                    .actionButton(size: .small)
                                }
                            }
                            .padding(PisaDesign.Spacing.related)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                SettingsStatusTone.error.background,
                                in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, PisaDesign.Spacing.inline)
                .padding(.bottom, PisaDesign.Spacing.compact)
            }
            .scrollEdgeFade(.paper)
            .padding(.horizontal, -PisaDesign.Spacing.inline)
            .id(selected)
        } else {
            HStack(alignment: .top, spacing: PisaDesign.Spacing.content) {
                Image(systemName: "person.wave.2")
                    .font(PisaDesign.Typography.Icon.medium)
                    .foregroundStyle(Color.moss)
                    .frame(width: PisaDesign.Metrics.regularHeight, height: PisaDesign.Metrics.regularHeight)
                    .background(Color.paper, in: Circle())
                    .accessibilityHidden(true)
                SectionHeading(
                    L("Выберите фрагмент слева"),
                    subtitle: requestedSegmentID != nil
                        ? L("Реплика, которую вы открыли, больше недоступна")
                        : L("Нажмите на реплику, чтобы послушать голос и назначить имя"),
                    style: .settingsSection
                )
                .measuredForInterfaceTest(.voiceEntryHint)
            }
            .padding(PisaDesign.Spacing.content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .plainSurface()
        }
    }

    private var nameEditor: some View {
        // Keep the suggestions in sync with AppKit's input before the next key event.
        FormTextField(title: L("Имя участника"), text: Binding(get: { name }, set: editName), isFocused: $nameFocused,
                      onSubmit: submitName, onCommand: handleNameCommand, caretEndRequest: caretEndRequest)
            .anchorPreference(key: FormSuggestionFieldBounds.self, value: .bounds) { $0 }
            .measuredForInterfaceTest(.voiceName)
    }

    private func handleNameCommand(_ command: Selector) -> Bool {
        let matches = suggestions
        if command == #selector(NSResponder.insertTab(_:)), suggestionSelection.activate(matches: matches) {
            suggestionListFocused = true
            return true
        }
        if suggestionSelection.handle(command, matches: matches) { return true }
        return tabOrder.moveFromEditingField(for: command)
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
            nameFocused = true
            return true
        default:
            return suggestionSelection.handle(command, matches: matches)
        }
    }

    private func submitName() {
        if let suggestion = suggestionSelection.selected(in: suggestions) {
            chooseSuggestion(suggestion)
        } else {
            applyName(rememberVoice: remember && automaticSample != nil)
        }
    }

    private func voiceGroup(_ group: VoiceManagerCache.LeftGroup, savedNames: [String], in meeting: Meeting) -> some View {
        let speaker = group.speaker
        let replies = group.replies
        let selectedSample = sample
        let previews = voicePreviews(group.previews, including: selectedSample?.speaker == speaker ? selectedSample : nil)
        let expanded = expandedGroups.contains(speaker)
        let isSaved = savedNames.contains { $0.caseInsensitiveCompare(speaker) == .orderedSame }
        return LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
            HStack(alignment: .center, spacing: PisaDesign.Spacing.inline) {
                screenButton(displaySpeakerName(speaker)) {
                    guard let fragment = group.previews.first ?? replies.first else { return }
                    if let playing = state.playingSegmentID, playing != fragment.id { state.stopPlayback() }
                    select(fragment)
                }
                .textStyle(PisaDesign.Typography.bodyStrong)
                .multilineTextAlignment(.leading)
                .shapeAwarePlainButton()
                .measuredForInterfaceTest(.voiceGroupHeading(speaker))
                if isSaved {
                    Image(systemName: "waveform")
                        .font(PisaDesign.Typography.Icon.small)
                        .foregroundStyle(Color.moss)
                        .accessibilityHidden(true)
                        .screenHelp(L("Голос сохранён в настройках"))
                }
                Spacer(minLength: PisaDesign.Spacing.none)
                if replies.count > previews.count {
                    screenButton(expanded ? L("Свернуть реплики") : Lfmt("Показать все реплики (%lld)", Int64(replies.count))) {
                        if expanded { expandedGroups.remove(speaker) }
                        else { expandedGroups.insert(speaker) }
                    }
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .measuredForInterfaceTest(.voiceExpand(speaker))
                } else {
                    screenText(russianRepliesCount(replies.count))
                        .textStyle(PisaDesign.Typography.footnote)
                        .monospacedDigit()
                        .foregroundStyle(Color.mutedInk)
                }
            }
            ForEach(expanded ? replies : previews) { segment in
                fragmentCard(segment, in: meeting)
                    .id(segment.id)
            }
        }
    }

    private func fragmentCard(_ segment: TranscriptSegment, in meeting: Meeting) -> some View {
        let canPlay = !meeting.audioFiles.isEmpty && !state.recording && !state.demo
        let isPlaying = state.playingSegmentID == segment.id
        let isSelected = selected == segment.id

        return VoiceFragmentCard(
            segment: segment,
            canPlay: canPlay,
            isPlaying: isPlaying,
            isSelected: isSelected
        ) {
            select(segment)
            if canPlay { state.preview(segment, in: meeting) }
        }
    }
}

private struct VoiceFragmentCard: View {
    let segment: TranscriptSegment
    let canPlay: Bool
    let isPlaying: Bool
    let isSelected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        let card = Button(action: action) {
            HStack(alignment: .top, spacing: PisaDesign.Spacing.related) {
                AudioPlayIndicator(isPlaying: isPlaying, size: 30, isEnabled: canPlay)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                    screenText(segment.displayText)
                        .textStyle(PisaDesign.Typography.detail)
                        .foregroundStyle(Color.ink)
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                    screenText("\(timecode(segment.start)) · \(timecode(max(0, segment.end - segment.start)))")
                        .textStyle(PisaDesign.Typography.footnote)
                        .monospacedDigit()
                        .foregroundStyle(Color.mutedInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(PisaDesign.Spacing.related)
            .background(
                isSelected ? PisaDesign.Colors.selection : (hovered ? PisaDesign.Colors.secondaryAction : PisaDesign.Colors.secondary),
                in: shape
            )
            .contentShape(shape)
        }
        .onHover { hovered = $0 }
        .shapeAwarePlainButton()
        .measuredForInterfaceTest(.voiceSample(segment.id))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .screenHelp(canPlay ? (isPlaying ? L("Остановить фрагмент") : L("Прослушать до 8 секунд")) : L("Выбрать фрагмент"))
#if PISA_TESTS
        return card.background {
            if isSelected { Color.clear.measuredForInterfaceTest(.voiceSelectedSample(segment.id)) }
        }
#else
        return card
#endif
    }
}

private func russianRepliesCount(_ count: Int) -> String {
    if PisaL10n.currentLanguage == .english {
        return "\(count)\u{00a0}\(abs(count) == 1 ? "line" : "lines")"
    }
    let noun: String
    switch (count % 100, count % 10) {
    case (11...14, _): noun = "реплик"
    case (_, 1): noun = "реплика"
    case (_, 2...4): noun = "реплики"
    default: noun = "реплик"
    }
    return "\(count)\u{00a0}\(noun)"
}
