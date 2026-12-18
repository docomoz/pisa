import SwiftUI
import AppKit

fileprivate enum VoiceControl: Hashable {
    case row(UUID), play(UUID), meeting(UUID), transfer(UUID), remove(UUID)

    var scrollID: UUID {
        switch self {
        case .row(let id), .play(let id), .meeting(let id), .transfer(let id), .remove(let id): id
        }
    }
}

struct SavedVoicesSettings: View {
#if PISA_TESTS
    @MainActor static var interfaceTestTransferObserver: ((UUID) -> Void)?
#endif
    @EnvironmentObject private var state: AppState
    @Environment(\.appTextScale) private var textScale
    @Environment(\.windowTabOrder) private var tabOrder
    let dateReference: Date
    let escapeCoordinator: SettingsEscapeCoordinator?

    @State private var query = ""
    @State private var selectedProfileID: UUID?

    // Inline rename
    @State private var renamingProfileID: UUID?
    @State private var renameDraft = ""
    @State private var renameFocused = false
    @State private var renameError: String?

    // Inline single-profile quick merge
    @State private var quickMergeProfileID: UUID?
    @State private var quickMergeQuery = ""
    @State private var quickMergeTargetID: UUID?

    // Multi-select batch merge
    @State private var selectingForMerge = false
    @State private var selectedForMerge: Set<UUID> = []
    @State private var batchMergeTargetID: UUID?

    // Inline confirmations & sample transfer popover
    @State private var confirmingForgetID: UUID?
    @State private var confirmingDeleteExampleID: UUID?
    @State private var transferPopoverExampleID: UUID?
    @State private var showsTransferKeyboardFocus = false

    // Feedback (pinned above detail ScrollView)
    @State private var actionError: String?
    @State private var statusNotice: (text: String, targetProfileID: UUID?)?
    @State private var statusNoticeID = UUID()

    @FocusState private var focusedControl: VoiceControl?

    init(dateReference: Date = Date(), escapeCoordinator: SettingsEscapeCoordinator? = nil) {
        self.dateReference = dateReference
        self.escapeCoordinator = escapeCoordinator
    }

    private var sortedProfiles: [VoiceProfile] {
        filteredVoices(state.voiceProfiles, query: "")
    }

    private var visibleProfiles: [VoiceProfile] {
        filteredVoices(state.voiceProfiles, query: query)
    }

    private var activeProfile: VoiceProfile? {
        if let id = selectedProfileID, let found = visibleProfiles.first(where: { $0.id == id }) {
            return found
        }
        return visibleProfiles.first
    }

    private var listColumnWidth: CGFloat {
        220 * max(1, min(textScale, 1.15))
    }

    private func meetingCount(for name: String) -> Int {
        var total = 0
        for meeting in state.meetings where meeting.deletedAt == nil {
            if meeting.participantNames.contains(name) {
                total += 1
            }
        }
        return total
    }

    private func computeMeetingCounts() -> [String: Int] {
        var counts: [String: Int] = [:]
        for meeting in state.meetings where meeting.deletedAt == nil {
            for name in meeting.participantNames {
                counts[name, default: 0] += 1
            }
        }
        return counts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
            headerRow
                .background(TabOrderRegion(order: tabOrder, role: .region(10)))

            if state.voiceProfiles.isEmpty {
                emptyState
            } else {
                masterDetailContent
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            syncSelection()
            registerEscapeHandler()
        }
        .onChange(of: state.voiceProfiles) { _, _ in syncSelection() }
        .onChange(of: query) { _, _ in syncSelection() }
        .onChange(of: selectedProfileID) { _, _ in resetTransientDetailState() }
        .onChange(of: renamingProfileID) { _, _ in registerEscapeHandler() }
        .onChange(of: selectingForMerge) { _, _ in registerEscapeHandler() }
        .onChange(of: quickMergeProfileID) { _, _ in registerEscapeHandler() }
        .onChange(of: transferPopoverExampleID) { _, _ in registerEscapeHandler() }
        .onChange(of: confirmingForgetID) { _, _ in registerEscapeHandler() }
        .onChange(of: confirmingDeleteExampleID) { _, _ in registerEscapeHandler() }
        .onChange(of: renameDraft) { _, _ in renameError = nil }
        .task(id: statusNoticeID) {
            guard statusNotice != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { statusNotice = nil }
        }
        .onDisappear {
            state.stopPlayback()
            escapeCoordinator?.setCancelInlineEdit(for: .voices, handler: nil)
            escapeCoordinator?.setHasUnsavedChanges(for: .voices, check: nil)
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(alignment: .top, spacing: PisaDesign.Spacing.related) {
            SectionHeading(
                L("Голоса"),
                subtitle: L("Pisa узнаёт участников по образцам голоса на новых встречах"),
                style: .settingsPanel
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .measuredForInterfaceTest(.savedVoiceHeading)

            if state.voiceProfiles.count >= 2 {
                if selectingForMerge {
                    screenButton(L("Отменить выбор")) { exitBatchMerge() }
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                        .measuredForInterfaceTest(.savedVoiceBatchMergeToggle)
                } else {
                    screenButton(L("Выбрать несколько")) { enterBatchMerge() }
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                        .screenHelp(L("Выбрать несколько голосов для объединения"))
                        .measuredForInterfaceTest(.savedVoiceBatchMergeToggle)
                }
            }
        }
    }

    // MARK: - Master-Detail Split

    private var masterDetailContent: some View {
        HStack(alignment: .top, spacing: PisaDesign.Spacing.none) {
            voicesListColumn
                .frame(width: listColumnWidth, alignment: .topLeading)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .background(TabOrderRegion(order: tabOrder, role: .region(15)))

            Rectangle()
                .fill(PisaDesign.Colors.separator)
                .frame(width: 1)
                .padding(.horizontal, PisaDesign.Spacing.content)

            detailColumn
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(TabOrderRegion(order: tabOrder, role: .region(20)))
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var voicesListColumn: some View {
        let profiles = visibleProfiles
        return VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
            SearchField(
                title: L("Поиск по имени"),
                text: $query,
                compact: true,
                surface: PisaDesign.Colors.secondary,
                fontStyle: PisaDesign.Typography.caption,
                onCommand: { command in
                    tabOrder?.update(for: command)
                    if command == #selector(NSResponder.cancelOperation(_:)), !query.isEmpty {
                        query = ""
                        return true
                    }
                    return false
                }
            )
            .measuredForInterfaceTest(.savedVoiceSearch)

            if profiles.isEmpty {
                SupportingText(L("Голоса с таким именем не найдены"), style: PisaDesign.Typography.caption)
                    .padding(PisaDesign.Spacing.related)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .plainSurface()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                            ForEach(profiles) { profile in
                                personListRow(profile)
                                    .measuredForInterfaceTest(.savedVoiceRow(profile.id))
                                    .id(profile.id)
                            }
                        }
                        .padding(.bottom, PisaDesign.Spacing.compact)
                    }
                    .scrollEdgeFade(.paper)
                    .onChange(of: focusedControl) { _, control in
                        if let control { proxy.scrollTo(control.scrollID) }
                    }
                }
            }

            if selectingForMerge {
                HStack(spacing: PisaDesign.Spacing.inline) {
                    screenText(selectedForMerge.isEmpty ? L("Отметьте от 2 голосов") : Lfmt("Выбрано: %lld", Int64(selectedForMerge.count)))
                        .textStyle(PisaDesign.Typography.footnote)
                        .monospacedDigit()
                        .foregroundStyle(Color.mutedInk)
                    Spacer(minLength: PisaDesign.Spacing.none)
                    if !selectedForMerge.isEmpty {
                        Button(L("Сбросить")) {
                            selectedForMerge.removeAll()
                            batchMergeTargetID = nil
                        }
                        .shapeAwarePlainButton()
                        .textStyle(PisaDesign.Typography.footnoteMedium)
                        .foregroundStyle(Color.moss)
                        .measuredForInterfaceTest(.savedVoiceBatchReset)
                    }
                }
                .padding(.horizontal, PisaDesign.Spacing.compact)
            }
        }
    }

    private func personListRow(_ profile: VoiceProfile) -> some View {
        let isSelected = !selectingForMerge && activeProfile?.id == profile.id
        let isChecked = selectedForMerge.contains(profile.id)

        let nameLabel = ZStack(alignment: .leading) {
            screenText(profile.name)
                .textStyle(PisaDesign.Typography.detail)
                .opacity(isSelected ? 0 : 1)
                .accessibilityHidden(isSelected)
            screenText(profile.name)
                .textStyle(PisaDesign.Typography.detailStrong)
                .opacity(isSelected ? 1 : 0)
                .accessibilityHidden(!isSelected)
        }
        .foregroundStyle(Color.ink)
        .lineLimit(2)
        .multilineTextAlignment(.leading)

        return Button {
            if selectingForMerge {
                toggleBatchMergeSelection(profile.id)
            } else {
                selectedProfileID = profile.id
            }
        } label: {
            HStack(spacing: PisaDesign.Spacing.inline) {
                if selectingForMerge {
                    Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                        .font(PisaDesign.Typography.Icon.regular)
                        .foregroundStyle(isChecked ? Color.brandAccent : Color.mutedInk)
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                }
                nameLabel
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, PisaDesign.Spacing.related)
            .padding(.vertical, PisaDesign.Spacing.inline)
            .frame(maxWidth: .infinity, minHeight: PisaDesign.Metrics.regularHeight, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
        }
        .shapeAwarePlainButton()
        .focused($focusedControl, equals: .row(profile.id))
        .accessibilityLabel(typographicText(profile.name))
        .accessibilityAddTraits((isSelected || isChecked) ? .isSelected : [])
        .plainSelection(isSelected || (selectingForMerge && isChecked), radius: PisaDesign.Metrics.cornerRadius)
        .settingsRowHighlight(false)
    }

    // MARK: - Detail Column

    @ViewBuilder
    private var detailColumn: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
            if let actionError {
                SupportingText(actionError, style: PisaDesign.Typography.caption)
                    .foregroundStyle(Color.recordingRed)
            }

            if let statusNotice {
                HStack(spacing: PisaDesign.Spacing.related) {
                    screenText(statusNotice.text)
                        .textStyle(PisaDesign.Typography.caption)
                        .foregroundStyle(Color.moss)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let targetID = statusNotice.targetProfileID,
                       state.voiceProfiles.contains(where: { $0.id == targetID }),
                       targetID != activeProfile?.id {
                        screenButton(L("Открыть")) {
                            selectedProfileID = targetID
                            self.statusNotice = nil
                        }
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .padding(.horizontal, PisaDesign.Spacing.related)
                .padding(.vertical, PisaDesign.Spacing.inline)
                .background(Color.brandAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
            }

            if selectingForMerge {
                batchMergePanel
            } else if let profile = activeProfile {
                profileDetailPanel(profile)
            } else {
                SupportingText(L("Выберите голос слева, чтобы послушать образцы, переименовать или объединить"), style: PisaDesign.Typography.caption)
                    .padding(PisaDesign.Spacing.content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .plainSurface()
            }
        }
    }

    private func profileDetailPanel(_ profile: VoiceProfile) -> some View {
        let examples = profile.examples ?? []
        let meetings = meetingCount(for: profile.name)
        let excludedCount = examples.count { $0.excludedFromRecognition == true }

        return ScrollView {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                        if renamingProfileID == profile.id {
                            inlineRenameEditor(for: profile)
                        } else {
                            InlineProfileTitle(name: profile.name) {
                                beginInlineRename(profile)
                            }
                            .measuredForInterfaceTest(.savedVoiceRenameButton)
                        }

                        FlowLayout(
                            horizontalSpacing: PisaDesign.Spacing.inline,
                            verticalSpacing: PisaDesign.Spacing.compact
                        ) {
                            screenText(voiceProfileStatsSubtitle(meetings: meetings, sampleCount: examples.count))
                                .textStyle(PisaDesign.Typography.detail)
                                .monospacedDigit()
                                .foregroundStyle(Color.mutedInk)
                            if excludedCount > 0 {
                                SettingsStatusPill(title: Lfmt("Не используется: %lld", Int64(excludedCount)), tone: .warning)
                            }
                        }
                    }

                    FlowLayout(
                        horizontalSpacing: PisaDesign.Spacing.inline,
                        verticalSpacing: PisaDesign.Spacing.inline
                    ) {
                        profileActionButtons(for: profile, meetings: meetings)
                    }
                }

                if quickMergeProfileID == profile.id {
                    inlineQuickMergeCard(for: profile)
                }

                if confirmingForgetID == profile.id {
                    inlineForgetConfirmation(for: profile)
                }

                Divider()

                VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                    SectionHeading(L("Образцы голоса"), style: .settingsSection)

                    if examples.isEmpty {
                        SupportingText(
                            L("Нет сохранённых образцов голоса. Во встрече откройте «Разметить голоса», назначьте имя и включите «Сохранить образец голоса»."),
                            style: PisaDesign.Typography.caption
                        )
                        .padding(PisaDesign.Spacing.content)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .plainSurface()
                    } else {
                        let sortedTransferTargets = sortedProfiles.filter { $0.id != profile.id }
                        let meetingsByID = Dictionary(
                            state.meetings.map { ($0.id, $0) },
                            uniquingKeysWith: { first, _ in first }
                        )
                        LazyVStack(spacing: PisaDesign.Spacing.inline) {
                            ForEach(Array(examples.enumerated()), id: \.element.id) { index, example in
                                sampleCard(
                                    example,
                                    number: index + 1,
                                    profile: profile,
                                    isOnlySample: examples.count == 1,
                                    sortedTransferTargets: sortedTransferTargets,
                                    meetingsByID: meetingsByID
                                )
                                .id(example.id)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, PisaDesign.Spacing.content)
        }
        .scrollEdgeFade(.paper)
        .id(profile.id)
        .measuredForInterfaceTest(.savedVoiceDetail)
    }

    @ViewBuilder
    private func profileActionButtons(for profile: VoiceProfile, meetings: Int) -> some View {
        screenButton(L("Встречи")) {
            state.openFolder()
            state.search = profile.name
            state.focusMainWindow()
        }
        .actionButton(size: .small)
        .disabled(meetings == 0)
        .fixedSize(horizontal: true, vertical: false)
        .screenHelp(L("Показать встречи с этим участником"))
        .measuredForInterfaceTest(.savedVoiceMeetings)

        screenButton(L("Объединить")) {
            confirmingForgetID = nil
            if quickMergeProfileID == profile.id {
                quickMergeProfileID = nil
            } else {
                quickMergeProfileID = profile.id
                quickMergeQuery = ""
                quickMergeTargetID = nil
                actionError = nil
            }
        }
        .actionButton(size: .small)
        .disabled(state.voiceProfiles.count < 2)
        .fixedSize(horizontal: true, vertical: false)
        .measuredForInterfaceTest(.savedVoiceQuickMergeButton)

        screenButton(L("Забыть")) {
            quickMergeProfileID = nil
            confirmingForgetID = confirmingForgetID == profile.id ? nil : profile.id
            actionError = nil
        }
        .actionButton(size: .small)
        .fixedSize(horizontal: true, vertical: false)
        .measuredForInterfaceTest(.savedVoiceForget)
    }

    // MARK: - Inline Rename

    private func inlineRenameEditor(for profile: VoiceProfile) -> some View {
        let clean = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = matchingProfiles(for: clean, excluding: profile)
        let singleMatch = uniqueMatchingProfile(for: clean, in: matches)
        let ambiguous = singleMatch == nil && !matches.isEmpty
        let canSave = !clean.isEmpty && clean != profile.name && !ambiguous

        return VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
            FormTextField(
                title: L("Имя участника"),
                text: $renameDraft,
                compact: true,
                isFocused: $renameFocused,
                accessibilityTitle: L("Имя участника"),
                onSubmit: { if matches.isEmpty { commitInlineRename(profile) } },
                onCommand: { command in
                    tabOrder?.update(for: command)
                    if command == #selector(NSResponder.cancelOperation(_:)) {
                        cancelInlineRename()
                        return true
                    }
                    return false
                }
            )
            .measuredForInterfaceTest(.savedVoiceName)

            HStack(spacing: PisaDesign.Spacing.inline) {
                screenButton(singleMatch == nil ? L("Сохранить") : L("Объединить")) {
                    commitInlineRename(profile)
                }
                .actionButton(.primary, size: .small)
                .disabled(!canSave)
                .fixedSize(horizontal: true, vertical: false)
                .measuredForInterfaceTest(.savedVoiceRenameSave)

                screenButton(L("Отмена"), action: cancelInlineRename)
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .measuredForInterfaceTest(.savedVoiceRenameCancel)
            }

            if let singleMatch {
                SupportingText(voiceMergeDetail(from: profile, into: singleMatch), style: PisaDesign.Typography.caption)
            } else if ambiguous {
                SupportingText(L("Найдено несколько похожих имён. Выберите нужное через «Объединить»."), style: PisaDesign.Typography.caption)
            } else {
                SupportingText(L("Имя обновится в прежних расшифровках и на новых встречах"), style: PisaDesign.Typography.caption)
            }

            if let renameError {
                SupportingText(renameError, style: PisaDesign.Typography.caption)
                    .foregroundStyle(Color.recordingRed)
            }
        }
        .padding(PisaDesign.Spacing.related)
        .plainSurface()
    }

    // MARK: - Inline Quick Merge Card (Single Profile)

    private func inlineQuickMergeCard(for profile: VoiceProfile) -> some View {
        let candidates = filteredVoices(state.voiceProfiles.filter { $0.id != profile.id }, query: quickMergeQuery)
        let selectedTarget = state.voiceProfiles.first { $0.id == quickMergeTargetID }

        return VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
            SectionHeading(
                Lfmt("Объединить «%@» с другим голосом", profile.name),
                subtitle: L("Выберите голос, чьё имя останется после объединения"),
                style: .settingsSection
            )

            if state.voiceProfiles.count > 5 {
                SearchField(
                    title: L("Поиск по имени"),
                    text: $quickMergeQuery,
                    compact: true,
                    surface: Color.paper,
                    fontStyle: PisaDesign.Typography.caption,
                    onCommand: { command in
                        tabOrder?.update(for: command)
                        if command == #selector(NSResponder.cancelOperation(_:)), !quickMergeQuery.isEmpty {
                            quickMergeQuery = ""
                            return true
                        }
                        return false
                    }
                )
            }

            if candidates.isEmpty {
                SupportingText(L("Голоса с таким именем не найдены"), style: PisaDesign.Typography.caption)
            } else {
                ScrollView {
                    LazyVStack(spacing: PisaDesign.Spacing.compact) {
                        ForEach(candidates) { candidate in
                            let isPicked = quickMergeTargetID == candidate.id
                            let candidateExamples = candidate.examples ?? []
                            let candidatePlayable = preferredPlayableExample(in: candidateExamples)
                            let candidatePlaying = candidateExamples.contains { $0.id == state.playingSegmentID }

                            ZStack(alignment: .leading) {
                                Button { quickMergeTargetID = candidate.id } label: {
                                    HStack(spacing: PisaDesign.Spacing.inline) {
                                        if candidatePlayable != nil {
                                            Color.clear
                                                .frame(width: 24, height: 24)
                                                .accessibilityHidden(true)
                                        }
                                        screenText(candidate.name)
                                            .textStyle(isPicked ? PisaDesign.Typography.captionStrong : PisaDesign.Typography.captionMedium)
                                            .foregroundStyle(Color.ink)
                                            .lineLimit(1)
                                        Spacer(minLength: PisaDesign.Spacing.inline)
                                        screenText(voiceSampleCount(candidateExamples.count, capitalizedWhenEmpty: true))
                                            .textStyle(PisaDesign.Typography.footnote)
                                            .monospacedDigit()
                                            .foregroundStyle(Color.mutedInk)
                                        Image(systemName: "checkmark")
                                            .font(PisaDesign.Typography.Icon.small)
                                            .foregroundStyle(Color.moss)
                                            .opacity(isPicked ? 1 : 0)
                                            .accessibilityHidden(true)
                                    }
                                    .padding(.horizontal, PisaDesign.Spacing.related)
                                    .padding(.vertical, PisaDesign.Spacing.inline)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                                }
                                .shapeAwarePlainButton()
                                .accessibilityAddTraits(isPicked ? .isSelected : [])

                                if let candidatePlayable {
                                    voicePlayButton(
                                        isPlaying: candidatePlaying,
                                        size: 24,
                                        help: candidatePlaying ? L("Остановить голос") : Lfmt("Послушать голос «%@»", candidate.name),
                                        accessibility: candidatePlaying ? Lfmt("Остановить голос «%@»", candidate.name) : Lfmt("Послушать голос «%@»", candidate.name)
                                    ) {
                                        togglePlayback(candidatePlayable, isPlaying: candidatePlaying)
                                    }
                                    .padding(.leading, PisaDesign.Spacing.related)
                                }
                            }
                            .background(isPicked ? Color.moss.opacity(0.12) : Color.paper, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                            .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                            .measuredForInterfaceTest(.voiceMergeCandidate(candidate.id))
                        }
                    }
                }
                .frame(maxHeight: 220)
            }

            if let selectedTarget {
                SupportingText(voiceMergeDetail(from: profile, into: selectedTarget), style: PisaDesign.Typography.caption)
            }

            HStack(spacing: PisaDesign.Spacing.inline) {
                screenButton(L("Объединить")) {
                    guard let selectedTarget else { return }
                    do {
                        try state.mergeVoice(profile.id, into: selectedTarget.id)
                        quickMergeProfileID = nil
                        selectedProfileID = selectedTarget.id
                        showNotice(Lfmt("Голоса объединены в «%@»", selectedTarget.name))
                    } catch {
                        actionError = error.localizedDescription
                    }
                }
                .actionButton(.primary, size: .small)
                .disabled(selectedTarget == nil)

                screenButton(L("Отмена")) { quickMergeProfileID = nil }
                    .actionButton(size: .small)
            }
        }
        .padding(PisaDesign.Spacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainSurface()
    }

    // MARK: - Inline Batch Merge Panel (Multi-select)

    private var batchMergePanel: some View {
        let meetingCounts = computeMeetingCounts()
        let pickedProfiles = sortedProfiles.filter { selectedForMerge.contains($0.id) }
        let resolvedTarget = pickedProfiles.first { $0.id == batchMergeTargetID } ?? defaultMergeTarget(in: pickedProfiles, meetingCounts: meetingCounts)

        return ScrollView {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
                SectionHeading(
                    L("Объединить несколько голосов"),
                    subtitle: L("Отметьте дубликаты слева и выберите имя, которое останется в расшифровках"),
                    style: .settingsSection
                )

                if pickedProfiles.count < 2 {
                    SupportingText(L("Выберите слева минимум два голоса, чтобы объединить их в один"), style: PisaDesign.Typography.caption)
                        .padding(PisaDesign.Spacing.content)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .plainSurface()
                } else {
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                        screenText(L("Какое имя оставить?"))
                            .textStyle(PisaDesign.Typography.detailStrong)

                        LazyVStack(spacing: PisaDesign.Spacing.compact) {
                            ForEach(pickedProfiles) { candidate in
                                let isTarget = resolvedTarget?.id == candidate.id
                                let candidateExamples = candidate.examples ?? []
                                let candidatePlayable = preferredPlayableExample(in: candidateExamples)
                                let candidatePlaying = candidateExamples.contains { $0.id == state.playingSegmentID }

                                ZStack(alignment: .trailing) {
                                    Button { batchMergeTargetID = candidate.id } label: {
                                        HStack(spacing: PisaDesign.Spacing.inline) {
                                            Image(systemName: isTarget ? "largecircle.fill.circle" : "circle")
                                                .font(PisaDesign.Typography.Icon.regular)
                                                .foregroundStyle(isTarget ? Color.moss : Color.mutedInk)
                                            screenText(candidate.name)
                                                .textStyle(isTarget ? PisaDesign.Typography.detailStrong : PisaDesign.Typography.detail)
                                                .foregroundStyle(Color.ink)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                            screenText(voiceSampleCount(candidateExamples.count, capitalizedWhenEmpty: true))
                                                .textStyle(PisaDesign.Typography.footnote)
                                                .monospacedDigit()
                                                .foregroundStyle(Color.mutedInk)
                                            if candidatePlayable != nil {
                                                Color.clear
                                                    .frame(width: 24, height: 24)
                                                    .accessibilityHidden(true)
                                            }
                                        }
                                        .padding(.horizontal, PisaDesign.Spacing.related)
                                        .padding(.vertical, PisaDesign.Spacing.inline)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                                    }
                                    .shapeAwarePlainButton()
                                    .accessibilityAddTraits(isTarget ? .isSelected : [])
                                    .measuredForInterfaceTest(.savedVoiceBatchTarget(candidate.id))

                                    if let candidatePlayable {
                                        voicePlayButton(
                                            isPlaying: candidatePlaying,
                                            size: 24,
                                            help: candidatePlaying ? L("Остановить голос") : Lfmt("Послушать голос «%@»", candidate.name),
                                            accessibility: candidatePlaying ? Lfmt("Остановить голос «%@»", candidate.name) : Lfmt("Послушать голос «%@»", candidate.name)
                                        ) {
                                            togglePlayback(candidatePlayable, isPlaying: candidatePlaying)
                                        }
                                        .measuredForInterfaceTest(.savedVoiceBatchPlay(candidate.id))
                                        .padding(.trailing, PisaDesign.Spacing.related)
                                    }
                                }
                                .background(isTarget ? Color.moss.opacity(0.12) : Color.paper, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                                .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                            }
                        }
                        .padding(PisaDesign.Spacing.inline)
                        .plainSurface()
                    }

                    if let resolvedTarget {
                        let othersCount = pickedProfiles.count - 1
                        let totalSamples = pickedProfiles.reduce(0) { $0 + ($1.examples?.count ?? 0) }
                        SupportingText(
                            Lfmt("Все образцы (%lld) сохранятся в «%@». Остальные профили (%lld) будут объединены, а подписи во встречах обновятся.", Int64(totalSamples), resolvedTarget.name, Int64(othersCount)),
                            style: PisaDesign.Typography.caption
                        )
                    }

                    HStack(spacing: PisaDesign.Spacing.inline) {
                        screenButton(Lfmt("Объединить (%lld)", Int64(pickedProfiles.count))) {
                            guard let target = resolvedTarget else { return }
                            let sources = pickedProfiles.map(\.id).filter { $0 != target.id }
                            do {
                                try state.mergeVoices(sources, into: target.id)
                                exitBatchMerge()
                                selectedProfileID = target.id
                                showNotice(Lfmt("Объединено в «%@»", target.name))
                            } catch {
                                actionError = error.localizedDescription
                            }
                        }
                        .actionButton(.primary, size: .small)
                        .measuredForInterfaceTest(.savedVoiceBatchConfirm)

                        screenButton(L("Отмена")) { exitBatchMerge() }
                            .actionButton(size: .small)
                            .measuredForInterfaceTest(.savedVoiceBatchCancel)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, PisaDesign.Spacing.content)
        }
        .scrollEdgeFade(.paper)
    }

    // MARK: - Inline Forget Confirmation

    private func inlineForgetConfirmation(for profile: VoiceProfile) -> some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
            SectionHeading(
                Lfmt("Забыть голос «%@»?", profile.name),
                subtitle: L("Профиль и его образцы будут удалены. Имена в прежних расшифровках сохранятся."),
                style: .settingsSection
            )
            HStack(spacing: PisaDesign.Spacing.inline) {
                screenButton(L("Забыть голос")) {
                    do {
                        try state.forgetVoice(profile.id)
                        confirmingForgetID = nil
                        syncSelection()
                    } catch {
                        actionError = error.localizedDescription
                    }
                }
                .actionButton(.recording, size: .small)

                screenButton(L("Отмена")) { confirmingForgetID = nil }
                    .actionButton(size: .small)
            }
        }
        .padding(PisaDesign.Spacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsStatusTone.error.background, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.surfaceRadius))
    }

    // MARK: - Sample Card

    private func sampleCard(
        _ example: VoiceExample,
        number: Int,
        profile: VoiceProfile,
        isOnlySample: Bool,
        sortedTransferTargets: [VoiceProfile],
        meetingsByID: [UUID: Meeting]
    ) -> some View {
        let playing = state.playingSegmentID == example.id
        let meeting = meetingsByID[example.meetingID]
        let segment = meeting?.segments.first { $0.id == example.segmentID }
        let quoteText: String = {
            if let text = segment?.displayText.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
            return Lfmt("Образец %lld", Int64(number))
        }()
        let durationLabel = segment.map { timecode(max(0, $0.end - $0.start)) }
        let meetingTitle: String? = meeting.map { item in
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? item.headingTitle : title
        }
        let meetingDate: String? = meeting.map { meetingDateLabel($0.date, now: dateReference) }
        let canOpenMeeting = meeting != nil && meeting?.deletedAt == nil
        let qualityBadge = sampleQualityBadge(for: example)
        let otherProfiles = sortedTransferTargets
        let willRemoveSource = state.willRemoveProfileAfterMovingExample(example.id, from: profile)
        let popoverPresented = Binding<Bool>(
            get: { transferPopoverExampleID == example.id },
            set: { open in
                if open {
#if PISA_TESTS
                    if let observe = Self.interfaceTestTransferObserver {
                        observe(example.id)
                        return
                    }
#endif
                    confirmingDeleteExampleID = nil
                    showsTransferKeyboardFocus = PopupKeyboardNavigation.openedWithKeyboard
                    transferPopoverExampleID = example.id
                } else if transferPopoverExampleID == example.id {
                    transferPopoverExampleID = nil
                }
            }
        )

        return SavedVoiceSampleCard(
            example: example,
            number: number,
            profileName: profile.name,
            isPlaying: playing,
            isRecording: state.recording,
            quoteText: quoteText,
            durationLabel: durationLabel,
            meetingTitle: meetingTitle,
            meetingDate: meetingDate,
            canOpenMeeting: canOpenMeeting,
            qualityBadge: qualityBadge,
            otherProfiles: otherProfiles,
            willRemoveSource: willRemoveSource,
            isOnlySample: isOnlySample,
            isConfirmingDelete: confirmingDeleteExampleID == example.id,
            isTransferPresented: popoverPresented,
            showsTransferKeyboardFocus: $showsTransferKeyboardFocus,
            focusedControl: $focusedControl,
            onTogglePlayback: {
                togglePlayback(example, isPlaying: playing)
            },
            onOpenMeeting: {
                guard let meeting else { return }
                state.openFolder()
                state.search = ""
                state.select(meeting.id)
                state.sourceReveal = AppState.SourceReveal(meetingID: meeting.id, segmentID: example.segmentID)
                state.focusMainWindow()
            },
            onToggleConfirmDelete: {
                transferPopoverExampleID = nil
                confirmingDeleteExampleID = confirmingDeleteExampleID == example.id ? nil : example.id
                actionError = nil
            },
            onConfirmDelete: {
                do {
                    if isOnlySample {
                        try state.forgetVoice(profile.id)
                        confirmingDeleteExampleID = nil
                        syncSelection()
                        showNotice(Lfmt("Профиль «%@» удалён", profile.name))
                    } else {
                        try state.removeVoiceExample(example.id, from: profile.id)
                        confirmingDeleteExampleID = nil
                        showNotice(L("Образец удалён"))
                    }
                } catch {
                    actionError = error.localizedDescription
                }
            },
            onCancelDelete: {
                confirmingDeleteExampleID = nil
            },
            onSelectTransferProfile: { target in
                transferPopoverExampleID = nil
                transferExample(example, from: profile, to: target)
            },
            onCreateNewTransferProfile: { newName in
                transferPopoverExampleID = nil
                commitTransferToNewPerson(example, from: profile, newName: newName)
            },
            onDismissTransfer: {
                transferPopoverExampleID = nil
            }
        )
    }

    // MARK: - Shared Play Button

    private func voicePlayButton(
        isPlaying: Bool,
        size: CGFloat,
        help: String,
        accessibility: String,
        action: @escaping () -> Void
    ) -> some View {
        AudioPlayButton(
            isPlaying: isPlaying,
            size: size,
            help: help,
            accessibility: accessibility,
            action: action
        )
        .disabled(state.recording)
    }

    private func togglePlayback(_ example: VoiceExample, isPlaying: Bool) {
        if isPlaying {
            state.stopPlayback()
        } else {
            state.playExample(example)
        }
    }

    // MARK: - Empty State

    private var emptyState: some View {
        HStack(alignment: .top, spacing: PisaDesign.Spacing.content) {
            Image(systemName: "waveform")
                .font(PisaDesign.Typography.Icon.medium)
                .foregroundStyle(Color.moss)
                .frame(width: PisaDesign.Metrics.regularHeight, height: PisaDesign.Metrics.regularHeight)
                .background(Color.paper, in: Circle())
                .accessibilityHidden(true)
            SectionHeading(
                L("Пока нет сохранённых голосов"),
                subtitle: L("Во встрече откройте «Разметить голоса», назначьте имя и включите «Сохранить образец голоса»"),
                style: .settingsSection
            )
        }
        .padding(PisaDesign.Spacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainSurface()
    }

    // MARK: - Helpers & State Transitions

    private func preferredPlayableExample(in examples: [VoiceExample]) -> VoiceExample? {
        examples.first { $0.excludedFromRecognition != true } ?? examples.first
    }

    private func sampleQualityBadge(for example: VoiceExample) -> (title: String, tone: SettingsStatusTone, help: String)? {
        guard example.excludedFromRecognition == true else { return nil }
        switch example.exclusionReason {
        case .overlappingSpeech:
            return (
                L("Наложение речи"),
                .warning,
                L("В этом фрагменте говорят несколько человек одновременно — образец не используется в распознавании и его можно удалить")
            )
        case .identityConflict:
            return (
                L("Конфликт голосов"),
                .warning,
                L("Образец слишком похож на другого участника — он не используется; проверьте запись, удалите или перенесите к нужному голосу")
            )
        case nil:
            return (
                L("Не используется"),
                .neutral,
                L("Этот образец исключён из автоматического узнавания")
            )
        }
    }

    private func syncSelection() {
        if let id = selectedProfileID, visibleProfiles.contains(where: { $0.id == id }) {
            return
        }
        selectedProfileID = visibleProfiles.first?.id
    }

    private func resetTransientDetailState() {
        renamingProfileID = nil
        renameError = nil
        quickMergeProfileID = nil
        confirmingForgetID = nil
        confirmingDeleteExampleID = nil
        transferPopoverExampleID = nil
        actionError = nil
    }

    private var hasUnsavedRenameChanges: Bool {
        guard let renamingProfileID,
              let profile = state.voiceProfiles.first(where: { $0.id == renamingProfileID }) else {
            return false
        }
        return renameDraft.trimmingCharacters(in: .whitespacesAndNewlines) != profile.name
    }

    private func registerEscapeHandler() {
        escapeCoordinator?.setCancelInlineEdit(for: .voices) {
            if transferPopoverExampleID != nil { transferPopoverExampleID = nil; return true }
            if renamingProfileID != nil { cancelInlineRename(); return true }
            if !quickMergeQuery.isEmpty { quickMergeQuery = ""; return true }
            if quickMergeProfileID != nil { quickMergeProfileID = nil; return true }
            if confirmingForgetID != nil { confirmingForgetID = nil; return true }
            if confirmingDeleteExampleID != nil { confirmingDeleteExampleID = nil; return true }
            if selectingForMerge { exitBatchMerge(); return true }
            if !query.isEmpty { query = ""; return true }
            return false
        }
        escapeCoordinator?.setHasUnsavedChanges(for: .voices) {
            hasUnsavedRenameChanges
        }
    }

    private func beginInlineRename(_ profile: VoiceProfile) {
        quickMergeProfileID = nil
        confirmingForgetID = nil
        renamingProfileID = profile.id
        renameDraft = profile.name
        renameError = nil
        renameFocused = true
    }

    private func cancelInlineRename() {
        renamingProfileID = nil
        renameDraft = ""
        renameError = nil
        renameFocused = false
    }

    private func commitInlineRename(_ profile: VoiceProfile) {
        let clean = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if clean == profile.name {
            cancelInlineRename()
            return
        }
        let matches = matchingProfiles(for: clean, excluding: profile)
        let singleMatch = uniqueMatchingProfile(for: clean, in: matches)
        do {
            if let singleMatch {
                try state.mergeVoice(profile.id, into: singleMatch.id)
                cancelInlineRename()
                selectedProfileID = singleMatch.id
                showNotice(Lfmt("Голоса объединены в «%@»", singleMatch.name))
            } else {
                guard matches.isEmpty else { return }
                try state.renameVoice(profile.id, to: clean)
                cancelInlineRename()
                showNotice(Lfmt("Переименовано в «%@»", clean))
            }
        } catch {
            renameError = error.localizedDescription
        }
    }

    private func matchingProfiles(for cleanName: String, excluding profile: VoiceProfile) -> [VoiceProfile] {
        guard cleanName != profile.name else { return [] }
        return state.voiceProfiles.filter {
            $0.id != profile.id && $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame
        }
    }

    private func uniqueMatchingProfile(for cleanName: String, in matches: [VoiceProfile]) -> VoiceProfile? {
        if matches.count == 1 { return matches.first }
        let exact = matches.filter { $0.name == cleanName }
        return exact.count == 1 ? exact.first : nil
    }

    private func enterBatchMerge() {
        resetTransientDetailState()
        selectingForMerge = true
        selectedForMerge = activeProfile.map { [$0.id] } ?? []
        batchMergeTargetID = activeProfile?.id
    }

    private func exitBatchMerge() {
        selectingForMerge = false
        selectedForMerge.removeAll()
        batchMergeTargetID = nil
        actionError = nil
    }

    private func toggleBatchMergeSelection(_ id: UUID) {
        if selectedForMerge.contains(id) {
            selectedForMerge.remove(id)
            if batchMergeTargetID == id { batchMergeTargetID = nil }
        } else {
            selectedForMerge.insert(id)
        }
        actionError = nil
    }

    private func defaultMergeTarget(in profiles: [VoiceProfile], meetingCounts: [String: Int]) -> VoiceProfile? {
        profiles.max { lhs, rhs in
            let leftScore = meetingCounts[lhs.name, default: 0] * 10 + (lhs.examples?.count ?? 0)
            let rightScore = meetingCounts[rhs.name, default: 0] * 10 + (rhs.examples?.count ?? 0)
            if leftScore != rightScore { return leftScore < rightScore }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedDescending
        }
    }

    private func transferExample(_ example: VoiceExample, from source: VoiceProfile, to target: VoiceProfile) {
        if state.playingSegmentID == example.id {
            state.stopPlayback()
        }
        do {
            try state.moveVoiceExample(example.id, from: source.id, to: target.id)
            confirmingDeleteExampleID = nil
            if !state.voiceProfiles.contains(where: { $0.id == source.id }) {
                selectedProfileID = target.id
                showNotice(Lfmt("Образец перенесён к «%@», пустой профиль «%@» удалён", target.name, source.name))
            } else {
                showNotice(Lfmt("Образец перенесён к «%@»", target.name), targetProfileID: target.id)
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func commitTransferToNewPerson(_ example: VoiceExample, from source: VoiceProfile, newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if state.playingSegmentID == example.id {
            state.stopPlayback()
        }
        do {
            let newID = try state.moveVoiceExample(example.id, from: source.id, toNewProfileNamed: clean)
            confirmingDeleteExampleID = nil
            if !state.voiceProfiles.contains(where: { $0.id == source.id }) {
                selectedProfileID = newID
                showNotice(Lfmt("Образец перенесён к «%@», пустой профиль «%@» удалён", clean, source.name))
            } else {
                showNotice(Lfmt("Образец перенесён к «%@»", clean), targetProfileID: newID)
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func showNotice(_ text: String, targetProfileID: UUID? = nil) {
        actionError = nil
        statusNotice = (text, targetProfileID)
        statusNoticeID = UUID()
    }
}

private struct SavedVoiceSampleCard: View {
    @Environment(\.windowTabOrder) private var tabOrder
    let example: VoiceExample
    let number: Int
    let profileName: String
    let isPlaying: Bool
    let isRecording: Bool
    let quoteText: String
    let durationLabel: String?
    let meetingTitle: String?
    let meetingDate: String?
    let canOpenMeeting: Bool
    let qualityBadge: (title: String, tone: SettingsStatusTone, help: String)?
    let otherProfiles: [VoiceProfile]
    let willRemoveSource: Bool
    let isOnlySample: Bool
    let isConfirmingDelete: Bool
    @Binding var isTransferPresented: Bool
    @Binding var showsTransferKeyboardFocus: Bool
    var focusedControl: FocusState<VoiceControl?>.Binding
    let onTogglePlayback: () -> Void
    let onOpenMeeting: () -> Void
    let onToggleConfirmDelete: () -> Void
    let onConfirmDelete: () -> Void
    let onCancelDelete: () -> Void
    let onSelectTransferProfile: (VoiceProfile) -> Void
    let onCreateNewTransferProfile: (String) -> Void
    let onDismissTransfer: () -> Void

    @State private var hovered = false

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.none) {
            HStack(alignment: .top, spacing: PisaDesign.Spacing.inline) {
                AudioPlayButton(
                    isPlaying: isPlaying,
                    size: 30,
                    help: isPlaying ? L("Остановить образец") : L("Послушать образец"),
                    accessibility: isPlaying
                        ? Lfmt("Остановить образец %lld, %@", Int64(number), profileName)
                        : Lfmt("Послушать образец %lld, %@", Int64(number), profileName),
                    action: onTogglePlayback
                )
                .disabled(isRecording)
                .focused(focusedControl, equals: .play(example.id))
                .background(TabOrderRegion(order: tabOrder, role: .groupItem(0)))
                .measuredForInterfaceTest(.savedVoiceSamplePlay(example.id))

                VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                    screenText(quoteText)
                        .textStyle(PisaDesign.Typography.detail)
                        .foregroundStyle(Color.ink)
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                        .measuredForInterfaceTest(.savedVoiceSampleQuote(example.id))

                    if let qualityBadge {
                        SettingsStatusPill(title: qualityBadge.title, tone: qualityBadge.tone)
                            .screenHelp(qualityBadge.help)
                            .allowsHitTesting(false)
                            .measuredForInterfaceTest(.savedVoiceQualityBadge(example.id))
                    }

                    if let meetingTitle {
                        if canOpenMeeting {
                            Button(action: onOpenMeeting) {
                                HStack(spacing: PisaDesign.Spacing.compact) {
                                    screenText(meetingTitle)
                                        .textStyle(PisaDesign.Typography.footnote)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Image(systemName: "arrow.up.forward")
                                        .font(PisaDesign.Typography.Icon.small)
                                        .accessibilityHidden(true)
                                }
                                .foregroundStyle(Color.moss)
                                .contentShape(Rectangle())
                            }
                            .shapeAwarePlainButton()
                            .focused(focusedControl, equals: .meeting(example.id))
                            .background(TabOrderRegion(order: tabOrder, role: .groupItem(1)))
                            .screenHelp(L("Открыть реплику во встрече"))
                            .accessibilityLabel(typographicText(Lfmt("Открыть встречу «%@»", meetingTitle)))
                            .measuredForInterfaceTest(.savedVoiceSampleMeeting(example.id))
                        } else {
                            screenText(meetingTitle)
                                .textStyle(PisaDesign.Typography.footnote)
                                .foregroundStyle(Color.mutedInk)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .allowsHitTesting(false)
                        }
                    }

                    if durationLabel != nil || meetingDate != nil {
                        HStack(spacing: PisaDesign.Spacing.compact) {
                            if let durationLabel {
                                screenText(durationLabel)
                                    .textStyle(PisaDesign.Typography.footnote)
                                    .monospacedDigit()
                                    .foregroundStyle(Color.mutedInk)
                                    .fixedSize()
                            }
                            if durationLabel != nil && meetingDate != nil {
                                screenText("·")
                                    .textStyle(PisaDesign.Typography.footnote)
                                    .foregroundStyle(Color.mutedInk)
                                    .fixedSize()
                            }
                            if let meetingDate {
                                screenText(meetingDate)
                                    .textStyle(PisaDesign.Typography.footnote)
                                    .foregroundStyle(Color.mutedInk)
                                    .lineLimit(1)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: PisaDesign.Spacing.hairline) {
                    VoiceSampleTransferTrigger(
                        isPresented: $isTransferPresented,
                        help: L("Перенести образец к другому голосу"),
                        accessibility: Lfmt("Перенести образец %lld к другому голосу", Int64(number))
                    )
                    .focused(focusedControl, equals: .transfer(example.id))
                    .background(TabOrderRegion(order: tabOrder, role: .groupItem(2)))
                    .measuredForInterfaceTest(.savedVoiceTransferSample(example.id))
                    .popover(isPresented: $isTransferPresented, arrowEdge: .bottom) {
                        VoiceSampleTransferPopover(
                            sourceName: profileName,
                            otherProfiles: otherProfiles,
                            willRemoveSourceProfile: willRemoveSource,
                            showsKeyboardFocus: $showsTransferKeyboardFocus,
                            onSelectProfile: onSelectTransferProfile,
                            onCreateNewProfile: onCreateNewTransferProfile,
                            onDismiss: onDismissTransfer
                        )
                    }

                    Button(action: onToggleConfirmDelete) {
                        Image(systemName: "trash")
                            .font(PisaDesign.Typography.Icon.regular)
                            .foregroundStyle(isConfirmingDelete ? Color.recordingRed : Color.mutedInk)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .shapeAwarePlainButton()
                    .focused(focusedControl, equals: .remove(example.id))
                    .background(TabOrderRegion(order: tabOrder, role: .groupItem(3)))
                    .screenHelp(L("Удалить образец"))
                    .accessibilityLabel(typographicText(Lfmt("Удалить образец %lld, %@", Int64(number), profileName)))
                    .measuredForInterfaceTest(.savedVoiceDeleteSample(example.id))
                }
            }
            .padding(PisaDesign.Spacing.related)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                Button(action: onTogglePlayback) {
                    cardShape
                        .fill(hovered && !isRecording ? PisaDesign.Colors.secondaryAction : PisaDesign.Colors.secondary)
                        .contentShape(cardShape)
                }
                .buttonStyle(CardTapButtonStyle())
                .focusable(false)
                .accessibilityHidden(true)
                .disabled(isRecording)
                .screenHelp(isPlaying ? L("Остановить образец") : L("Послушать образец"))
            }
            .onHover { hovered = $0 }
            .background(TabOrderRegion(order: tabOrder, role: .group))
            .measuredForInterfaceTest(.savedVoiceSampleCard(example.id))

            if isConfirmingDelete {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                    screenText(
                        isOnlySample
                            ? Lfmt("Это единственный образец — удаление забудет профиль «%@». Имена в расшифровках останутся.", profileName)
                            : L("Удалить этот образец?")
                    )
                    .textStyle(PisaDesign.Typography.caption)
                    .foregroundStyle(Color.ink)
                    .fixedSize(horizontal: false, vertical: true)

                    FlowLayout(
                        horizontalSpacing: PisaDesign.Spacing.inline,
                        verticalSpacing: PisaDesign.Spacing.inline
                    ) {
                        screenButton(isOnlySample ? L("Удалить с профилем") : L("Удалить"), action: onConfirmDelete)
                            .actionButton(.recording, size: .small)

                        screenButton(L("Отмена"), action: onCancelDelete)
                            .actionButton(size: .small)
                    }
                }
                .padding(.horizontal, PisaDesign.Spacing.related)
                .padding(.bottom, PisaDesign.Spacing.related)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
        }
        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
    }
}

private struct CardTapButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.05 : 0)
            .focusEffectDisabled()
            .pointingHandCursor()
    }
}

private struct VoiceSampleTransferTrigger: View {
    @Binding var isPresented: Bool
    let help: String
    let accessibility: String
    @State private var hovered = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: PisaDesign.Spacing.compact) {
                screenText(L("Перенести"))
                    .textStyle(PisaDesign.Typography.footnoteMedium)
                Image(systemName: "chevron.down")
                    .font(PisaDesign.Typography.Icon.disclosure)
                    .accessibilityHidden(true)
            }
            .foregroundStyle((isPresented || hovered) ? Color.ink : Color.mutedInk)
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .frame(height: 28)
            .background(
                (isPresented || hovered) ? PisaDesign.Colors.secondaryHover : Color.clear,
                in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
            )
            .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
        }
        .shapeAwarePlainButton()
        .onHover { hovered = $0 }
        .screenHelp(help)
        .accessibilityLabel(typographicText(accessibility))
        .accessibilityValue(isPresented ? L("Открыто") : L("Закрыто"))
    }
}

struct VoiceSampleTransferPopover: View {
    @Environment(\.appTextScale) private var textScale
    let sourceName: String
    let otherProfiles: [VoiceProfile]
    let willRemoveSourceProfile: Bool
    @Binding var showsKeyboardFocus: Bool
    let onSelectProfile: (VoiceProfile) -> Void
    let onCreateNewProfile: (String) -> Void
    let onDismiss: () -> Void

    @State private var query = ""
    @State private var fieldFocused = false
    @State private var highlightedIndex: Int?

    private var cleanQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchingProfiles: [VoiceProfile] {
        filteredVoices(otherProfiles, query: query)
    }

    private var canCreateNew: Bool {
        guard !cleanQuery.isEmpty else { return false }
        if sourceName.localizedCaseInsensitiveCompare(cleanQuery) == .orderedSame {
            return false
        }
        return !otherProfiles.contains { $0.name.localizedCaseInsensitiveCompare(cleanQuery) == .orderedSame }
    }

    private var totalItemCount: Int {
        matchingProfiles.count + (canCreateNew ? 1 : 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
            SearchField(
                title: L("Имя участника"),
                text: $query,
                compact: true,
                surface: PisaDesign.Colors.secondary,
                fontStyle: PisaDesign.Typography.caption,
                isFocused: $fieldFocused,
                onCommand: handleFieldCommand
            )
            .measuredForInterfaceTest(.savedVoiceTransferSearch)

            if totalItemCount == 0 {
                SupportingText(
                    cleanQuery.isEmpty
                        ? L("Введите имя, чтобы создать новый голос")
                        : L("Это текущий голос — выберите или введите другое имя"),
                    style: PisaDesign.Typography.footnote
                )
                .padding(.horizontal, PisaDesign.Spacing.inline)
                .padding(.vertical, PisaDesign.Spacing.compact)
            } else {
                ScrollViewReader { proxy in
                    Group {
                        if totalItemCount <= 6 {
                            ViewThatFits(in: .vertical) {
                                transferRows(lazy: false)
                                    .fixedSize(horizontal: false, vertical: true)
                                ScrollView {
                                    transferRows(lazy: true)
                                }
                                .frame(maxHeight: 208)
                                .scrollEdgeFade(.paper)
                            }
                        } else {
                            ScrollView {
                                transferRows(lazy: true)
                            }
                            .frame(height: 208)
                            .scrollEdgeFade(.paper)
                        }
                    }
                    .onChange(of: highlightedIndex) { _, index in
                        if let index { proxy.scrollTo(index) }
                    }
                }
            }

            if cleanQuery.isEmpty {
                Divider()

                Button {
                    fieldFocused = true
                } label: {
                    HStack(spacing: PisaDesign.Spacing.inline) {
                        Image(systemName: "plus")
                            .font(PisaDesign.Typography.Icon.small)
                            .accessibilityHidden(true)
                        screenText(L("Новый голос"))
                            .textStyle(PisaDesign.Typography.captionMedium)
                    }
                    .foregroundStyle(Color.moss)
                    .padding(.horizontal, PisaDesign.Spacing.inline)
                    .frame(maxWidth: .infinity, minHeight: PisaDesign.Metrics.smallHeight, alignment: .leading)
                    .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                }
                .shapeAwarePlainButton()
                .measuredForInterfaceTest(.savedVoiceTransferPromptNew)
            }

            if willRemoveSourceProfile {
                SupportingText(
                    Lfmt("Единственный образец — пустой профиль «%@» удалится", sourceName),
                    style: PisaDesign.Typography.footnote
                )
                .padding(.horizontal, PisaDesign.Spacing.inline)
            }
        }
        .padding(PisaDesign.Spacing.related)
        .frame(width: 256 * max(1, textScale), alignment: .topLeading)
        .popupCanvas()
        .environment(\.locale, PisaL10n.currentLocale)
        .environment(\.appTextScale, textScale)
        .modifier(PopupKeyboardNavigation(showsFocus: $showsKeyboardFocus, closeOnEscape: {
            if !query.isEmpty {
                query = ""
            } else {
                onDismiss()
            }
        }))
        .onAppear {
            if otherProfiles.count > 5 || otherProfiles.isEmpty {
                fieldFocused = true
            }
        }
        .onChange(of: query) { _, _ in
            highlightedIndex = nil
        }
    }

    @ViewBuilder
    private func transferRows(lazy: Bool) -> some View {
        let profiles = matchingProfiles
        let showCreate = canCreateNew
        if lazy {
            LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                transferRowItems(profiles: profiles, showCreate: showCreate)
            }
        } else {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                transferRowItems(profiles: profiles, showCreate: showCreate)
            }
        }
    }

    @ViewBuilder
    private func transferRowItems(profiles: [VoiceProfile], showCreate: Bool) -> some View {
        ForEach(Array(profiles.enumerated()), id: \.element.id) { index, target in
            TransferTargetRow(
                title: target.name,
                highlighted: highlightedIndex == index,
                onSelect: { onSelectProfile(target) }
            )
            .id(index)
            .measuredForInterfaceTest(.savedVoiceTransferTarget(target.id))
            .background {
                if highlightedIndex == index {
                    Color.clear.measuredForInterfaceTest(.savedVoiceTransferHighlighted)
                }
            }
        }
        if showCreate {
            let createIndex = profiles.count
            TransferCreateRow(
                name: cleanQuery,
                highlighted: highlightedIndex == createIndex,
                onSelect: { onCreateNewProfile(cleanQuery) }
            )
            .id(createIndex)
            .measuredForInterfaceTest(.savedVoiceTransferCreateNew)
            .background {
                if highlightedIndex == createIndex {
                    Color.clear.measuredForInterfaceTest(.savedVoiceTransferHighlighted)
                }
            }
        }
    }

    private func handleFieldCommand(_ command: Selector) -> Bool {
        let count = totalItemCount
        switch command {
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            highlightedIndex = nil
            return false
        case #selector(NSResponder.moveDown(_:)):
            guard count > 0 else { return false }
            highlightedIndex = min((highlightedIndex ?? -1) + 1, count - 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            guard count > 0, let current = highlightedIndex else { return false }
            highlightedIndex = max(current - 1, 0)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            guard count > 0 else { return false }
            let index = highlightedIndex ?? 0
            let profiles = matchingProfiles
            if profiles.indices.contains(index) {
                onSelectProfile(profiles[index])
                return true
            }
            if canCreateNew {
                onCreateNewProfile(cleanQuery)
                return true
            }
            return false
        case #selector(NSResponder.cancelOperation(_:)):
            if !query.isEmpty {
                query = ""
                return true
            }
            onDismiss()
            return true
        default:
            return false
        }
    }
}

private struct TransferTargetRow: View {
    let title: String
    let highlighted: Bool
    let onSelect: () -> Void
    @State private var hovered = false

    private var fill: Color {
        if highlighted { return Color.moss.opacity(0.12) }
        return hovered ? PisaDesign.Colors.secondaryHover : .clear
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        Button(action: onSelect) {
            screenText(title)
                .textStyle(PisaDesign.Typography.detail)
                .foregroundStyle(Color.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, PisaDesign.Spacing.inline)
                .frame(maxWidth: .infinity, minHeight: PisaDesign.Metrics.smallHeight, alignment: .leading)
                .background(fill, in: shape)
                .contentShape(shape)
        }
        .shapeAwarePlainButton(shape)
        .onHover { hovered = $0 }
        .screenHelp(title)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

private struct TransferCreateRow: View {
    let name: String
    let highlighted: Bool
    let onSelect: () -> Void
    @State private var hovered = false

    private var fill: Color {
        if highlighted { return Color.moss.opacity(0.12) }
        return hovered ? PisaDesign.Colors.secondaryHover : .clear
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        Button(action: onSelect) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                Image(systemName: "plus.circle.fill")
                    .font(PisaDesign.Typography.Icon.regular)
                    .foregroundStyle(Color.moss)
                    .accessibilityHidden(true)
                screenText(Lfmt("Новый голос «%@»", name))
                    .textStyle(PisaDesign.Typography.detail)
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .frame(maxWidth: .infinity, minHeight: PisaDesign.Metrics.smallHeight, alignment: .leading)
            .background(fill, in: shape)
            .contentShape(shape)
        }
        .shapeAwarePlainButton(shape)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

private struct InlineProfileTitle: View {
    let name: String
    let onEdit: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onEdit) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                screenText(name)
                    .textStyle(PisaDesign.Typography.dialogTitle)
                    .foregroundStyle(Color.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Image(systemName: "pencil")
                    .font(PisaDesign.Typography.Icon.small)
                    .foregroundStyle(hovered ? Color.moss : Color.mutedInk.opacity(0.35))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .shapeAwarePlainButton()
        .onHover { hovered = $0 }
        .screenHelp(L("Нажмите, чтобы переименовать"))
        .accessibilityLabel(typographicText(Lfmt("Переименовать «%@»", name)))
    }
}

private func filteredVoices(_ profiles: [VoiceProfile], query: String) -> [VoiceProfile] {
    profiles.filter { matchesVoiceSearch($0, query: query) }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

private func matchesVoiceSearch(_ profile: VoiceProfile, query: String) -> Bool {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return query.isEmpty || profile.name.localizedStandardContains(query)
}

private func voiceMergeDetail(from source: VoiceProfile, into target: VoiceProfile) -> String {
    Lfmt("Образцы обоих профилей сохранятся. В прежних расшифровках вместо «%@» будет «%@».", source.name, target.name)
}
