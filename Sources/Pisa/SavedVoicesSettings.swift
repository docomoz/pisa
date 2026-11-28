import SwiftUI

struct SavedVoicesSettings: View {
    @EnvironmentObject private var state: AppState
    @State private var query = ""
    @State private var expandedVoices: Set<UUID> = []
    @State private var dialog: VoiceDialog?
    @State private var mergedVoiceID: UUID?
    @State private var voiceToReveal: UUID?
    @FocusState private var focusedControl: VoiceControl?

    private enum VoiceControl: Hashable {
        case disclosure(UUID), actions(UUID), play(UUID), meeting(UUID), remove(UUID)

        var scrollID: UUID {
            switch self {
            case .disclosure(let id), .actions(let id), .play(let id), .meeting(let id), .remove(let id): id
            }
        }
    }

    private enum VoiceDialog: Identifiable {
        case rename(VoiceProfile), merge(VoiceProfile), forget(VoiceProfile)
        case remove(VoiceExample, number: Int, from: VoiceProfile)

        var id: UUID {
            switch self {
            case .rename(let profile), .merge(let profile), .forget(let profile): profile.id
            case .remove(let example, _, _): example.id
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
            SectionHeading(
                "Люди",
                subtitle: "Pisa узнаёт участников по образцам голоса на новых встречах ·\u{00a0}\(savedPeopleCount)",
                style: .settingsPanel
            )
                .monospacedDigit()
                .measuredForInterfaceTest(.savedVoiceHeading)
            if state.voiceProfiles.isEmpty {
                emptyState
            } else {
                SearchField(title: "Найти человека по имени", text: $query)
                    .measuredForInterfaceTest(.savedVoiceSearch)
                ScrollViewReader { proxy in
                    ScrollView { voiceList }
                        .scrollEdgeFade(.paper)
                        .onChange(of: focusedControl) { _, control in
                            if let control { proxy.scrollTo(control.scrollID) }
                        }
                        .onChange(of: voiceToReveal) { _, id in
                            if let id { proxy.scrollTo(id); voiceToReveal = nil }
                        }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $dialog, onDismiss: revealMergedVoice) { dialog in
            switch dialog {
            case .rename(let profile):
                SavedVoiceNameEditor(profile: profile) { mergedVoiceID = $0 }
            case .merge(let profile):
                SavedVoiceMergeEditor(profile: profile) { mergedVoiceID = $0 }
            case .forget(let profile):
                SavedVoiceConfirmation(
                    title: "Забыть голос «\(profile.name)»?",
                    detail: "Профиль и его образцы будут удалены. Имена в прежних расшифровках сохранятся.",
                    action: "Забыть голос"
                ) {
                    try state.forgetVoice(profile.id)
                }
            case .remove(let example, let number, let profile):
                SavedVoiceConfirmation(
                    title: "Удалить образец \(number)?",
                    detail: "Для распознавания голоса «\(profile.name)» останутся другие образцы",
                    action: "Удалить образец"
                ) {
                    try state.removeVoiceExample(example.id, from: profile.id)
                }
            }
        }
        .onDisappear { state.stopPlayback() }
    }

    private var savedPeopleCount: String {
        let count = state.voiceProfiles.count
        let noun = (2...4).contains(count % 10) && !(12...14).contains(count % 100) ? "человека" : "человек"
        return "\(count)\u{00a0}\(noun)"
    }

    private func revealMergedVoice() {
        guard let id = mergedVoiceID else { return }
        if let profile = state.voiceProfiles.first(where: { $0.id == id }) {
            if !matchesVoiceSearch(profile, query: query) { query = "" }
            if profile.examples?.isEmpty == false { expandedVoices.insert(id) }
            voiceToReveal = id
        }
        mergedVoiceID = nil
    }

    private var voiceList: some View {
        let profiles = filteredVoices(state.voiceProfiles, query: query)
        return Group {
            if profiles.isEmpty {
                SupportingText("Люди с таким именем не найдены", style: PisaDesign.Typography.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(PisaDesign.Spacing.content)
                    .plainSurface()
            } else {
                VStack(spacing: PisaDesign.Spacing.related) {
                    ForEach(profiles) { profile in
                        voiceRow(profile)
                            .measuredForInterfaceTest(.savedVoiceRow(profile.id))
                    }
                }
                .padding(.bottom, PisaDesign.Spacing.compact)
            }
        }
    }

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

    private func meetingsCount(for profile: VoiceProfile) -> Int {
        state.meetings.count { meeting in
            meeting.deletedAt == nil && meeting.participantNames.contains(profile.name)
        }
    }

    private func profileSubtitle(meetings: Int, sampleCount: Int) -> String {
        let samplePart = sampleCount == 0 ? "Без аудиообразцов" : voiceSampleCount(sampleCount)
        if meetings > 0 {
            return "\(voiceMeetingCount(meetings)) · \(samplePart)"
        }
        return samplePart
    }

    private func voiceRow(_ profile: VoiceProfile) -> some View {
        let examples = profile.examples ?? []
        let expanded = expandedVoices.contains(profile.id) && !examples.isEmpty
        let meetings = meetingsCount(for: profile)
        let subtitle = profileSubtitle(meetings: meetings, sampleCount: examples.count)
        return VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
            HStack(spacing: PisaDesign.Spacing.related) {
                if examples.isEmpty {
                    voiceIdentity(profile, subtitle: subtitle)
                } else {
                    Button {
                        if expanded {
                            expandedVoices.remove(profile.id)
                            if examples.contains(where: { $0.id == state.playingSegmentID }) { state.stopPlayback() }
                        } else {
                            expandedVoices.insert(profile.id)
                        }
                    } label: {
                        HStack(spacing: PisaDesign.Spacing.related) {
                            voiceIdentity(profile, subtitle: subtitle)
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(PisaDesign.Typography.Icon.disclosure)
                                .foregroundStyle(Color.mutedInk)
                                .frame(width: PisaDesign.Metrics.smallHeight, height: PisaDesign.Metrics.smallHeight)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .shapeAwarePlainButton()
                    .focused($focusedControl, equals: .disclosure(profile.id))
                    .accessibilityLabel(typographicText("\(profile.name), \(subtitle)"))
                    .accessibilityValue(expanded ? "Образцы показаны" : "Образцы свёрнуты")
                }
                voiceActions(profile, meetingCount: meetings)
            }
            .padding(.horizontal, PisaDesign.Spacing.related)
            .padding(.vertical, PisaDesign.Spacing.compact)
            .settingsRowHighlight()
            .id(profile.id)
            if expanded {
                VStack(spacing: PisaDesign.Spacing.compact) {
                    ForEach(Array(examples.enumerated()), id: \.element.id) { index, example in
                        sampleRow(example, number: index + 1, profile: profile, canRemove: examples.count > 1)
                            .id(example.id)
                    }
                }
                .padding(PisaDesign.Spacing.inline)
                .plainSurface()
                .padding(.horizontal, PisaDesign.Spacing.related)
                .padding(.bottom, PisaDesign.Spacing.compact)
            }
        }
    }

    private func voiceIdentity(_ profile: VoiceProfile, subtitle: String) -> some View {
        HStack(spacing: PisaDesign.Spacing.related) {
            screenText(verbatim: profile.name.prefix(1).uppercased())
                .textStyle(PisaDesign.Typography.captionStrong)
                .foregroundStyle(Color.moss)
                .frame(width: PisaDesign.Metrics.smallHeight, height: PisaDesign.Metrics.smallHeight)
                .background(Color.moss.opacity(0.10), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
                screenText(profile.name)
                    .textStyle(PisaDesign.Typography.detailStrong)
                    .lineLimit(2)
                    .screenHelp(profile.name)
                screenText(subtitle)
                    .textStyle(PisaDesign.Typography.caption)
                    .monospacedDigit()
                    .foregroundStyle(Color.mutedInk)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func voiceActions(_ profile: VoiceProfile, meetingCount: Int) -> some View {
        SettingsRowMenu(help: "Действия с профилем", accessibilityTitle: "Действия с профилем «\(profile.name)»") {
            [
                NativeActionMenuItem("Показать встречи", enabled: meetingCount > 0) {
                    state.openFolder()
                    state.search = profile.name
                    state.focusMainWindow()
                },
                .separator(),
                NativeActionMenuItem("Переименовать…") { dialog = .rename(profile) },
                NativeActionMenuItem("Объединить с другим человеком…", enabled: state.voiceProfiles.count > 1) { dialog = .merge(profile) },
                .separator(),
                NativeActionMenuItem("Забыть голос") { dialog = .forget(profile) },
            ]
        }
        .focused($focusedControl, equals: .actions(profile.id))
    }

    private func sampleRow(_ example: VoiceExample, number: Int, profile: VoiceProfile, canRemove: Bool) -> some View {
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

        return HStack(alignment: .top, spacing: PisaDesign.Spacing.inline) {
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

            VStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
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
            .padding(.vertical, PisaDesign.Spacing.compact)

            if canRemove {
                Button { dialog = .remove(example, number: number, from: profile) } label: {
                    Image(systemName: "trash")
                        .font(PisaDesign.Typography.Icon.medium)
                        .foregroundStyle(Color.mutedInk)
                        .frame(width: PisaDesign.Metrics.smallHeight, height: PisaDesign.Metrics.smallHeight)
                        .contentShape(Rectangle())
                }
                .shapeAwarePlainButton()
                .focused($focusedControl, equals: .remove(example.id))
                .screenHelp("Удалить образец")
                .accessibilityLabel(typographicText("Удалить образец \(number), \(profile.name)"))
            }
        }
        .padding(.horizontal, PisaDesign.Spacing.inline)
        .padding(.vertical, PisaDesign.Spacing.compact)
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

struct SavedVoiceNameEditor: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let profile: VoiceProfile
    let onMerge: (UUID) -> Void
    @State private var name = ""
    @State private var saveError: String?
    @State private var nameFocused = false

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var matchingVoices: [VoiceProfile] {
        guard cleanName != profile.name else { return [] }
        return state.voiceProfiles.filter {
            $0.id != profile.id && $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame
        }
    }
    private var matchingVoice: VoiceProfile? {
        let matches = matchingVoices
        if matches.count == 1 { return matches.first }
        let exact = matches.filter { $0.name == cleanName }
        return exact.count == 1 ? exact.first : nil
    }

    var body: some View {
        let match = matchingVoice
        let ambiguous = match == nil && !matchingVoices.isEmpty
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            SectionHeading("Переименовать участника", subtitle: "Имя обновится в прежних расшифровках и на новых встречах", style: .dialog)
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                FormTextField(title: "Имя участника", text: $name, isFocused: $nameFocused,
                              accessibilityTitle: "Имя участника",
                              onSubmit: { if matchingVoices.isEmpty { save() } })
                    .measuredForInterfaceTest(.savedVoiceName)
                if let match {
                    SupportingText(voiceMergeDetail(from: profile, into: match))
                } else if ambiguous {
                    SupportingText("Найдено несколько похожих имён. Выберите нужное через «Объединить с другим человеком…».")
                }
                if let saveError { SupportingText(saveError) }
            }
            HStack(spacing: PisaDesign.Spacing.related) {
                screenButton("Отмена") { dismiss() }.actionButton().keyboardShortcut(.cancelAction)
                Spacer(minLength: PisaDesign.Spacing.none)
                screenButton(match == nil ? "Сохранить" : "Объединить", action: save)
                    .actionButton(.primary)
                    .disabled(cleanName.isEmpty || cleanName == profile.name || ambiguous)
            }
        }
        .dialogContent()
        .frame(width: 480)
        .onAppear { name = profile.name; nameFocused = true }
        .onChange(of: name) { saveError = nil }
    }

    private func save() {
        guard !cleanName.isEmpty, cleanName != profile.name else { return }
        do {
            if let match = matchingVoice {
                try state.mergeVoice(profile.id, into: match.id)
                onMerge(match.id)
            } else {
                guard matchingVoices.isEmpty else { return }
                try state.renameVoice(profile.id, to: cleanName)
            }
            dismiss()
        } catch { saveError = error.localizedDescription }
    }
}

struct SavedVoiceMergeEditor: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let profile: VoiceProfile
    let onMerge: (UUID) -> Void
    @State private var query = ""
    @State private var targetID: UUID?
    @State private var saveError: String?
    @FocusState private var focusedTargetID: UUID?

    private var target: VoiceProfile? { state.voiceProfiles.first { $0.id == targetID } }

    var body: some View {
        let candidates = filteredVoices(state.voiceProfiles.filter { $0.id != profile.id }, query: query)
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
            SectionHeading("Объединить профили", subtitle: "Выберите, какое имя оставить для «\(profile.name)»", style: .dialog)
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                SearchField(title: "Найти человека по имени", text: $query)
                    .measuredForInterfaceTest(.voiceMergeSearch)
                ScrollViewReader { proxy in
                    ScrollView {
                        if candidates.isEmpty {
                            SupportingText("Люди с таким именем не найдены")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(PisaDesign.Spacing.inline)
                        } else {
                            VStack(spacing: PisaDesign.Spacing.compact) {
                                ForEach(candidates) { candidate in
                                    candidateRow(candidate)
                                        .measuredForInterfaceTest(.voiceMergeCandidate(candidate.id))
                                        .id(candidate.id)
                                }
                            }
                            .padding(PisaDesign.Spacing.compact)
                        }
                    }
                    .scrollIndicators(.never, axes: .vertical)
                    .frame(height: PisaDesign.Metrics.editorHeight)
                    .plainSurface()
                    .measuredForInterfaceTest(.voiceMergeList)
                    .onChange(of: focusedTargetID) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }
            if let target { SupportingText(voiceMergeDetail(from: profile, into: target)) }
            if let saveError { SupportingText(saveError) }
            HStack(spacing: PisaDesign.Spacing.related) {
                screenButton("Отмена") { dismiss() }.actionButton().keyboardShortcut(.cancelAction)
                Spacer(minLength: PisaDesign.Spacing.none)
                screenButton("Объединить", action: merge)
                    .actionButton(.primary)
                    .disabled(target == nil)
            }
        }
        .dialogContent()
        .frame(width: 480)
        .onChange(of: query) {
            if let target, !matchesVoiceSearch(target, query: query) { targetID = nil }
            saveError = nil
        }
    }

    private func candidateRow(_ candidate: VoiceProfile) -> some View {
        let selected = targetID == candidate.id
        return Button {
            targetID = candidate.id
            saveError = nil
        } label: {
            HStack(spacing: PisaDesign.Spacing.inline) {
                screenText(candidate.name)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "checkmark")
                    .foregroundStyle(Color.moss)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .padding(.vertical, PisaDesign.Spacing.compact)
            .frame(minHeight: PisaDesign.Metrics.regularHeight)
            .background(selected ? Color.moss.opacity(0.10) : Color.paper, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
            .contentShape(Rectangle())
        }
        .shapeAwarePlainButton()
        .focused($focusedTargetID, equals: candidate.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .screenHelp(candidate.name)
    }

    private func merge() {
        guard let target else { return }
        do {
            try state.mergeVoice(profile.id, into: target.id)
            onMerge(target.id)
            dismiss()
        } catch { saveError = error.localizedDescription }
    }
}

private struct SavedVoiceConfirmation: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let detail: String
    let action: String
    let confirm: () throws -> Void
    @State private var saveError: String?
    @FocusState private var cancelFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            SectionHeading(title, subtitle: detail, style: .dialog)
            if let saveError { SupportingText(saveError) }
            HStack(spacing: PisaDesign.Spacing.related) {
                screenButton("Отмена", role: .cancel) { dismiss() }
                    .actionButton()
                    .focused($cancelFocused)
                    .keyboardShortcut(.cancelAction)
                    .onKeyPress(.return) { dismiss(); return .handled }
                Spacer(minLength: PisaDesign.Spacing.none)
                screenButton(action, role: .destructive) {
                    do { try confirm(); dismiss() }
                    catch { saveError = error.localizedDescription }
                }.actionButton(.recording)
            }
        }
        .dialogContent()
        .frame(width: 480)
        .defaultFocus($cancelFocused, true)
    }
}
