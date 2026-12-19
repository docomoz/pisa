import SwiftUI

// Attach passive measurements only when a test host supplies the named space.
enum InterfaceLayoutElement: Hashable {
    case welcomeContent, welcomeTitle, welcomeDescription, welcomeAction
    case audioImportOverlay, audioImportOverlayIcon, audioImportOverlayHeading
    case mainToolbar, mainToolbarLeading, brandMood, mainToolbarActions, meetingMetadata, meetingTitle, meetingContent, meetingStatus, recordingHeaderSeparator, audioToggle, waveform
    case emptySceneArea, emptySceneBox, emptyScene(EmptyStateScene), emptySceneHeading, savedAudioPlayer
    case updateFooterLink, updateFooterIcon
    case transcriptionStatusHeading, transcriptionStatusAction, transcriptionStoppingAction
    case transcriptionProgressCaption, transcriptionProgressRow
    case transcriptionProgressTrack, transcriptionProgressFill
    case savedAudioTranscriptionAction(String)
    case audioToggleLabel
    case savedAudioFollow(Bool), savedAudioTimecodes, waveformHover
    case transcriptSearch, librarySearch, firstMeetingAction, detailsButton, transcriptCopyFeedback
    case transcriptSearchCount(String), transcriptSearchPrevious, transcriptSearchNext
    case transcriptSearchContext, transcriptSearchMatches, transcriptActiveMatch(UUID)
    case transcriptScroll, transcriptTopFade, transcriptBottomFade
    case detailsScroll, detailsTopFade, detailsBottomFade
    case transcriptSegment(UUID), transcriptEditButton(UUID), transcriptSpeakerFilter, transcriptSpeakerReset, transcriptNoMatches, emptyTranscriptSpeakerReset
    case transcriptPlaybackButton(UUID), transcriptPlaybackHighlight(UUID), transcriptTimecode(UUID), transcriptPlaybackIcon(UUID)
    case transcriptSpeakerName(UUID), transcriptRenameAction(UUID), transcriptBody(UUID)
    case segmentEditor, segmentRename, segmentSave, segmentSaveAndContinue, segmentDiscardAndContinue, segmentKeepEditing, segmentSaveError
    case participantsHeading, participantsReset
    case participantRow(String), participantName(String), participantStatistics(String)
    case sidebarRecording(UUID), sidebarTranscriptionStatus(UUID, String)
    case sidebarSearchSnippet(UUID)
    case sidebarRecordingFolder(UUID)
    case sidebarRecordingMetadata(UUID)
    case sidebarRecordingElapsed(UUID)
    case sidebarFolders, sidebarAllRecordings, sidebarTrash, sidebarTrashLabel, sidebarTrashProgressCount, sidebarTrashPurgeProgress, sidebarTrashPurgeStatus, sidebarSectionHeading, sidebarOtherFoldersHeading
    case sidebarFolder(UUID), sidebarUnfiled, sidebarDropHighlight(RecordingDropDestination)
    case sidebarDateSectionHeading(String), sidebarDateSectionToggle(String)
    case sidebarRecordingsScroll, sidebarTopFade, sidebarBottomFade
    case setupStatus, setupAction
    case microphoneLabel, microphoneDeviceName, systemAudioLabel, microphoneWarning, systemAudioWarning
    case settingsSidebar, settingsTab(String), settingsTabLabel(String), settingsTabCount(String), settingsContent(String)
    case settingsVersionButton
    case settingsAppearanceOption(AppAppearance)
    case settingsInterfaceLanguageOption(AppInterfaceLanguage)
    case settingsMeetingLanguageOption(MeetingLanguage)
    case recordingLanguageMenu
    case settingsPanelHeading, settingsTextScalePicker, settingsTextScaleOption(Int), settingsMicrophonePermission, settingsSystemAudioPermission
    case settingsModelHeading, settingsModelAction, settingsModelDownloadSize
    case settingsModelFolder, settingsModelPath, settingsModelChooseFolder
    case settingsStorageAge, settingsStorageAction, settingsStorageProgress, settingsStorageStatus
    case settingsUpdateCheckButton, settingsUpdateCheckProgress
    case settingsCheckbox(SettingsCheckbox), settingsCheckboxDetails(SettingsCheckbox)
    case settingsRecordingDisclosure, settingsRecordingDetails, settingsConstrainedMemoryNote, settingsMCPDisclosure
    case exportPath, exportChooseFolder, exportUnavailableNotice, exportCloudNotice
    case mcpAccessNotice, mcpApprovalNotice, mcpOpenLoginItems, mcpCopyConfiguration, mcpCopyFeedback
    case dictionarySearch, dictionaryEntry, dictionaryAdd, dictionaryHint(String), dictionaryEmptySearch, dictionaryResult, dictionaryEdit, dictionaryRow(Int)
    case dictionaryListToggle, dictionaryListEditor, dictionaryListSave, dictionaryUndo, dictionaryNotice, dictionaryDelete(Int)
    case dictionaryTerm(Int), dictionaryEditSave, dictionaryEditCancel, dictionaryListCancel, dictionaryDiscard, dictionaryKeepEditing
    case termSearch, termReplacement, termSuggestionToggle, termQuickBind, termApply, termAdd, termUndo, termDone
    case termCandidate(String), termSuggestion(String), termOccurrence(String)
    case renameField, folderName, voiceName, voiceSample(UUID), savedVoiceSearch, savedVoiceName
    case reprocessLanguageOption(MeetingLanguage), reprocessCancel, reprocessConfirm
    case folderIcon(String), folderCancel, folderSave
    case savedVoiceHeading, savedVoiceRow(UUID), savedVoiceSamplePlay(UUID), savedVoiceSampleCard(UUID), savedVoiceDetail
    case savedVoiceBatchMergeToggle, savedVoiceRenameButton, savedVoiceQuickMergeButton
    case savedVoiceQualityBadge(UUID), savedVoiceSampleQuote(UUID), savedVoiceSampleMeeting(UUID), savedVoiceTransferSample(UUID), savedVoiceDeleteSample(UUID)
    case savedVoiceTransferSearch, savedVoiceTransferTarget(UUID), savedVoiceTransferCreateNew
    case savedVoiceRenameSave, savedVoiceRenameCancel, savedVoiceMeetings, savedVoiceForget
    case savedVoiceBatchReset, savedVoiceBatchTarget(UUID), savedVoiceBatchPlay(UUID), savedVoiceBatchConfirm, savedVoiceBatchCancel
    case savedVoiceTransferPromptNew, savedVoiceTransferHighlighted
    case voiceMergeCandidate(UUID)
    case voiceAllMatching, voiceRememberSample, voiceRememberSampleNote, voiceUnavailableSampleNote, voiceSuggestion(String)
    case voiceDone, voiceApply, voiceExpand(String)
    case voiceList, voiceSelectedSample(UUID), voiceGroupHeading(String), voiceEntryHint, voiceScopeNote, voiceDraftWarning, voiceDiscardDraft
    case aboutBrandMark, aboutHeading, aboutTagline, aboutVersionPill, aboutSeparator, aboutFooter, aboutAuthorCard
}

#if PISA_TESTS
struct InterfaceFrames: PreferenceKey {
    static var defaultValue: [InterfaceLayoutElement: CGRect] { [:] }
    static func reduce(value: inout [InterfaceLayoutElement: CGRect], nextValue: () -> [InterfaceLayoutElement: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { first, _ in first })
    }
}

struct InterfaceHelpEntry: Equatable {
    let text: String
    let frame: CGRect
}

struct InterfaceHelps: PreferenceKey {
    static var defaultValue: [InterfaceHelpEntry] { [] }
    static func reduce(value: inout [InterfaceHelpEntry], nextValue: () -> [InterfaceHelpEntry]) {
        value.append(contentsOf: nextValue())
    }
}

final class InterfaceSheetFrameReporter: Equatable {
    let report: ([InterfaceLayoutElement: CGRect]) -> Void

    init(_ report: @escaping ([InterfaceLayoutElement: CGRect]) -> Void) {
        self.report = report
    }

    static func == (lhs: InterfaceSheetFrameReporter, rhs: InterfaceSheetFrameReporter) -> Bool {
        lhs === rhs
    }
}

extension EnvironmentValues {
    @Entry var measuresInterfaceLayout = false
    @Entry var showsAudioImportDropForTest = false
    @Entry var emptySceneTimeForTest: TimeInterval? = nil
    @Entry var recordingDropDestinationForTest: RecordingDropDestination? = nil
    // Only the website renderer supplies these; ordinary meetings keep their normal order and dates.
    @Entry var websiteScreenshotParticipantOrder: [String]? = nil
    @Entry var websiteScreenshotDateReference: Date? = nil
    @Entry var hoveredTranscriptSegmentForTest: UUID? = nil
    @Entry var interfaceSheetFrameReporter: InterfaceSheetFrameReporter? = nil
}

extension View {
    func measuredForInterfaceTest(_ element: InterfaceLayoutElement) -> some View {
        modifier(InterfaceMeasurement(element: element))
    }

    func recordScreenHelpForInterfaceTest(_ text: String) -> some View {
        modifier(InterfaceHelpMeasurement(text: text))
    }

    func reportInterfaceSheetFrames() -> some View {
        modifier(InterfaceSheetMeasurement())
    }

    func scrollEdgeFade(_ color: Color,
                        topElement: InterfaceLayoutElement,
                        bottomElement: InterfaceLayoutElement) -> some View {
        scrollEdgeFade(color,
                       topModifier: InterfaceMeasurement(element: topElement),
                       bottomModifier: InterfaceMeasurement(element: bottomElement))
    }
}

private struct InterfaceSheetMeasurement: ViewModifier {
    @Environment(\.interfaceSheetFrameReporter) private var reporter

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: "interface-layout-test")
            .onPreferenceChange(InterfaceFrames.self) { reporter?.report($0) }
    }
}

private struct InterfaceMeasurement: ViewModifier {
    @Environment(\.measuresInterfaceLayout) private var enabled
    let element: InterfaceLayoutElement

    func body(content: Content) -> some View {
        content.background {
            if enabled {
                GeometryReader { geometry in
                    Color.clear.preference(key: InterfaceFrames.self,
                                           value: [element: geometry.frame(in: .named("interface-layout-test"))])
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct InterfaceHelpMeasurement: ViewModifier {
    @Environment(\.measuresInterfaceLayout) private var enabled
    let text: String

    func body(content: Content) -> some View {
        content.background {
            if enabled {
                GeometryReader { geometry in
                    Color.clear.preference(key: InterfaceHelps.self,
                                           value: [InterfaceHelpEntry(text: text, frame: geometry.frame(in: .named("interface-layout-test")))])
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}
#else
extension EnvironmentValues {
    var websiteScreenshotParticipantOrder: [String]? { nil }
    var websiteScreenshotDateReference: Date? { nil }
}

extension View {
    func measuredForInterfaceTest(_ element: InterfaceLayoutElement) -> Self {
        self
    }

    func recordScreenHelpForInterfaceTest(_ text: String) -> Self {
        self
    }

    func reportInterfaceSheetFrames() -> Self {
        self
    }

    func scrollEdgeFade(_ color: Color,
                        topElement: InterfaceLayoutElement,
                        bottomElement: InterfaceLayoutElement) -> some View {
        scrollEdgeFade(color, topModifier: EmptyModifier(), bottomModifier: EmptyModifier())
    }
}
#endif
