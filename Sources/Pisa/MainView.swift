import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum GlobalSpacePlaybackPolicy {
    static func shouldHandleGlobalSpacePlayback(firstResponder: NSResponder?) -> Bool {
        guard let firstResponder else { return true }
        if firstResponder is NSTextView || firstResponder is NSControl || firstResponder is NSTextField { return false }
        let name = String(describing: type(of: firstResponder)).lowercased()
        return !name.contains("button") && !name.contains("checkbox") && !name.contains("text")
    }
}

private struct MainGlobalShortcuts: NSViewRepresentable {
    let state: AppState
    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.state = state }

    final class MonitorView: NSView {
        weak var state: AppState?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.attachedSheet == nil, let state = self.state else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if flags == .command && event.keyCode == 3 {
                    guard state.canSearchSelectedMeeting else { return event }
                    state.focusTranscriptSearchTrigger &+= 1
                    return nil
                }
                guard event.keyCode == 49, flags.isEmpty,
                      GlobalSpacePlaybackPolicy.shouldHandleGlobalSpacePlayback(firstResponder: window.firstResponder),
                      let meeting = state.selected, !state.demo, !state.recording, !state.starting,
                      state.hasAudio(meeting) else { return event }
                if state.playingSegmentID != nil { state.stopPlayback() }
                else { state.savedAudioPlaybackTrigger &+= 1 }
                return nil
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

enum VoiceMeetingEvent {
    case renamed(meetingID: UUID, from: String, to: String, allMatching: Bool)
    case returned(meetingID: UUID, segmentID: UUID)
}

struct MainView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.websiteScreenshotDateReference) private var websiteScreenshotDateReference
    @State private var recordingDateReference = Date()
    @State private var isDropTargeted = false
    @State private var voiceReturn: VoiceMeetingEvent?
    @State private var tabOrder = WindowTabOrder()
#if PISA_TESTS
    @Environment(\.showsAudioImportDropForTest) private var showsAudioImportDropForTest
#endif
    var installUpdate: () -> Void = {}
    var canInstallUpdate = false

    private struct EmptySceneContext {
        let key: EmptyStateSceneAssignments.Key
        let screen: EmptyStateScreenKind
    }

    private var emptySceneContext: EmptySceneContext? {
        if let meeting = state.selected {
            guard meeting.segments.isEmpty else { return nil }
            let presentation = MeetingPresentation(
                meeting: meeting, recordingID: state.recordingMeetingID, savingID: state.savingMeetingID,
                processingID: state.processingID, isQueued: state.isQueued(meeting.id), isLivePaused: state.livePaused
            )
            if presentation.isLivePaused { return EmptySceneContext(key: .meeting(meeting.id), screen: .paused) }
            if presentation.isRecording { return EmptySceneContext(key: .meeting(meeting.id), screen: .recordingDraft) }
            if presentation.isSaving || presentation.isTranscribing || presentation.isQueued {
                return EmptySceneContext(key: .meeting(meeting.id), screen: .transcriptionPending)
            }
        } else if let folderID = state.folderFilter, !state.showingTrash,
                  state.search.isEmpty, state.visibleMeetings.isEmpty {
            return EmptySceneContext(key: .folder(folderID), screen: .emptyFolder)
        }
        return nil
    }

    private var effectiveDateReference: Date { websiteScreenshotDateReference ?? recordingDateReference }
    private var showsInstallUpdate: Bool { canInstallUpdate && !state.showingSettings }
    private var showsAudioImportDrop: Bool {
        guard !state.demo else { return false }
#if PISA_TESTS
        if showsAudioImportDropForTest { return true }
#endif
        return isDropTargeted
    }

    var body: some View {
        let context = emptySceneContext
        let scene = context.flatMap { state.emptyScene(for: $0.key) }
        let changeScene = { changeEmptyScene(for: context?.key) }
        HStack(spacing: PisaDesign.Spacing.none) {
            sidebar.frame(width: 270)
                .background(TabOrderRegion(order: tabOrder, role: .region(0)))
            Rectangle().fill(PisaDesign.Colors.separator).frame(width: 1)
            VStack(spacing: PisaDesign.Spacing.none) {
                topbar
                    .background(TabOrderRegion(order: tabOrder, role: .region(1)))
                Group {
                    if state.demo { screenText("ДЕМОНСТРАЦИЯ · вымышленные реплики, не настоящая запись").textStyle(PisaDesign.Typography.microMedium).foregroundStyle(Color.moss).padding(PisaDesign.Spacing.related).frame(maxWidth: .infinity).background(Color.moss.opacity(0.08)) }
                    if let meeting = state.selected {
                        MeetingView(meeting: meeting, dateReference: effectiveDateReference,
                                    emptyScene: scene, changeEmptyScene: changeScene).id(meeting.id)
                    } else if context?.screen == .emptyFolder {
                        IllustratedEmptyState(scene: scene, changeScene: changeScene) {
                            SectionHeading("В папке пока нет записей")
                                .measuredForInterfaceTest(.emptySceneHeading)
                        }
                        .padding(.horizontal, PisaDesign.Spacing.page)
                    } else {
                        welcome
                    }
                    if showsInstallUpdate {
                        footer
                            .background(TabOrderRegion(order: tabOrder, role: .region(5)))
                    }
                }
                .background(TabOrderRegion(order: tabOrder, role: .region(2)))
            }.background(Color.paper)
        }
        .overlay(alignment: .bottomTrailing) {
            if copyFeedbackVisible {
                screenText("Расшифровка скопирована")
                    .textStyle(PisaDesign.Typography.caption)
                    .measuredForInterfaceTest(.transcriptCopyFeedback)
                    .foregroundStyle(Color.moss)
                    .padding(PisaDesign.Spacing.related)
                    .background(Color.paper.opacity(0.96), in: Capsule())
                    .overlay { Capsule().strokeBorder(PisaDesign.Colors.border, lineWidth: 1).allowsHitTesting(false) }
                    .shadow(color: .black.opacity(0.14), radius: PisaDesign.Spacing.inline, y: PisaDesign.Spacing.hairline)
                    .padding(.bottom, PisaDesign.Metrics.navigationRowHeight + PisaDesign.Spacing.section)
                    .padding(.trailing, PisaDesign.Spacing.page)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .onDrop(of: state.demo ? [] : [.fileURL], isTargeted: $isDropTargeted, perform: receiveAudioDrop)
        .overlay {
            if showsAudioImportDrop { audioImportOverlay }
        }
        .background(SlimScrollbars().allowsHitTesting(false))
        .background(MainGlobalShortcuts(state: state).allowsHitTesting(false))
        .background(ClickToUnfocus())
        .background(TabOrderRegion(order: tabOrder, role: .installer))
        .environment(\.windowTabOrder, tabOrder)
        .textStyle(PisaDesign.Typography.detail)
        .foregroundStyle(Color.ink)
        .tint(Color.brandAccent)
        .focusEffectDisabled()
        .onChange(of: context?.key, initial: true) {
            guard let context else { return }
            let hour = Calendar.current.component(.hour, from: websiteScreenshotDateReference ?? .now)
            state.selectEmptyScene(for: context.key, screen: context.screen, hour: hour)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in recordingDateReference = Date() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in recordingDateReference = Date() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in recordingDateReference = Date() }
        .task(id: state.transcriptCopyFeedbackID) {
            guard state.transcriptCopyFeedbackID > 0 else { return }
            copyFeedbackVisible = true
            try? await Task.sleep(for: .seconds(2.8))
            if !Task.isCancelled { copyFeedbackVisible = false }
        }
        .sheet(item: $state.reprocessTarget) { meeting in
            ConfirmationSheet(
                title: "Расшифровать встречу заново?",
                message: "Текущий текст, исправления и разметка участников будут заменены. Аудио сохранится.",
                actionTitle: "Расшифровать заново"
            ) { state.enqueue(meeting.id, reprocess: true) }
        }
        .sheet(item: $state.renameTarget) { meeting in NameEditor(title: "Переименовать запись", initial: meeting.headingTitle) { state.rename(meeting, to: $0) } }
        .sheet(item: $state.permanentDeleteTarget) { meeting in
            ConfirmationSheet(
                title: "Удалить запись?",
                message: "Запись и её аудио будут удалены навсегда",
                actionTitle: "Удалить",
                role: .destructive
            ) { state.startDeletingPermanently(meeting) }
        }
        .sheet(item: $state.voiceMeeting, onDismiss: {
            if let voiceReturn {
                self.voiceReturn = nil
                state.voiceMeetingEvents.send(voiceReturn)
            }
        }) { request in
            VoiceManager(request: request) { oldName, newName, allMatching in
                state.voiceMeetingEvents.send(.renamed(meetingID: request.meetingID, from: oldName, to: newName,
                                                       allMatching: allMatching))
            } onReturnToSegment: { segmentID in
                voiceReturn = .returned(meetingID: request.meetingID, segmentID: segmentID)
            }
            .environmentObject(state)
            .reportInterfaceSheetFrames()
        }
        .sheet(item: $state.newFolderMeeting) { meeting in
            FolderEditor(folder: nil) { name, symbol in
                state.moveToNewFolder(meeting, name: name, symbol: symbol)
            }
        }
    }

    private func changeEmptyScene(for key: EmptyStateSceneAssignments.Key?) {
        guard let key, emptySceneContext?.key == key else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            state.changeEmptyScene(for: key)
        }
    }
    @State private var copyFeedbackVisible = false

    private var audioImportOverlay: some View {
        let surface = RoundedRectangle(cornerRadius: PisaDesign.Metrics.surfaceRadius)
        return VStack(spacing: PisaDesign.Spacing.content) {
            Image(systemName: "tray.and.arrow.down")
                .font(PisaDesign.Typography.Icon.emptyState)
                .foregroundStyle(Color.moss)
                .measuredForInterfaceTest(.audioImportOverlayIcon)
            VStack(spacing: PisaDesign.Spacing.inline) {
                screenText("Отпустите, чтобы импортировать аудио")
                    .textStyle(PisaDesign.Typography.dialogTitle)
                    .foregroundStyle(Color.ink)
                screenText("M4A, WAV, MP3 и другие записи")
                    .textStyle(PisaDesign.Typography.body)
                    .foregroundStyle(Color.mutedInk)
            }
            .multilineTextAlignment(.center)
            .measuredForInterfaceTest(.audioImportOverlayHeading)
        }
        .padding(PisaDesign.Spacing.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.paper.opacity(0.92), in: surface)
        .overlay {
            surface.strokeBorder(Color.moss, style: StrokeStyle(
                lineWidth: PisaDesign.Spacing.hairline,
                dash: [PisaDesign.Spacing.inline, PisaDesign.Spacing.compact]
            ))
        }
        .measuredForInterfaceTest(.audioImportOverlay)
        .padding(PisaDesign.Spacing.content)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func receiveAudioDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !state.demo, !providers.isEmpty else { return false }
        let pendingURLs = providers.map { provider in
            // Start the loads during the drop callback and consume them in drop order.
            AsyncStream<URL> { continuation in
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let url = item as? URL {
                        continuation.yield(url)
                    } else if let data = item as? Data,
                              let url = URL(dataRepresentation: data, relativeTo: nil) {
                        continuation.yield(url)
                    }
                    continuation.finish()
                }
            }
        }
        Task { @MainActor in
            var urls: [URL] = []
            for pending in pendingURLs {
                for await url in pending { urls.append(url) }
            }
            state.importAudioURLs(urls)
        }
        return true
    }
    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.related) {
            Spacer(minLength: PisaDesign.Spacing.none)
            UpdateInstallLink(action: installUpdate)
        }
        .textStyle(PisaDesign.Typography.footnote)
        .frame(minHeight: PisaDesign.Metrics.navigationRowHeight)
        .padding(.horizontal, PisaDesign.Spacing.page)
        .padding(.top, PisaDesign.Spacing.inline + PisaDesign.Spacing.hairline)
        .padding(.bottom, PisaDesign.Spacing.content)
    }

    private var sidebar: some View { LibrarySidebar(dateReference: effectiveDateReference) }
    private var topbar: some View {
        let panelHeight = PisaDesign.Metrics.regularHeight + 2 * PisaDesign.Spacing.inline
        return GeometryReader { geometry in
            topbarControls(compact: state.recording && geometry.size.width < 740)
        }
        .frame(height: panelHeight)
        .padding(.bottom, PisaDesign.Spacing.related)
        .measuredForInterfaceTest(.mainToolbar)
    }
    private func topbarControls(compact: Bool) -> some View {
        let spacing = compact ? PisaDesign.Spacing.inline : PisaDesign.Spacing.related
        return HStack(spacing: spacing) {
            HStack(spacing: PisaDesign.Spacing.none) {
                Group {
                    if state.recording, let started = state.recordingStarted {
                        RecordingIndicator(monitor: state.recordingMonitor, started: started)
                            .measuredForInterfaceTest(.mainToolbarLeading)
                    } else {
                        HStack(spacing: PisaDesign.Spacing.inline) {
                            BrandMark.headerIcon(size: 24)
                            BrandMoodView(isTranscribing: state.processingID != nil || state.hasQueuedTranscriptions)
                        }
                        .measuredForInterfaceTest(.mainToolbarLeading)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .leading)
                .layoutPriority(1)

                Spacer(minLength: PisaDesign.Spacing.none)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(TitleBarZoom().allowsHitTesting(false))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            HStack(spacing: spacing) {
                Button { state.openSettings() } label: {
                    Image(systemName: "gearshape").textStyle(PisaDesign.Typography.detailMedium)
                }.actionButton().screenHelp("Настройки · ⌘,").accessibilityLabel("Настройки")
                Button { state.importAudio() } label: {
                    screenLabel("Импорт", systemImage: "tray.and.arrow.down")
                }.actionButton().disabled(state.demo)
                    .screenHelp("Импортировать аудио").accessibilityLabel("Импортировать аудио")
                Button { state.toggleManualRecording() } label: {
                    screenLabel(state.starting ? (state.recordingStarted == nil ? "Подготовка…" : "Сохраняю…") : state.recording ? "Остановить запись" : "Начать запись", systemImage: state.recording ? "stop.fill" : "record.circle")
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }.actionButton(.recording)
                    .disabled(!state.canToggleManualRecording)
            }
            .controlSize(.large)
            .fixedSize(horizontal: true, vertical: false)
            .measuredForInterfaceTest(.mainToolbarActions)
        }
        .padding(.horizontal, compact ? PisaDesign.Spacing.section : PisaDesign.Spacing.page)
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.none) {
            Spacer()
            VStack(spacing: PisaDesign.Spacing.none) {
                AnimatedBrandMark(size: 76)
                    .accessibilityHidden(true)
                    .padding(.bottom, PisaDesign.Spacing.section)
                screenText("Вы разговариваете.\nPisa записывает.")
                    .textStyle(PisaDesign.Typography.hero)
                    .measuredForInterfaceTest(.welcomeTitle)
                screenText("Записывайте встречи и находите нужное в расшифровке.\nАудио и распознавание — на вашем Mac.")
                    .textStyle(PisaDesign.Typography.secondary)
                    .foregroundStyle(Color.mutedInk)
                    .measuredForInterfaceTest(.welcomeDescription)
                    .padding(.top, PisaDesign.Spacing.content)
                screenButton("Настроить") { state.openSettings() }
                    .actionButton(.primary)
                    .measuredForInterfaceTest(.welcomeAction)
                    .padding(.top, PisaDesign.Spacing.section)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .measuredForInterfaceTest(.welcomeContent)
            Spacer()
            HStack(alignment: .top, spacing: PisaDesign.Spacing.section) {
                feature("lock", "Локальное распознавание", "Расшифровывайте аудио на своём Mac")
                feature("doc.text", "Экспорт расшифровок", "Сохраняйте Markdown в папку на Mac, в Dropbox или в Obsidian")
                feature("link", "Работа через MCP", "Получайте от ИИ‑ассистента итоги встреч и список задач")
            }.padding(.bottom, PisaDesign.Spacing.page)
        }.padding(.horizontal, PisaDesign.Spacing.page).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func feature(_ icon: String, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
            Image(systemName: icon).font(PisaDesign.Typography.Icon.medium).foregroundStyle(Color.moss)
            SectionHeading(title, subtitle: detail, style: .feature)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct UpdateInstallLink: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                screenText("Установить обновление")
                    .measuredForInterfaceTest(.updateFooterLink)
            } icon: {
                Image(systemName: "tray.and.arrow.down")
                    .imageScale(.small)
                    .accessibilityHidden(true)
                    .measuredForInterfaceTest(.updateFooterIcon)
            }
            .foregroundStyle(Color.moss)
            .contentShape(Rectangle())
        }
        .textStyle(PisaDesign.Typography.footnote)
        .shapeAwarePlainButton()
    }
}

struct TitleBarZoom: NSViewRepresentable {
    var titleBarOnly = false

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.titleBarOnly = titleBarOnly
        return view
    }

    func updateNSView(_ nsView: Observer, context: Context) {
        nsView.titleBarOnly = titleBarOnly
    }

    final class Observer: NSView {
        var titleBarOnly = false
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }

            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, let window, event.window === window,
                      event.clickCount == 2, window.attachedSheet == nil,
                      !window.styleMask.contains(.fullScreen),
                      !isHiddenOrHasHiddenAncestor else { return event }

                let location = event.locationInWindow
                let inTitleBar = location.y >= window.contentLayoutRect.maxY
                let inObserverBounds = !titleBarOnly && !bounds.isEmpty && bounds.contains(convert(location, from: nil))
                guard inTitleBar || inObserverBounds else { return event }

                // Let the traffic lights handle their own clicks inside the title bar.
                let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
                guard !buttons.contains(where: { type in
                    guard let button = window.standardWindowButton(type), !button.isHidden else { return false }
                    return button.bounds.contains(button.convert(location, from: nil))
                }) else { return event }

                // Never swallow double-clicks over AppKit controls or selectable/editable text views.
                let hitPoint = window.contentView?.superview.map { $0.convert(location, from: nil) } ?? location
                var hit = window.contentView?.hitTest(hitPoint)
                while let view = hit {
                    if view is NSControl || view is NSTextView { return event }
                    hit = view.superview
                }

                window.zoom(nil)
                return nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

struct MeetingView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appTextScale) private var textScale
    @Environment(\.websiteScreenshotParticipantOrder) private var websiteScreenshotParticipantOrder
    @Environment(\.windowTabOrder) private var tabOrder
    let meeting: Meeting
    let dateReference: Date
    var emptyScene: EmptyStateScene? = nil
    var changeEmptyScene: () -> Void = {}
    @State private var editing: TranscriptSegment?
    @State private var voiceAfterEditing: VoiceMeetingRequest?
    @State private var returnedVoiceSegment: UUID?
    @State private var reviewingTerms = false
    @State private var termCandidates = TermReview.CandidateList()
    @State private var title = ""
    @State private var confirmDeleteAudio = false
    @State private var transcriptSearch = ""
    @State private var hasEditedTranscriptSearch = false
    @State private var transcriptMatches = TranscriptSearchNavigation(segments: [], query: "")
    @State private var transcriptMatchIndex: Int?
    @State private var transcriptMatchesOnly = false
    @State private var transcriptScrollTrigger = 0
    @State private var immediateTranscriptScroll = false
    @State private var selectedSpeaker: String?
    @State private var showsSavedAudio = false
    @State private var playbackSync = TranscriptPlaybackSync([])
    @State private var audioPlaybackRequest: SavedAudioPlayer.Request?
    @State private var activePlaybackSegmentID: UUID?
    @State private var isPlayingSavedAudio = false
    @State private var followsPlayback = true
    @State private var followRequest = 0
    @State private var showsMeetingDetails = false
    @State private var showsDetailsKeyboardFocus = false
    private enum RecordingContentTab: Equatable {
        case notes
        case draft
    }

    private enum ReadyContentTab: Equatable {
        case transcript
        case notes
    }

    @State private var titleFocused = false
    @State private var transcriptSearchFocused = false
    @State private var recordingTab: RecordingContentTab = .notes
    @State private var readyTab: ReadyContentTab = .transcript
    @State private var isEditingNotes = false
    @State private var notesDraft = ""
    @State private var notesEditorFocused = false
    @State private var notesInsertTimecodeRequest: NotesEditorInsertRequest?
    @State private var currentAudioPlaybackTime: TimeInterval = 0
    @State private var pendingNoteJumpSegmentID: UUID?
    @State private var highlightedNoteSegmentIDs: Set<UUID> = []
    @State private var transcriptReadyWhileEditingNotes = false
    @State private var showsNotesSearch = false
    @State private var savedNotesScrollLine: [UUID: Int] = [:]
    // Keep at least this much space for the transcript and the gap beside it.
    private static let transcriptWidthWithDetails: CGFloat = 529
    private static let detailsColumnWidth: CGFloat = 244
    private static let detailsPopoverBaseWidth: CGFloat = 256

    static func detailsColumnWidth(for textScale: CGFloat) -> CGFloat {
        detailsColumnWidth * max(1, textScale)
    }

    static func detailsPopoverWidth(for textScale: CGFloat) -> CGFloat {
        detailsPopoverBaseWidth * max(1, textScale)
    }
    private struct FollowTarget: Equatable {
        let segmentID: UUID
        let request: Int
    }
    private var followTarget: FollowTarget? {
        guard followsPlayback, let activePlaybackSegmentID else { return nil }
        return FollowTarget(segmentID: activePlaybackSegmentID, request: followRequest)
    }
    private var presentation: MeetingPresentation {
        MeetingPresentation(meeting: meeting, recordingID: state.recordingMeetingID,
                            savingID: state.savingMeetingID, processingID: state.processingID,
                            isQueued: state.isQueued(meeting.id), isLivePaused: state.livePaused)
    }
    private var isRecording: Bool { presentation.isRecording }
    private var isSaving: Bool { presentation.isSaving }
    private var isQueued: Bool { presentation.isQueued }
    private var isTranscribing: Bool { presentation.isTranscribing }
    private var isLivePaused: Bool { presentation.isLivePaused }
    private var isStoppingProcessing: Bool { state.processingID == meeting.id && state.isStoppingProcessing }
    private var canStartLiveTranscription: Bool { isRecording && state.canStartLiveTranscription }
    private var showsTranscriptTools: Bool { presentation.showsTranscriptTools }
    private var showsAutomaticPlayer: Bool { presentation.showsAutomaticPlayer }
    private var showsTranscriptStatus: Bool { presentation.showsTranscriptStatus }
    private var hasNotes: Bool { MeetingNotes.hasContent(meeting.notes) }
    private var showsNotesTabs: Bool { !isRecording && !isSaving && (hasNotes || isEditingNotes) }
    private var canEditMeetingNotes: Bool {
        !state.demo && !isRecording && !isSaving && !state.purgingMeetingIDs.contains(meeting.id)
    }
    private var recordingNotesBinding: Binding<String> {
        Binding(
            get: { meeting.notes },
            set: { state.stageRecordingNotes($0, for: meeting) }
        )
    }
    private var finishesRecording: Bool {
        !state.isReprocessing && (meeting.liveCommittedUntil != nil || meeting.source == state.source)
    }
    private var transcriptQuery: String {
        let allowsNotesSearch = showsNotesTabs && readyTab == .notes
        return (showsTranscriptTools || allowsNotesSearch)
            ? transcriptSearch.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }
    private var isFilteringSpeakers: Bool { showsTranscriptTools && selectedSpeaker != nil }
    private var missingSpeakerFilter: String? {
        guard state.voiceMeeting?.meetingID != meeting.id, let selectedSpeaker,
              !meeting.participantNames.contains(selectedSpeaker) else { return nil }
        return selectedSpeaker
    }
    private var transcriptSearchInput: Binding<String> {
        Binding(get: { transcriptSearch }, set: { value in
            guard value != transcriptSearch else { return }
            hasEditedTranscriptSearch = true
            returnedVoiceSegment = nil
            transcriptSearch = value
        })
    }
    private struct TranscriptSearchScope: Equatable {
        let query: String
        let segments: [TranscriptSegment]
    }
    private var activeTranscriptMatch: UUID? {
        guard let index = transcriptMatchIndex, transcriptMatches.segmentIDs.indices.contains(index) else { return nil }
        return transcriptMatches.segmentIDs[index]
    }
    private func updateTranscriptMatches(_ scope: TranscriptSearchScope, preservingActiveMatch: Bool) {
        let previous = preservingActiveMatch ? activeTranscriptMatch : nil
        let matches = TranscriptSearchNavigation(segments: scope.segments, query: scope.query)
        transcriptMatches = matches
        transcriptMatchIndex = previous.flatMap { matches.segmentIDs.firstIndex(of: $0) } ?? matches.nextIndex(after: nil)
        requestTranscriptSearchScroll()
    }
    private func requestTranscriptSearchScroll(explicit: Bool = false) {
        if explicit { returnedVoiceSegment = nil }
        guard returnedVoiceSegment == nil else { return }
        transcriptScrollTrigger &+= 1
    }
    private func moveTranscriptMatch(forward: Bool) {
        guard !transcriptQuery.isEmpty else { return }
        let next = forward ? transcriptMatches.nextIndex(after: transcriptMatchIndex)
                           : transcriptMatches.previousIndex(before: transcriptMatchIndex)
        guard let next else { return }
        transcriptMatchIndex = next
        requestTranscriptSearchScroll(explicit: true)
    }
    private func handleTranscriptSearchCommand(_ command: Selector) -> Bool {
        guard !transcriptQuery.isEmpty else { return false }
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            moveTranscriptMatch(forward: NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
             #selector(NSResponder.insertLineBreak(_:)):
            moveTranscriptMatch(forward: false)
        default:
            return false
        }
        return true
    }
    private var titleInput: Binding<String> {
        Binding(get: { title }, set: { value in
            title = value
            state.stageRecordingTitle(value, for: meeting)
        })
    }
    private var termReviewInput: TermReview.ReviewInput? {
        guard !reviewingTerms, state.canReviewTerms(meeting) else { return nil }
        return TermReview.ReviewInput(segments: meeting.segments, vocabulary: state.preferences.vocabulary)
    }
    var body: some View {
        let hasAudio = presentation.allowsSavedAudio && state.hasAudio(meeting)
        let audioSources = presentation.allowsSavedAudio && !state.demo && (showsAutomaticPlayer || hasAudio)
            ? state.playbackSources(for: meeting) : []
        let termReviewInput = self.termReviewInput
        let canToggleAudio = !showsAutomaticPlayer && !audioSources.isEmpty
        let visibleAudioSources = showsAutomaticPlayer || (canToggleAudio && showsSavedAudio) ? audioSources : []
        meetingBody(
            hasAudio: hasAudio,
            canToggleAudio: canToggleAudio,
            visibleAudioSources: visibleAudioSources,
            canPlaySegments: !audioSources.isEmpty
        )
        .onAppear {
            if showsTranscriptTools {
                let preferNotesFromSearch = state.transcriptSearchRequest?.meetingID == meeting.id &&
                    state.transcriptSearchRequest?.preferNotesTab == true
                readyTab = (preferNotesFromSearch && hasNotes) ? .notes : .transcript
            } else if hasNotes && state.sourceReveal?.meetingID != meeting.id {
                readyTab = .notes
            }
        }
        .onChange(of: canToggleAudio) { _, enabled in
            if !enabled { showsSavedAudio = false }
        }
        .onChange(of: meeting.segments, initial: true) { _, segments in
            playbackSync = TranscriptPlaybackSync(segments)
        }
        .onChange(of: showsTranscriptTools) { _, visible in
            if visible {
                if isEditingNotes {
                    transcriptReadyWhileEditingNotes = true
                } else {
                    readyTab = .transcript
                    transcriptReadyWhileEditingNotes = false
                }
            } else {
                transcriptReadyWhileEditingNotes = false
                returnedVoiceSegment = nil
                selectedSpeaker = nil
                showsMeetingDetails = false
                pendingNoteJumpSegmentID = nil
                if readyTab != .notes {
                    transcriptSearch = ""
                    showsNotesSearch = false
                    if isEditingNotes {
                        commitNotesEditing()
                    } else {
                        isEditingNotes = false
                        notesEditorFocused = false
                    }
                }
            }
        }
        .onChange(of: readyTab) { _, tab in
            if tab == .transcript {
                transcriptReadyWhileEditingNotes = false
            }
        }
        .onChange(of: meeting.id) { oldID, _ in
            if isEditingNotes, let previous = state.meetings.first(where: { $0.id == oldID }) {
                state.updateNotes(notesDraft, for: previous)
            }
            isEditingNotes = false
            notesEditorFocused = false
            showsNotesSearch = false
            transcriptReadyWhileEditingNotes = false
            highlightedNoteSegmentIDs = []
            let targetHasNotes = MeetingNotes.hasContent(meeting.notes)
            let preferNotesFromSearch = state.transcriptSearchRequest?.meetingID == meeting.id &&
                state.transcriptSearchRequest?.preferNotesTab == true
            readyTab = ((!showsTranscriptTools && targetHasNotes) || (preferNotesFromSearch && targetHasNotes)) ? .notes : .transcript
            recordingTab = .notes
            notesDraft = meeting.notes
            pendingNoteJumpSegmentID = nil
            currentAudioPlaybackTime = 0
        }
        .onChange(of: state.reprocessTarget?.id) { _, targetID in
            if targetID == meeting.id, isEditingNotes {
                commitNotesEditing()
            }
        }
        .onChange(of: isRecording) { wasRecording, nowRecording in
            if !wasRecording && nowRecording {
                recordingTab = .notes
                highlightedNoteSegmentIDs = []
                transcriptReadyWhileEditingNotes = false
            } else if wasRecording && !nowRecording {
                notesEditorFocused = false
                if !showsTranscriptTools && MeetingNotes.hasContent(meeting.notes) {
                    readyTab = .notes
                } else if showsTranscriptTools {
                    readyTab = .transcript
                }
            }
        }
        .onChange(of: meeting.notes, initial: true) { _, value in
            if !isEditingNotes { notesDraft = value }
        }
        .onChange(of: state.sourceReveal, initial: true) { _, reveal in
            guard let reveal, reveal.meetingID == meeting.id else { return }
            if isEditingNotes {
                guard state.updateNotes(notesDraft, for: meeting) else { return }
                isEditingNotes = false
                notesEditorFocused = false
            }
            readyTab = .transcript
        }
        .onChange(of: state.focusTranscriptSearchTrigger) { _, _ in
            guard NSApp.keyWindow?.attachedSheet == nil, !isRecording, !isSaving else { return }
            let hasSearchableNotes = MeetingNotes.hasContent(meeting.notes) || MeetingNotes.hasContent(notesDraft)
            let shouldSearchNotes = (showsNotesTabs && readyTab == .notes)
                || ((!showsTranscriptTools || meeting.segments.isEmpty) && hasSearchableNotes)
            if shouldSearchNotes {
                if isEditingNotes {
                    commitNotesEditing()
                    guard !isEditingNotes else { return }
                }
                guard MeetingNotes.hasContent(meeting.notes) || MeetingNotes.hasContent(notesDraft) else { return }
                readyTab = .notes
                showsNotesSearch = true
                DispatchQueue.main.async {
                    transcriptSearchFocused = true
                    DispatchQueue.main.async {
                        (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
                    }
                }
                return
            }
            guard showsTranscriptTools, !meeting.segments.isEmpty else { return }
            transcriptSearchFocused = true
            DispatchQueue.main.async {
                (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
            }
        }
        .onDisappear {
            if isEditingNotes {
                state.updateNotes(notesDraft, for: meeting)
            }
        }
        .onChange(of: state.savedAudioPlaybackTrigger) { _, _ in
            guard !audioSources.isEmpty, !state.recording, !state.starting else { return }
            if !showsAutomaticPlayer { showsSavedAudio = true }
            audioPlaybackRequest = audioPlaybackRequest == nil ? .toggle : nil
        }
        .onChange(of: missingSpeakerFilter) { _, missing in
            if missing != nil { selectedSpeaker = nil }
        }
        .onChange(of: transcriptSearch) { oldValue, newValue in
            if !oldValue.isEmpty && newValue.isEmpty && showsNotesSearch && !transcriptSearchFocused {
                showsNotesSearch = false
            }
        }
        .onChange(of: transcriptSearchFocused) { wasFocused, isFocused in
            if wasFocused && !isFocused && transcriptSearch.isEmpty && showsNotesSearch {
                showsNotesSearch = false
            }
        }
        .onReceive(state.voiceMeetingEvents, perform: handleVoiceMeetingEvent)
        .onExitCommand {
            showsMeetingDetails = false
            titleFocused = false
            transcriptSearchFocused = false
            if readyTab == .notes && showsNotesSearch && transcriptSearch.isEmpty {
                showsNotesSearch = false
            }
            if isEditingNotes {
                commitNotesEditing()
            } else {
                notesEditorFocused = false
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
        }
        .background(
            MeetingNotesShortcutMonitor(
                isEnabled: (isRecording && recordingTab == .notes)
                    || (showsNotesTabs && readyTab == .notes && isEditingNotes),
                onInsertTimecode: {
                    if isRecording {
                        insertRecordingTimecode()
                    } else if presentation.allowsSavedAudio {
                        insertReadyTimecode()
                    }
                }
            )
            .allowsHitTesting(false)
        )
        .sheet(isPresented: $confirmDeleteAudio) {
            ConfirmationSheet(
                title: "Удалить аудио этой встречи?",
                message: "Аудио удалится навсегда. Текст и сохранённые голосовые признаки останутся. Прослушать запись или расшифровать её заново будет нельзя.",
                actionTitle: "Удалить аудио",
                role: .destructive
            ) { state.startDeletingAudio(meeting) }
        }
        .sheet(item: $editing, onDismiss: {
            guard let request = voiceAfterEditing else { return }
            voiceAfterEditing = nil
            state.voiceMeeting = request
        }) { segment in
            SegmentEditor(segment: segment, meeting: meeting) { text in
                state.editSegmentText(text, from: segment, meetingID: meeting.id)
            } onRename: {
                voiceAfterEditing = VoiceMeetingRequest(meetingID: meeting.id, target: .segment(segment.id),
                                                       origin: .segmentEditor)
                editing = nil
            }
            .reportInterfaceSheetFrames()
        }
        .onChange(of: termReviewInput, initial: true) { _, input in
            if let input { termCandidates.prepare(input) }
        }
        .sheet(isPresented: $reviewingTerms) {
            TermReview(meeting: meeting, candidateList: termCandidates).environmentObject(state)
        }
    }

    private func meetingBody(
        hasAudio: Bool,
        canToggleAudio: Bool,
        visibleAudioSources: [RecordingAudioSource],
        canPlaySegments: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.none) {
            HStack(spacing: textScale > 1 ? PisaDesign.Spacing.compact : PisaDesign.Spacing.related) {
                // Keep the same row height when the audio toggle is absent.
                screenText(meetingDateLabel(meeting.date, now: dateReference))
                    .padding(.vertical, PisaDesign.Spacing.compact)
                screenText("·")
                screenText(meeting.source)
                if presentation.allowsSavedAudio {
                    screenText("·")
                    screenText(timecode(meeting.duration)).monospacedDigit()
                    screenText("·")
                    audioStatus(hasAudio: hasAudio, canToggleAudio: canToggleAudio)
                }
                if !isRecording && !isSaving && !showsTranscriptTools && !hasNotes && !isEditingNotes && !state.demo && meeting.deletedAt == nil {
                    screenText("·")
                    Button {
                        startNotesEditing()
                    } label: {
                        Label {
                            screenText("Добавить заметку")
                        } icon: {
                            Image(systemName: "square.and.pencil")
                                .textStyle(PisaDesign.Typography.footnote)
                        }
                        .padding(.vertical, PisaDesign.Spacing.compact)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(AccentIconStyle())
                    .controlKeyboardFocus()
                    .fixedSize()
                    .measuredForInterfaceTest(.metaAddMeetingNoteButton)
                }
                Spacer(minLength: PisaDesign.Spacing.none)
                if state.demo { screenButton("Закрыть пример") { state.showDemo() }.actionButton(size: .small) }
            }
            .lineLimit(1)
            .textStyle(PisaDesign.Typography.detail)
            .foregroundStyle(Color.mutedInk)
            .measuredForInterfaceTest(.meetingMetadata)
            .padding(.bottom, PisaDesign.Spacing.related)
            SingleLineTextField(
                title: "Название встречи",
                text: titleInput,
                fontStyle: PisaDesign.Typography.pageTitle,
                isFocused: $titleFocused,
                onSubmit: { saveTitle(resetIfEmpty: true); titleFocused = false }
            )
            .layoutPriority(1)
            .disabled(!state.canRename(meeting))
            .onChange(of: titleFocused) { _, focused in if !focused { saveTitle() } }
            .onAppear { title = meeting.headingTitle }
            .onChange(of: meeting.headingTitle) { old, value in
                if !titleFocused || title == old { title = value }
            }
            .onDisappear { if title != meeting.headingTitle { state.rename(meeting, to: title) } }
            .measuredForInterfaceTest(.meetingTitle)
            GeometryReader { geometry in
                let detailsWidth = Self.detailsColumnWidth(for: textScale)
                let showsColumn = showsTranscriptTools && geometry.size.width >= Self.transcriptWidthWithDetails + detailsWidth
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.none) {
                    if showsTranscriptTools && !visibleAudioSources.isEmpty {
                        savedAudioPlayer(sources: visibleAudioSources, isInline: true)
                            .padding(.bottom, PisaDesign.Spacing.related)
                    }
                    HStack(alignment: .top, spacing: PisaDesign.Spacing.section) {
                        transcriptColumn(showsDetailsButton: !showsColumn, audioSources: visibleAudioSources,
                                         hasAudio: hasAudio, canPlaySegments: canPlaySegments,
                                         availableHeight: geometry.size.height)
                        if showsColumn {
                            ScrollView(.vertical, showsIndicators: false) {
                                meetingDetails(buttonSize: .regular)
                                    .padding(.leading, PisaDesign.Spacing.content)
                                    .padding(.bottom, PisaDesign.Spacing.related)
                            }
                            .scrollIndicators(.never)
                            .scrollEdgeFade(.paper, topElement: .detailsTopFade, bottomElement: .detailsBottomFade)
                            .measuredForInterfaceTest(.detailsScroll)
                            .frame(width: detailsWidth)
                            .background(TabOrderRegion(order: tabOrder, role: .region(4)))
                            .overlay(alignment: .leading) {
                                Rectangle().fill(PisaDesign.Colors.separator).frame(width: 1)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .measuredForInterfaceTest(.meetingContent)
                .onChange(of: showsColumn) { _, visible in
                    if visible { showsMeetingDetails = false }
                }
            }
            .background(TabOrderRegion(order: tabOrder, role: .region(3)))
            .padding(.top, !isRecording && showsTranscriptStatus ? PisaDesign.Spacing.inline : PisaDesign.Spacing.content)
        }
        .padding(.top, PisaDesign.Spacing.related)
        .padding(.horizontal, PisaDesign.Spacing.page)
        .background(SlimScrollbars().allowsHitTesting(false))
    }

    @ViewBuilder
    private func audioStatus(hasAudio: Bool, canToggleAudio: Bool) -> some View {
        if canToggleAudio {
            Button(action: toggleSavedAudio) {
                HStack(spacing: PisaDesign.Spacing.compact) {
                    screenLabel("Аудио сохранено", systemImage: "waveform")
                        .measuredForInterfaceTest(.audioToggleLabel)
                    Image(systemName: showsSavedAudio ? "chevron.up" : "chevron.down")
                        .textStyle(PisaDesign.Typography.footnoteMedium)
                        .offset(y: 1.5 * textScale)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, PisaDesign.Spacing.compact)
                .contentShape(Rectangle())
            }
            .buttonStyle(AccentIconStyle())
            .onKeyPress(.space) {
                toggleSavedAudio()
                return .handled
            }
            .controlKeyboardFocus()
            .fixedSize()
            .accessibilityValue(showsSavedAudio ? "Плеер открыт" : "Плеер закрыт")
            .measuredForInterfaceTest(.audioToggle)
            .screenHelp(showsSavedAudio ? "Свернуть плеер" : "Показать плеер")
        } else {
            screenLabel(hasAudio ? "Аудио сохранено" : "Без аудио", systemImage: "waveform")
                .fixedSize()
        }
    }

    private func toggleSavedAudio() {
        showsSavedAudio.toggle()
        if !showsSavedAudio { audioPlaybackRequest = nil }
    }

    private var savedAudioTranscriptionTitle: String {
        switch state.modelSetup.phase {
        case .checking: return "Проверяем модели…"
        case .downloading: return "Загружаем модели…"
        case .available, .failed: return "Добавить модель"
        case .ready:
            return meeting.status == .failed || meeting.liveCommittedUntil != nil ? "Продолжить расшифровку" : "Расшифровать"
        }
    }

    private func savedAudioPlayer(sources: [RecordingAudioSource], isInline: Bool = false) -> some View {
        SavedAudioPlayer(meetingID: meeting.id, sources: sources, isInline: isInline,
                         transcript: playbackSync,
                         searchMatches: transcriptQuery.isEmpty ? [] : Set(transcriptMatches.segmentIDs),
                         request: $audioPlaybackRequest, activeSegmentID: $activePlaybackSegmentID,
                         isPlaying: $isPlayingSavedAudio, followsTranscript: $followsPlayback,
                         resumeFollowing: resumeFollowingPlayback,
                         currentTime: $currentAudioPlaybackTime)
            .measuredForInterfaceTest(.savedAudioPlayer)
    }

    private func resumeFollowingPlayback() {
        followsPlayback = true
        followRequest &+= 1
    }

    private func playFromTranscript(_ segment: TranscriptSegment) {
        resumeFollowingPlayback()
        showsSavedAudio = true
        audioPlaybackRequest = .segment(id: segment.id, time: segment.start)
    }

    private static func recordingNotesEstimatedLineCount(_ notes: String) -> Int {
        guard MeetingNotes.hasContent(notes) else { return 0 }
        let lines = MeetingNotes.normalizedLineBreaks(notes)
            .split(separator: "\n", omittingEmptySubsequences: false)
        return lines.reduce(0) { sum, line in
            sum + max(1, Int(ceil(Double(line.count) / 56.0)))
        }
    }

    private func transcriptColumn(showsDetailsButton: Bool, audioSources: [RecordingAudioSource],
                                  hasAudio: Bool, canPlaySegments: Bool,
                                  availableHeight: CGFloat) -> some View {
        let interruptedProgress = hasAudio && !isQueued ? meeting.interruptedTranscriptionProgress : nil
        let query = transcriptQuery
        let activeMatch = query.isEmpty ? nil : activeTranscriptMatch
        let speakerSegments = isFilteringSpeakers
            ? SpeakerTalkTime.filter(meeting.segments, selectedSpeaker: selectedSpeaker) : meeting.segments
        let searchScope = TranscriptSearchScope(query: query, segments: query.isEmpty ? [] : speakerSegments)
        let segments: [TranscriptSegment]
        if transcriptMatchesOnly && !query.isEmpty {
            let matchingIDs = Set(transcriptMatches.segmentIDs)
            segments = speakerSegments.filter { matchingIDs.contains($0.id) }
        } else {
            segments = speakerSegments
        }
        return VStack(alignment: .leading, spacing: PisaDesign.Spacing.none) {
            if isRecording {
                recordingToolbar
                    .padding(.bottom, PisaDesign.Spacing.related)
                Rectangle()
                    .fill(PisaDesign.Colors.separator)
                    .frame(height: 1)
                    .accessibilityHidden(true)
                    .measuredForInterfaceTest(.recordingHeaderSeparator)
                if recordingTab == .notes {
                    let chromeHeight = PisaDesign.Metrics.regularHeight + 2 * PisaDesign.Spacing.related + PisaDesign.Spacing.section + 1
                    let bodyHeight = max(0, availableHeight - chromeHeight)
                    let isCompactRecordingStatusCard = Self.recordingNotesEstimatedLineCount(meeting.notes) >= 4
                    let expandedCardHeight = min(220, max(164, bodyHeight * 0.44))
                    VStack(spacing: PisaDesign.Spacing.related) {
                        NotesTextEditor(
                            text: recordingNotesBinding,
                            placeholder: "Запишите мысль — момент встречи привяжется сам",
                            isFocused: $notesEditorFocused,
                            pendingInsertion: $notesInsertTimecodeRequest,
                            externalInsertionRevision: state.externalNoteInsertionRevision,
                            autoAnchors: meeting.noteAnchors,
                            showsAnchorGutter: true,
                            recordingStarted: state.recordingStarted ?? meeting.date,
                            onInsertTimecodeShortcut: insertRecordingTimecode,
                            onEscape: resignNotesEditorFocus
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
                        .background(TabOrderRegion(order: tabOrder, role: .tabExitsTextEditor))
                        .measuredForInterfaceTest(.meetingNotesEditor)

                        RecordingLiveStatusCard(
                            monitor: state.recordingMonitor,
                            started: state.recordingStarted ?? meeting.date,
                            presentation: presentation,
                            isCompact: isCompactRecordingStatusCard,
                            expandedHeight: expandedCardHeight
                        )
                        .measuredForInterfaceTest(.recordingStatusCard)
                    }
                    .padding(.top, PisaDesign.Spacing.related)
                    .padding(.bottom, PisaDesign.Spacing.section)
                } else {
                    if showsTranscriptStatus {
                        transcriptStatus(hasAudio: hasAudio, interruptedProgress: interruptedProgress)
                            .measuredForInterfaceTest(.meetingStatus)
                            .padding(.top, PisaDesign.Spacing.related)
                            .padding(.bottom, PisaDesign.Spacing.related)
                    }
                    transcriptContent(segments: segments, query: query, activeMatch: activeMatch,
                                      audioSources: audioSources, hasAudio: hasAudio, canPlaySegments: canPlaySegments,
                                      interruptedProgress: interruptedProgress)
                }
            } else {
                if showsTranscriptTools {
                    transcriptTools(showsDetailsButton: showsDetailsButton)
                } else {
                    if showsTranscriptStatus {
                        transcriptStatus(hasAudio: hasAudio, interruptedProgress: interruptedProgress)
                            .measuredForInterfaceTest(.meetingStatus)
                            .padding(.bottom, PisaDesign.Spacing.related)
                    }
                    if !showsAutomaticPlayer && !audioSources.isEmpty {
                        savedAudioPlayer(sources: audioSources, isInline: true)
                            .padding(.bottom, PisaDesign.Spacing.related)
                    }
                }
                if showsAutomaticPlayer && !audioSources.isEmpty {
                    savedAudioPlayer(sources: audioSources)
                }
                if !showsTranscriptTools && showsNotesTabs {
                    HStack(spacing: PisaDesign.Spacing.inline) {
                        notesTabToolbarContent(showsDetailsButton: false)
                    }
                    .padding(.top, showsAutomaticPlayer && !audioSources.isEmpty ? PisaDesign.Spacing.related : PisaDesign.Spacing.none)
                    .padding(.bottom, PisaDesign.Spacing.inline)
                }
                if showsNotesTabs && readyTab == .notes {
                    if isEditingNotes {
                        NotesTextEditor(
                            text: $notesDraft,
                            placeholder: "Короткие тезисы и решения по ходу встречи",
                            isFocused: $notesEditorFocused,
                            pendingInsertion: $notesInsertTimecodeRequest,
                            onInsertTimecodeShortcut: insertReadyTimecode,
                            onEscape: commitNotesEditing
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
                        .background(TabOrderRegion(order: tabOrder, role: .tabExitsTextEditor))
                        .measuredForInterfaceTest(.meetingNotesEditor)
                        .padding(.bottom, PisaDesign.Spacing.section)
                    } else {
                        NotesReaderView(
                            notes: meeting.notes,
                            anchors: meeting.noteAnchors,
                            searchQuery: query,
                            savedScrollLine: savedNotesScrollLine[meeting.id],
                            onJump: { seconds, lineIndex in
                                jumpToNoteTimecode(seconds, fromLine: lineIndex)
                            },
                            onJumpAnchor: { anchor, lineIndex in
                                jumpToNoteAnchor(anchor, fromLine: lineIndex)
                            }
                        )
                    }
                } else {
                    transcriptContent(segments: segments, query: query, activeMatch: activeMatch,
                                      audioSources: audioSources, hasAudio: hasAudio, canPlaySegments: canPlaySegments,
                                      interruptedProgress: interruptedProgress)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: state.transcriptSearchRequest, initial: true) { _, request in
            guard let request, request.meetingID == meeting.id, !hasEditedTranscriptSearch else { return }
            returnedVoiceSegment = nil
            if request.preferNotesTab && MeetingNotes.hasContent(meeting.notes) {
                if isEditingNotes {
                    commitNotesEditing()
                }
                if !isEditingNotes {
                    readyTab = .notes
                    showsNotesSearch = true
                }
            } else if showsTranscriptTools {
                if isEditingNotes {
                    commitNotesEditing()
                }
                if !isEditingNotes {
                    readyTab = .transcript
                }
            }
            if transcriptSearch == request.query {
                transcriptMatchIndex = transcriptMatches.nextIndex(after: nil)
                requestTranscriptSearchScroll()
            } else {
                transcriptSearch = request.query
            }
        }
        .onChange(of: searchScope, initial: true) { previous, scope in
            updateTranscriptMatches(scope, preservingActiveMatch: previous.query == scope.query)
        }
    }

    private func transcriptContent(
        segments: [TranscriptSegment],
        query: String,
        activeMatch: UUID?,
        audioSources: [RecordingAudioSource],
        hasAudio: Bool,
        canPlaySegments: Bool,
        interruptedProgress: Meeting.InterruptedTranscriptionProgress?
    ) -> some View {
        ZStack {
            if meeting.segments.isEmpty {
                if isRecording || isSaving || isTranscribing || isQueued {
                    IllustratedEmptyState(scene: emptyScene, changeScene: changeEmptyScene) {
                        SectionHeading(isRecording && (isTranscribing || isLivePaused) ? "Здесь появится черновик" : "Здесь появится расшифровка")
                            .measuredForInterfaceTest(.emptySceneHeading)
                        if canStartLiveTranscription && !showsTranscriptStatus {
                            liveTranscriptionButton.controlSize(.large)
                        }
                    }
                    .transition(.opacity)
                } else {
                    VStack(spacing: PisaDesign.Spacing.section) {
                        Spacer()
                        if audioSources.isEmpty {
                            Image(systemName: meeting.status == .failed ? "exclamationmark.waveform" : "waveform")
                                .font(PisaDesign.Typography.Icon.emptyState).foregroundStyle(Color.moss)
                        }
                        SectionHeading(meeting.status == .failed ? (hasAudio ? "Обработка не завершена" : "Запись не началась") : "Аудио сохранено", style: .dialog)
                        if let error = meeting.error {
                            SupportingText(
                                error == "The user declined TCCs for application, window, display capture" ? CapturePermission.systemAudio.localizedDescription : error,
                                style: PisaDesign.Typography.secondary
                            )
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                        }
                        if let interruptedProgress {
                            interruptedProgressBar(interruptedProgress).frame(maxWidth: 320)
                        }
                        if hasAudio {
                            let title = savedAudioTranscriptionTitle
                            screenButton(title) {
                                if isEditingNotes { commitNotesEditing() }
                                state.enqueue(meeting.id)
                            }
                                .actionButton(.primary).controlSize(.large)
                                .disabled(state.modelSetup.busy)
                                .measuredForInterfaceTest(.savedAudioTranscriptionAction(title))
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                let anchoredSegmentLinks = (showsTranscriptTools && !meeting.noteAnchors.isEmpty)
                    ? MeetingNotes.anchoredSegmentLinks(
                        anchors: meeting.noteAnchors,
                        notes: meeting.notes,
                        segments: meeting.segments
                    )
                    : [:]
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
                            ForEach(segments) { segment in
                                transcriptSegmentRow(
                                    segment,
                                    canPlay: canPlaySegments,
                                    isActiveMatch: activeMatch == segment.id,
                                    noteLine: anchoredSegmentLinks[segment.id],
                                    query: query
                                )
                                .id(segment.id)
                            }
                        }
                        .padding(.top, PisaDesign.Spacing.content)
                        .padding(.bottom, PisaDesign.Spacing.section)
                        .padding(.trailing, PisaDesign.Spacing.related)
                        .padding(.leading, PisaDesign.Spacing.inline)
                        .opacity(isTranscribing && state.isReprocessing ? 0.6 : 1)
                    }
                    .onScrollPhaseChange { _, phase in
                        if phase == .interacting, !audioSources.isEmpty { followsPlayback = false }
                    }
                    .task(id: followTarget) {
                        await Task.yield()
                        guard !Task.isCancelled, let target = followTarget,
                              segments.contains(where: { $0.id == target.segmentID }) else { return }
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                            proxy.scrollTo(target.segmentID, anchor: .center)
                        }
                    }
                    .scrollEdgeFade(.paper, topElement: .transcriptTopFade, bottomElement: .transcriptBottomFade)
                    .measuredForInterfaceTest(.transcriptScroll)
                    .overlay {
                        if segments.isEmpty {
                            VStack(spacing: PisaDesign.Spacing.inline) {
                                SectionHeading("Реплики не найдены")
                                    .measuredForInterfaceTest(.transcriptNoMatches)
                                if isFilteringSpeakers {
                                    resetSpeakerFilter(measurement: .emptyTranscriptSpeakerReset)
                                }
                            }
                        }
                    }
                    // Give the highlight room inside the scroll view while keeping rows aligned.
                    .padding(.leading, -PisaDesign.Spacing.inline)
                    .onAppear {
                        revealSource(using: proxy)
                        scrollToPendingNoteJump(using: proxy)
                    }
                    .onChange(of: state.sourceReveal) { _, _ in revealSource(using: proxy) }
                    .onChange(of: pendingNoteJumpSegmentID) { _, _ in scrollToPendingNoteJump(using: proxy) }
                    .task(id: transcriptScrollTrigger) {
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        if let returnedVoiceSegment {
                            immediateTranscriptScroll = false
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { proxy.scrollTo(returnedVoiceSegment, anchor: .center) }
                            return
                        }
                        guard !transcriptQuery.isEmpty, let target = activeTranscriptMatch else {
                            immediateTranscriptScroll = false
                            return
                        }
                        if immediateTranscriptScroll || reduceMotion {
                            immediateTranscriptScroll = false
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { proxy.scrollTo(target, anchor: .center) }
                        } else {
                            withAnimation(.easeInOut(duration: 0.22)) { proxy.scrollTo(target, anchor: .center) }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: meeting.segments.isEmpty)
    }

    private func transcriptSegmentRow(
        _ segment: TranscriptSegment,
        canPlay: Bool,
        isActiveMatch: Bool,
        noteLine: Int?,
        query: String
    ) -> some View {
        TranscriptSegmentRow(
            segment: segment,
            isRecording: isRecording,
            isActive: activePlaybackSegmentID == segment.id,
            isPlayingSavedAudio: isPlayingSavedAudio,
            canPlay: canPlay && !state.recording && !state.starting && segment.start.isFinite,
            showsTranscriptTools: showsTranscriptTools,
            canEdit: state.canModify(meeting),
            isActiveMatch: isActiveMatch,
            isSourceReveal: state.sourceReveal?.meetingID == meeting.id && state.sourceReveal?.segmentID == segment.id,
            isHighlightedNoteSegment: highlightedNoteSegmentIDs.contains(segment.id),
            onOpenNote: noteLine.map { line in
                {
                    savedNotesScrollLine[meeting.id] = line
                    readyTab = .notes
                }
            },
            query: query,
            timecodeWidth: 56 * max(1, textScale),
            reduceMotion: reduceMotion,
            onPlay: { playFromTranscript(segment) },
            onEdit: { editing = segment },
            onRename: {
                state.voiceMeeting = VoiceMeetingRequest(meetingID: meeting.id, target: .segment(segment.id),
                                                        origin: .transcript)
            }
        )
    }

    private func handleVoiceMeetingEvent(_ event: VoiceMeetingEvent) {
        switch event {
        case let .renamed(meetingID, oldName, newName, allMatching):
            guard meetingID == meeting.id, allMatching, selectedSpeaker == oldName else { return }
            selectedSpeaker = newName
        case let .returned(meetingID, segmentID):
            guard meetingID == meeting.id,
                  let segment = state.meetings.first(where: { $0.id == meetingID })?.segments.first(where: { $0.id == segmentID })
            else { return }
            // Scroll the returned reply before any search refresh can request another target.
            returnedVoiceSegment = segmentID
            if isFilteringSpeakers && selectedSpeaker != segment.speaker { selectedSpeaker = nil }
            if transcriptMatchesOnly && !transcriptMatches.segmentIDs.contains(segmentID) { transcriptMatchesOnly = false }
            transcriptScrollTrigger &+= 1
        }
    }

    private func revealSource(using proxy: ScrollViewProxy) {
        guard let reveal = state.sourceReveal, reveal.meetingID == meeting.id else { return }
        returnedVoiceSegment = nil
        transcriptSearch = ""
        if isFilteringSpeakers, let segment = meeting.segments.first(where: { $0.id == reveal.segmentID }),
           selectedSpeaker != segment.speaker {
            selectedSpeaker = nil
        }
        titleFocused = false
        transcriptSearchFocused = false
        // Wait for the cleared search and the newly selected meeting to enter the layout.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard state.sourceReveal == reveal else { return }
            withAnimation { proxy.scrollTo(reveal.segmentID, anchor: .center) }
        }
    }

    private var recordingToolbar: some View {
        HStack(spacing: PisaDesign.Spacing.related) {
            recordingTabPicker
            Spacer(minLength: PisaDesign.Spacing.none)
        }
    }

    private var recordingTabPicker: some View {
        HStack(spacing: PisaDesign.Spacing.none) {
            recordingTabButton("Заметки", tab: .notes)
                .measuredForInterfaceTest(.recordingNotesTab)
            recordingTabButton("Черновик", tab: .draft)
                .measuredForInterfaceTest(.recordingDraftTab)
        }
        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
    }

    private func recordingTabButton(_ label: String, tab: RecordingContentTab) -> some View {
        let selected = recordingTab == tab
        return Button {
            guard !selected else { return }
            if tab == .draft {
                resignNotesEditorFocus()
            }
            notesInsertTimecodeRequest = nil
            recordingTab = tab
        } label: {
            screenText(label)
                .textStyle(PisaDesign.Typography.captionMedium)
                .fixedSize()
                .padding(.horizontal, PisaDesign.Spacing.related)
                .frame(minHeight: PisaDesign.Metrics.regularHeight)
                .foregroundStyle(Color.ink)
                .contentShape(Rectangle())
        }
        .shapeAwarePlainButton()
        .plainSelection(selected, radius: PisaDesign.Metrics.cornerRadius)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var readyTabPicker: some View {
        let query = transcriptQuery
        let transcriptCount = (!query.isEmpty && readyTab == .notes) ? transcriptMatches.count : 0
        let noteCount = (!query.isEmpty && readyTab == .transcript)
            ? MeetingNotes.occurrenceCount(in: meeting.notes, query: query) : 0
        let transcriptTitle = transcriptCount > 0 ? "Расшифровка · \(transcriptCount)" : "Расшифровка"
        let notesTitle = noteCount > 0 ? "Заметки · \(noteCount)" : "Заметки"
        let showsReadyDot = transcriptReadyWhileEditingNotes && readyTab == .notes
        return HStack(spacing: PisaDesign.Spacing.none) {
            readyTabButton(transcriptTitle, tab: .transcript, showsBadgeDot: showsReadyDot)
                .measuredForInterfaceTest(.readyTranscriptTab)
            readyTabButton(notesTitle, tab: .notes)
                .measuredForInterfaceTest(.readyNotesTab)
        }
        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
    }

    private func readyTabButton(_ label: String, tab: ReadyContentTab, showsBadgeDot: Bool = false) -> some View {
        let selected = readyTab == tab
        return Button {
            guard !selected else { return }
            if tab == .transcript && isEditingNotes {
                guard state.updateNotes(notesDraft, for: meeting) else { return }
                notesInsertTimecodeRequest = nil
                isEditingNotes = false
                resignNotesEditorFocus()
            }
            readyTab = tab
        } label: {
            HStack(spacing: PisaDesign.Spacing.compact) {
                screenText(label)
                if showsBadgeDot {
                    Circle()
                        .fill(PisaDesign.Colors.brandAccent)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                        .measuredForInterfaceTest(.readyTranscriptDot)
                }
            }
            .textStyle(PisaDesign.Typography.captionMedium)
            .monospacedDigit()
            .fixedSize()
            .padding(.horizontal, PisaDesign.Spacing.related)
            .frame(minHeight: PisaDesign.Metrics.regularHeight)
            .foregroundStyle(Color.ink)
            .contentShape(Rectangle())
        }
        .shapeAwarePlainButton()
        .plainSelection(selected, radius: PisaDesign.Metrics.cornerRadius)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func startNotesEditing() {
        notesDraft = meeting.notes
        showsNotesSearch = false
        savedNotesScrollLine[meeting.id] = nil
        readyTab = .notes
        isEditingNotes = true
        notesEditorFocused = true
    }

    private func commitNotesEditing() {
        guard state.updateNotes(notesDraft, for: meeting) else { return }
        notesInsertTimecodeRequest = nil
        isEditingNotes = false
        resignNotesEditorFocus()
        if !MeetingNotes.hasContent(notesDraft) {
            readyTab = .transcript
        }
    }

    private func resignNotesEditorFocus() {
        notesEditorFocused = false
        if (NSApp.keyWindow?.firstResponder as? NSTextView)?.isFieldEditor == false {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    private func insertRecordingTimecode() {
        let stamp = timecode(state.currentRecordingElapsedSeconds(for: meeting))
        notesInsertTimecodeRequest = NotesEditorInsertRequest(timecode: stamp)
    }

    private func insertReadyTimecode() {
        let stamp = timecode(currentAudioPlaybackTime)
        notesInsertTimecodeRequest = NotesEditorInsertRequest(timecode: stamp)
    }

    private func jumpToNoteTimecode(_ seconds: TimeInterval, fromLine lineIndex: Int) {
        state.sourceReveal = nil
        highlightedNoteSegmentIDs = []
        let currentMeeting = state.meetings.first(where: { $0.id == meeting.id }) ?? meeting
        let currentPresentation = MeetingPresentation(
            meeting: currentMeeting,
            recordingID: state.recordingMeetingID,
            savingID: state.savingMeetingID,
            processingID: state.processingID,
            isQueued: state.isQueued(currentMeeting.id),
            isLivePaused: state.livePaused
        )
        let currentAudioSources = currentPresentation.allowsSavedAudio && !state.demo
            ? state.playbackSources(for: currentMeeting) : []
        if currentMeeting.segments.isEmpty {
            if currentPresentation.allowsSavedAudio && !currentAudioSources.isEmpty {
                showsSavedAudio = true
                audioPlaybackRequest = .seekAndPlay(segmentID: nil, time: max(0, seconds - 4.0))
            }
            return
        }
        guard let target = MeetingNotes.resolveTarget(for: seconds, in: currentMeeting.segments) else { return }
        savedNotesScrollLine[currentMeeting.id] = lineIndex
        if let speaker = selectedSpeaker,
           currentMeeting.segments.first(where: { $0.id == target.segmentID })?.speaker != speaker {
            selectedSpeaker = nil
        }
        let query = transcriptSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if transcriptMatchesOnly && !query.isEmpty {
            let matching = TranscriptSearchNavigation(segments: currentMeeting.segments, query: query).segmentIDs
            if !matching.contains(target.segmentID) {
                transcriptMatchesOnly = false
            }
        }
        returnedVoiceSegment = nil
        readyTab = .transcript
        pendingNoteJumpSegmentID = target.segmentID
        activePlaybackSegmentID = target.segmentID
        if currentPresentation.allowsSavedAudio && !currentAudioSources.isEmpty {
            followsPlayback = true
            showsSavedAudio = true
            audioPlaybackRequest = .seekAndPlay(segmentID: target.segmentID, time: target.seekTime)
        }
    }

    private func jumpToNoteAnchor(_ anchor: MeetingNoteAnchor, fromLine lineIndex: Int) {
        state.sourceReveal = nil
        let currentMeeting = state.meetings.first(where: { $0.id == meeting.id }) ?? meeting
        let currentPresentation = MeetingPresentation(
            meeting: currentMeeting,
            recordingID: state.recordingMeetingID,
            savingID: state.savingMeetingID,
            processingID: state.processingID,
            isQueued: state.isQueued(currentMeeting.id),
            isLivePaused: state.livePaused
        )
        let currentAudioSources = currentPresentation.allowsSavedAudio && !state.demo
            ? state.playbackSources(for: currentMeeting) : []
        if currentMeeting.segments.isEmpty {
            if currentPresentation.allowsSavedAudio && !currentAudioSources.isEmpty {
                showsSavedAudio = true
                audioPlaybackRequest = .seekAndPlay(
                    segmentID: nil,
                    time: max(0, anchor.start - MeetingNotes.anchorReactionLookback)
                )
            }
            return
        }
        guard let target = MeetingNotes.resolveAnchorTarget(for: anchor, in: currentMeeting.segments) else { return }
        savedNotesScrollLine[currentMeeting.id] = lineIndex
        highlightedNoteSegmentIDs = Set(target.highlightedSegmentIDs)
        if let speaker = selectedSpeaker {
            let anyHidden = target.highlightedSegmentIDs.contains { id in
                currentMeeting.segments.first(where: { $0.id == id })?.speaker != speaker
            }
            if anyHidden || currentMeeting.segments.first(where: { $0.id == target.segmentID })?.speaker != speaker {
                selectedSpeaker = nil
            }
        }
        let query = transcriptSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if transcriptMatchesOnly && !query.isEmpty {
            let matching = Set(TranscriptSearchNavigation(segments: currentMeeting.segments, query: query).segmentIDs)
            if !matching.contains(target.segmentID) || !matching.isSuperset(of: target.highlightedSegmentIDs) {
                transcriptMatchesOnly = false
            }
        }
        returnedVoiceSegment = nil
        readyTab = .transcript
        pendingNoteJumpSegmentID = target.segmentID
        activePlaybackSegmentID = target.segmentID
        if currentPresentation.allowsSavedAudio && !currentAudioSources.isEmpty {
            followsPlayback = true
            showsSavedAudio = true
            audioPlaybackRequest = .seekAndPlay(segmentID: target.segmentID, time: target.seekTime)
        }
    }

    private func scrollToPendingNoteJump(using proxy: ScrollViewProxy) {
        guard let targetID = pendingNoteJumpSegmentID, readyTab == .transcript else { return }
        DispatchQueue.main.async {
            guard pendingNoteJumpSegmentID == targetID else { return }
            if meeting.segments.contains(where: { $0.id == targetID }) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    proxy.scrollTo(targetID, anchor: .center)
                }
            }
            pendingNoteJumpSegmentID = nil
        }
    }

    @ViewBuilder
    private func transcriptTools(showsDetailsButton: Bool) -> some View {
        let showsTabs = showsNotesTabs
        if showsTabs || !meeting.segments.isEmpty || showsDetailsButton || isFilteringSpeakers {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                if showsTabs {
                    if readyTab == .transcript {
                        VStack(alignment: .trailing, spacing: PisaDesign.Spacing.compact) {
                            HStack(spacing: PisaDesign.Spacing.inline) {
                                readyTabPicker
                                if !meeting.segments.isEmpty {
                                    SearchField(title: "Поиск внутри записи", text: transcriptSearchInput,
                                                isFocused: $transcriptSearchFocused, onCommand: handleTranscriptSearchCommand)
                                        .measuredForInterfaceTest(.transcriptSearch)
                                } else {
                                    Spacer(minLength: PisaDesign.Spacing.none)
                                }
                                if showsDetailsButton { detailsButton }
                            }
                            if !transcriptQuery.isEmpty, !meeting.segments.isEmpty {
                                transcriptSearchNavigation
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    } else {
                        HStack(spacing: PisaDesign.Spacing.inline) {
                            notesTabToolbarContent(showsDetailsButton: showsDetailsButton)
                        }
                    }
                } else if !meeting.segments.isEmpty || showsDetailsButton {
                    VStack(alignment: .trailing, spacing: PisaDesign.Spacing.compact) {
                        HStack(spacing: PisaDesign.Spacing.inline) {
                            if !meeting.segments.isEmpty {
                                SearchField(title: "Поиск внутри записи", text: transcriptSearchInput,
                                            isFocused: $transcriptSearchFocused, onCommand: handleTranscriptSearchCommand)
                                    .measuredForInterfaceTest(.transcriptSearch)
                            }
                            if showsDetailsButton { detailsButton }
                        }
                        if !transcriptQuery.isEmpty, !meeting.segments.isEmpty {
                            transcriptSearchNavigation
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if (!showsTabs || readyTab == .transcript), isFilteringSpeakers, let selectedSpeaker {
                    HStack(alignment: .center, spacing: PisaDesign.Spacing.inline) {
                        screenText("Собеседник: \(selectedSpeaker)")
                            .textStyle(PisaDesign.Typography.footnote)
                            .foregroundStyle(Color.mutedInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .measuredForInterfaceTest(.transcriptSpeakerFilter)
                        Spacer(minLength: PisaDesign.Spacing.none)
                        resetSpeakerFilter(measurement: .transcriptSpeakerReset)
                    }
                }
            }
            .padding(.bottom, PisaDesign.Spacing.inline)
        }
    }

    @ViewBuilder
    private func notesTabToolbarContent(showsDetailsButton: Bool) -> some View {
        readyTabPicker
        if !isEditingNotes && (showsNotesSearch || !transcriptSearch.isEmpty) {
            SearchField(title: "Поиск внутри записи", text: transcriptSearchInput,
                        isFocused: $transcriptSearchFocused,
                        onClear: {
                            showsNotesSearch = false
                            transcriptSearchFocused = false
                        })
                .measuredForInterfaceTest(.transcriptSearch)
            if transcriptSearch.isEmpty && showsNotesSearch {
                Button {
                    transcriptSearch = ""
                    showsNotesSearch = false
                    transcriptSearchFocused = false
                } label: {
                    Image(systemName: "xmark")
                        .font(PisaDesign.Typography.Icon.medium)
                        .frame(width: PisaDesign.Metrics.smallHeight, height: PisaDesign.Metrics.smallHeight)
                        .contentShape(Rectangle())
                }
                .shapeAwarePlainButton()
                .controlKeyboardFocus()
                .accessibilityLabel(screenText("Закрыть поиск"))
                .screenHelp("Закрыть поиск")
            }
        } else {
            Spacer(minLength: PisaDesign.Spacing.none)
        }
        if isEditingNotes {
            if presentation.allowsSavedAudio {
                let stamp = timecode(currentAudioPlaybackTime)
                screenButton("+ \(stamp)") {
                    notesInsertTimecodeRequest = NotesEditorInsertRequest(timecode: stamp)
                }
                .actionButton(size: .regular)
                .monospacedDigit()
                .fixedSize()
                .screenHelp("Вставить текущий таймкод записи (⌘D)")
                .accessibilityLabel(typographicText("Вставить таймкод \(stamp)"))
                .measuredForInterfaceTest(.noteInsertTimecodeButton)
            }
            screenButton("Готово") {
                commitNotesEditing()
            }
            .actionButton(.primary, size: .regular)
            .fixedSize()
            .measuredForInterfaceTest(.doneMeetingNotesButton)
        } else {
            Button {
                startNotesEditing()
            } label: {
                screenLabel("Изменить", systemImage: "pencil")
            }
            .actionButton(size: .regular)
            .fixedSize()
            .disabled(!canEditMeetingNotes)
            .measuredForInterfaceTest(.editMeetingNotesButton)
        }
        if showsDetailsButton { detailsButton }
    }

    private var transcriptSearchNavigation: some View {
        let count = transcriptMatchIndex.map { "\($0 + 1) из \(transcriptMatches.count)" } ?? "Нет совпадений"
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                transcriptSearchCounterAndArrows(count: count)
                transcriptSearchModePicker
            }
            VStack(alignment: .trailing, spacing: PisaDesign.Spacing.compact) {
                transcriptSearchCounterAndArrows(count: count)
                transcriptSearchModePicker
            }
        }
    }

    private func transcriptSearchCounterAndArrows(count: String) -> some View {
        HStack(spacing: PisaDesign.Spacing.inline) {
            screenText(count)
                .textStyle(PisaDesign.Typography.caption)
                .monospacedDigit()
                .foregroundStyle(Color.mutedInk)
                .fixedSize()
                .measuredForInterfaceTest(.transcriptSearchCount(count))
            HStack(spacing: PisaDesign.Spacing.none) {
                transcriptMatchButton(forward: false)
                transcriptMatchButton(forward: true)
            }
        }
    }

    private var transcriptSearchModePicker: some View {
        HStack(spacing: PisaDesign.Spacing.none) {
            transcriptSearchModeButton("В контексте", matchesOnly: false)
                .measuredForInterfaceTest(.transcriptSearchContext)
            transcriptSearchModeButton("Только совпадения", matchesOnly: true)
                .measuredForInterfaceTest(.transcriptSearchMatches)
        }
        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
    }

    private func transcriptMatchButton(forward: Bool) -> some View {
        let label = forward ? "Следующее совпадение" : "Предыдущее совпадение"
        return Button {
            moveTranscriptMatch(forward: forward)
        } label: {
            Image(systemName: forward ? "chevron.down" : "chevron.up")
                .font(PisaDesign.Typography.Icon.medium)
                .frame(width: PisaDesign.Metrics.smallHeight, height: PisaDesign.Metrics.smallHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(AccentIconStyle())
        .controlKeyboardFocus()
        .disabled(transcriptMatches.count == 0)
        .accessibilityLabel(screenText(label))
        .screenHelp(forward ? "\(label) (Enter)" : "\(label) (⇧Enter)")
        .measuredForInterfaceTest(forward ? .transcriptSearchNext : .transcriptSearchPrevious)
    }

    private func transcriptSearchModeButton(_ label: String, matchesOnly: Bool) -> some View {
        let selected = transcriptMatchesOnly == matchesOnly
        return Button {
            guard !selected else { return }
            immediateTranscriptScroll = true
            transcriptMatchesOnly = matchesOnly
            requestTranscriptSearchScroll(explicit: true)
        } label: {
            screenText(label)
                .textStyle(PisaDesign.Typography.captionMedium)
                .fixedSize()
                .padding(.horizontal, PisaDesign.Spacing.related)
                .frame(minHeight: PisaDesign.Metrics.smallHeight)
                .foregroundStyle(Color.ink)
                .contentShape(Rectangle())
        }
        .shapeAwarePlainButton()
        .plainSelection(selected, radius: PisaDesign.Metrics.cornerRadius)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func resetSpeakerFilter(measurement: InterfaceLayoutElement) -> some View {
        SpeakerResetButton {
            returnedVoiceSegment = nil
            selectedSpeaker = nil
        }
        .measuredForInterfaceTest(measurement)
    }

    private var detailsButton: some View {
        Button {
            showsDetailsKeyboardFocus = PopupKeyboardNavigation.openedWithKeyboard
            showsMeetingDetails.toggle()
        } label: {
            screenLabel("Детали", systemImage: "sidebar.right").fixedSize()
        }
        .actionButton()
        .accessibilityValue(showsMeetingDetails ? "Открыто" : "Закрыто")
        .measuredForInterfaceTest(.detailsButton)
        .popover(isPresented: $showsMeetingDetails, attachmentAnchor: .point(.bottomLeading), arrowEdge: .top) {
            detailsPopoverContent
                .modifier(PopupKeyboardNavigation(showsFocus: $showsDetailsKeyboardFocus))
        }
    }

    private var detailsPopoverContent: some View {
        ViewThatFits(in: .vertical) {
            meetingDetails(buttonSize: .small).fixedSize(horizontal: false, vertical: true)
            ScrollView { meetingDetails(buttonSize: .small) }
        }
        .padding(PisaDesign.Spacing.content)
        .frame(width: Self.detailsPopoverWidth(for: textScale))
        .frame(maxHeight: 360)
        .popupCanvas()
    }

    @ViewBuilder
    private func transcriptStatus(hasAudio: Bool, interruptedProgress: Meeting.InterruptedTranscriptionProgress?) -> some View {
        if showsTranscriptStatus {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                if state.canUseTurboTranscription(meeting.id) && !isSaving && (isQueued || isTranscribing) {
                    ViewThatFits(in: .horizontal) {
                        transcriptionStatusRow(hasAudio: hasAudio, compact: false)
                        transcriptionStatusRow(hasAudio: hasAudio, compact: true)
                    }
                } else {
                    transcriptionStatusRow(hasAudio: hasAudio, compact: false)
                }
                if isSaving || (isTranscribing && !isRecording) {
                    let isLive = !isSaving && !state.liveStatus.isEmpty
                    let fraction = isSaving ? nil : isLive ? liveAudioProgress : processingProgress
                    TranscriptionProgress(fraction: fraction,
                                          label: isSaving ? "Сохранение записи" : isLive ? "Доля обработанного аудио" : "Ход расшифровки",
                                          caption: transcriptionDetail,
                                          roundsDown: isLive,
                                          active: !isSaving && state.isProgressActivelyAdvancing)
                } else if let interruptedProgress {
                    interruptedProgressBar(interruptedProgress)
                } else if let transcriptionDetail {
                    SupportingText(transcriptionDetail, style: PisaDesign.Typography.detail)
                }
            }
        }
    }
    private func transcriptionStatusRow(hasAudio: Bool, compact: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.related) {
            Group {
                if isRecording && (isTranscribing || isLivePaused) {
                    screenText(transcriptStatusTitle)
                        .textStyle(PisaDesign.Typography.detail)
                        .foregroundStyle(Color.mutedInk)
                } else {
                    SectionHeading(transcriptStatusTitle)
                }
            }
            .measuredForInterfaceTest(.transcriptionStatusHeading)
            Spacer(minLength: PisaDesign.Spacing.none)
            if meeting.status == .failed && meeting.deletedAt == nil && hasAudio && !isQueued {
                screenButton("Продолжить расшифровку") {
                    if isEditingNotes { commitNotesEditing() }
                    state.enqueue(meeting.id)
                }.actionButton(.primary)
                    .disabled(!state.canModify(meeting) || state.modelSetup.busy)
                    .measuredForInterfaceTest(.transcriptionStatusAction)
            }
            if isRecording && (isTranscribing || isLivePaused) {
                screenButton(state.livePaused ? "Продолжить расшифровку" : "Приостановить расшифровку") {
                    state.toggleLivePause()
                }.actionButton()
            } else if canStartLiveTranscription {
                liveTranscriptionButton
            } else if isQueued || (isTranscribing && !isSaving) {
                HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.related) {
                    if state.canUseTurboTranscription(meeting.id) {
                        screenToggle(compact ? "Турбо" : "Турбо-режим", isOn: Binding(
                            get: { state.isTurboTranscriptionEnabled(for: meeting.id) },
                            set: { state.setTurboTranscription($0, for: meeting.id) }
                        ))
                        .textStyle(PisaDesign.Typography.detail)
                        .disabled(isStoppingProcessing)
                        .accessibilityLabel("Турбо-режим")
                        .screenHelp("Повышает приоритет распознавания. Mac может нагреваться сильнее.")
                    }
                    if isQueued {
                        screenButton("Убрать из очереди") { state.cancelQueued(meeting.id) }.actionButton()
                    } else {
                        let label = isStoppingProcessing ? "Останавливаю…" : "Остановить обработку"
                        let title = compact && !isStoppingProcessing ? "Остановить" : label
                        screenButton(title) { state.cancelProcessing(for: meeting.id) }
                            .actionButton()
                            .disabled(isStoppingProcessing)
                            .accessibilityLabel(label)
                            .measuredForInterfaceTest(isStoppingProcessing ? .transcriptionStoppingAction : .transcriptionStatusAction)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
    private func interruptedProgressBar(_ progress: Meeting.InterruptedTranscriptionProgress) -> some View {
        let label: String
        let fraction: Double
        switch progress {
        case .savedAudio(let value): (label, fraction) = ("Обработано аудио", value)
        case .batch(let value): (label, fraction) = ("Ход обработки", value)
        }
        return TranscriptionProgress(fraction: fraction, label: label, caption: label, roundsDown: true)
    }
    private var liveTranscriptionButton: some View {
        screenButton((meeting.liveCommittedUntil ?? 0) > 0 ? "Продолжить расшифровку" : "Начать расшифровку") {
            state.enqueue(meeting.id)
        }.actionButton(.primary)
    }
    private var transcriptStatusTitle: String {
        if isSaving { return "Сохраняю запись" }
        if isQueued { return "В очереди на расшифровку" }
        if isLivePaused { return "Расшифровка на паузе. Запись\u{00a0}продолжается." }
        if isTranscribing {
            if isRecording && !state.liveStatus.isEmpty { return state.liveStatus }
            if state.liveStatus == "Собираю расшифровку" { return state.liveStatus }
            let isLive = !state.liveStatus.isEmpty
            return TranscriptionStatus.title(fraction: isLive ? liveAudioProgress : processingProgress,
                                             roundsDown: isLive, phase: isLive ? "" : state.phase)
        }
        return "Расшифровка не завершена"
    }
    private var transcriptionDetail: String? {
        guard isTranscribing, !isRecording, !isSaving else { return nil }
        if !state.liveStatus.isEmpty { return "Доля обработанного аудио" }
        if !state.phase.isEmpty { return state.phase }
        return finishesRecording ? "Запись сохранена" : nil
    }
    private var liveAudioProgress: Double? {
        // Use the saved duration until the worker measures the audio tracks.
        state.liveAudioProgress(for: meeting)
    }
    private var processingProgress: Double? { state.phase.isEmpty ? nil : state.progress }
    private func saveTitle(resetIfEmpty: Bool = false) {
        let savedTitle = state.meetings.first(where: { $0.id == meeting.id })?.headingTitle ?? meeting.headingTitle
        if title != savedTitle { state.rename(meeting, to: title, resetIfEmpty: resetIfEmpty) }
        title = state.meetings.first(where: { $0.id == meeting.id })?.headingTitle ?? meeting.headingTitle
    }
    private func meetingDetails(buttonSize: ActionButtonSize) -> some View {
        let folder = state.folders.first { $0.id == meeting.folderID }
        let participants = SpeakerTalkTime.calculate(in: meeting.segments, preferredOrder: websiteScreenshotParticipantOrder)
        let actions = MeetingActionSet(state: state, meeting: meeting)
        return VStack(alignment: .leading, spacing: buttonSize == .small ? PisaDesign.Spacing.content : PisaDesign.Spacing.section) {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                if buttonSize == .small {
                    Eyebrow("ДЕЙСТВИЯ")
                }
                VStack(spacing: PisaDesign.Spacing.inline) {
                    Button {
                        showsMeetingDetails = false
                        let target = selectedSpeaker.map(VoiceMeetingRequest.Target.speaker) ?? .automatic
                        state.voiceMeeting = VoiceMeetingRequest(meetingID: meeting.id, target: target)
                    } label: {
                        detailsActionLabel("Разметить голоса", iconName: "person.wave.2")
                    }
                    .actionButton(size: buttonSize)
                    .disabled(participants.isEmpty || !state.canModify(meeting))
                    .measuredForInterfaceTest(.firstMeetingAction)

                    Button {
                        guard termReviewInput != nil else { return }
                        showsMeetingDetails = false
                        reviewingTerms = true
                    } label: {
                        detailsActionLabel("Разметить термины", iconName: "text.magnifyingglass")
                    }
                    .actionButton(size: buttonSize)
                    .disabled(!state.canReviewTerms(meeting))

                    if !hasNotes && !isEditingNotes {
                        Button {
                            showsMeetingDetails = false
                            startNotesEditing()
                        } label: {
                            detailsActionLabel("Добавить заметку", iconName: "square.and.pencil")
                        }
                        .actionButton(size: buttonSize)
                        .disabled(!state.canModify(meeting))
                        .measuredForInterfaceTest(.addMeetingNoteButton)
                    }

                    NativeActionMenu {
                        actions.folderMenuItems { showsMeetingDetails = false }
                    } label: {
                        detailsActionLabel(folder?.name ?? "Папка", iconName: folder?.iconName ?? "folder", hasMenu: true)
                    }
                    .actionButton(size: buttonSize)
                    .disabled(!state.canModify(meeting))
                    .screenHelp(folder?.name ?? "Переместить в папку")

                    NativeActionMenu {
                        actions.shareMenuItems { showsMeetingDetails = false }
                    } label: {
                        detailsActionLabel("Поделиться", iconName: "square.and.arrow.up", hasMenu: true)
                    }
                    .actionButton(size: buttonSize)
                    .disabled(!actions.canShare)

                    NativeActionMenu {
                        meetingMenuItems
                    } label: {
                        detailsActionLabel("Ещё", iconName: "ellipsis", hasMenu: true)
                    }
                    .actionButton(size: buttonSize)
                    .disabled(!state.canModify(meeting))
                }
            }
            if !participants.isEmpty {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                    ZStack(alignment: .leading) {
                        // Keep the header row height stable when the reset button appears.
                        SpeakerResetLabel()
                            .hidden()
                            .accessibilityHidden(true)
                        HStack(alignment: .center, spacing: PisaDesign.Spacing.inline) {
                            Eyebrow("СОБЕСЕДНИКИ")
                                .measuredForInterfaceTest(.participantsHeading)
                            Spacer(minLength: PisaDesign.Spacing.none)
                            if isFilteringSpeakers {
                                resetSpeakerFilter(measurement: .participantsReset)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                        ForEach(participants, id: \.speaker) { participant in
                            SpeakerTalkTimeRow(participant: participant,
                                               selected: selectedSpeaker == participant.speaker) {
                                returnedVoiceSegment = nil
                                selectedSpeaker = selectedSpeaker == participant.speaker ? nil : participant.speaker
                            }
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .controlSize(.large)
    }

    private var meetingMenuItems: [NSMenuItem] {
        let actions = MeetingActionSet(state: state, meeting: meeting)
        var items = meeting.deletedAt == nil
            ? [
                NativeActionMenuItem("Переименовать", enabled: state.canRename(meeting)) {
                    showsMeetingDetails = false
                    DispatchQueue.main.async { titleFocused = true }
                },
                .separator(),
                actions.transcribe.nativeItem,
                .separator(),
                actions.trash.nativeItem
            ]
            : [actions.restore.nativeItem, actions.deletePermanently.nativeItem]
        if meeting.deletedAt == nil && !meeting.audioFiles.isEmpty {
            let size = state.library.audioSize(for: meeting).map { " (\(meetingAudioSizeLabel($0)))" } ?? ""
            items.append(NativeActionMenuItem("Удалить аудио\(size)") {
                showsMeetingDetails = false
                confirmDeleteAudio = true
            })
        }
        return items
    }

    private func detailsActionLabel(_ title: String, iconName: String, hasMenu: Bool = false) -> some View {
        HStack(spacing: PisaDesign.Spacing.inline) {
            Label {
                screenText(title)
            } icon: {
                let icon = FolderIcon.image(iconName, size: PisaDesign.Typography.detail.size * textScale)
                ViewThatFits(in: .horizontal) {
                    icon.fixedSize()
                    icon.resizable().scaledToFit()
                        .frame(width: PisaDesign.Metrics.labelIconWidth)
                        .fixedSize()
                }
            }
            .labelStyle(AlignedIconLabelStyle())
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            if hasMenu {
                Image(systemName: "chevron.down").font(PisaDesign.Typography.Icon.disclosure)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct IllustratedEmptyState<Content: View>: View {
    let scene: EmptyStateScene?
    let changeScene: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { geometry in
            EmptySceneLayout(size: geometry.size) {
                ZStack {
                    if let scene {
                        EmptyStateIllustrationView(scene: scene)
                            .measuredForInterfaceTest(.emptyScene(scene))
                            .id(scene)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
                .overlay {
                    if let scene {
                        let ink = EmptyStateIllustrationView.opticalBounds(for: scene)
                        GeometryReader { art in
                            Color.clear
                                .frame(width: art.size.width, height: art.size.height * ink.height)
                                .contentShape(Rectangle())
                                .onTapGesture(perform: changeScene)
                                .position(x: art.size.width / 2, y: art.size.height / 2)
                        }
                    }
                }
                .accessibilityHidden(true)
                .measuredForInterfaceTest(.emptySceneBox)
                VStack(spacing: PisaDesign.Spacing.section) { content }
                    .multilineTextAlignment(.center)
            }
        }
        .clipped()
        .measuredForInterfaceTest(.emptySceneArea)
    }
}

private struct EmptySceneLayout: Layout {
    let size: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let textProposal = ProposedViewSize(width: bounds.width, height: nil)
        let gap = PisaDesign.Spacing.content
        let textHeight = subviews[1].sizeThatFits(textProposal).height
        let aspect = EmptyStateIllustrationView.aspectRatio
        let availableHeight = max(0, bounds.height - textHeight - gap - 2 * PisaDesign.Spacing.inline)
        let imageWidth = min(EmptyStateIllustrationView.maxWidth, bounds.width, availableHeight * aspect)
        let imageHeight = imageWidth / aspect
        let top = bounds.midY - (imageHeight + gap + textHeight) / 2

        subviews[0].place(
            at: CGPoint(x: bounds.midX, y: top),
            anchor: .top,
            proposal: ProposedViewSize(width: imageWidth, height: imageHeight)
        )
        subviews[1].place(at: CGPoint(x: bounds.midX, y: top + imageHeight + gap), anchor: .top, proposal: textProposal)
    }
}

private struct SpeakerResetLabel: View {
    var hovered = false

    var body: some View {
        screenText("Сбросить")
            .textStyle(PisaDesign.Typography.footnoteMedium)
            .foregroundStyle(hovered ? Color.ink : Color.mutedInk)
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .padding(.vertical, PisaDesign.Spacing.compact)
            .fixedSize()
    }
}

private struct SpeakerResetButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        Button(action: action) {
            SpeakerResetLabel(hovered: hovered)
                .background(hovered ? PisaDesign.Colors.secondaryHover : PisaDesign.Colors.secondary, in: shape)
                .contentShape(shape)
        }
        .shapeAwarePlainButton(shape)
        .onHover { hovered = $0 }
        .screenHelp("Сбросить фильтр по собеседнику")
        .fixedSize()
    }
}

private struct SpeakerTalkTimeRow: View {
    let participant: SpeakerTalkTime
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let statistics = "\(participant.durationLabel) · \(participant.percentageLabel)"
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        Button(action: action) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                ZStack(alignment: .leading) {
                    screenText(participant.speaker)
                        .textStyle(PisaDesign.Typography.detail)
                        .opacity(selected ? 0 : 1)
                        .accessibilityHidden(selected)
                    screenText(participant.speaker)
                        .textStyle(PisaDesign.Typography.detailStrong)
                        .opacity(selected ? 1 : 0)
                        .accessibilityHidden(!selected)
                }
                .foregroundStyle(Color.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .measuredForInterfaceTest(.participantName(participant.speaker))
                screenText(statistics)
                    .textStyle(PisaDesign.Typography.footnote)
                    .monospacedDigit()
                    .foregroundStyle(selected ? Color.ink : Color.mutedInk)
                    .fixedSize()
                    .measuredForInterfaceTest(.participantStatistics(participant.speaker))
            }
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .padding(.vertical, PisaDesign.Spacing.compact)
            .background(selected ? PisaDesign.Colors.selection : hovered ? PisaDesign.Colors.sidebarHover : .clear, in: shape)
            .contentShape(shape)
        }
        .shapeAwarePlainButton(shape)
        .onHover { hovered = $0 }
        .accessibilityLabel(screenText(participant.speaker))
        .accessibilityValue(screenText(statistics))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .screenHelp("\(participant.speaker) · \(statistics)")
        .measuredForInterfaceTest(.participantRow(participant.speaker))
    }
}

private struct TranscriptSegmentRow: View {
    let segment: TranscriptSegment
    let isRecording: Bool
    let isActive: Bool
    let isPlayingSavedAudio: Bool
    let canPlay: Bool
    let showsTranscriptTools: Bool
    let canEdit: Bool
    let isActiveMatch: Bool
    let isSourceReveal: Bool
    let isHighlightedNoteSegment: Bool
    let onOpenNote: (() -> Void)?
    let query: String
    let timecodeWidth: CGFloat
    let reduceMotion: Bool
    let onPlay: () -> Void
    let onEdit: () -> Void
    let onRename: () -> Void
    @State private var hovered = false
    @State private var notePillHovered = false
#if PISA_TESTS
    @Environment(\.hoveredTranscriptSegmentForTest) private var hoveredTranscriptSegmentForTest
#endif

    private var canClickToEdit: Bool { showsTranscriptTools && canEdit }
    private var renameTitle: String? { canClickToEdit ? segmentRenameTitle(segment.speaker) : nil }
    private var showsHoverActions: Bool {
#if PISA_TESTS
        if hoveredTranscriptSegmentForTest == segment.id { return true }
#endif
        return hovered
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.section) {
            if isRecording {
                screenText(timecode(segment.start)).textStyle(PisaDesign.Typography.caption)
                    .measuredForInterfaceTest(.transcriptTimecode(segment.id))
                    .frame(width: timecodeWidth, alignment: .leading)
            } else {
                let isPlaying = isActive && isPlayingSavedAudio
                let label = isPlaying ? "Пауза" : "Воспроизвести с этой реплики"
                Button(action: onPlay) {
                    VStack(spacing: PisaDesign.Spacing.related) {
                        screenText(timecode(segment.start)).textStyle(PisaDesign.Typography.caption)
                            .measuredForInterfaceTest(.transcriptTimecode(segment.id))
                        ZStack {
                            screenText("Н")
                                .textStyle(PisaDesign.Typography.body)
                                .hidden()
                                .accessibilityHidden(true)
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .textStyle(PisaDesign.Typography.footnote)
                                .measuredForInterfaceTest(.transcriptPlaybackIcon(segment.id))
                        }
                    }
                    .frame(width: timecodeWidth, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(AccentIconStyle())
                .controlKeyboardFocus()
                .disabled(!canPlay)
                .accessibilityLabel(label)
                .accessibilityValue(timecode(segment.start))
                .screenHelp(label)
                .measuredForInterfaceTest(.transcriptPlaybackButton(segment.id))
            }
            HStack(alignment: .top, spacing: PisaDesign.Spacing.section) {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                    HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.inline) {
                        speakerName
                        if let onOpenNote {
                            let pillShape = RoundedRectangle(cornerRadius: 6)
                            Button(action: onOpenNote) {
                                screenText("Заметка")
                                    .textStyle(PisaDesign.Typography.captionMedium)
                                    .foregroundStyle(PisaDesign.Colors.actionInk)
                                    .padding(.horizontal, PisaDesign.Spacing.inline)
                                    .padding(.vertical, PisaDesign.Spacing.hairline)
                                    .background(
                                        PisaDesign.Colors.actionInk.opacity(notePillHovered ? 0.18 : 0.10),
                                        in: pillShape
                                    )
                                    .contentShape(pillShape)
                            }
                            .shapeAwarePlainButton(pillShape)
                            .onHover { notePillHovered = $0 }
                            .fixedSize()
                            .screenHelp("Открыть связанную заметку")
                            .accessibilityLabel(typographicText("Открыть связанную заметку"))
                            .measuredForInterfaceTest(.transcriptNoteBadge(segment.id))
                        }
                    }
                    segmentBodyText
                }
                if showsTranscriptTools {
                    Button(action: onEdit) {
                        SegmentEditIcon(hovered: showsHoverActions)
                    }
                    .buttonStyle(AccentIconStyle())
                    .controlKeyboardFocus()
                    .disabled(!canEdit)
                    .screenHelp("Исправить реплику…")
                    .accessibilityLabel(typographicText("Исправить реплику…"))
                    .measuredForInterfaceTest(.transcriptEditButton(segment.id))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .measuredForInterfaceTest(.transcriptSegment(segment.id))
        .background {
            if isActiveMatch {
                RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                    .fill(PisaDesign.Colors.selection.opacity(0.65))
                    .padding(-PisaDesign.Spacing.inline)
                    .allowsHitTesting(false)
                    .measuredForInterfaceTest(.transcriptActiveMatch(segment.id))
            } else if isSourceReveal {
                Rectangle()
                    .fill(PisaDesign.Colors.actionInk.opacity(0.12))
                    .padding(-PisaDesign.Spacing.inline)
                    .allowsHitTesting(false)
            } else if isHighlightedNoteSegment {
                RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                    .fill(PisaDesign.Colors.brandAccent.opacity(0.10))
                    .padding(-PisaDesign.Spacing.inline)
                    .allowsHitTesting(false)
                    .measuredForInterfaceTest(.transcriptNoteHighlight(segment.id))
            }
            RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                .fill(PisaDesign.Colors.actionInk.opacity(isActive && !isHighlightedNoteSegment && !isActiveMatch && !isSourceReveal ? 0.10 : 0))
                .padding(-PisaDesign.Spacing.inline)
                .allowsHitTesting(false)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isActive)
        }
        .overlay(alignment: .leading) {
            if isActive {
                Capsule()
                    .fill(PisaDesign.Colors.actionInk.opacity(0.70))
                    .frame(width: PisaDesign.Spacing.hairline)
                    .padding(.vertical, PisaDesign.Spacing.compact)
                    .offset(x: -PisaDesign.Spacing.compact)
                    .measuredForInterfaceTest(.transcriptPlaybackHighlight(segment.id))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private var speakerName: some View {
        let label = screenText(segment.speaker, highlighting: query)
            .textStyle(PisaDesign.Typography.detailStrong)
            .foregroundStyle(segment.speaker == "Я" ? Color.moss : Color.ink)
        if let renameTitle {
            Button(action: onRename) {
                HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.related) {
                    label
                        .measuredForInterfaceTest(.transcriptSpeakerName(segment.id))
                    if showsHoverActions {
                        screenText(renameTitle)
                            .textStyle(PisaDesign.Typography.caption)
                            .foregroundStyle(Color.moss)
                            .fixedSize(horizontal: true, vertical: false)
                            .measuredForInterfaceTest(.transcriptRenameAction(segment.id))
                    }
                }
                .contentShape(Rectangle())
            }
            .shapeAwarePlainButton()
            .accessibilityLabel(typographicText(segment.speaker))
            .screenHelp(renameTitle)
        } else {
            label
                .measuredForInterfaceTest(.transcriptSpeakerName(segment.id))
        }
    }

    @ViewBuilder
    private var segmentBodyText: some View {
        let base = screenText(segment.displayText, highlighting: query)
            .textStyle(PisaDesign.Typography.body)
            .frame(maxWidth: .infinity, alignment: .leading)
        if canClickToEdit {
            Button(action: onEdit) { base.multilineTextAlignment(.leading) }
                .buttonStyle(TranscriptSegmentTapButtonStyle())
                .focusable(false)
                .accessibilityRepresentation { screenText(segment.displayText, highlighting: query) }
                .measuredForInterfaceTest(.transcriptBody(segment.id))
        } else {
            base.textSelection(.enabled)
        }
    }
}

private struct TranscriptSegmentTapButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .focusEffectDisabled()
            .pointingHandCursor()
    }
}

private struct SegmentEditIcon: View {
    @Environment(\.controlFocused) private var focused
    let hovered: Bool

    var body: some View {
        Image(systemName: "pencil")
            .textStyle(PisaDesign.Typography.detail)
            .opacity(hovered || focused ? 1 : 0)
            .frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
    }
}

private struct TranscriptionProgress: View {
    let fraction: Double?
    let label: String
    let caption: String?
    var roundsDown = false
    var active = false
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
            if let caption {
                SupportingText(caption, style: PisaDesign.Typography.detail)
                    .accessibilityHidden(caption == label)
                    .measuredForInterfaceTest(.transcriptionProgressCaption)
            }
            progressRow
                .measuredForInterfaceTest(.transcriptionProgressRow)
        }
    }

    private var progressRow: some View {
        let fraction = fraction.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        return HStack(spacing: PisaDesign.Spacing.related) {
            GeometryReader { geometry in
                let width = geometry.size.width
                Capsule().fill(Color.moss.opacity(0.12))
                    .overlay(alignment: .leading) {
                        if let fraction {
                            let fillWidth = width * fraction
                            Capsule().fill(Color.brandAccent)
                                .overlay {
                                    if active && !reduceMotion && fraction > 0 && fraction < 1 && fillWidth > 0 {
                                        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { context in
                                            let cycle = context.date.timeIntervalSinceReferenceDate
                                                .truncatingRemainder(dividingBy: 2.2) / 2.2
                                            let bandWidth = max(48, fillWidth * 0.35)
                                            LinearGradient(
                                                colors: [.clear, Color.white.opacity(0.26), .clear],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                            .frame(width: bandWidth)
                                            .offset(x: (fillWidth + bandWidth) * cycle - bandWidth)
                                            .frame(width: fillWidth, alignment: .leading)
                                            .clipped()
                                        }
                                        .allowsHitTesting(false)
                                    }
                                }
                                .clipShape(Capsule())
                                .frame(width: fillWidth)
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: fraction)
                        } else {
                            let segmentWidth = width * 0.25
                            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
                                let cycle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
                                let offset = reduceMotion ? (width - segmentWidth) / 2 : (width + segmentWidth) * cycle - segmentWidth
                                Capsule().fill(Color.brandAccent).frame(width: segmentWidth).offset(x: offset)
                            }
                        }
                    }
                    .clipShape(Capsule())
            }
            .frame(height: PisaDesign.Metrics.progressHeight)
            if let fraction {
                screenText(fraction.formatted(.percent.precision(.fractionLength(0))
                    .rounded(rule: roundsDown ? .down : .toNearestOrEven).locale(locale)))
                    .textStyle(PisaDesign.Typography.detailStrong)
                    .monospacedDigit()
                    .foregroundStyle(Color.moss)
                    .frame(minWidth: PisaDesign.Metrics.progressValueWidth, alignment: .trailing)
                    .fixedSize()
            }
        }
        .accessibilityRepresentation {
            ProgressView(value: fraction).accessibilityLabel(label)
        }
    }
}

private func segmentRenameTitle(_ speaker: String) -> String? {
    guard speaker != TranscriptSegment.unidentifiedSpeaker else { return nil }
    return "Переименовать…"
}

private struct SegmentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var tabOrder = WindowTabOrder()
    @State private var confirmsRename = false
    @State private var hasSaveError = false
    @FocusState private var editorFocused: Bool
    private let segment: TranscriptSegment
    private let meeting: Meeting
    private let save: (String) -> Bool
    private let onRename: () -> Void

    init(segment: TranscriptSegment, meeting: Meeting, save: @escaping (String) -> Bool, onRename: @escaping () -> Void) {
        self.segment = segment
        self.meeting = meeting
        _text = State(initialValue: segment.displayText)
        self.save = save
        self.onRename = onRename
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            SectionHeading("Исправить реплику", style: .dialog)
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                HStack(spacing: PisaDesign.Spacing.related) {
                    screenText(segment.speaker).textStyle(PisaDesign.Typography.detailStrong)
                    if let renameTitle = segmentRenameTitle(segment.speaker) {
                        screenButton(renameTitle) {
                            if text == segment.displayText { onRename() }
                            else { confirmsRename = true }
                        }
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                        .measuredForInterfaceTest(.segmentRename)
                    }
                }
                SegmentAudioPlayer(segment: segment, meeting: meeting)
                FormTextEditor(text: $text)
                    .focused($editorFocused)
                    .background(TabOrderRegion(order: tabOrder, role: .tabExitsTextEditor))
                    .accessibilityLabel("Текст реплики")
            }
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                if hasSaveError {
                    screenText("Не удалось сохранить текст. Черновик остался в редакторе.")
                        .textStyle(PisaDesign.Typography.caption)
                        .foregroundStyle(SettingsStatusTone.error.foreground)
                        .measuredForInterfaceTest(.segmentSaveError)
                }
                if confirmsRename {
                    renameConfirmation
                } else {
                    HStack(spacing: PisaDesign.Spacing.related) {
                        screenButton("Отмена") { dismiss() }.actionButton().keyboardShortcut(.cancelAction)
                        Spacer()
                        screenButton("Сохранить") { saveDraft(then: { dismiss() }) }
                            .actionButton(.primary)
                            .keyboardShortcut(.return, modifiers: .command)
                            .measuredForInterfaceTest(.segmentSave)
                    }
                }
            }
        }
        .dialogContent()
        .frame(width: 520)
        .background(TabOrderRegion(order: tabOrder, role: .region(0)))
        .background(TabOrderRegion(order: tabOrder, role: .installer))
        .defaultFocus($editorFocused, true)
        .onAppear { editorFocused = true }
        .onChange(of: text) {
            hasSaveError = false
            if text == segment.displayText { confirmsRename = false }
        }
        .measuredForInterfaceTest(.segmentEditor)
    }

    private var renameConfirmation: some View {
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
            SupportingText(empty ? "Текст реплики стёрт. Вернитесь к правке или продолжите с прежним текстом."
                           : "Текст реплики изменён. Сохраните его, чтобы перейти к имени участника.",
                           style: PisaDesign.Typography.caption)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PisaDesign.Spacing.related) {
                    keepEditingButton
                    Spacer(minLength: PisaDesign.Spacing.none)
                    continueRenameButton(empty: empty)
                }
                VStack(alignment: .trailing, spacing: PisaDesign.Spacing.related) {
                    keepEditingButton
                    continueRenameButton(empty: empty)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var keepEditingButton: some View {
        screenButton("Вернуться к правке") {
            confirmsRename = false
            editorFocused = true
        }
        .actionButton()
        .fixedSize(horizontal: true, vertical: false)
        .keyboardShortcut(.cancelAction)
        .measuredForInterfaceTest(.segmentKeepEditing)
    }

    @ViewBuilder
    private func continueRenameButton(empty: Bool) -> some View {
        if empty {
            screenButton("Отбросить правку и перейти", action: onRename)
                .actionButton()
                .fixedSize(horizontal: true, vertical: false)
                .measuredForInterfaceTest(.segmentDiscardAndContinue)
        } else {
            screenButton("Сохранить текст и перейти") { saveDraft(then: onRename) }
                .actionButton(.primary)
                .fixedSize(horizontal: true, vertical: false)
                .measuredForInterfaceTest(.segmentSaveAndContinue)
        }
    }

    private func saveDraft(then action: () -> Void) {
        guard text == segment.displayText || save(text) else {
            hasSaveError = true
            return
        }
        action()
    }
}


private struct RecordingIndicator: View {
    @ObservedObject var monitor: RecordingMonitor
    let started: Date
    @State private var showsWaveforms = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            indicator(compact: false)
            indicator(compact: true)
        }
    }

    private func indicator(compact: Bool) -> some View {
        HStack(spacing: PisaDesign.Spacing.related) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                Circle().fill(Color.recordingRed).frame(width: 7, height: 7)
                    .accessibilityLabel("Идёт запись")
                    .accessibilityHidden(!compact)
                HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.inline) {
                    if !compact {
                        screenText("Идёт запись")
                            .textStyle(PisaDesign.Typography.detailStrong)
                            .foregroundStyle(Color.recordingRed)
                    }
                    RecordingElapsed(started: started)
                }
            }
            .accessibilityElement(children: .combine)
            Button { showsWaveforms.toggle() } label: {
                Group {
                    if compact {
                        Image(systemName: "waveform")
                    } else {
                        HStack(spacing: PisaDesign.Spacing.related) {
                            meter("mic", track: monitor.microphone)
                            meter("speaker.wave.2", track: monitor.system)
                        }
                    }
                }.accessibilityHidden(true)
            }
            .actionButton(size: .small)
            .accessibilityLabel("Уровни записи")
            .accessibilityValue("Микрофон: \(monitor.microphoneName.map { $0 + ". " } ?? "")\(signalDescription(monitor.microphone)). Системный звук: \(signalDescription(monitor.system))")
            .screenHelp("Показать дорожки микрофона и системного звука")
            .popover(isPresented: $showsWaveforms, arrowEdge: .bottom) {
                RecordingWaveformView(monitor: monitor)
            }
        }.fixedSize(horizontal: true, vertical: false)
    }

    private func missingSignal(_ track: AudioMeterTrack) -> Bool {
        monitor.now - monitor.began >= 3 && !track.isFresh(now: monitor.now)
    }
    private func signalDescription(_ track: AudioMeterTrack) -> String {
        if missingSignal(track) { return "Нет новых данных" }
        return "Записано \(timecode(track.seconds))"
    }
    private func meter(_ icon: String, track: AudioMeterTrack) -> some View {
        HStack(spacing: PisaDesign.Spacing.compact) {
            Image(systemName: icon).textStyle(PisaDesign.Typography.footnote)
            Group {
                if missingSignal(track) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(SettingsStatusTone.warning.foreground)
                } else {
                    Capsule().fill(Color.moss.opacity(0.17)).overlay(alignment: .leading) {
                        Capsule().fill(Color.moss).frame(width: 18 * CGFloat(track.level))
                    }.frame(height: 4)
                }
            }.frame(width: 18).textStyle(PisaDesign.Typography.footnote)
        }
    }
}

struct RecordingWaveformView: View {
    @ObservedObject var monitor: RecordingMonitor
    @Environment(\.appTextScale) private var textScale

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
            SectionHeading("Уровни записи")
            lane("Микрофон", icon: "mic", track: monitor.microphone, color: .moss)
            lane("Системный звук", icon: "speaker.wave.2", track: monitor.system, color: PisaDesign.Colors.mutedInk.opacity(0.85))
        }.padding(PisaDesign.Spacing.section).frame(width: 500).popupCanvas()
    }
    private func lane(_ title: String, icon: String, track: AudioMeterTrack, color: Color) -> some View {
        let fresh = track.isFresh(now: monitor.now)
        let waiting = monitor.now - monitor.began < 3
        let status = !fresh && !waiting ? "Нет новых данных" : ""
        return HStack(spacing: PisaDesign.Spacing.related) {
            HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.inline) {
                Image(systemName: icon)
                    .textStyle(PisaDesign.Typography.detailMedium)
                    .frame(width: PisaDesign.Metrics.labelIconWidth)
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                    screenText(title).textStyle(PisaDesign.Typography.detailMedium)
                        .measuredForInterfaceTest(icon == "mic" ? .microphoneLabel : .systemAudioLabel)
                    if icon == "mic", let deviceName = monitor.microphoneName, !deviceName.isEmpty {
                        screenText(verbatim: deviceName).textStyle(PisaDesign.Typography.footnote).foregroundStyle(Color.mutedInk)
                            .lineLimit(1).truncationMode(.tail).screenHelp(deviceName)
                            .measuredForInterfaceTest(.microphoneDeviceName)
                    }
                    if !status.isEmpty {
                        screenText(status).textStyle(PisaDesign.Typography.footnote).foregroundStyle(SettingsStatusTone.warning.foreground)
                            .measuredForInterfaceTest(icon == "mic" ? .microphoneWarning : .systemAudioWarning)
                    }
                }
            }.frame(width: 156 * max(1, textScale), alignment: .leading)
            TimelineView(.animation(minimumInterval: 1.0 / 60)) { timeline in
                Canvas { context, size in
                    // Position by capture time, not by polling index: late samples never reset scrolling.
                    let now = monitor.now + max(0, timeline.date.timeIntervalSince(monitor.updatedAt))
                    for (index, value) in track.history.enumerated() {
                        let x = size.width - 1.5 - CGFloat(now - track.historyTimes[index]) * 105
                        guard x >= -2, x <= size.width else { continue }
                        let height = max(2, CGFloat(value) * (size.height - 4))
                        let rect = CGRect(x: x, y: (size.height - height) / 2, width: 1.5, height: height)
                        context.fill(Path(roundedRect: rect, cornerRadius: 0.75), with: .color(color.opacity(value > 0 ? 0.85 : 0.18)))
                    }
                }
            }.frame(height: 40).clipped().accessibilityHidden(true)
            VStack(alignment: .trailing, spacing: PisaDesign.Spacing.compact) {
                screenText(timecode(track.seconds)).textStyle(PisaDesign.Typography.footnote).monospacedDigit()
                screenText("записано").textStyle(PisaDesign.Typography.footnote).foregroundStyle(Color.mutedInk)
            }.frame(width: 66 * max(1, textScale), alignment: .trailing)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title). \(icon == "mic" ? (monitor.microphoneName.map { $0 + ". " } ?? "") : "")\(status.isEmpty ? "" : status + ". ")Записано \(timecode(track.seconds))")
            .screenHelp("Уровень звука после записи в аудиофайл. Нет новых данных — проверьте источник; системный звук может отсутствовать, когда приложения молчат.")
    }
}

private struct RecordingStatusWaveform: View {
    @ObservedObject var monitor: RecordingMonitor
    let compact: Bool

    var body: some View {
        let _ = monitor.now
        let minBarHeight: CGFloat = compact ? 3 : 5
        let barWidth: CGFloat = compact ? 2.5 : 3
        let samplesPerBar = 4

        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let barCount = compact
                ? 16
                : max(32, min(110, Int(floor((size.width - barWidth) / 9)) + 1))
            let activeTailCount = compact ? 3 : max(6, barCount / 8)
            let bars = sampledBars(count: barCount, samplesPerBar: samplesPerBar)
            let step = barCount > 1 ? (size.width - barWidth) / CGFloat(barCount - 1) : 0
            let radius = barWidth / 2
            for index in 0 ..< barCount {
                let level = CGFloat(bars[index])
                let barHeight = max(minBarHeight, level * size.height)
                let x = CGFloat(index) * step
                let y = (size.height - barHeight) / 2
                let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                let isRecent = index >= barCount - activeTailCount
                let color = isRecent ? PisaDesign.Colors.recording : PisaDesign.Colors.recording.opacity(0.35)
                context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
            }
        }
        .frame(width: compact ? 72 : nil, height: compact ? 16 : 32)
        .frame(maxWidth: compact ? nil : .infinity)
        .accessibilityHidden(true)
    }

    private func sampledBars(count: Int, samplesPerBar: Int) -> [Float] {
        let mic = monitor.microphone.history
        let sys = monitor.system.history
        let available = min(mic.count, sys.count)
        let window = count * samplesPerBar
        let start = max(0, available - window)
        var result = [Float](repeating: 0, count: count)
        for barIndex in 0 ..< count {
            let bucketStart = start + barIndex * samplesPerBar
            let bucketEnd = min(available, bucketStart + samplesPerBar)
            var peak: Float = 0
            if bucketStart < bucketEnd {
                for idx in bucketStart ..< bucketEnd {
                    peak = max(peak, mic[idx], sys[idx])
                }
            }
            result[barIndex] = min(1, max(0, peak))
        }
        return result
    }
}

private struct RecordingLiveStatusCard: View {
    @ObservedObject var monitor: RecordingMonitor
    let started: Date
    let presentation: MeetingPresentation
    let isCompact: Bool
    let expandedHeight: CGFloat

    private var expandedExplanation: String {
        if presentation.isTranscribing || presentation.isQueued {
            return "Звук записывается. Черновик собирается во вкладке «Черновик», а итоговая расшифровка откроется после остановки."
        }
        if presentation.isLivePaused {
            return "Звук записывается, черновик на паузе. Итоговая расшифровка откроется после остановки."
        }
        return "Звук записывается. Расшифровка начнётся сразу после остановки записи."
    }

    private var compactStatusLabel: String {
        if presentation.isTranscribing || presentation.isQueued {
            return "Черновик обновляется"
        }
        if presentation.isLivePaused {
            return "Черновик на паузе"
        }
        return "Расшифровка после остановки"
    }

    var body: some View {
        Group {
            if isCompact {
                let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                HStack(spacing: PisaDesign.Spacing.related) {
                    HStack(spacing: PisaDesign.Spacing.inline) {
                        Circle()
                            .fill(PisaDesign.Colors.recording)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        screenText("Идёт запись")
                            .textStyle(PisaDesign.Typography.detailStrong)
                            .foregroundStyle(PisaDesign.Colors.ink)
                            .fixedSize()
                        RecordingElapsed(started: started, fixedWidth: false, style: PisaDesign.Typography.captionMedium)
                            .foregroundStyle(PisaDesign.Colors.recording)
                    }
                    Spacer(minLength: PisaDesign.Spacing.related)
                    RecordingStatusWaveform(monitor: monitor, compact: true)
                    screenText(compactStatusLabel)
                        .textStyle(PisaDesign.Typography.caption)
                        .foregroundStyle(PisaDesign.Colors.mutedInk)
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.horizontal, PisaDesign.Spacing.content)
                .padding(.vertical, PisaDesign.Spacing.inline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PisaDesign.Colors.recording.opacity(0.05), in: shape)
                .overlay {
                    shape
                        .strokeBorder(PisaDesign.Colors.recording.opacity(0.16), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .accessibilityElement(children: .combine)
            } else {
                let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.surfaceRadius)
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
                    HStack(spacing: PisaDesign.Spacing.inline) {
                        ZStack {
                            Circle()
                                .fill(PisaDesign.Colors.recording.opacity(0.16))
                                .frame(width: 16, height: 16)
                            Circle()
                                .fill(PisaDesign.Colors.recording)
                                .frame(width: 8, height: 8)
                        }
                        .accessibilityHidden(true)
                        screenText("Идёт запись")
                            .textStyle(PisaDesign.Typography.sectionTitle)
                            .foregroundStyle(PisaDesign.Colors.ink)
                        Spacer(minLength: PisaDesign.Spacing.inline)
                        RecordingElapsed(started: started, fixedWidth: false, style: PisaDesign.Typography.detailStrong)
                            .foregroundStyle(PisaDesign.Colors.recording)
                    }
                    RecordingStatusWaveform(monitor: monitor, compact: false)
                    screenText(expandedExplanation)
                        .textStyle(PisaDesign.Typography.detail)
                        .foregroundStyle(PisaDesign.Colors.mutedInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, PisaDesign.Spacing.section)
                .padding(.vertical, PisaDesign.Spacing.content)
                .frame(maxWidth: .infinity, minHeight: expandedHeight, alignment: .leading)
                .background(PisaDesign.Colors.recording.opacity(0.05), in: shape)
                .overlay {
                    shape
                        .strokeBorder(PisaDesign.Colors.recording.opacity(0.16), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .clipped()
        .transaction { $0.animation = nil }
    }
}

private struct NotesEditorInsertRequest: Equatable {
    let id = UUID()
    let timecode: String
}

private struct MeetingNotesShortcutMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onInsertTimecode: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) {
        view.isEnabled = isEnabled
        view.onInsertTimecode = onInsertTimecode
    }

    final class MonitorView: NSView {
        var isEnabled = false
        var onInsertTimecode: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isEnabled, let window = self.window,
                      event.window === window, window.attachedSheet == nil else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let key = event.charactersIgnoringModifiers?.lowercased()
                guard flags == .command, key == "d" || (key == "в" && event.keyCode == 2) else { return event }
                self.onInsertTimecode?()
                return nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

enum NotesEditorLayoutMetrics {
    static let gutterLeadingInset = PisaDesign.Spacing.content
    static let gutterToTextGap = PisaDesign.Spacing.related
    static let trailingInset = PisaDesign.Spacing.content
    static let verticalInset = PisaDesign.Spacing.content

    static func gutterWidth(scale: CGFloat) -> CGFloat {
        ceil(76 * scale)
    }

    static func gutterTrailingX(scale: CGFloat) -> CGFloat {
        gutterLeadingInset + gutterWidth(scale: scale)
    }

    static func leadingInset(scale: CGFloat, showsAnchorGutter: Bool) -> CGFloat {
        showsAnchorGutter
            ? (gutterLeadingInset + gutterWidth(scale: scale) + gutterToTextGap)
            : PisaDesign.Spacing.content
    }
}

private struct NotesTextEditor: NSViewRepresentable {
    @Environment(\.appTextScale) private var scale
    @Binding var text: String
    let placeholder: String
    var isFocused: Binding<Bool>?
    @Binding var pendingInsertion: NotesEditorInsertRequest?
    var externalInsertionRevision: Int = 0
    var autoAnchors: [MeetingNoteAnchor] = []
    var showsAnchorGutter: Bool = false
    var recordingStarted: Date? = nil
    var onInsertTimecodeShortcut: (() -> Void)?
    var onEscape: (() -> Void)?

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.focusRingType = .none

        let textView = NotesTextView()
        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.focusRingType = .none
        textView.usesFindPanel = false
        textView.usesInspectorBar = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.inlinePredictionType = .no
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = NSSize(
            width: NotesEditorLayoutMetrics.trailingInset,
            height: NotesEditorLayoutMetrics.verticalInset
        )
        textView.delegate = context.coordinator

        let coordinator = context.coordinator
        coordinator.textView = textView
        coordinator.lastExternalInsertionRevision = externalInsertionRevision
        textView.onFocusChange = { [weak coordinator] focused in
            coordinator?.handleFocusChange(focused)
        }
        textView.onInsertTimecodeShortcut = { [weak coordinator] in
            coordinator?.editor.onInsertTimecodeShortcut?()
        }
        textView.onEscape = { [weak coordinator] in
            coordinator?.editor.onEscape?()
        }
        textView.onAppearanceChange = { [weak coordinator] in
            guard let coordinator, let view = coordinator.textView else { return }
            coordinator.applyTypography(to: view)
        }

        scrollView.documentView = textView
        coordinator.applyTypography(to: textView)
        textView.string = text
        coordinator.applyTextAttributesIfNeeded(to: textView)
        textView.updateEmptyAnchorTimer()
        textView.setAccessibilityLabel(typographicText(placeholder))
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.editor = self
        guard let textView = scrollView.documentView as? NotesTextView else { return }
        coordinator.textView = textView

        let styleChanged = coordinator.appliedScale != scale
            || coordinator.appliedPlaceholder != placeholder
            || coordinator.appliedShowsAnchorGutter != showsAnchorGutter
        if styleChanged {
            coordinator.applyTypography(to: textView)
            textView.setAccessibilityLabel(typographicText(placeholder))
        }

        if textView.autoAnchors != autoAnchors
            || textView.showsAnchorGutter != showsAnchorGutter
            || textView.recordingStarted != recordingStarted {
            textView.autoAnchors = autoAnchors
            textView.showsAnchorGutter = showsAnchorGutter
            textView.recordingStarted = recordingStarted
            textView.updateEmptyAnchorTimer()
            textView.setNeedsDisplay(textView.bounds)
        }

        let hasExternalInsertion = coordinator.lastExternalInsertionRevision != externalInsertionRevision
        if hasExternalInsertion {
            coordinator.lastExternalInsertionRevision = externalInsertionRevision
        }
        if !textView.hasMarkedText(), !coordinator.pendingMarkedSync, textView.string != text {
            let previousSelection = textView.selectedRange()
            textView.string = text
            coordinator.applyTextAttributesIfNeeded(to: textView)
            let newLength = (text as NSString).length
            let loc: Int
            if hasExternalInsertion {
                loc = newLength
                coordinator.hasUserSelection = true
                textView.hasTouchedCaret = true
            } else {
                loc = min(previousSelection.location, newLength)
            }
            let targetRange = NSRange(location: loc, length: 0)
            textView.setSelectedRange(targetRange)
            coordinator.lastSelectedRange = targetRange
            if hasExternalInsertion {
                textView.scrollRangeToVisible(targetRange)
            }
            if text.isEmpty {
                coordinator.hasUserSelection = false
                textView.hasTouchedCaret = false
            }
            textView.updateEmptyAnchorTimer()
            textView.setNeedsDisplay(textView.bounds)
        } else if styleChanged {
            coordinator.applyTextAttributesIfNeeded(to: textView)
        }

        if let request = pendingInsertion, request.id != coordinator.lastInsertRequestID {
            coordinator.lastInsertRequestID = request.id
            let timecode = request.timecode
            let binding = _pendingInsertion
            DispatchQueue.main.async { [weak coordinator, weak textView] in
                if binding.wrappedValue?.id == request.id {
                    binding.wrappedValue = nil
                }
                guard let coordinator, let textView else { return }
                coordinator.insertTimecode(timecode, into: textView)
            }
        }

        let requestedFocus = isFocused?.wrappedValue
        guard coordinator.requestedFocus != requestedFocus else { return }
        coordinator.requestedFocus = requestedFocus
        guard let requestedFocus else { return }
        DispatchQueue.main.async { [weak coordinator, weak textView] in
            guard let coordinator, let textView, coordinator.requestedFocus == requestedFocus,
                  let window = textView.window else { return }
            if requestedFocus && window.firstResponder !== textView {
                if !coordinator.hasUserSelection {
                    let end = NSRange(location: (textView.string as NSString).length, length: 0)
                    textView.setSelectedRange(end)
                    coordinator.lastSelectedRange = end
                }
                window.makeFirstResponder(textView)
                coordinator.hasUserSelection = true
                textView.hasTouchedCaret = true
            } else if !requestedFocus && window.firstResponder === textView {
                window.makeFirstResponder(nil)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(editor: self) }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: NotesTextEditor
        weak var textView: NotesTextView?
        var requestedFocus: Bool?
        var appliedScale: CGFloat = 0
        var appliedPlaceholder: String?
        var appliedShowsAnchorGutter: Bool?
        var pendingMarkedSync = false
        var hasUserSelection = false
        var lastSelectedRange = NSRange(location: 0, length: 0)
        var lastInsertRequestID: UUID?
        var lastExternalInsertionRevision = 0

        init(editor: NotesTextEditor) {
            self.editor = editor
        }

        func applyTypography(to textView: NotesTextView) {
            let font = AppTypography.singleLineField(scale: editor.scale, compact: false, style: PisaDesign.Typography.body)
            let anchorFont = AppTypography.noteAnchorGutter(scale: editor.scale)
            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.lineSpacing = PisaDesign.Typography.body.lineSpacing * editor.scale
            paragraphStyle.firstLineHeadIndent = 0
            paragraphStyle.headIndent = 0
            paragraphStyle.baseWritingDirection = .leftToRight
            let ink = PisaDesign.Colors.nativeInk
            let muted = PisaDesign.Colors.nativeMutedInk
            let leadingInset = NotesEditorLayoutMetrics.leadingInset(
                scale: editor.scale,
                showsAnchorGutter: editor.showsAnchorGutter
            )

            textView.leadingInset = leadingInset
            textView.trailingInset = NotesEditorLayoutMetrics.trailingInset
            textView.verticalInset = NotesEditorLayoutMetrics.verticalInset
            textView.gutterLeadingX = NotesEditorLayoutMetrics.gutterLeadingInset
            textView.gutterTrailingX = NotesEditorLayoutMetrics.gutterTrailingX(scale: editor.scale)
            textView.textContainer?.lineFragmentPadding = 0
            textView.textContainerInset = NSSize(
                width: NotesEditorLayoutMetrics.trailingInset,
                height: NotesEditorLayoutMetrics.verticalInset
            )
            textView.syncContainerWidth()
            textView.font = font
            textView.textColor = ink
            textView.insertionPointColor = ink
            textView.defaultParagraphStyle = paragraphStyle
            textView.typingAttributes = [
                .font: font,
                .foregroundColor: ink,
                .paragraphStyle: paragraphStyle,
            ]
            textView.placeholderText = typographicText(editor.placeholder)
            textView.placeholderAttributes = [
                .font: font,
                .foregroundColor: muted,
                .paragraphStyle: paragraphStyle,
            ]
            textView.placeholderBaselineOffset = AppTypography.defaultBaselineOffset(for: font)
            textView.anchorFont = anchorFont
            textView.anchorBaselineOffset = AppTypography.defaultBaselineOffset(for: anchorFont)
            textView.anchorColor = muted
            textView.showsAnchorGutter = editor.showsAnchorGutter
            textView.autoAnchors = editor.autoAnchors
            textView.recordingStarted = editor.recordingStarted
            appliedScale = editor.scale
            appliedPlaceholder = editor.placeholder
            appliedShowsAnchorGutter = editor.showsAnchorGutter
            textView.updateEmptyAnchorTimer()
            textView.setNeedsDisplay(textView.bounds)
        }

        func applyTextAttributesIfNeeded(to textView: NotesTextView) {
            guard let storage = textView.textStorage, storage.length > 0 else { return }
            storage.addAttributes(textView.typingAttributes, range: NSRange(location: 0, length: storage.length))
        }

        func handleFocusChange(_ focused: Bool) {
            if focused {
                hasUserSelection = true
                textView?.hasTouchedCaret = true
                if let textView { lastSelectedRange = textView.selectedRange() }
            }
            requestedFocus = focused
            if let binding = editor.isFocused, binding.wrappedValue != focused {
                binding.wrappedValue = focused
            }
        }

        func textDidBeginEditing(_ notification: Notification) {
            hasUserSelection = true
            if let textView = notification.object as? NotesTextView {
                textView.hasTouchedCaret = true
                lastSelectedRange = textView.selectedRange()
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NotesTextView,
                  textView.window?.firstResponder === textView else { return }
            hasUserSelection = true
            textView.hasTouchedCaret = true
            lastSelectedRange = textView.selectedRange()
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NotesTextView else { return }
            textView.updateEmptyAnchorTimer()
            textView.setNeedsDisplay(textView.bounds)
            textView.hasTouchedCaret = true
            lastSelectedRange = textView.selectedRange()
            if textView.hasMarkedText() {
                pendingMarkedSync = true
                DispatchQueue.main.async { [weak self, weak textView] in
                    guard let self, let textView, self.pendingMarkedSync, !textView.hasMarkedText() else { return }
                    self.pendingMarkedSync = false
                    if self.editor.text != textView.string {
                        self.editor.text = textView.string
                    }
                }
                return
            }
            pendingMarkedSync = false
            if editor.text != textView.string {
                editor.text = textView.string
            }
        }

        func insertTimecode(_ formatted: String, into textView: NotesTextView) {
            textView.insertTimecode(formatted)
            hasUserSelection = true
            lastSelectedRange = textView.selectedRange()
        }
    }
}

private final class NotesTextView: NSTextView {
    var placeholderText = ""
    var placeholderAttributes: [NSAttributedString.Key: Any] = [:]
    var autoAnchors: [MeetingNoteAnchor] = []
    var showsAnchorGutter = false
    var recordingStarted: Date?
    var anchorFont: NSFont?
    var anchorColor: NSColor = PisaDesign.Colors.nativeMutedInk
    var leadingInset: CGFloat = NotesEditorLayoutMetrics.trailingInset
    var trailingInset: CGFloat = NotesEditorLayoutMetrics.trailingInset
    var verticalInset: CGFloat = NotesEditorLayoutMetrics.verticalInset
    var gutterLeadingX: CGFloat = NotesEditorLayoutMetrics.gutterLeadingInset
    var gutterTrailingX: CGFloat = NotesEditorLayoutMetrics.gutterTrailingX(scale: 1)
    var placeholderBaselineOffset: CGFloat = 15
    var anchorBaselineOffset: CGFloat = 11
    var hasTouchedCaret = false
    var onFocusChange: ((Bool) -> Void)?
    var onInsertTimecodeShortcut: (() -> Void)?
    var onEscape: (() -> Void)?
    var onAppearanceChange: (() -> Void)?
    private var emptyAnchorTimer: Timer?

    deinit {
        emptyAnchorTimer?.invalidate()
    }

    override var textContainerOrigin: NSPoint {
        NSPoint(x: leadingInset, y: verticalInset)
    }

    func syncContainerWidth() {
        guard let textContainer, bounds.width > 0 else { return }
        let targetWidth = max(40, bounds.width - leadingInset - trailingInset)
        if abs(textContainer.containerSize.width - targetWidth) > 0.5 {
            textContainer.containerSize = NSSize(width: targetWidth, height: CGFloat.greatestFiniteMagnitude)
            setNeedsDisplay(bounds)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncContainerWidth()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateEmptyAnchorTimer()
    }

    func updateEmptyAnchorTimer() {
        let needsTimer = window != nil && showsAnchorGutter && recordingStarted != nil && string.isEmpty
        if needsTimer {
            guard emptyAnchorTimer == nil else { return }
            emptyAnchorTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.showsAnchorGutter, self.string.isEmpty else { return }
                    self.setNeedsDisplay(NSRect(x: 0, y: 0, width: self.leadingInset, height: self.bounds.height))
                }
            }
        } else {
            emptyAnchorTimer?.invalidate()
            emptyAnchorTimer = nil
        }
    }

    func insertTimecode(_ formatted: String) {
        let range = (hasTouchedCaret || window?.firstResponder === self)
            ? selectedRange()
            : NSRange(location: (string as NSString).length, length: 0)
        if let window, window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
        let edit = MeetingNotes.timecodeInsertionEdit(in: string, selectedRange: range, formattedTimecode: formatted)
        if shouldChangeText(in: edit.replacementRange, replacementString: edit.replacementString) {
            replaceCharacters(in: edit.replacementRange, with: edit.replacementString)
            didChangeText()
            let newSelection = NSRange(location: edit.newCursorLocation, length: 0)
            setSelectedRange(newSelection)
            hasTouchedCaret = true
            scrollRangeToVisible(newSelection)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onFocusChange?(true)
            needsDisplay = true
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onFocusChange?(false)
            needsDisplay = true
        }
        return resigned
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
        needsDisplay = true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased()
            if flags == .command, key == "d" || (key == "в" && event.keyCode == 2) {
                onInsertTimecodeShortcut?()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "d" || (key == "в" && event.keyCode == 2) {
            onInsertTimecodeShortcut?()
            return
        }
        if event.keyCode == 48,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           !hasMarkedText() {
            if event.modifierFlags.contains(.shift) {
                window?.selectPreviousKeyView(nil)
            } else {
                window?.selectNextKeyView(nil)
            }
            return
        }
        super.keyDown(with: event)
    }

    override func insertTab(_ sender: Any?) {
        guard !hasMarkedText() else { super.insertTab(sender); return }
        window?.selectNextKeyView(nil)
    }

    override func insertBacktab(_ sender: Any?) {
        guard !hasMarkedText() else { super.insertBacktab(sender); return }
        window?.selectPreviousKeyView(nil)
    }

    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() {
            super.cancelOperation(sender)
            return
        }
        if let onEscape {
            onEscape()
        } else {
            window?.makeFirstResponder(nil)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Restore graphics state because NSTextView.draw clips to the text container rect when non-empty.
        NSGraphicsContext.saveGraphicsState()
        super.draw(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()

        if string.isEmpty {
            if !placeholderText.isEmpty {
                let origin = textContainerOrigin
                let rect = NSRect(
                    x: origin.x,
                    y: origin.y,
                    width: max(0, bounds.width - origin.x - trailingInset),
                    height: max(0, bounds.height - origin.y - verticalInset)
                )
                (placeholderText as NSString).draw(
                    with: rect,
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: placeholderAttributes
                )
            }
            drawEmptyAnchorPlaceholderIfNeeded(in: dirtyRect)
            return
        }
        drawAutoAnchorsIfNeeded(in: dirtyRect)
    }

    private func drawEmptyAnchorPlaceholderIfNeeded(in dirtyRect: NSRect) {
        guard showsAnchorGutter, string.isEmpty,
              let resolvedFont = anchorFont ?? font else { return }
        let gutterWidth = gutterTrailingX - gutterLeadingX
        guard gutterWidth > 0 else { return }

        let origin = textContainerOrigin
        let lineHeight = ceil(resolvedFont.ascender - resolvedFont.descender + resolvedFont.leading)
        let baselineY = origin.y + placeholderBaselineOffset
        let drawY = baselineY - anchorBaselineOffset
        let drawRect = NSRect(x: gutterLeadingX, y: drawY, width: gutterWidth, height: lineHeight + 2)
        guard drawRect.intersects(dirtyRect) else { return }

        let elapsed = recordingStarted.map { max(0, Date().timeIntervalSince($0)) } ?? 0
        let label = MeetingNotes.formattedAnchorRange(start: elapsed, end: elapsed)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .right
        paragraphStyle.lineBreakMode = .byTruncatingHead
        let attributes: [NSAttributedString.Key: Any] = [
            .font: resolvedFont,
            .foregroundColor: anchorColor.withAlphaComponent(0.5),
            .paragraphStyle: paragraphStyle,
        ]
        (label as NSString).draw(
            with: drawRect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attributes
        )
    }

    private func drawAutoAnchorsIfNeeded(in dirtyRect: NSRect) {
        guard showsAnchorGutter, !autoAnchors.isEmpty, !string.isEmpty,
              let resolvedFont = anchorFont ?? font else { return }
        let nsText = string as NSString
        let totalLength = nsText.length
        guard totalLength > 0 else { return }

        let origin = textContainerOrigin
        let gutterWidth = gutterTrailingX - gutterLeadingX
        guard gutterWidth > 0 else { return }

        let baselineForCharacter: (Int) -> CGFloat?
        if let tlm = textLayoutManager, let contentManager = tlm.textContentManager {
            tlm.ensureLayout(for: tlm.documentRange)
            baselineForCharacter = { charOffset in
                guard let loc = contentManager.location(tlm.documentRange.location, offsetBy: charOffset),
                      let frag = tlm.textLayoutFragment(for: loc),
                      let firstLine = frag.textLineFragments.first else { return nil }
                return origin.y + frag.layoutFragmentFrame.minY + firstLine.typographicBounds.minY + firstLine.glyphOrigin.y
            }
        } else if let layoutManager, let textContainer {
            layoutManager.ensureLayout(for: textContainer)
            let numberOfGlyphs = layoutManager.numberOfGlyphs
            guard numberOfGlyphs > 0 else { return }
            baselineForCharacter = { charOffset in
                let glyphIndex = layoutManager.glyphIndexForCharacter(at: charOffset)
                guard glyphIndex < numberOfGlyphs else { return nil }
                let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                let glyphLocation = layoutManager.location(forGlyphAt: glyphIndex)
                return origin.y + lineRect.minY + glyphLocation.y
            }
        } else {
            return
        }

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .right
        paragraphStyle.lineBreakMode = .byTruncatingHead
        let attributes: [NSAttributedString.Key: Any] = [
            .font: resolvedFont,
            .foregroundColor: anchorColor,
            .paragraphStyle: paragraphStyle,
        ]

        var lineRanges: [NSRange] = []
        var lineStart = 0
        var index = 0
        while index < totalLength {
            if nsText.character(at: index) == 0x000A {
                var contentEnd = index
                if contentEnd > lineStart && nsText.character(at: contentEnd - 1) == 0x000D {
                    contentEnd -= 1
                }
                lineRanges.append(NSRange(location: lineStart, length: contentEnd - lineStart))
                lineStart = index + 1
            }
            index += 1
        }
        var finalEnd = totalLength
        if finalEnd > lineStart && nsText.character(at: finalEnd - 1) == 0x000D {
            finalEnd -= 1
        }
        lineRanges.append(NSRange(location: lineStart, length: finalEnd - lineStart))

        let lineHeight = ceil(resolvedFont.ascender - resolvedFont.descender + resolvedFont.leading)
        for anchor in autoAnchors {
            guard lineRanges.indices.contains(anchor.lineIndex) else { continue }
            let lineRange = lineRanges[anchor.lineIndex]
            guard lineRange.length > 0 else { continue }
            let lineText = nsText.substring(with: lineRange)
            guard !lineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let hasManualTimecode = MeetingNotes.tokenize(lineText).contains {
                if case .timecode = $0 { return true }
                return false
            }
            guard !hasManualTimecode else { continue }

            guard let baselineY = baselineForCharacter(lineRange.location) else { continue }
            let drawY = baselineY - anchorBaselineOffset
            let drawRect = NSRect(x: gutterLeadingX, y: drawY, width: gutterWidth, height: lineHeight + 2)
            guard drawRect.intersects(dirtyRect) else { continue }
            let label = MeetingNotes.formattedAnchorRange(start: anchor.start, end: anchor.end)
            (label as NSString).draw(
                with: drawRect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attributes
            )
        }
    }
}

private struct NotesReaderView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appTextScale) private var textScale
    let notes: String
    var anchors: [MeetingNoteAnchor] = []
    var searchQuery: String = ""
    var savedScrollLine: Int? = nil
    let onJump: (TimeInterval, Int) -> Void
    var onJumpAnchor: ((MeetingNoteAnchor, Int) -> Void)? = nil

    private enum InlinePiece {
        case word(String)
        case timecode(display: String, seconds: TimeInterval)
    }

    var body: some View {
        let lines = notes.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let validAnchors = MeetingNotes.normalizedAnchors(anchors, for: notes)
        let anchorByLine = Dictionary(uniqueKeysWithValues: validAnchors.map { ($0.lineIndex, $0) })
        let hasRangeAnchor = validAnchors.contains {
            MeetingNotes.formattedAnchorRange(start: $0.start, end: $0.end).contains("–")
        }
        let anchorColumnWidth: CGFloat? = validAnchors.isEmpty ? nil : (hasRangeAnchor ? 92 : 52) * max(1, textScale)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { lineIndex, line in
                        if line.trimmingCharacters(in: .whitespaces).isEmpty {
                            Color.clear.frame(height: PisaDesign.Spacing.inline)
                                .accessibilityHidden(true)
                                .id(lineIndex)
                        } else {
                            noteLineView(
                                line,
                                lineIndex: lineIndex,
                                anchorByLine: anchorByLine,
                                anchorColumnWidth: anchorColumnWidth
                            )
                            .id(lineIndex)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, PisaDesign.Spacing.content)
                .padding(.bottom, PisaDesign.Spacing.section)
                .padding(.trailing, PisaDesign.Spacing.related)
            }
            .scrollEdgeFade(.paper)
            .onAppear {
                if !searchQuery.isEmpty, let firstMatch = MeetingNotes.matchingLineIndices(in: notes, query: searchQuery).first {
                    DispatchQueue.main.async {
                        proxy.scrollTo(firstMatch, anchor: .center)
                    }
                } else if let savedScrollLine, lines.indices.contains(savedScrollLine) {
                    DispatchQueue.main.async {
                        proxy.scrollTo(savedScrollLine, anchor: .center)
                    }
                }
            }
            .onChange(of: searchQuery) { _, query in
                guard !query.isEmpty,
                      let firstMatch = MeetingNotes.matchingLineIndices(in: notes, query: query).first else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    proxy.scrollTo(firstMatch, anchor: .center)
                }
            }
        }
    }

    @ViewBuilder
    private func noteLineView(
        _ line: String,
        lineIndex: Int,
        anchorByLine: [Int: MeetingNoteAnchor],
        anchorColumnWidth: CGFloat?
    ) -> some View {
        let tokens = MeetingNotes.tokenize(line)
        let hasTimecodes = tokens.contains {
            if case .timecode = $0 { return true }
            return false
        }
        if !hasTimecodes {
            if let anchor = anchorByLine[lineIndex], let onJumpAnchor {
                let display = MeetingNotes.formattedAnchorRange(start: anchor.start, end: anchor.end)
                HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.related) {
                    NoteTimecodeButton(display: display, textScale: textScale) {
                        onJumpAnchor(anchor, lineIndex)
                    }
                    .frame(minWidth: anchorColumnWidth, alignment: .leading)
                    highlightedText(line)
                        .textStyle(PisaDesign.Typography.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                highlightedText(line)
                    .textStyle(PisaDesign.Typography.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if case .timecode(let display, let seconds) = tokens.first,
                  !tokens.dropFirst().contains(where: {
                      if case .timecode = $0 { return true }
                      return false
                  }) {
            let trailing = tokens.dropFirst().reduce(into: "") { result, token in
                if case .text(let part) = token { result += part }
            }
            let bodyText = String(trailing.drop { $0 == " " || $0 == "\t" })
            if bodyText.isEmpty {
                NoteTimecodeButton(display: display, textScale: textScale) { onJump(seconds, lineIndex) }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.inline) {
                    NoteTimecodeButton(display: display, textScale: textScale) { onJump(seconds, lineIndex) }
                    highlightedText(bodyText)
                        .textStyle(PisaDesign.Typography.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            let pieces = inlinePieces(from: tokens)
            FlowLayout(horizontalSpacing: PisaDesign.Spacing.compact, verticalSpacing: PisaDesign.Spacing.compact) {
                ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                    switch piece {
                    case .word(let word):
                        highlightedText(word)
                            .textStyle(PisaDesign.Typography.body)
                    case .timecode(let display, let seconds):
                        NoteTimecodeButton(display: display, textScale: textScale) { onJump(seconds, lineIndex) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func highlightedText(_ value: String) -> Text {
        searchQuery.isEmpty ? screenText(value) : screenText(value, highlighting: searchQuery)
    }

    private func inlinePieces(from tokens: [MeetingNoteToken]) -> [InlinePiece] {
        var pieces: [InlinePiece] = []
        for token in tokens {
            switch token {
            case .text(let value):
                for word in value.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                    pieces.append(.word(String(word)))
                }
            case .timecode(let display, let seconds):
                pieces.append(.timecode(display: display, seconds: seconds))
            }
        }
        return pieces
    }
}

private struct NoteTimecodeButton: View {
    let display: String
    var textScale: CGFloat = 1
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.controlFocused) private var focused

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        Button(action: action) {
            screenText(verbatim: display)
                .textStyle(PisaDesign.Typography.captionMedium)
                .monospacedDigit()
                .foregroundStyle(Color.moss)
                .padding(.horizontal, PisaDesign.Spacing.compact)
                .padding(.vertical, PisaDesign.Spacing.hairline)
                .background(Color.moss.opacity(hovered || focused ? 0.18 : 0.09), in: shape)
                .contentShape(shape)
        }
        .shapeAwarePlainButton(shape)
        .onHover { hovered = $0 }
        .screenHelp("Перейти к моменту \(display)")
        .accessibilityLabel(typographicText("Перейти к моменту \(display)"))
        .fixedSize()
        .measuredForInterfaceTest(.noteTimecodeLink(display))
    }
}
