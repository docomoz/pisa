import SwiftUI

// Attach passive measurements only when a test host supplies the named space.
enum InterfaceLayoutElement: Hashable {
    case welcomeContent, welcomeTitle, welcomeDescription, welcomeAction
    case audioImportOverlay, audioImportOverlayIcon, audioImportOverlayHeading
    case mainToolbar, mainToolbarLeading, brandMood, mainToolbarActions, meetingMetadata, meetingTitle, meetingContent, meetingStatus, recordingHeaderSeparator, audioToggle, waveform
    case recognitionFooterLabel, recognitionFooterIcon, updateFooterLink, updateFooterIcon
    case transcriptionStatusHeading, transcriptionStatusAction, transcriptionStoppingAction
    case transcriptionProgressCaption, transcriptionProgressRow
    case savedAudioTranscriptionAction(String)
    case audioToggleLabel
    case savedAudioFollow(Bool), savedAudioTimecodes, waveformHover
    case transcriptSearch, librarySearch, firstMeetingAction, detailsButton, transcriptCopyFeedback
    case transcriptSearchCount(String), transcriptSearchPrevious, transcriptSearchNext
    case transcriptSearchContext, transcriptSearchMatches, transcriptActiveMatch(UUID)
    case transcriptHeading, transcriptFragmentCount, transcriptScroll, transcriptTopFade, transcriptBottomFade
    case transcriptSegment(UUID), transcriptSpeakerReset, transcriptNoMatches, emptyTranscriptSpeakerReset
    case transcriptPlaybackButton(UUID), transcriptPlaybackHighlight(UUID)
    case participantsHeading, participantsReset
    case participantRow(String), participantName(String), participantStatistics(String)
    case reviewDisclosure(UUID), reviewReason(UUID), reviewDetails(UUID)
    case sidebarRecording(UUID), sidebarTranscriptionStatus(UUID, String)
    case sidebarSearchSnippet(UUID)
    case sidebarRecordingFolder(UUID)
    case sidebarFolders, sidebarAllRecordings, sidebarTrash, sidebarTrashLabel, sidebarTrashProgressCount, sidebarTrashPurgeProgress, sidebarTrashPurgeStatus, sidebarSectionHeading, sidebarOtherFoldersHeading
    case sidebarFolder(UUID), sidebarUnfiled, sidebarDropHighlight(RecordingDropDestination)
    case sidebarDateSectionHeading(String), sidebarDateSectionToggle(String)
    case sidebarRecordingsScroll, sidebarTopFade, sidebarBottomFade
    case setupStatus, setupAction
    case microphoneLabel, microphoneDeviceName, systemAudioLabel, microphoneWarning, systemAudioWarning
    case settingsSidebar, settingsTab(String), settingsTabLabel(String), settingsTabCount(String), settingsContent(String)
    case settingsVersionButton
    case settingsAppearanceOption(AppAppearance)
    case settingsPanelHeading, settingsTextScalePicker, settingsTextScaleOption(Int), settingsMicrophonePermission, settingsSystemAudioPermission
    case settingsModelHeading, settingsModelAction, settingsModelDownloadSize
    case settingsModelFolder, settingsModelPath, settingsModelChooseFolder
    case settingsStorageAge, settingsStorageAction, settingsStorageProgress, settingsStorageStatus
    case settingsCheckbox(SettingsCheckbox), settingsCheckboxDetails(SettingsCheckbox)
    case settingsRecordingDisclosure, settingsRecordingDetails, settingsConstrainedMemoryNote, settingsMCPDisclosure
    case exportPath, exportChooseFolder, exportUnavailableNotice, exportCloudNotice
    case mcpAccessNotice, mcpDisabledBanner, mcpCopyAndEnable, mcpCopyConfiguration, mcpCopyFeedback
    case dictionarySearch, dictionaryEntry, dictionaryAdd, dictionaryHint(String), dictionaryEmptySearch, dictionaryResult, dictionaryEdit, dictionaryRow(Int)
    case dictionaryListToggle, dictionaryListEditor, dictionaryListSave, dictionaryUndo, dictionaryDelete(Int)
    case dictionaryTerm(Int), dictionaryEditSave, dictionaryEditCancel, dictionaryListCancel, dictionaryDiscard, dictionaryKeepEditing
    case termSearch, termFind, termReplacement, termApply, termAdd, termUndo, termDone
    case termCandidate(String), termSuggestion(String), termOccurrence(String)
    case reviewTranscriptButton, reviewTranscriptLabel, reviewTranscriptBadge, reviewTabSegments, reviewTabTerms
    case reviewSegmentItem(UUID), reviewSegmentEditor, reviewSegmentSave, reviewSegmentDismiss, reviewSegmentUndo, reviewGoToTerms
    case reviewDiscardConfirmationBanner, reviewStayButton, reviewDiscardConfirmButton
    case renameField, folderName, voiceName, voiceSample(UUID), savedVoiceSearch, savedVoiceName
    case folderIcon(String), folderSave
    case savedVoiceHeading, savedVoiceRow(UUID), savedVoiceSamplePlay(UUID), savedVoiceSampleCard(UUID), savedVoiceDetail
    case savedVoiceBatchMergeToggle, savedVoiceRenameButton, savedVoiceQuickMergeButton
    case savedVoiceQualityBadge(UUID), savedVoiceSampleQuote(UUID), savedVoiceSampleMeeting(UUID), savedVoiceTransferSample(UUID), savedVoiceDeleteSample(UUID)
    case savedVoiceTransferSearch, savedVoiceTransferTarget(UUID), savedVoiceTransferCreateNew
    case savedVoiceRenameSave, savedVoiceRenameCancel, savedVoiceMeetings, savedVoiceForget
    case savedVoiceBatchReset, savedVoiceBatchTarget(UUID), savedVoiceBatchPlay(UUID), savedVoiceBatchConfirm, savedVoiceBatchCancel
    case savedVoiceTransferPromptNew, savedVoiceTransferHighlighted
    case voiceMergeCandidate(UUID)
    case voiceAllMatching, voiceRememberSample, voicePreviewSample, voiceSuggestion(String)
    case voiceDone, voiceApply, voiceExpand(String)
    case aboutBrandMark, aboutHeading, aboutTagline, aboutVersionPill, aboutSeparator, aboutFooter, aboutAuthorCard
}

#if PISA_TESTS
struct InterfaceFrames: PreferenceKey {
    static var defaultValue: [InterfaceLayoutElement: CGRect] { [:] }
    static func reduce(value: inout [InterfaceLayoutElement: CGRect], nextValue: () -> [InterfaceLayoutElement: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { first, _ in first })
    }
}

extension EnvironmentValues {
    @Entry var measuresInterfaceLayout = false
    @Entry var showsAudioImportDropForTest = false
    @Entry var showsMeetingDetailsPopoverForTest = false
    @Entry var recordingDropDestinationForTest: RecordingDropDestination? = nil
    // Only the website renderer supplies these; ordinary meetings keep their normal order and dates.
    @Entry var websiteScreenshotParticipantOrder: [String]? = nil
    @Entry var websiteScreenshotDateReference: Date? = nil
}

extension View {
    func measuredForInterfaceTest(_ element: InterfaceLayoutElement) -> some View {
        modifier(InterfaceMeasurement(element: element))
    }

    func scrollEdgeFade(_ color: Color,
                        topElement: InterfaceLayoutElement,
                        bottomElement: InterfaceLayoutElement) -> some View {
        scrollEdgeFade(color,
                       topModifier: InterfaceMeasurement(element: topElement),
                       bottomModifier: InterfaceMeasurement(element: bottomElement))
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
#else
extension EnvironmentValues {
    var websiteScreenshotParticipantOrder: [String]? { nil }
    var websiteScreenshotDateReference: Date? { nil }
}

extension View {
    func measuredForInterfaceTest(_ element: InterfaceLayoutElement) -> Self {
        self
    }

    func scrollEdgeFade(_ color: Color,
                        topElement: InterfaceLayoutElement,
                        bottomElement: InterfaceLayoutElement) -> some View {
        scrollEdgeFade(color, topModifier: EmptyModifier(), bottomModifier: EmptyModifier())
    }
}
#endif
