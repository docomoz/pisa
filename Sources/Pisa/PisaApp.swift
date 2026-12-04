import SwiftUI
import AppKit

struct PisaApp: App {
    @NSApplicationDelegateAdaptor(PisaDelegate.self) private var delegate
    @StateObject private var state = AppState()
    @ObservedObject private var updates = AppUpdates.shared
    @AppStorage("appTextSize") private var textSize = AppTextSize.normal
    var body: some Scene {
        Window("Pisa", id: "main") {
            MainView(installUpdate: updates.check, canInstallUpdate: updates.canInstallUpdate)
                .environmentObject(state).frame(minWidth: 980, minHeight: 660)
                .background(MainWindowConnection(state: state, delegate: delegate).allowsHitTesting(false))
                .pisaAppearance()
                .environment(\.locale, Locale(identifier: "ru_RU"))
                .alert(state.permissionIssue == nil ? "Pisa" : "Нужно разрешение macOS", isPresented: Binding(get: { state.message != nil || state.permissionIssue != nil }, set: { if !$0 { state.message = nil; state.permissionIssue = nil } })) {
                    if let permission = state.permissionIssue {
                        screenButton("Открыть настройки") { NSWorkspace.shared.open(permission.settingsURL) }
                        screenButton("Позже", role: .cancel) { }
                    } else {
                        screenButton("Понятно", role: .cancel) { }
                    }
                } message: { screenText(state.permissionIssue?.localizedDescription ?? state.message ?? "") }
                .background(
                    Color.clear
                        .allowsHitTesting(false)
                        .alert("Pisa", isPresented: Binding(get: { state.quitBlocker != nil }, set: { if !$0 { state.clearQuitBlockerPresentation() } }), presenting: state.quitBlocker) { blocker in
                            switch blocker {
                            case .recording(let meetingID, _):
                                if let id = meetingID, !state.isMeetingVisibleInCurrentScope(id) {
                                    screenButton("Показать запись") { state.revealMeeting(id) }
                                }
                                screenButton("Понятно", role: .cancel) { state.dismissQuitBlocker() }
                            case .saving:
                                screenButton("Понятно", role: .cancel) { state.dismissQuitBlocker() }
                            case .processing(let id, _, false):
                                screenButton("Остановить и выйти", role: .destructive) { state.stopProcessingAndTerminate(for: id) }
                                if !state.isMeetingVisibleInCurrentScope(id) {
                                    screenButton("Показать встречу") { state.revealMeeting(id) }
                                }
                                screenButton("Отмена", role: .cancel) { state.dismissQuitBlocker() }
                            case .processing(_, _, true):
                                screenButton("Закрыть сейчас", role: .destructive) { state.forceTerminateNow() }
                                screenButton("Подождать", role: .cancel) { state.dismissQuitBlocker() }
                            }
                        } message: { blocker in
                            screenText(blocker.message)
                        }
                )
                .sheet(item: $state.sourceNotice) { notice in
                    SourceNoticeView(message: notice.message)
                }
                .sheet(isPresented: Binding(get: { state.modelSetup.presented }, set: { state.modelSetup.presented = $0 })) {
                    ModelSetupView(setup: state.modelSetup, onReady: { state.modelInstallationCompleted() })
                }
                .environment(\.appTextScale, AppTextSize.factor(for: textSize))
                .focusEffectDisabled()
        }
        .defaultSize(width: 1200, height: 800)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appInfo) {
                screenButton("О программе Pisa") {
                    delegate.showAboutWindow()
                }
                screenButton("Проверить обновления…") { updates.check() }
                    .disabled(!updates.canCheck)
            }
            CommandGroup(replacing: .newItem) { screenButton("Импортировать аудио…") { state.importAudio() }.keyboardShortcut("o") }
            CommandGroup(after: .textEditing) {
                screenButton("Найти в записи") { state.focusTranscriptSearchTrigger &+= 1 }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(!isMainWindowKey || state.selected.map {
                        $0.status == .ready && !$0.segments.isEmpty && state.canModify($0)
                    } != true)
                screenButton("Найти в библиотеке") { state.focusLibrarySearchTrigger &+= 1 }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(!isMainWindowKey)
                screenButton("Скопировать расшифровку") {
                    if let meeting = state.selected { _ = state.copyTranscript(meeting) }
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(state.selected.map { state.canExport($0) } != true)
                screenButton("Воспроизвести или приостановить (Пробел)") { togglePlaybackShortcut() }
                    .disabled(!canHandlePlaybackShortcut)
            }
            CommandGroup(after: .toolbar) {
                screenButton("Увеличить текст") { changeTextSize(by: AppTextSize.step) }.keyboardShortcut("+")
                    .disabled(textSize >= AppTextSize.limits.upperBound)
                screenButton("Уменьшить текст") { changeTextSize(by: -AppTextSize.step) }.keyboardShortcut("-")
                    .disabled(textSize <= AppTextSize.limits.lowerBound)
                screenButton("Обычный размер текста") { textSize = AppTextSize.normal }.keyboardShortcut("0")
                    .disabled(textSize == AppTextSize.normal)
            }
            CommandGroup(after: .windowList) {
                screenButton("На всю ширину") {
                    guard let window = NSApp.mainWindow, let screen = window.screen,
                          !window.styleMask.contains(.fullScreen) else { return }
                    var frame = window.frame
                    frame.origin.x = screen.visibleFrame.minX
                    frame.size.width = screen.visibleFrame.width
                    window.setFrame(frame, display: true, animate: true)
                }
                screenButton("Показать меню записи") { delegate.showStatusMenu() }.keyboardShortcut("r", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appSettings) { screenButton("Настройки") { state.openSettings() }.keyboardShortcut(",") }
        }
    }

    private func changeTextSize(by step: Int) {
        textSize = AppTextSize.clamp(AppTextSize.clamp(textSize) + step)
    }

    private var isMainWindowKey: Bool {
        guard let window = NSApp.keyWindow, window.attachedSheet == nil else { return false }
        return window.identifier != SettingsWindowController.windowIdentifier
            && window.identifier != AboutWindowController.windowIdentifier
    }

    private var canHandlePlaybackShortcut: Bool {
        guard isMainWindowKey, let window = NSApp.keyWindow,
              GlobalSpacePlaybackPolicy.shouldHandleGlobalSpacePlayback(firstResponder: window.firstResponder),
              let meeting = state.selected, !state.demo, !state.recording, !state.starting,
              state.hasAudio(meeting) else { return false }
        return true
    }

    private func togglePlaybackShortcut() {
        guard canHandlePlaybackShortcut else { return }
        if state.playingSegmentID != nil { state.stopPlayback() }
        else { state.savedAudioPlaybackTrigger &+= 1 }
    }
}
struct SourceNoticeView: View {
    let message: String
    @Environment(\.dismiss) private var dismiss
    @FocusState private var buttonFocused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            SectionHeading("Ссылка на фрагмент", subtitle: message, style: .dialog)
            HStack(spacing: PisaDesign.Spacing.related) {
                Spacer(minLength: PisaDesign.Spacing.none)
                screenButton("Понятно") { dismiss() }
                    .actionButton(.primary).focused($buttonFocused)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .dialogContent().frame(width: 480)
        .defaultFocus($buttonFocused, true)
        .onExitCommand { dismiss() }
    }
}
private struct MainWindowConnection: View {
    let state: AppState
    let delegate: PisaDelegate
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Color.clear.onAppear { delegate.connect(state, openMain: { openWindow(id: "main") }); state.modelSetup.check() }
    }
}

struct RecordingElapsed: View {
    @Environment(\.appTextScale) private var textScale
    let started: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { clock in
            screenText(recordingTimecode(clock.date.timeIntervalSince(started))).textStyle(PisaDesign.Typography.elapsed)
        }.frame(
            width: PisaDesign.Metrics.elapsedWidth * max(1, textScale),
            height: PisaDesign.Metrics.elapsedHeight * max(1, textScale),
            alignment: .leading
        )
    }
}
@MainActor
final class PisaDelegate: NSObject, NSApplicationDelegate {
    weak var state: AppState?
    private let aboutWindow = AboutWindowController()
    private let settingsWindow = SettingsWindowController()
    private var statusController: StatusBarController?
    private var dockIconController: DockIconController?
    private var quitShortcutMonitor: Any?
    private var openMain: (() -> Void)?
    private var pendingURLs: [URL] = []

    private var mainWindow: NSWindow? {
        NSApp.windows.first {
            $0.canBecomeMain &&
                $0.identifier != SettingsWindowController.windowIdentifier &&
                $0.identifier != AboutWindowController.windowIdentifier
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingURLs.append(contentsOf: urls)
        deliverURLs()
    }
    private func deliverURLs() {
        guard let state, openMain != nil else { return }
        guard !pendingURLs.isEmpty else { return }
        focusMainWindow()
        let urls = pendingURLs
        pendingURLs.removeAll()
        let fileURLs = urls.filter(\.isFileURL)
        if !fileURLs.isEmpty { state.importAudioURLs(fileURLs) }
        for url in urls where !url.isFileURL { state.openSource(url) }
    }
    func connectSettings(_ state: AppState) {
        state.onOpenSettings = { [weak self, weak state] section in
            guard let self, let state else { return }
            self.settingsWindow.show(state: state, section: section)
        }
        state.onCloseSettings = { [weak self] in
            self?.settingsWindow.close()
        }
    }
    func connect(_ state: AppState, openMain: @escaping () -> Void) {
        self.state = state
        Analytics.startMCPTracking(root: state.library.root)
        self.openMain = openMain
        connectSettings(state)
        state.onFocusMainWindow = { [weak self] in
            self?.focusMainWindow()
        }
        state.onOpenAbout = { [weak self] in
            self?.showAboutWindow()
        }
        deliverURLs()
        if statusController == nil { statusController = StatusBarController(state: state, openMain: openMain) }
        if dockIconController == nil { dockIconController = DockIconController(state: state) }
    }
    func focusMainWindow() {
        let hadWindow = mainWindow != nil
        openMain?()
        NSApp.activate(ignoringOtherApps: true)
        if let window = mainWindow {
            window.makeKeyAndOrderFront(nil)
        } else if !hadWindow {
            DispatchQueue.main.async { [weak self] in
                NSApp.activate(ignoringOtherApps: true)
                self?.mainWindow?.makeKeyAndOrderFront(nil)
            }
        }
    }
    func showStatusMenu() { statusController?.showMenu() }
    func showAboutWindow() { aboutWindow.show() }
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppAppearance.applyCurrent()
        quitShortcutMonitor = QuitShortcut.install { QuitShortcut.terminate(NSApp) }
        AppUpdates.shared.start()
        Analytics.appLaunched()
        if dockIconController == nil,
           let url = Bundle.main.url(forResource: "PisaPlain", withExtension: "icns") {
            NSApp.applicationIconImage = NSImage(contentsOf: url)
        }
        DispatchQueue.main.async {
            // Start without highlighting a toolbar action; Tab still enables keyboard navigation.
            self.mainWindow?.makeFirstResponder(nil)
        }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        Analytics.appActivated()
    }
    func applicationWillTerminate(_ notification: Notification) {
        dockIconController?.invalidate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let state else { return .terminateNow }
        if state.consumeForceTerminateAuthorization() {
            state.cancelBackgroundMaintenance()
            return .terminateNow
        }
        if let blocker = state.activeQuitBlocker() {
            state.presentQuitBlocker(blocker)
            focusMainWindow()
            sender.activate(ignoringOtherApps: true)
            return .terminateCancel
        }
        state.cancelBackgroundMaintenance()
        if state.modelSetup.busy || state.launchAtLogin.hasPendingChange {
            Task { @MainActor in
                if state.modelSetup.busy { await state.modelSetup.cancelAndWait() }
                await state.launchAtLogin.waitForPendingChange()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateNow
    }
}
