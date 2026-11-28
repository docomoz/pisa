import SwiftUI

struct SavedVoicesSettings: View {
    @EnvironmentObject private var state: AppState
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

    // Inline confirmations & sample transfer
    @State private var confirmingForgetID: UUID?
    @State private var confirmingDeleteExampleID: UUID?
    @State private var transferringNewPersonExampleID: UUID?
    @State private var newPersonName = ""
    @State private var newPersonFocused = false

    // Feedback
    @State private var actionError: String?
    @State private var statusNotice: (text: String, targetProfileID: UUID?)?
    @State private var statusNoticeID = UUID()

    @FocusState private var focusedControl: VoiceControl?

    init(escapeCoordinator: SettingsEscapeCoordinator? = nil) {
        self.escapeCoordinator = escapeCoordinator
    }

    private enum VoiceControl: Hashable {
        case row(UUID), rowPlay(UUID), play(UUID), meeting(UUID), transfer(UUID), remove(UUID)

        var scrollID: UUID {
            switch self {
            case .row(let id), .rowPlay(let id), .play(let id), .meeting(let id), .transfer(let id), .remove(let id): id
            }
        }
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

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
            headerRow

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
        .onChange(of: transferringNewPersonExampleID) { _, _ in registerEscapeHandler() }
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
            escapeCoordinator?.cancelInlineEdit = nil
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(alignment: .top, spacing: PisaDesign.Spacing.related) {
            SectionHeading(
                "Люди",
                subtitle: "Pisa узнаёт участников по образцам голоса на новых встречах ·\u{00a0}\(savedPeopleCount)",
                style: .settingsPanel
            )
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
            .measuredForInterfaceTest(.savedVoiceHeading)

            if state.voiceProfiles.count >= 2 {
                if selectingForMerge {
                    screenButton("Готово") { exitBatchMerge() }
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                        .measuredForInterfaceTest(.savedVoiceBatchMergeToggle)
                } else {
                    screenButton("Объединить") { enterBatchMerge() }
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                        .screenHelp("Выбрать несколько профилей для объединения")
                        .measuredForInterfaceTest(.savedVoiceBatchMergeToggle)
                }
            }
        }
    }

    // MARK: - Master-Detail Split

    private var masterDetailContent: some View {
        HStack(alignment: .top, spacing: PisaDesign.Spacing.none) {
            peopleListColumn
                .frame(width: 204, alignment: .topLeading)
                .frame(maxHeight: .infinity, alignment: .topLeading)

            Rectangle()
                .fill(Color.black.opacity(0.07))
                .frame(width: 1)
                .padding(.horizontal, PisaDesign.Spacing.related)

            detailColumn
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var peopleListColumn: some View {
        let profiles = visibleProfiles
        return VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
            SearchField(title: "Найти человека", text: $query)
                .measuredForInterfaceTest(.savedVoiceSearch)

            if profiles.isEmpty {
                SupportingText("Люди с таким именем не найдены", style: PisaDesign.Typography.caption)
                    .padding(PisaDesign.Spacing.related)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .plainSurface()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: PisaDesign.Spacing.compact) {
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
                    screenText(selectedForMerge.isEmpty ? "Отметьте от 2 людей" : "Выбрано: \(selectedForMerge.count)")
                        .textStyle(PisaDesign.Typography.footnote)
                        .monospacedDigit()
                        .foregroundStyle(Color.mutedInk)
                    Spacer(minLength: PisaDesign.Spacing.none)
                    if !selectedForMerge.isEmpty {
                        Button("Сбросить") {
                            selectedForMerge.removeAll()
                            batchMergeTargetID = nil
                        }
                        .shapeAwarePlainButton()
                        .textStyle(PisaDesign.Typography.footnoteMedium)
                        .foregroundStyle(Color.moss)
                    }
                }
                .padding(.horizontal, PisaDesign.Spacing.compact)
            }
        }
    }

    private func personListRow(_ profile: VoiceProfile) -> some View {
        let examples = profile.examples ?? []
        let primaryExample = preferredPlayableExample(in: examples)
        let isPlaying = examples.contains { $0.id == state.playingSegmentID }
        let meetings = meetingsCount(for: profile)
        let excludedCount = examples.count { $0.excludedFromRecognition == true }
        let isSelected = !selectingForMerge && activeProfile?.id == profile.id
        let isChecked = selectedForMerge.contains(profile.id)

        return HStack(spacing: PisaDesign.Spacing.inline) {
            if selectingForMerge {
                Button { toggleBatchMergeSelection(profile.id) } label: {
                    Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                        .font(PisaDesign.Typography.Icon.regular)
                        .foregroundStyle(isChecked ? Color.brandAccent : Color.mutedInk)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .shapeAwarePlainButton()
                .accessibilityLabel(typographicText("Выбрать «\(profile.name)»"))
            } else if let primaryExample {
                Button {
                    if isPlaying {
                        state.stopPlayback()
                    } else {
                        state.playExample(primaryExample)
                    }
                } label: {
                    Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                        .font(PisaDesign.Typography.Icon.small)
                        .foregroundStyle(state.recording ? Color.disabledInk : (isPlaying ? Color.paper : Color.moss))
                        .frame(width: 26, height: 26)
                        .background(
                            isPlaying ? Color.moss : Color.moss.opacity(0.12),
                            in: Circle()
                        )
                        .contentShape(Circle())
                }
                .shapeAwarePlainButton()
                .disabled(state.recording)
                .focused($focusedControl, equals: .rowPlay(profile.id))
                .screenHelp(isPlaying ? "Остановить голос" : "Послушать голос «\(profile.name)»")
                .accessibilityLabel(typographicText("\(isPlaying ? "Остановить" : "Послушать") голос «\(profile.name)»"))
                .measuredForInterfaceTest(.savedVoiceRowPlay(profile.id))
            } else {
                screenText(verbatim: profile.name.prefix(1).uppercased())
                    .textStyle(PisaDesign.Typography.footnoteMedium)
                    .foregroundStyle(Color.mutedInk)
                    .frame(width: 26, height: 26)
                    .background(Color.black.opacity(0.06), in: Circle())
                    .accessibilityHidden(true)
            }

            Button {
                if selectingForMerge {
                    toggleBatchMergeSelection(profile.id)
                } else {
                    selectedProfileID = profile.id
                }
            } label: {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                    screenText(profile.name)
                        .textStyle(isSelected ? PisaDesign.Typography.captionStrong : PisaDesign.Typography.captionMedium)
                        .foregroundStyle(Color.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: PisaDesign.Spacing.compact) {
                        screenText(compactRowSubtitle(meetings: meetings, sampleCount: examples.count))
                            .textStyle(PisaDesign.Typography.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Color.mutedInk)
                            .lineLimit(1)
                        if excludedCount > 0 {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(PisaDesign.Typography.Icon.small)
                                .foregroundStyle(SettingsStatusTone.warning.foreground)
                                .screenHelp("Есть исключённые образцы: \(excludedCount)")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .shapeAwarePlainButton()
            .focused($focusedControl, equals: .row(profile.id))
            .accessibilityAddTraits((isSelected || isChecked) ? .isSelected : [])
        }
        .padding(.horizontal, PisaDesign.Spacing.inline)
        .padding(.vertical, PisaDesign.Spacing.compact + PisaDesign.Spacing.hairline)
        .plainSelection(isSelected || (selectingForMerge && isChecked), radius: PisaDesign.Metrics.cornerRadius)
        .settingsRowHighlight(false)
    }

    // MARK: - Detail Column

    @ViewBuilder
    private var detailColumn: some View {
        if selectingForMerge {
            batchMergePanel
        } else if let profile = activeProfile {
            profileDetailPanel(profile)
        } else {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                SupportingText("Выберите человека слева, чтобы послушать образцы, переименовать или объединить профиль", style: PisaDesign.Typography.caption)
            }
            .padding(PisaDesign.Spacing.content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .plainSurface()
        }
    }

    private func profileDetailPanel(_ profile: VoiceProfile) -> some View {
        let examples = profile.examples ?? []
        let meetings = meetingsCount(for: profile)
        let excludedCount = examples.count { $0.excludedFromRecognition == true }

        return ScrollView {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
                // Profile header with inline rename
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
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
                        screenText(profileSubtitle(meetings: meetings, sampleCount: examples.count))
                            .textStyle(PisaDesign.Typography.caption)
                            .monospacedDigit()
                            .foregroundStyle(Color.mutedInk)
                        if excludedCount > 0 {
                            SettingsStatusPill(title: "Исключено: \(excludedCount)", tone: .warning)
                        }
                    }

                    // Explicit quick action bar (wraps cleanly with FlowLayout)
                    FlowLayout(
                        horizontalSpacing: PisaDesign.Spacing.inline,
                        verticalSpacing: PisaDesign.Spacing.inline
                    ) {
                        profileActionButtons(for: profile, meetings: meetings)
                    }
                    .padding(.top, PisaDesign.Spacing.compact)
                }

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
                           targetID != profile.id {
                            screenButton("Открыть") {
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

                if quickMergeProfileID == profile.id {
                    inlineQuickMergeCard(for: profile)
                }

                if confirmingForgetID == profile.id {
                    inlineForgetConfirmation(for: profile)
                }

                Divider()

                // Voice samples list
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                    HStack(spacing: PisaDesign.Spacing.inline) {
                        screenText("Образцы голоса")
                            .textStyle(PisaDesign.Typography.detailStrong)
                        if !examples.isEmpty {
                            screenText("\(examples.count)")
                                .textStyle(PisaDesign.Typography.footnote)
                                .monospacedDigit()
                                .foregroundStyle(Color.mutedInk)
                        }
                    }

                    if examples.isEmpty {
                        SupportingText(
                            "Нет сохранённых аудиообразцов. Во встрече откройте «Разметить голоса», назначьте имя и включите «Сохранить образец голоса».",
                            style: PisaDesign.Typography.caption
                        )
                        .padding(PisaDesign.Spacing.content)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .plainSurface()
                    } else {
                        VStack(spacing: PisaDesign.Spacing.inline) {
                            ForEach(Array(examples.enumerated()), id: \.element.id) { index, example in
                                sampleCard(example, number: index + 1, profile: profile, canRemove: examples.count > 1)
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
        .measuredForInterfaceTest(.savedVoiceDetail)
    }

    @ViewBuilder
    private func profileActionButtons(for profile: VoiceProfile, meetings: Int) -> some View {
        screenButton("Встречи") {
            state.openFolder()
            state.search = profile.name
            state.focusMainWindow()
        }
        .actionButton(size: .small)
        .disabled(meetings == 0)
        .fixedSize(horizontal: true, vertical: false)
        .screenHelp("Показать встречи с этим человеком")

        screenButton("Объединить") {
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

        screenButton("Забыть") {
            quickMergeProfileID = nil
            confirmingForgetID = confirmingForgetID == profile.id ? nil : profile.id
            actionError = nil
        }
        .actionButton(size: .small)
        .fixedSize(horizontal: true, vertical: false)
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
                title: "Имя участника",
                text: $renameDraft,
                isFocused: $renameFocused,
                accessibilityTitle: "Имя участника",
                onSubmit: { if matches.isEmpty { commitInlineRename(profile) } },
                onCommand: { command in
                    if command == #selector(NSResponder.cancelOperation(_:)) {
                        cancelInlineRename()
                        return true
                    }
                    return false
                }
            )
            .measuredForInterfaceTest(.savedVoiceName)

            HStack(spacing: PisaDesign.Spacing.inline) {
                screenButton(singleMatch == nil ? "Сохранить" : "Объединить") {
                    commitInlineRename(profile)
                }
                .actionButton(.primary, size: .small)
                .disabled(!canSave)
                .fixedSize(horizontal: true, vertical: false)

                screenButton("Отмена", action: cancelInlineRename)
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if let singleMatch {
                SupportingText(voiceMergeDetail(from: profile, into: singleMatch), style: PisaDesign.Typography.caption)
            } else if ambiguous {
                SupportingText("Найдено несколько похожих имён. Выберите нужное через «Объединить».", style: PisaDesign.Typography.caption)
            } else {
                SupportingText("Имя обновится в прежних расшифровках и на новых встречах", style: PisaDesign.Typography.caption)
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
                "Объединить «\(profile.name)» с другим человеком",
                subtitle: "Выберите профиль, чьё имя останется после объединения",
                style: .settingsSection
            )

            if state.voiceProfiles.count > 5 {
                SearchField(title: "Найти человека", text: $quickMergeQuery)
                    .measuredForInterfaceTest(.voiceMergeSearch)
            }

            if candidates.isEmpty {
                SupportingText("Люди с таким именем не найдены", style: PisaDesign.Typography.caption)
            } else {
                VStack(spacing: PisaDesign.Spacing.compact) {
                    ForEach(candidates.prefix(8)) { candidate in
                        let isPicked = quickMergeTargetID == candidate.id
                        Button { quickMergeTargetID = candidate.id } label: {
                            HStack(spacing: PisaDesign.Spacing.inline) {
                                screenText(candidate.name)
                                    .textStyle(isPicked ? PisaDesign.Typography.captionStrong : PisaDesign.Typography.captionMedium)
                                    .foregroundStyle(Color.ink)
                                    .lineLimit(1)
                                Spacer(minLength: PisaDesign.Spacing.inline)
                                screenText(compactRowSubtitle(meetings: meetingsCount(for: candidate), sampleCount: (candidate.examples ?? []).count))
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
                            .background(isPicked ? Color.moss.opacity(0.12) : Color.paper, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                            .contentShape(Rectangle())
                        }
                        .shapeAwarePlainButton()
                        .measuredForInterfaceTest(.voiceMergeCandidate(candidate.id))
                    }
                }
                .measuredForInterfaceTest(.voiceMergeList)
            }

            if let selectedTarget {
                SupportingText(voiceMergeDetail(from: profile, into: selectedTarget), style: PisaDesign.Typography.caption)
            }

            HStack(spacing: PisaDesign.Spacing.inline) {
                screenButton("Объединить") {
                    guard let selectedTarget else { return }
                    do {
                        try state.mergeVoice(profile.id, into: selectedTarget.id)
                        quickMergeProfileID = nil
                        selectedProfileID = selectedTarget.id
                        showNotice("Профили объединены в «\(selectedTarget.name)»")
                    } catch {
                        actionError = error.localizedDescription
                    }
                }
                .actionButton(.primary, size: .small)
                .disabled(selectedTarget == nil)

                screenButton("Отмена") { quickMergeProfileID = nil }
                    .actionButton(size: .small)
            }
        }
        .padding(PisaDesign.Spacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainSurface()
    }

    // MARK: - Inline Batch Merge Panel (Multi-select)

    private var batchMergePanel: some View {
        let pickedProfiles = sortedProfiles.filter { selectedForMerge.contains($0.id) }
        let resolvedTarget = pickedProfiles.first { $0.id == batchMergeTargetID } ?? defaultMergeTarget(in: pickedProfiles)

        return ScrollView {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
                SectionHeading(
                    "Объединить несколько профилей",
                    subtitle: "Отметьте дубликаты слева и выберите имя, которое останется в расшифровках",
                    style: .settingsSection
                )

                if pickedProfiles.count < 2 {
                    SupportingText("Выберите слева минимум двух людей, чтобы объединить их в один профиль", style: PisaDesign.Typography.caption)
                        .padding(PisaDesign.Spacing.content)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .plainSurface()
                } else {
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                        screenText("Какое имя оставить?")
                            .textStyle(PisaDesign.Typography.detailStrong)

                        VStack(spacing: PisaDesign.Spacing.compact) {
                            ForEach(pickedProfiles) { candidate in
                                let isTarget = resolvedTarget?.id == candidate.id
                                Button { batchMergeTargetID = candidate.id } label: {
                                    HStack(spacing: PisaDesign.Spacing.inline) {
                                        Image(systemName: isTarget ? "largecircle.fill.circle" : "circle")
                                            .font(PisaDesign.Typography.Icon.regular)
                                            .foregroundStyle(isTarget ? Color.moss : Color.mutedInk)
                                        screenText(candidate.name)
                                            .textStyle(isTarget ? PisaDesign.Typography.detailStrong : PisaDesign.Typography.detail)
                                            .foregroundStyle(Color.ink)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        screenText(compactRowSubtitle(meetings: meetingsCount(for: candidate), sampleCount: (candidate.examples ?? []).count))
                                            .textStyle(PisaDesign.Typography.footnote)
                                            .monospacedDigit()
                                            .foregroundStyle(Color.mutedInk)
                                    }
                                    .padding(.horizontal, PisaDesign.Spacing.related)
                                    .padding(.vertical, PisaDesign.Spacing.inline)
                                    .background(isTarget ? Color.moss.opacity(0.12) : Color.paper, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                                    .contentShape(Rectangle())
                                }
                                .shapeAwarePlainButton()
                            }
                        }
                        .padding(PisaDesign.Spacing.inline)
                        .plainSurface()
                    }

                    if let resolvedTarget {
                        let othersCount = pickedProfiles.count - 1
                        SupportingText(
                            "Все образцы (\(pickedProfiles.reduce(0) { $0 + ($1.examples?.count ?? 0) })) сохранятся в «\(resolvedTarget.name)». Остальные профили (\(othersCount)) будут объединены, а подписи во встречах обновятся.",
                            style: PisaDesign.Typography.caption
                        )
                    }

                    if let actionError {
                        SupportingText(actionError, style: PisaDesign.Typography.caption)
                            .foregroundStyle(Color.recordingRed)
                    }

                    HStack(spacing: PisaDesign.Spacing.inline) {
                        screenButton("Объединить (\(pickedProfiles.count))") {
                            guard let target = resolvedTarget else { return }
                            let sources = pickedProfiles.map(\.id).filter { $0 != target.id }
                            do {
                                try state.mergeVoices(sources, into: target.id)
                                exitBatchMerge()
                                selectedProfileID = target.id
                                showNotice("Объединено в «\(target.name)»")
                            } catch {
                                actionError = error.localizedDescription
                            }
                        }
                        .actionButton(.primary, size: .small)

                        screenButton("Отмена") { exitBatchMerge() }
                            .actionButton(size: .small)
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
                "Забыть голос «\(profile.name)»?",
                subtitle: "Профиль и его образцы будут удалены. Имена в прежних расшифровках сохранятся.",
                style: .settingsSection
            )
            HStack(spacing: PisaDesign.Spacing.inline) {
                screenButton("Забыть голос") {
                    do {
                        try state.forgetVoice(profile.id)
                        confirmingForgetID = nil
                        syncSelection()
                    } catch {
                        actionError = error.localizedDescription
                    }
                }
                .actionButton(.recording, size: .small)

                screenButton("Отмена") { confirmingForgetID = nil }
                    .actionButton(size: .small)
            }
        }
        .padding(PisaDesign.Spacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsStatusTone.error.background, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.surfaceRadius))
    }

    // MARK: - Sample Card

    private func sampleCard(_ example: VoiceExample, number: Int, profile: VoiceProfile, canRemove: Bool) -> some View {
        let playing = state.playingSegmentID == example.id
        let meeting = state.meetings.first { $0.id == example.meetingID }
        let segment = meeting?.segments.first { $0.id == example.segmentID }
        let quoteText: String = {
            if let text = segment?.displayText.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return "«\(text)»"
            }
            return "Образец \(number)"
        }()
        let durationLabel = segment.map { timecode(max(0, $0.end - $0.start)) }
        let meetingLabel: String? = meeting.map { item in
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = title.isEmpty ? item.headingTitle : title
            return "\(displayTitle) · \(meetingDateLabel(item.date, compact: true))"
        }
        let canOpenMeeting = meeting != nil && meeting?.deletedAt == nil
        let qualityBadge = sampleQualityBadge(for: example)
        let otherProfiles = sortedProfiles.filter { $0.id != profile.id }

        return VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
            HStack(alignment: .top, spacing: PisaDesign.Spacing.inline) {
                Button { state.playExample(example) } label: {
                    Image(systemName: playing ? "stop.circle.fill" : "play.circle.fill")
                        .font(PisaDesign.Typography.Icon.featured)
                        .foregroundStyle(state.recording ? Color.disabledInk : Color.moss)
                        .frame(width: PisaDesign.Metrics.smallHeight, height: PisaDesign.Metrics.smallHeight)
                        .contentShape(Rectangle())
                }
                .shapeAwarePlainButton()
                .disabled(state.recording)
                .focused($focusedControl, equals: .play(example.id))
                .screenHelp(playing ? "Остановить образец" : "Послушать образец")
                .accessibilityLabel(typographicText("\(playing ? "Остановить" : "Послушать") образец \(number), \(profile.name)"))

                VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                    Button { state.playExample(example) } label: {
                        screenText(quoteText)
                            .textStyle(PisaDesign.Typography.caption)
                            .foregroundStyle(Color.ink)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .shapeAwarePlainButton()
                    .disabled(state.recording)
                    .accessibilityHidden(true)

                    if let qualityBadge {
                        SettingsStatusPill(title: qualityBadge.title, tone: qualityBadge.tone)
                            .screenHelp(qualityBadge.help)
                            .measuredForInterfaceTest(.savedVoiceQualityBadge(example.id))
                    }

                    if durationLabel != nil || meetingLabel != nil {
                        HStack(spacing: PisaDesign.Spacing.compact) {
                            if let durationLabel {
                                screenText(durationLabel)
                                    .textStyle(PisaDesign.Typography.footnote)
                                    .monospacedDigit()
                                    .foregroundStyle(Color.mutedInk)
                                    .fixedSize()
                            }
                            if durationLabel != nil && meetingLabel != nil {
                                screenText("·")
                                    .textStyle(PisaDesign.Typography.footnote)
                                    .foregroundStyle(Color.mutedInk)
                                    .fixedSize()
                            }
                            if let meeting, let meetingLabel {
                                if canOpenMeeting {
                                    Button {
                                        state.openFolder()
                                        state.search = ""
                                        state.select(meeting.id)
                                        state.focusMainWindow()
                                    } label: {
                                        HStack(spacing: PisaDesign.Spacing.hairline) {
                                            screenText(meetingLabel)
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
                                    .focused($focusedControl, equals: .meeting(example.id))
                                    .screenHelp("Открыть встречу")
                                    .accessibilityLabel(typographicText("Открыть встречу «\(meeting.title)»"))
                                } else {
                                    screenText(meetingLabel)
                                        .textStyle(PisaDesign.Typography.footnote)
                                        .foregroundStyle(Color.mutedInk)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: PisaDesign.Spacing.hairline) {
                    NativeActionMenu {
                        var items: [NSMenuItem] = otherProfiles.map { target in
                            NativeActionMenuItem("Перенести к «\(target.name)»") {
                                transferExample(example, from: profile, to: target)
                            }
                        }
                        if !items.isEmpty { items.append(.separator()) }
                        items.append(NativeActionMenuItem("Выделить в нового человека…") {
                            confirmingDeleteExampleID = nil
                            transferringNewPersonExampleID = example.id
                            newPersonName = ""
                            newPersonFocused = true
                            actionError = nil
                        })
                        return items
                    } label: {
                        Image(systemName: "arrow.uturn.right")
                            .font(PisaDesign.Typography.Icon.regular)
                            .foregroundStyle(Color.mutedInk)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .shapeAwarePlainButton()
                    .focused($focusedControl, equals: .transfer(example.id))
                    .screenHelp("Перенести образец к другому человеку")
                    .accessibilityLabel(typographicText("Перенести образец \(number) к другому человеку"))
                    .measuredForInterfaceTest(.savedVoiceTransferSample(example.id))

                    if canRemove {
                        Button {
                            transferringNewPersonExampleID = nil
                            confirmingDeleteExampleID = confirmingDeleteExampleID == example.id ? nil : example.id
                            actionError = nil
                        } label: {
                            Image(systemName: "trash")
                                .font(PisaDesign.Typography.Icon.regular)
                                .foregroundStyle(confirmingDeleteExampleID == example.id ? Color.recordingRed : Color.mutedInk)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .shapeAwarePlainButton()
                        .focused($focusedControl, equals: .remove(example.id))
                        .screenHelp("Удалить образец")
                        .accessibilityLabel(typographicText("Удалить образец \(number), \(profile.name)"))
                    }
                }
            }

            if confirmingDeleteExampleID == example.id {
                HStack(spacing: PisaDesign.Spacing.inline) {
                    screenText("Удалить этот образец?")
                        .textStyle(PisaDesign.Typography.caption)
                        .foregroundStyle(Color.ink)
                    Spacer(minLength: PisaDesign.Spacing.inline)
                    screenButton("Удалить") {
                        do {
                            try state.removeVoiceExample(example.id, from: profile.id)
                            confirmingDeleteExampleID = nil
                            showNotice("Образец удалён")
                        } catch {
                            actionError = error.localizedDescription
                        }
                    }
                    .actionButton(.recording, size: .small)

                    screenButton("Отмена") { confirmingDeleteExampleID = nil }
                        .actionButton(size: .small)
                }
                .padding(.top, PisaDesign.Spacing.compact)
            }

            if transferringNewPersonExampleID == example.id {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                    FormTextField(
                        title: "Имя нового человека",
                        text: $newPersonName,
                        isFocused: $newPersonFocused,
                        onSubmit: { commitTransferToNewPerson(example, from: profile) },
                        onCommand: { command in
                            if command == #selector(NSResponder.cancelOperation(_:)) {
                                transferringNewPersonExampleID = nil
                                return true
                            }
                            return false
                        }
                    )
                    HStack(spacing: PisaDesign.Spacing.inline) {
                        screenButton("Перенести") {
                            commitTransferToNewPerson(example, from: profile)
                        }
                        .actionButton(.primary, size: .small)
                        .disabled(newPersonName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .fixedSize(horizontal: true, vertical: false)

                        screenButton("Отмена") { transferringNewPersonExampleID = nil }
                            .actionButton(size: .small)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .padding(.top, PisaDesign.Spacing.compact)
            }
        }
        .padding(PisaDesign.Spacing.related)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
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
                "Пока нет сохранённых людей",
                subtitle: "Во встрече откройте «Разметить голоса», назначьте имя и включите «Сохранить образец голоса»",
                style: .settingsSection
            )
        }
        .padding(PisaDesign.Spacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainSurface()
    }

    // MARK: - Helpers & State Transitions

    private var savedPeopleCount: String {
        let count = state.voiceProfiles.count
        let noun = (2...4).contains(count % 10) && !(12...14).contains(count % 100) ? "человека" : "человек"
        return "\(count)\u{00a0}\(noun)"
    }

    private func preferredPlayableExample(in examples: [VoiceExample]) -> VoiceExample? {
        examples.first { $0.excludedFromRecognition != true } ?? examples.first
    }

    private func sampleQualityBadge(for example: VoiceExample) -> (title: String, tone: SettingsStatusTone, help: String)? {
        guard example.excludedFromRecognition == true else { return nil }
        switch example.exclusionReason {
        case .overlappingSpeech:
            return (
                "Наложение речи",
                .warning,
                "В этом фрагменте говорят несколько человек одновременно — образец не используется в распознавании и его можно удалить"
            )
        case .identityConflict:
            return (
                "Конфликт голосов",
                .warning,
                "Образец слишком похож на другого участника — он не используется; проверьте запись, удалите или перенесите к нужному человеку"
            )
        case nil:
            return (
                "Не используется",
                .neutral,
                "Этот образец исключён из автоматического узнавания"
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
        transferringNewPersonExampleID = nil
        actionError = nil
    }

    private func registerEscapeHandler() {
        escapeCoordinator?.cancelInlineEdit = {
            if renamingProfileID != nil { cancelInlineRename(); return true }
            if transferringNewPersonExampleID != nil { transferringNewPersonExampleID = nil; return true }
            if quickMergeProfileID != nil { quickMergeProfileID = nil; return true }
            if confirmingForgetID != nil { confirmingForgetID = nil; return true }
            if confirmingDeleteExampleID != nil { confirmingDeleteExampleID = nil; return true }
            if selectingForMerge { exitBatchMerge(); return true }
            return false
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
                showNotice("Профили объединены в «\(singleMatch.name)»")
            } else {
                guard matches.isEmpty else { return }
                try state.renameVoice(profile.id, to: clean)
                cancelInlineRename()
                showNotice("Переименовано в «\(clean)»")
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

    private func defaultMergeTarget(in profiles: [VoiceProfile]) -> VoiceProfile? {
        profiles.max { lhs, rhs in
            let leftScore = meetingsCount(for: lhs) * 10 + (lhs.examples?.count ?? 0)
            let rightScore = meetingsCount(for: rhs) * 10 + (rhs.examples?.count ?? 0)
            if leftScore != rightScore { return leftScore < rightScore }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedDescending
        }
    }

    private func transferExample(_ example: VoiceExample, from source: VoiceProfile, to target: VoiceProfile) {
        do {
            try state.moveVoiceExample(example.id, from: source.id, to: target.id)
            confirmingDeleteExampleID = nil
            transferringNewPersonExampleID = nil
            if !state.voiceProfiles.contains(where: { $0.id == source.id }) {
                selectedProfileID = target.id
                showNotice("Образец перенесён к «\(target.name)»")
            } else {
                showNotice("Образец перенесён к «\(target.name)»", targetProfileID: target.id)
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func commitTransferToNewPerson(_ example: VoiceExample, from source: VoiceProfile) {
        let clean = newPersonName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        do {
            let newID = try state.moveVoiceExample(example.id, from: source.id, toNewProfileNamed: clean)
            transferringNewPersonExampleID = nil
            newPersonName = ""
            if !state.voiceProfiles.contains(where: { $0.id == source.id }) {
                selectedProfileID = newID
                showNotice("Образец перенесён к «\(clean)»")
            } else {
                showNotice("Образец перенесён к «\(clean)»", targetProfileID: newID)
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

    private func meetingsCount(for profile: VoiceProfile) -> Int {
        state.meetings.count { meeting in
            meeting.deletedAt == nil && meeting.participantNames.contains(profile.name)
        }
    }

    private func compactRowSubtitle(meetings: Int, sampleCount: Int) -> String {
        if meetings > 0 && sampleCount > 0 {
            return "\(meetings)\u{00a0}встр. · \(sampleCount)\u{00a0}обр."
        }
        if sampleCount > 0 {
            return voiceSampleCount(sampleCount)
        }
        if meetings > 0 {
            return voiceMeetingCount(meetings)
        }
        return "Без образцов"
    }

    private func profileSubtitle(meetings: Int, sampleCount: Int) -> String {
        let samplePart = sampleCount == 0 ? "Без аудиообразцов" : voiceSampleCount(sampleCount)
        if meetings > 0 {
            return "\(voiceMeetingCount(meetings)) ·\u{00a0}\(samplePart)"
        }
        return samplePart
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
                    .textStyle(PisaDesign.Typography.sectionTitle)
                    .foregroundStyle(Color.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Image(systemName: "pencil")
                    .font(PisaDesign.Typography.Icon.small)
                    .foregroundStyle(hovered ? Color.moss : Color.mutedInk.opacity(0.45))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .shapeAwarePlainButton()
        .onHover { hovered = $0 }
        .screenHelp("Нажмите, чтобы переименовать")
        .accessibilityLabel(typographicText("Переименовать «\(name)»"))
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

private func voiceSampleCount(_ count: Int) -> String {
    let ending: String
    switch (count % 100, count % 10) {
    case (11...14, _): ending = "образцов"
    case (_, 1): ending = "образец"
    case (_, 2...4): ending = "образца"
    default: ending = "образцов"
    }
    return "\(count)\u{00a0}\(ending)"
}

private func voiceMeetingCount(_ count: Int) -> String {
    let ending: String
    switch (count % 100, count % 10) {
    case (11...14, _): ending = "встреч"
    case (_, 1): ending = "встреча"
    case (_, 2...4): ending = "встречи"
    default: ending = "встреч"
    }
    return "\(count)\u{00a0}\(ending)"
}

private func voiceMergeDetail(from source: VoiceProfile, into target: VoiceProfile) -> String {
    "Образцы обоих профилей сохранятся. В прежних расшифровках вместо «\(source.name)» будет «\(target.name)»."
}
