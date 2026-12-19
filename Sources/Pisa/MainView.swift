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
                    guard let meeting = state.selected, state.canModify(meeting), !meeting.segments.isEmpty,
                          MeetingPresentation(meeting: meeting, recordingID: state.recordingMeetingID,
                                              savingID: state.savingMeetingID, processingID: state.processingID,
                                              isQueued: state.isQueued(meeting.id), isLivePaused: state.livePaused).showsTranscriptTools else { return event }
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
    private var showsInstallUpdate: Bool { canInstallUpdate && !state.showingSettings && !state.demo }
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
            Rectangle().fill(PisaDesign.Colors.separator).frame(width: 1)
            VStack(spacing: PisaDesign.Spacing.none) {
                topbar
                if state.demo { screenText(L("ДЕМОНСТРАЦИЯ · вымышленные реплики, не настоящая запись")).textStyle(PisaDesign.Typography.microMedium).foregroundStyle(Color.moss).padding(PisaDesign.Spacing.related).frame(maxWidth: .infinity).background(Color.moss.opacity(0.08)) }
                if let meeting = state.selected {
                    MeetingView(meeting: meeting, dateReference: effectiveDateReference,
                                emptyScene: scene, changeEmptyScene: changeScene,
                                showsInstallUpdate: showsInstallUpdate, installUpdate: installUpdate).id(meeting.id)
                } else if context?.screen == .emptyFolder {
                    IllustratedEmptyState(scene: scene, changeScene: changeScene) {
                        SectionHeading(L("В папке пока нет записей"))
                            .measuredForInterfaceTest(.emptySceneHeading)
                    }
                    .padding(.horizontal, PisaDesign.Spacing.page)
                    .overlay(alignment: .topTrailing) { updateInstallOverlay }
                } else {
                    welcome
                        .overlay(alignment: .topTrailing) { updateInstallOverlay }
                }
            }.background(Color.paper)
        }
        .overlay(alignment: .bottomTrailing) {
            if copyFeedbackVisible {
                screenText(L("Расшифровка скопирована"))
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
            ReprocessMeetingSheet(
                initialLanguage: meeting.language ?? state.preferences.meetingLanguage
            ) { selectedLanguage in
                state.reprocessMeeting(meeting.id, language: selectedLanguage)
            }
            .id(meeting.id)
            .reportInterfaceSheetFrames()
        }
        .sheet(item: $state.renameTarget) { meeting in NameEditor(title: L("Переименовать запись"), initial: meeting.headingTitle) { state.rename(meeting, to: $0) } }
        .sheet(item: $state.permanentDeleteTarget) { meeting in
            ConfirmationSheet(
                title: L("Удалить запись?"),
                message: L("Запись и её аудио будут удалены навсегда"),
                actionTitle: L("Удалить"),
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
                screenText(L("Отпустите, чтобы импортировать аудио"))
                    .textStyle(PisaDesign.Typography.dialogTitle)
                    .foregroundStyle(Color.ink)
                screenText(L("M4A, WAV, MP3 и другие записи"))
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
    @ViewBuilder
    private var updateInstallOverlay: some View {
        if showsInstallUpdate {
            UpdateInstallLink(action: installUpdate)
                .padding(.top, PisaDesign.Spacing.related)
                .padding(.trailing, PisaDesign.Spacing.page)
        }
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
                }.actionButton().screenHelp(L("Настройки · ⌘,")).accessibilityLabel(L("Настройки"))
                Button { state.importAudio() } label: {
                    screenLabel(L("Импорт"), systemImage: "tray.and.arrow.down")
                }.actionButton().disabled(state.demo)
                    .screenHelp(L("Импортировать аудио")).accessibilityLabel(L("Импортировать аудио"))
                Button { state.toggleManualRecording() } label: {
                    screenLabel(state.starting ? (state.recordingStarted == nil ? L("Подготовка…") : L("Сохраняю…")) : state.recording ? L("Остановить запись") : L("Начать запись"), systemImage: state.recording ? "stop.fill" : "record.circle")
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
                screenText(L("Вы разговариваете.\nPisa записывает."))
                    .textStyle(PisaDesign.Typography.hero)
                    .measuredForInterfaceTest(.welcomeTitle)
                screenText(L("Записывайте встречи и находите нужное в расшифровке.\nАудио и распознавание — на вашем Mac."))
                    .textStyle(PisaDesign.Typography.secondary)
                    .foregroundStyle(Color.mutedInk)
                    .measuredForInterfaceTest(.welcomeDescription)
                    .padding(.top, PisaDesign.Spacing.content)
                screenButton(L("Настроить")) { state.openSettings() }
                    .actionButton(.primary)
                    .measuredForInterfaceTest(.welcomeAction)
                    .padding(.top, PisaDesign.Spacing.section)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .measuredForInterfaceTest(.welcomeContent)
            Spacer()
            HStack(alignment: .top, spacing: PisaDesign.Spacing.section) {
                feature("lock", L("Локальное распознавание"), L("Расшифровывайте аудио на своём Mac"))
                feature("doc.text", L("Экспорт расшифровок"), L("Сохраняйте Markdown в папку на Mac, в Dropbox или в Obsidian"))
                feature("link", L("Работа через MCP"), L("Получайте от ИИ‑ассистента итоги встреч и список задач"))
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
            ViewThatFits(in: .horizontal) {
                linkLabel(L("Установить обновление"))
                linkLabel(L("Обновить"))
            }
            .foregroundStyle(Color.moss)
            .padding(.vertical, PisaDesign.Spacing.compact)
            .contentShape(Rectangle())
        }
        .textStyle(PisaDesign.Typography.detail)
        .shapeAwarePlainButton()
        .screenHelp(L("Установить обновление"))
    }

    private func linkLabel(_ title: String) -> some View {
        Label {
            screenText(title)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .measuredForInterfaceTest(.updateFooterLink)
        } icon: {
            Image(systemName: "arrow.down.circle")
                .accessibilityHidden(true)
                .measuredForInterfaceTest(.updateFooterIcon)
        }
        .fixedSize(horizontal: true, vertical: false)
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
    let meeting: Meeting
    let dateReference: Date
    var emptyScene: EmptyStateScene? = nil
    var changeEmptyScene: () -> Void = {}
    var showsInstallUpdate = false
    var installUpdate: () -> Void = {}
    @State private var editing: TranscriptSegment?
    @State private var voiceAfterEditing: VoiceMeetingRequest?
    @State private var returnedVoiceSegment: UUID?
    @State private var reviewingTerms = false
    @State private var termCandidates = TermReview.CandidateList()
    @State private var title = ""
    @State private var confirmDeleteAudio = false
    @State private var transcriptSearch = ""
    @State private var hasEditedTranscriptSearch = false
    @State private var transcriptSearchAnalyticsTask: Task<Void, Never>?
    @State private var transcriptSearchReported = false
    @State private var transcriptMatches = TranscriptSearchNavigation(segments: [], query: "")
    @State private var transcriptMatchIndex: Int?
    @State private var transcriptMatchesOnly = false
    @State private var transcriptScrollTrigger = 0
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
    @State private var titleFocused = false
    @State private var transcriptSearchFocused = false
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
    private var finishesRecording: Bool {
        !state.isReprocessing && (meeting.liveCommittedUntil != nil || meeting.source == state.source)
    }
    private var transcriptQuery: String {
        showsTranscriptTools ? transcriptSearch.trimmingCharacters(in: .whitespacesAndNewlines) : ""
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
            scheduleTranscriptSearchAnalytics(query: value)
        })
    }
    private func scheduleTranscriptSearchAnalytics(query: String) {
        transcriptSearchAnalyticsTask?.cancel()
        transcriptSearchAnalyticsTask = nil
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            transcriptSearchReported = false
            return
        }
        guard !transcriptSearchReported, !state.demo else { return }
        transcriptSearchAnalyticsTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            guard !Task.isCancelled, !transcriptSearchReported, !state.demo,
                  !transcriptSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            transcriptSearchReported = true
            Analytics.feature(.transcriptSearched)
        }
    }
    private func resetTranscriptSearchAnalytics() {
        transcriptSearchAnalyticsTask?.cancel()
        transcriptSearchAnalyticsTask = nil
        transcriptSearchReported = false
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
        .onChange(of: canToggleAudio) { _, enabled in
            if !enabled { showsSavedAudio = false }
        }
        .onChange(of: meeting.segments, initial: true) { _, segments in
            playbackSync = TranscriptPlaybackSync(segments)
        }
        .onChange(of: showsTranscriptTools) { _, visible in
            if !visible {
                transcriptSearch = ""
                resetTranscriptSearchAnalytics()
                returnedVoiceSegment = nil
                selectedSpeaker = nil
                showsMeetingDetails = false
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
        .onReceive(state.voiceMeetingEvents, perform: handleVoiceMeetingEvent)
        .onExitCommand {
            showsMeetingDetails = false
            titleFocused = false
            transcriptSearchFocused = false
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        .sheet(isPresented: $confirmDeleteAudio) {
            ConfirmationSheet(
                title: L("Удалить аудио этой встречи?"),
                message: L("Аудио удалится навсегда. Текст и сохранённые голосовые признаки останутся. Прослушать запись или расшифровать её заново будет нельзя."),
                actionTitle: L("Удалить аудио"),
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
        .onChange(of: meeting.id) { _, _ in
            resetTranscriptSearchAnalytics()
        }
        .onDisappear {
            resetTranscriptSearchAnalytics()
        }
    }

    private func meetingBody(
        hasAudio: Bool,
        canToggleAudio: Bool,
        visibleAudioSources: [RecordingAudioSource],
        canPlaySegments: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.none) {
            let metadataSpacing = textScale > 1 ? PisaDesign.Spacing.compact : PisaDesign.Spacing.related
            HStack(spacing: metadataSpacing) {
                HStack(spacing: metadataSpacing) {
                    // Keep the same row height when the audio toggle is absent.
                    screenText(meetingDateLabel(meeting.date, now: dateReference))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.vertical, PisaDesign.Spacing.compact)
                    screenText("·")
                    screenText(displayMeetingSource(meeting.source))
                    if isRecording {
                        screenText("·")
                        recordingLanguagePicker
                    } else if let meetingLanguage = meeting.language, meetingLanguage != state.preferences.meetingLanguage {
                        screenText("·")
                        screenText(meetingLanguage.rawValue.uppercased())
                            .fixedSize(horizontal: true, vertical: false)
                            .screenHelp(Lfmt("Язык расшифровки: %@", meetingLanguage.displayName))
                    }
                    if presentation.allowsSavedAudio {
                        screenText("·")
                        screenText(timecode(meeting.duration)).monospacedDigit()
                            .fixedSize(horizontal: true, vertical: false)
                        screenText("·")
                        audioStatus(hasAudio: hasAudio, canToggleAudio: canToggleAudio)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: PisaDesign.Spacing.none)
                if state.demo { screenButton(L("Закрыть пример")) { state.showDemo() }.actionButton(size: .small) }
                else if showsInstallUpdate { UpdateInstallLink(action: installUpdate) }
            }
            .lineLimit(1)
            .textStyle(PisaDesign.Typography.detail)
            .foregroundStyle(Color.mutedInk)
            .measuredForInterfaceTest(.meetingMetadata)
            .padding(.bottom, PisaDesign.Spacing.related)
            SingleLineTextField(
                title: L("Название встречи"),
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
                                         hasAudio: hasAudio, canPlaySegments: canPlaySegments)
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
            .padding(.top, showsTranscriptStatus ? PisaDesign.Spacing.inline : PisaDesign.Spacing.content)
        }
        .padding(.top, PisaDesign.Spacing.related)
        .padding(.horizontal, PisaDesign.Spacing.page)
        .background(SlimScrollbars().allowsHitTesting(false))
    }

    private var recordingLanguagePicker: some View {
        let selectedLanguage = meeting.language ?? state.preferences.meetingLanguage
        return NativeActionMenu(items: {
            MeetingLanguage.allCases.map { lang in
                let item = NativeActionMenuItem(lang.displayName, enabled: true) {
                    state.setMeetingLanguage(lang, for: meeting.id)
                }
                item.state = lang == selectedLanguage ? .on : .off
                return item
            }
        }) {
            HStack(spacing: PisaDesign.Spacing.compact) {
                screenLabel(Lfmt("Язык встречи: %@", selectedLanguage.displayName), systemImage: "globe")
                Image(systemName: "chevron.down")
                    .textStyle(PisaDesign.Typography.footnoteMedium)
                    .offset(y: 1.5 * textScale)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, PisaDesign.Spacing.compact)
            .contentShape(Rectangle())
        }
        .buttonStyle(AccentIconStyle())
        .controlKeyboardFocus()
        .fixedSize()
        .accessibilityLabel(Lfmt("Язык встречи: %@", selectedLanguage.displayName))
        .measuredForInterfaceTest(.recordingLanguageMenu)
        .screenHelp(L("Изменить язык распознавания для этой встречи"))
    }

    @ViewBuilder
    private func audioStatus(hasAudio: Bool, canToggleAudio: Bool) -> some View {
        if canToggleAudio {
            Button(action: toggleSavedAudio) {
                HStack(spacing: PisaDesign.Spacing.compact) {
                    screenLabel(L("Аудио сохранено"), systemImage: "waveform")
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
            .accessibilityValue(showsSavedAudio ? L("Плеер открыт") : L("Плеер закрыт"))
            .measuredForInterfaceTest(.audioToggle)
            .screenHelp(showsSavedAudio ? L("Свернуть плеер") : L("Показать плеер"))
        } else {
            screenLabel(hasAudio ? L("Аудио сохранено") : L("Без аудио"), systemImage: "waveform")
                .fixedSize()
        }
    }

    private func toggleSavedAudio() {
        showsSavedAudio.toggle()
        if !showsSavedAudio { audioPlaybackRequest = nil }
    }

    private var savedAudioTranscriptionTitle: String {
        switch state.modelSetup.phase {
        case .checking: return L("Проверяем модели…")
        case .downloading: return L("Загружаем модели…")
        case .available, .failed: return L("Добавить модель")
        case .ready:
            return meeting.status == .failed || meeting.liveCommittedUntil != nil ? L("Продолжить расшифровку") : L("Расшифровать")
        }
    }

    private func savedAudioPlayer(sources: [RecordingAudioSource], isInline: Bool = false) -> some View {
        SavedAudioPlayer(meetingID: meeting.id, sources: sources, isInline: isInline,
                         transcript: playbackSync,
                         searchMatches: transcriptQuery.isEmpty ? [] : Set(transcriptMatches.segmentIDs),
                         request: $audioPlaybackRequest, activeSegmentID: $activePlaybackSegmentID,
                         isPlaying: $isPlayingSavedAudio, followsTranscript: $followsPlayback,
                         resumeFollowing: resumeFollowingPlayback)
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

    private func transcriptColumn(showsDetailsButton: Bool, audioSources: [RecordingAudioSource],
                                  hasAudio: Bool, canPlaySegments: Bool) -> some View {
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
            if isRecording {
                Rectangle()
                    .fill(PisaDesign.Colors.separator)
                    .frame(height: 1)
                    .accessibilityHidden(true)
                    .measuredForInterfaceTest(.recordingHeaderSeparator)
            }
            ZStack {
                if meeting.segments.isEmpty {
                    if isRecording || isSaving || isTranscribing || isQueued {
                        IllustratedEmptyState(scene: emptyScene, changeScene: changeEmptyScene) {
                            SectionHeading(isRecording && (isTranscribing || isLivePaused) ? L("Здесь появится черновик") : L("Здесь появится расшифровка"))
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
                            SectionHeading(meeting.status == .failed ? (hasAudio ? L("Обработка не завершена") : L("Запись не началась")) : L("Аудио сохранено"), style: .dialog)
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
                                screenButton(title) { state.enqueue(meeting.id) }
                                    .actionButton(.primary).controlSize(.large)
                                    .disabled(state.modelSetup.busy)
                                    .measuredForInterfaceTest(.savedAudioTranscriptionAction(title))
                            }
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
                                ForEach(segments) { segment in
                                    transcriptSegmentRow(segment, canPlay: canPlaySegments, isActiveMatch: activeMatch == segment.id, query: query)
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
                                    SectionHeading(L("Реплики не найдены"))
                                        .measuredForInterfaceTest(.transcriptNoMatches)
                                    if isFilteringSpeakers {
                                        resetSpeakerFilter(measurement: .emptyTranscriptSpeakerReset)
                                    }
                                }
                            }
                        }
                        // Give the highlight room inside the scroll view while keeping rows aligned.
                        .padding(.leading, -PisaDesign.Spacing.inline)
                        .onAppear { revealSource(using: proxy) }
                        .onChange(of: state.sourceReveal) { _, _ in revealSource(using: proxy) }
                        .task(id: transcriptScrollTrigger) {
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            if let returnedVoiceSegment {
                                var transaction = Transaction(animation: nil)
                                transaction.disablesAnimations = true
                                withTransaction(transaction) { proxy.scrollTo(returnedVoiceSegment, anchor: .center) }
                                return
                            }
                            guard !transcriptQuery.isEmpty, let target = activeTranscriptMatch else { return }
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { proxy.scrollTo(target, anchor: .center) }
                        }
                        .onChange(of: state.focusTranscriptSearchTrigger) { _, _ in
                            guard NSApp.keyWindow?.attachedSheet == nil,
                                  showsTranscriptTools, !meeting.segments.isEmpty else { return }
                            transcriptSearchFocused = true
                            DispatchQueue.main.async {
                                (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
                            }
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: meeting.segments.isEmpty)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: state.transcriptSearchRequest, initial: true) { _, request in
            guard let request, request.meetingID == meeting.id, !hasEditedTranscriptSearch else { return }
            returnedVoiceSegment = nil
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

    private func transcriptSegmentRow(_ segment: TranscriptSegment, canPlay: Bool, isActiveMatch: Bool, query: String) -> some View {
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
        resetTranscriptSearchAnalytics()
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

    @ViewBuilder
    private func transcriptTools(showsDetailsButton: Bool) -> some View {
        if !meeting.segments.isEmpty || showsDetailsButton || isFilteringSpeakers {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                if !meeting.segments.isEmpty || showsDetailsButton {
                    VStack(alignment: .trailing, spacing: PisaDesign.Spacing.compact) {
                        HStack(spacing: PisaDesign.Spacing.inline) {
                            if !meeting.segments.isEmpty {
                                SearchField(title: L("Поиск внутри записи"), text: transcriptSearchInput,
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
                if isFilteringSpeakers, let selectedSpeaker {
                    HStack(alignment: .center, spacing: PisaDesign.Spacing.inline) {
                        screenText(Lfmt("Собеседник: %@", displaySpeakerName(selectedSpeaker)))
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

    private var transcriptSearchNavigation: some View {
        let count = transcriptMatchIndex.map { Lfmt("%lld из %lld", Int64($0 + 1), Int64(transcriptMatches.count)) } ?? L("Нет совпадений")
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
            transcriptSearchModeButton(L("В контексте"), matchesOnly: false)
                .measuredForInterfaceTest(.transcriptSearchContext)
            transcriptSearchModeButton(L("Только совпадения"), matchesOnly: true)
                .measuredForInterfaceTest(.transcriptSearchMatches)
        }
        .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
    }

    private func transcriptMatchButton(forward: Bool) -> some View {
        let label = forward ? L("Следующее совпадение") : L("Предыдущее совпадение")
        let help = forward ? L("Следующее совпадение (Enter)") : L("Предыдущее совпадение (⇧Enter)")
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
        .screenHelp(help)
        .measuredForInterfaceTest(forward ? .transcriptSearchNext : .transcriptSearchPrevious)
    }

    private func transcriptSearchModeButton(_ label: String, matchesOnly: Bool) -> some View {
        let selected = transcriptMatchesOnly == matchesOnly
        return Button {
            guard !selected else { return }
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
            screenLabel(L("Детали"), systemImage: "sidebar.right").fixedSize()
        }
        .actionButton()
        .accessibilityValue(showsMeetingDetails ? L("Открыто") : L("Закрыто"))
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
                                          label: isSaving ? L("Сохранение записи") : isLive ? L("Доля обработанного аудио") : L("Ход расшифровки"),
                                          caption: transcriptionDetail,
                                          roundsDown: isLive,
                                          active: isSaving || state.isProgressActivelyAdvancing)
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
                screenButton(L("Продолжить расшифровку")) { state.enqueue(meeting.id) }.actionButton(.primary)
                    .disabled(!state.canModify(meeting) || state.modelSetup.busy)
                    .measuredForInterfaceTest(.transcriptionStatusAction)
            }
            if isRecording && (isTranscribing || isLivePaused) {
                screenButton(state.livePaused ? L("Продолжить расшифровку") : L("Приостановить расшифровку")) {
                    state.toggleLivePause()
                }.actionButton()
            } else if canStartLiveTranscription {
                liveTranscriptionButton
            } else if isQueued || (isTranscribing && !isSaving) {
                HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.related) {
                    if state.canUseTurboTranscription(meeting.id) {
                        screenToggle(compact ? L("Турбо") : L("Турбо-режим"), isOn: Binding(
                            get: { state.isTurboTranscriptionEnabled(for: meeting.id) },
                            set: { state.setTurboTranscription($0, for: meeting.id) }
                        ))
                        .textStyle(PisaDesign.Typography.detail)
                        .disabled(isStoppingProcessing)
                        .accessibilityLabel(L("Турбо-режим"))
                        .screenHelp(L("Повышает приоритет распознавания. Mac может нагреваться сильнее."))
                    }
                    if isQueued {
                        screenButton(L("Убрать из очереди")) { state.cancelQueued(meeting.id) }.actionButton()
                    } else {
                        let label = isStoppingProcessing ? L("Останавливаю…") : L("Остановить обработку")
                        let title = compact && !isStoppingProcessing ? L("Остановить") : label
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
        case .savedAudio(let value): (label, fraction) = (L("Обработано аудио"), value)
        case .batch(let value): (label, fraction) = (L("Ход обработки"), value)
        }
        return TranscriptionProgress(fraction: fraction, label: label, caption: label, roundsDown: true)
    }
    private var liveTranscriptionButton: some View {
        screenButton((meeting.liveCommittedUntil ?? 0) > 0 ? L("Продолжить расшифровку") : L("Начать расшифровку")) {
            state.enqueue(meeting.id)
        }.actionButton(.primary)
    }
    private var transcriptStatusTitle: String {
        if isSaving { return L("Сохраняю запись") }
        if isQueued { return L("В очереди на расшифровку") }
        if isLivePaused { return L("Расшифровка на паузе. Запись\u{00a0}продолжается.") }
        if isTranscribing {
            if isRecording && !state.liveStatus.isEmpty { return state.liveStatus }
            if state.liveStatus == L("Собираю расшифровку") || state.liveStatus == "Собираю расшифровку" { return L("Собираю расшифровку") }
            let isLive = !state.liveStatus.isEmpty
            return TranscriptionStatus.title(fraction: isLive ? liveAudioProgress : processingProgress,
                                             roundsDown: isLive, phase: isLive ? "" : state.phase)
        }
        return L("Расшифровка не завершена")
    }
    private var transcriptionDetail: String? {
        guard isTranscribing, !isRecording, !isSaving else { return nil }
        if !state.liveStatus.isEmpty { return L("Доля обработанного аудио") }
        if !state.phase.isEmpty { return state.phase }
        return finishesRecording ? L("Запись сохранена") : nil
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
                    Eyebrow(L("ДЕЙСТВИЯ"))
                }
                VStack(spacing: PisaDesign.Spacing.inline) {
                    Button {
                        showsMeetingDetails = false
                        let target = selectedSpeaker.map(VoiceMeetingRequest.Target.speaker) ?? .automatic
                        state.voiceMeeting = VoiceMeetingRequest(meetingID: meeting.id, target: target)
                    } label: {
                        detailsActionLabel(L("Разметить голоса"), iconName: "person.wave.2")
                    }
                    .actionButton(size: buttonSize)
                    .disabled(participants.isEmpty || !state.canModify(meeting))
                    .measuredForInterfaceTest(.firstMeetingAction)

                    Button {
                        guard termReviewInput != nil else { return }
                        showsMeetingDetails = false
                        reviewingTerms = true
                    } label: {
                        detailsActionLabel(L("Разметить термины"), iconName: "text.magnifyingglass")
                    }
                    .actionButton(size: buttonSize)
                    .disabled(!state.canReviewTerms(meeting))

                    NativeActionMenu {
                        actions.folderMenuItems { showsMeetingDetails = false }
                    } label: {
                        detailsActionLabel(folder?.name ?? L("Папка"), iconName: folder?.iconName ?? "folder", hasMenu: true)
                    }
                    .actionButton(size: buttonSize)
                    .disabled(!state.canModify(meeting))
                    .screenHelp(folder?.name ?? L("Переместить в папку"))

                    NativeActionMenu {
                        actions.shareMenuItems { showsMeetingDetails = false }
                    } label: {
                        detailsActionLabel(L("Поделиться"), iconName: "square.and.arrow.up", hasMenu: true)
                    }
                    .actionButton(size: buttonSize)
                    .disabled(!actions.canShare)

                    NativeActionMenu {
                        meetingMenuItems
                    } label: {
                        detailsActionLabel(L("Ещё"), iconName: "ellipsis", hasMenu: true)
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
                            Eyebrow(L("СОБЕСЕДНИКИ"))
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
                                let next = selectedSpeaker == participant.speaker ? nil : participant.speaker
                                selectedSpeaker = next
                                if next != nil, !state.demo { Analytics.feature(.speakerFiltered) }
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
                NativeActionMenuItem(L("Переименовать"), enabled: state.canRename(meeting)) {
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
            let title = state.library.audioSize(for: meeting).map {
                Lfmt("Удалить аудио (%@)", meetingAudioSizeLabel($0))
            } ?? L("Удалить аудио")
            items.append(NativeActionMenuItem(title) {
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
        screenText(L("Сбросить"))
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
        .screenHelp(L("Сбросить фильтр по собеседнику"))
        .fixedSize()
    }
}

private struct SpeakerTalkTimeRow: View {
    let participant: SpeakerTalkTime
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let displayedSpeaker = displaySpeakerName(participant.speaker)
        let statistics = "\(participant.durationLabel) · \(participant.percentageLabel)"
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        Button(action: action) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                ZStack(alignment: .leading) {
                    screenText(displayedSpeaker)
                        .textStyle(PisaDesign.Typography.detail)
                        .opacity(selected ? 0 : 1)
                        .accessibilityHidden(selected)
                    screenText(displayedSpeaker)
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
        .accessibilityLabel(screenText(displayedSpeaker))
        .accessibilityValue(screenText(statistics))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .screenHelp("\(displayedSpeaker) · \(statistics)")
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
    let query: String
    let timecodeWidth: CGFloat
    let reduceMotion: Bool
    let onPlay: () -> Void
    let onEdit: () -> Void
    let onRename: () -> Void
    @State private var hovered = false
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
                let label = isPlaying ? L("Пауза") : L("Воспроизвести с этой реплики")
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
                    speakerName
                    segmentBodyText
                }
                if showsTranscriptTools {
                    Button(action: onEdit) {
                        SegmentEditIcon(hovered: showsHoverActions)
                    }
                    .buttonStyle(AccentIconStyle())
                    .controlKeyboardFocus()
                    .disabled(!canEdit)
                    .screenHelp(L("Исправить реплику…"))
                    .accessibilityLabel(typographicText(L("Исправить реплику…")))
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
            }
            RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                .fill(PisaDesign.Colors.actionInk.opacity(isActive ? 0.10 : 0))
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
        let displayedSpeaker = displaySpeakerName(segment.speaker)
        let label = screenText(displayedSpeaker, highlighting: query)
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
            .accessibilityLabel(typographicText(displayedSpeaker))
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
                Capsule().fill(PisaDesign.Colors.secondaryAction)
                    .overlay(alignment: .leading) {
                        if let fraction {
                            let fillWidth = fraction > 0 ? min(width, max(PisaDesign.Metrics.progressHeight, width * fraction)) : 0
                            Capsule().fill(Color.moss)
                                .frame(width: fillWidth)
                                .measuredForInterfaceTest(.transcriptionProgressFill)
                                .animation(active && !reduceMotion && fraction < 1 ? .linear(duration: 0.10) : nil, value: fraction)
                        } else {
                            let segmentWidth = width * 0.25
                            let paused = reduceMotion || !active
                            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: paused)) { context in
                                let cycle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
                                let offset = paused ? (width - segmentWidth) / 2 : (width + segmentWidth) * cycle - segmentWidth
                                Capsule().fill(Color.moss).frame(width: segmentWidth).offset(x: offset)
                            }
                        }
                    }
                    .clipShape(Capsule())
            }
            .frame(height: PisaDesign.Metrics.progressHeight)
            .measuredForInterfaceTest(.transcriptionProgressTrack)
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
    return L("Переименовать…")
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
            SectionHeading(L("Исправить реплику"), style: .dialog)
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                HStack(spacing: PisaDesign.Spacing.related) {
                    screenText(displaySpeakerName(segment.speaker)).textStyle(PisaDesign.Typography.detailStrong)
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
                    .accessibilityLabel(L("Текст реплики"))
            }
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                if hasSaveError {
                    screenText(L("Не удалось сохранить текст. Черновик остался в редакторе."))
                        .textStyle(PisaDesign.Typography.caption)
                        .foregroundStyle(SettingsStatusTone.error.foreground)
                        .measuredForInterfaceTest(.segmentSaveError)
                }
                if confirmsRename {
                    renameConfirmation
                } else {
                    HStack(spacing: PisaDesign.Spacing.related) {
                        screenButton(L("Отмена")) { dismiss() }.actionButton().keyboardShortcut(.cancelAction)
                        Spacer()
                        screenButton(L("Сохранить")) { saveDraft(then: { dismiss() }) }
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
            SupportingText(empty ? L("Текст реплики стёрт. Вернитесь к правке или продолжите с прежним текстом.")
                           : L("Текст реплики изменён. Сохраните его, чтобы перейти к имени участника."),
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
        screenButton(L("Вернуться к правке")) {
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
            screenButton(L("Отбросить правку и перейти"), action: onRename)
                .actionButton()
                .fixedSize(horizontal: true, vertical: false)
                .measuredForInterfaceTest(.segmentDiscardAndContinue)
        } else {
            screenButton(L("Сохранить текст и перейти")) { saveDraft(then: onRename) }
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
        let micDetails = monitor.microphoneName.map {
            Lfmt("%@. %@", $0, signalDescription(monitor.microphone))
        } ?? signalDescription(monitor.microphone)
        return HStack(spacing: PisaDesign.Spacing.related) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                Circle().fill(Color.recordingRed).frame(width: 7, height: 7)
                    .accessibilityLabel(L("Идёт запись"))
                    .accessibilityHidden(!compact)
                HStack(alignment: .firstTextBaseline, spacing: PisaDesign.Spacing.inline) {
                    if !compact {
                        screenText(L("Идёт запись"))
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
            .accessibilityLabel(L("Уровни записи"))
            .accessibilityValue(Lfmt("Микрофон: %@. Системный звук: %@", micDetails, signalDescription(monitor.system)))
            .screenHelp(L("Показать дорожки микрофона и системного звука"))
            .popover(isPresented: $showsWaveforms, arrowEdge: .bottom) {
                RecordingWaveformView(monitor: monitor)
            }
        }.fixedSize(horizontal: true, vertical: false)
    }

    private func missingSignal(_ track: AudioMeterTrack) -> Bool {
        monitor.now - monitor.began >= 3 && !track.isFresh(now: monitor.now)
    }
    private func signalDescription(_ track: AudioMeterTrack) -> String {
        if missingSignal(track) { return L("Нет новых данных") }
        return Lfmt("Записано %@", timecode(track.seconds))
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
            SectionHeading(L("Уровни записи"))
            lane(L("Микрофон"), icon: "mic", track: monitor.microphone, color: .moss)
            lane(L("Системный звук"), icon: "speaker.wave.2", track: monitor.system, color: PisaDesign.Colors.mutedInk.opacity(0.85))
        }.padding(PisaDesign.Spacing.section).frame(width: 500).popupCanvas()
    }
    private func lane(_ title: String, icon: String, track: AudioMeterTrack, color: Color) -> some View {
        let fresh = track.isFresh(now: monitor.now)
        let waiting = monitor.now - monitor.began < 3
        let status = !fresh && !waiting ? L("Нет новых данных") : ""
        let recorded = Lfmt("Записано %@", timecode(track.seconds))
        let micName = icon == "mic" ? monitor.microphoneName.flatMap { $0.isEmpty ? nil : $0 } : nil
        let accessibilityParts = [title, micName, status.isEmpty ? nil : status, recorded].compactMap { $0 }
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
                screenText(L("записано")).textStyle(PisaDesign.Typography.footnote).foregroundStyle(Color.mutedInk)
            }.frame(width: 66 * max(1, textScale), alignment: .trailing)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityParts.joined(separator: ". "))
            .screenHelp(L("Уровень звука после записи в аудиофайл. Нет новых данных — проверьте источник; системный звук может отсутствовать, когда приложения молчат."))
    }
}

struct ReprocessMeetingSheet: View {
    let initialLanguage: MeetingLanguage
    let confirm: (MeetingLanguage) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTextScale) private var textScale
    @State private var selectedLanguage: MeetingLanguage
    @State private var tabOrder = WindowTabOrder()
    @FocusState private var cancelFocused: Bool

    static func dialogWidth(for textScale: CGFloat) -> CGFloat {
        520 * max(1, textScale)
    }

    init(initialLanguage: MeetingLanguage, confirm: @escaping (MeetingLanguage) -> Void) {
        self.initialLanguage = initialLanguage
        self.confirm = confirm
        _selectedLanguage = State(initialValue: initialLanguage)
    }

    static func languageMenuItems(selected: MeetingLanguage, select: @escaping (MeetingLanguage) -> Void) -> [NSMenuItem] {
        MeetingLanguage.allCases.map { lang in
            let item = NativeActionMenuItem(lang.displayName, enabled: true) {
                select(lang)
            }
            item.state = lang == selected ? .on : .off
            return item
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            SectionHeading(
                L("Расшифровать встречу заново?"),
                subtitle: L("Текущий текст, исправления и разметка участников будут заменены. Аудио сохранится."),
                style: .dialog
            )
            HStack(alignment: .center, spacing: PisaDesign.Spacing.related) {
                NativeActionMenu(items: {
                    Self.languageMenuItems(selected: selectedLanguage) { selectedLanguage = $0 }
                }) {
                    HStack(spacing: PisaDesign.Spacing.compact) {
                        screenLabel(selectedLanguage.displayName, systemImage: "globe")
                        Image(systemName: "chevron.down")
                            .textStyle(PisaDesign.Typography.footnoteMedium)
                            .offset(y: 1.5 * textScale)
                            .accessibilityHidden(true)
                    }
                    .textStyle(PisaDesign.Typography.button)
                    .padding(.horizontal, PisaDesign.Spacing.inline)
                    .frame(minHeight: PisaDesign.Metrics.regularHeight)
                    .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                }
                .buttonStyle(AccentIconStyle())
                .controlKeyboardFocus()
                .fixedSize()
                .accessibilityLabel(Lfmt("Язык расшифровки: %@", selectedLanguage.displayName))
                .screenHelp(L("Изменить язык распознавания для этой встречи"))
                .measuredForInterfaceTest(.reprocessLanguageMenu)
                .padding(.leading, -PisaDesign.Spacing.inline)
                .background(TabOrderRegion(order: tabOrder, role: .region(0)))

                Spacer(minLength: PisaDesign.Spacing.inline)

                HStack(spacing: PisaDesign.Spacing.related) {
                    screenButton(L("Отмена"), role: .cancel) { dismiss() }
                        .actionButton().focused($cancelFocused)
                        .keyboardShortcut(.cancelAction)
                        .onKeyPress(.return) { dismiss(); return .handled }
                        .measuredForInterfaceTest(.reprocessCancel)
                    screenButton(L("Расшифровать заново")) {
                        dismiss()
                        confirm(selectedLanguage)
                    }
                    .actionButton(.primary)
                    .measuredForInterfaceTest(.reprocessConfirm)
                }
                .background(TabOrderRegion(order: tabOrder, role: .region(1)))
            }
        }
        .dialogContent()
        .frame(width: Self.dialogWidth(for: textScale))
        .focusEffectDisabled()
        .defaultFocus($cancelFocused, true)
        .background(TabOrderRegion(order: tabOrder, role: .installer))
    }
}
