import SwiftUI
import AppKit
import Combine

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
                .preferredColorScheme(.light)
                .environment(\.locale, Locale(identifier: "ru_RU"))
                .alert(state.permissionIssue == nil ? "Pisa" : "Нужно разрешение macOS", isPresented: Binding(get: { state.message != nil || state.permissionIssue != nil }, set: { if !$0 { state.message = nil; state.permissionIssue = nil } })) {
                    if let permission = state.permissionIssue {
                        screenButton("Открыть настройки") { NSWorkspace.shared.open(permission.settingsURL) }
                        screenButton("Позже", role: .cancel) { }
                    } else {
                        screenButton("Понятно", role: .cancel) { }
                    }
                } message: { screenText(state.permissionIssue?.localizedDescription ?? state.message ?? "") }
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
                    delegate.showAboutWindow(textScale: AppTextSize.factor(for: textSize))
                }
                screenButton("Проверить обновления…") { updates.check() }
                    .disabled(!updates.canCheck)
            }
            CommandGroup(replacing: .newItem) { screenButton("Импортировать аудио…") { state.importAudio() }.keyboardShortcut("o") }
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
    private var settingsObservation: AnyCancellable?
    private var statusController: StatusBarController?
    private var quitShortcutMonitor: Any?
    private var openMain: (() -> Void)?
    private var pendingURLs: [URL] = []

    private var mainWindow: NSWindow? {
        NSApp.windows.first { $0.canBecomeMain && $0.identifier != SettingsWindowController.windowIdentifier }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingURLs.append(contentsOf: urls)
        deliverURLs()
    }
    private func deliverURLs() {
        guard let state, openMain != nil else { return }
        guard !pendingURLs.isEmpty else { return }
        focusMainWindow()
        let urls = pendingURLs; pendingURLs.removeAll()
        for url in urls { state.openSource(url) }
    }
    func connect(_ state: AppState, openMain: @escaping () -> Void) {
        self.state = state
        Analytics.startMCPTracking(root: state.library.root)
        self.openMain = openMain
        state.onOpenSettings = { [weak self, weak state] section in
            guard let self, let state else { return }
            self.settingsWindow.show(state: state, section: section)
        }
        state.onCloseSettings = { [weak self] in
            self?.settingsWindow.close()
        }
        state.onFocusMainWindow = { [weak self] in
            self?.focusMainWindow()
        }
        state.onOpenAbout = { [weak self] in
            let stored = UserDefaults.standard.object(forKey: "appTextSize") as? Int ?? AppTextSize.normal
            self?.showAboutWindow(textScale: AppTextSize.factor(for: stored))
        }
        settingsObservation = state.$showingSettings.dropFirst().sink { [weak self, weak state] showing in
            guard let self, let state else { return }
            if showing {
                if !self.settingsWindow.isOpen {
                    self.settingsWindow.show(state: state, section: nil)
                }
            } else {
                self.settingsWindow.close()
            }
        }
        deliverURLs()
        if statusController == nil { statusController = StatusBarController(state: state, openMain: openMain) }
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
    func showAboutWindow(textScale: CGFloat) { aboutWindow.show(textScale: textScale) }
    func applicationDidFinishLaunching(_ notification: Notification) {
        quitShortcutMonitor = QuitShortcut.install { QuitShortcut.terminate(NSApp) }
        AppUpdates.shared.start()
        Analytics.appLaunched()
        if let url = Bundle.main.url(forResource: "PisaPlain", withExtension: "icns") {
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
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let state else { return .terminateNow }
        if state.recording || state.starting || state.processingID != nil {
            state.message = "Сначала завершите запись или остановите обработку, чтобы сохранить результат"
            sender.activate(ignoringOtherApps: true)
            (mainWindow ?? sender.windows.first)?.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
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
