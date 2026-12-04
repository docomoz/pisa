import SwiftUI
import AppKit

private struct SelectableVoiceName: NSViewRepresentable {
    let name: String
    @Environment(\.appTextScale) private var textScale

    func makeNSView(context: Context) -> NSTextField {
        let field = CopyableLabel(labelWithString: name)
        field.isSelectable = true
        field.maximumNumberOfLines = 0
        field.lineBreakMode = .byWordWrapping
        field.focusRingType = .none
        return field
    }

    private final class CopyableLabel: NSTextField {
        override var canBecomeKeyView: Bool { false }
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        field.stringValue = name
        field.textColor = PisaDesign.Colors.nativeInk
        field.font = .systemFont(ofSize: PisaDesign.Typography.bodyStrong.size * textScale, weight: .semibold)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let width = proposal.width ?? nsView.intrinsicContentSize.width
        return nsView.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
    }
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
    private var leftData = LeftColumnData(groups: [], speakerNames: [])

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
        let data = LeftColumnData(groups: groups, speakerNames: anchors.map(\.speaker))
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
    let meetingID: UUID
    @State private var selected: UUID?
    @State private var name = ""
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
    @State private var samplePreviewID = UUID()
    @State private var cache = VoiceManagerCache()
    private var meeting: Meeting? { state.meetings.first { $0.id == meetingID } }
    private var sample: TranscriptSegment? {
        cache.selectedSegment(for: selected, in: meeting, state: state)
    }
    private var canApplyName: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var automaticName: Bool { isAutomaticSpeakerName(name) }
    private var suggestions: [String] {
        guard suggestionSelection.isOpen else { return [] }
        let meetingNames = meeting.map { cache.leftColumnData(for: $0, state: state).speakerNames } ?? []
        return voiceNameSuggestions(query: name, meetingNames: meetingNames, savedNames: cache.savedProfileNames(state: state))
    }
    private var automaticSample: TranscriptSegment? {
        cache.automaticSample(for: selected, in: meeting, state: state)
    }
    private func select(_ segment: TranscriptSegment) {
        assignmentError = nil
        suggestionSelection.close()
        suggestionListFocused = false
        let currentSpeaker = sample?.speaker
        if currentSpeaker != segment.speaker {
            remember = true
        }
        name = voiceNameForSelection(currentSpeaker: currentSpeaker, currentName: name, segment: segment)
        selected = segment.id
    }

    private func editName(_ newName: String) {
        name = newName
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

    private func applyName(rememberVoice: Bool) {
        guard assignment == nil, canApplyName, let selected else { return }
        suggestionSelection.close()
        suggestionListFocused = false
        assignmentError = nil
        let name = name
        let allMatching = allMatching
        let canRememberName = !automaticName
        let rememberVoice = rememberVoice && canRememberName
        assignment = Task {
            defer { assignment = nil }
            do {
                try await state.assignVoice(meetingID: meetingID, segmentID: selected, name: name,
                                            allMatching: allMatching, remember: rememberVoice)
                if !rememberVoice, canRememberName, automaticSample != nil { remember = false }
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
                SectionHeading("Голоса встречи", subtitle: "Послушайте реплики и назначьте имена участникам", style: .settingsPanel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                screenButton("Готово") { dismiss() }
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .keyboardShortcut(.cancelAction)
                    .disabled(assignment != nil)
                    .background(TabOrderRegion(order: tabOrder, role: .region(2)))
                    .measuredForInterfaceTest(.voiceDone)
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
        .interactiveDismissDisabled(assignment != nil)
        .onChange(of: allMatching) { assignmentError = nil }
        .onChange(of: remember) { assignmentError = nil }
        .background(ClickToUnfocus(onEscape: dismissSuggestions))
        .onDisappear { assignment?.cancel(); state.stopPlayback() }
    }

    private var leftColumn: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
                if let meeting {
                    let data = cache.leftColumnData(for: meeting, state: state)
                    let savedNames = cache.savedProfileNames(state: state)
                    ForEach(data.groups) { group in
                        voiceGroup(group, savedNames: savedNames, in: meeting)
                    }
                }
            }
            .padding(.bottom, PisaDesign.Spacing.compact)
        }
        .scrollEdgeFade(.paper)
    }

    @ViewBuilder
    private var rightColumn: some View {
        if let sample {
            ScrollView {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
                    let automaticSample = automaticSample

                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                        SectionHeading(
                            "Кто говорит?",
                            subtitle: "Фрагмент \(timecode(sample.start)) · сейчас «\(sample.speaker)»",
                            style: .settingsSection
                        )
                        nameEditor
                    }

                    Rectangle()
                        .fill(PisaDesign.Colors.separator)
                        .frame(height: 1)

                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                        screenToggle("Все реплики «\(sample.speaker)»", isOn: $allMatching, alignment: .top)
                            .textStyle(PisaDesign.Typography.detail)
                            .measuredForInterfaceTest(.voiceAllMatching)

                        screenToggle(
                            "Сохранить образец голоса",
                            isOn: Binding(get: { remember && !automaticName }, set: { remember = $0 }),
                            alignment: .top
                        )
                        .textStyle(PisaDesign.Typography.detail)
                        .disabled(automaticSample == nil || automaticName)
                        .measuredForInterfaceTest(.voiceRememberSample)

                        if automaticName, automaticSample != nil {
                            SupportingText("Введите имя участника, чтобы сохранить образец голоса", style: PisaDesign.Typography.caption)
                        } else if let automaticSample, remember, let meeting {
                            VoiceSamplePreviewCard(
                                sample: automaticSample,
                                canPlay: !meeting.audioFiles.isEmpty && !state.recording && !state.demo,
                                isPlaying: state.playingSegmentID == samplePreviewID
                            ) {
                                var previewClip = automaticSample
                                previewClip.id = samplePreviewID
                                state.preview(previewClip, in: meeting)
                            }
                        } else if automaticSample == nil {
                            SupportingText(
                                "В выбранном фрагменте нет 2 секунд доступного аудио без отмеченных наложений. Имя можно применить без сохранения образца.",
                                style: PisaDesign.Typography.caption
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                        screenButton(assignment == nil ? "Применить имя" : "Сохраняем…") {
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
                                    screenButton("Применить только к этой встрече") {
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
                    "Выберите фрагмент слева",
                    subtitle: "Нажмите на реплику, чтобы послушать голос и назначить имя",
                    style: .settingsSection
                )
            }
            .padding(PisaDesign.Spacing.content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .plainSurface()
        }
    }

    private var nameEditor: some View {
        // Keep the suggestions in sync with AppKit's input before the next key event.
        FormTextField(title: "Имя участника", text: Binding(get: { name }, set: editName), isFocused: $nameFocused,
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
        let previews = group.previews
        let expanded = expandedGroups.contains(speaker)
        let isSaved = savedNames.contains { $0.caseInsensitiveCompare(speaker) == .orderedSame }
        return LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
            HStack(alignment: .center, spacing: PisaDesign.Spacing.inline) {
                SelectableVoiceName(name: speaker)
                if isSaved {
                    Image(systemName: "waveform")
                        .font(PisaDesign.Typography.Icon.small)
                        .foregroundStyle(Color.moss)
                        .accessibilityHidden(true)
                        .screenHelp("Голос сохранён в настройках")
                }
                Spacer(minLength: PisaDesign.Spacing.none)
                if replies.count > previews.count {
                    screenButton(expanded ? "Свернуть реплики" : "Показать все реплики (\(replies.count))") {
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
        Button(action: action) {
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
        .screenHelp(canPlay ? (isPlaying ? "Остановить фрагмент" : "Прослушать до 8 секунд") : "Выбрать фрагмент")
    }
}

private struct VoiceSamplePreviewCard: View {
    let sample: TranscriptSegment
    let canPlay: Bool
    let isPlaying: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        Button(action: action) {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                HStack(spacing: PisaDesign.Spacing.inline) {
                    AudioPlayIndicator(
                        isPlaying: isPlaying,
                        size: 28,
                        isEnabled: canPlay
                    )
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                        screenText(isPlaying ? "Остановить образец" : "Послушать образец")
                            .textStyle(PisaDesign.Typography.detailMedium)
                            .foregroundStyle(canPlay ? Color.ink : Color.disabledInk)
                        screenText("\(timecode(sample.start))–\(timecode(sample.end)) · без наложений")
                            .textStyle(PisaDesign.Typography.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Color.mutedInk)
                    }
                    Spacer(minLength: PisaDesign.Spacing.none)
                }

                SupportingText(
                    "Образец и голосовой слепок останутся в настройках после удаления аудио встречи",
                    style: PisaDesign.Typography.footnote
                )
            }
            .multilineTextAlignment(.leading)
            .padding(PisaDesign.Spacing.related)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovered && canPlay ? PisaDesign.Colors.secondaryAction : PisaDesign.Colors.secondary, in: shape)
            .contentShape(shape)
        }
        .onHover { hovered = $0 }
        .shapeAwarePlainButton(shape)
        .disabled(!canPlay)
        .screenHelp(isPlaying ? "Остановить образец" : "Послушать образец")
        .measuredForInterfaceTest(.voicePreviewSample)
    }
}

private func russianRepliesCount(_ count: Int) -> String {
    let noun: String
    switch (count % 100, count % 10) {
    case (11...14, _): noun = "реплик"
    case (_, 1): noun = "реплика"
    case (_, 2...4): noun = "реплики"
    default: noun = "реплик"
    }
    return "\(count)\u{00a0}\(noun)"
}
