import SwiftUI
import AppKit
import AVFoundation

enum SettingsCheckbox: Hashable {
    case automaticRecording, backgroundTranscription, launchAtLogin, quietProcessing, autoExport, mcpAccess, automaticUpdates, usageAnalytics
}

@MainActor
final class SettingsEscapeCoordinator {
    private var cancelHandlers: [SettingsSection: () -> Bool] = [:]
    private var unsavedChangesChecks: [SettingsSection: () -> Bool] = [:]
    var activeSection: SettingsSection = .general

    var cancelInlineEdit: (() -> Bool)? {
        get { cancelHandlers[activeSection] }
        set { cancelHandlers[activeSection] = newValue }
    }

    func setCancelInlineEdit(for section: SettingsSection, handler: (() -> Bool)?) {
        cancelHandlers[section] = handler
    }

    func setHasUnsavedChanges(for section: SettingsSection, check: (() -> Bool)?) {
        unsavedChangesChecks[section] = check
    }

    func hasUnsavedChanges(in section: SettingsSection) -> Bool {
        unsavedChangesChecks[section]?() ?? false
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let windowIdentifier = NSUserInterfaceItemIdentifier("pisa-settings")
    static let defaultSize = NSSize(width: 960, height: 660)
    static let minSize = NSSize(width: 860, height: 560)
#if PISA_TESTS
    static var headlessTestMode = false
#endif

    private var window: SettingsWindow?
    private weak var state: AppState?
    private let escapeCoordinator = SettingsEscapeCoordinator()
    var onClose: (() -> Void)?
    var isOpen: Bool { window != nil }

    func show(state: AppState, section: SettingsSection?) {
        self.state = state
        if let section { state.settingsSection = section }

        if let window {
            window.appearance = AppAppearance.current.windowAppearance
            if !state.showingSettings { state.showingSettings = true }
#if PISA_TESTS
            if Self.headlessTestMode {
                window.orderBack(nil)
            } else {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
#else
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
#endif
            return
        }

        let rect = NSRect(origin: .zero, size: Self.defaultSize)
        let window = SettingsWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = Self.windowIdentifier
        window.title = typographicText("Настройки")
        window.appearance = AppAppearance.current.windowAppearance
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = Self.minSize
        window.delegate = self
        window.escapeCoordinator = escapeCoordinator

        let hosting = NSHostingView(rootView: SettingsWindowRoot(
            state: state,
            bindsToState: true,
            escapeCoordinator: escapeCoordinator,
            onAppearanceChange: { [weak window] in window?.appearance = $0 }
        ))
        hosting.sizingOptions = []
        window.contentView = hosting
        window.setContentSize(Self.defaultSize)
        self.window = window
        if !state.showingSettings { state.showingSettings = true }
#if PISA_TESTS
        if Self.headlessTestMode {
            window.setFrameOrigin(NSPoint(x: -32_000, y: -32_000))
            window.alphaValue = 0
            window.animationBehavior = .none
            window.collectionBehavior = [.transient, .ignoresCycle]
            window.orderBack(nil)
        } else {
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
#else
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
#endif
        DispatchQueue.main.async { [weak window] in
            window?.makeFirstResponder(nil)
        }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard window != nil else { return }
        window = nil
        state?.stopPlayback()
        if state?.showingSettings == true {
            state?.showingSettings = false
        }
        onClose?()
    }
}

private final class SettingsWindow: NSWindow {
    weak var escapeCoordinator: SettingsEscapeCoordinator?

#if PISA_TESTS
    override var canBecomeKey: Bool { SettingsWindowController.headlessTestMode || super.canBecomeKey }
    override var canBecomeMain: Bool { SettingsWindowController.headlessTestMode || super.canBecomeMain }
    override var isKeyWindow: Bool { SettingsWindowController.headlessTestMode ? true : super.isKeyWindow }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        SettingsWindowController.headlessTestMode ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
#endif

    override func cancelOperation(_ sender: Any?) {
        guard attachedSheet == nil, !(firstResponder is NSTextView) else { return }
        _ = escapeCoordinator?.cancelInlineEdit?()
    }
}

struct SettingsWindowRoot: View {
    @ObservedObject var state: AppState
    var initialSection: SettingsSection = .general
    var bindsToState = false
    var escapeCoordinator: SettingsEscapeCoordinator? = nil
    var onAppearanceChange: ((NSAppearance?) -> Void)? = nil
    @AppStorage("appTextSize") private var textSize = AppTextSize.normal

    var body: some View {
        Group {
            if bindsToState {
                SettingsView(bindsToState: true, escapeCoordinator: escapeCoordinator)
            } else {
                SettingsView(initialSection: initialSection, escapeCoordinator: escapeCoordinator)
            }
        }
        .environmentObject(state)
        .pisaAppearance(updateWindow: onAppearanceChange)
        .environment(\.locale, Locale(identifier: "ru_RU"))
        .environment(\.appTextScale, AppTextSize.factor(for: textSize))
        .alert(
            state.permissionIssue == nil ? "Pisa" : "Нужно разрешение macOS",
            isPresented: Binding(
                get: {
                    let settingsIsKey = NSApp.keyWindow?.identifier == SettingsWindowController.windowIdentifier
                    return settingsIsKey && (state.message != nil || state.permissionIssue != nil)
                },
                set: { if !$0 { state.message = nil; state.permissionIssue = nil } }
            )
        ) {
            if let permission = state.permissionIssue {
                screenButton("Открыть настройки") { NSWorkspace.shared.open(permission.settingsURL) }
                screenButton("Позже", role: .cancel) { }
            } else {
                screenButton("Понятно", role: .cancel) { }
            }
        } message: {
            screenText(state.permissionIssue?.localizedDescription ?? state.message ?? "")
        }
        .focusEffectDisabled()
    }
}

struct SettingsView: View {
    static let sidebarWidth: CGFloat = 216
    static let systemContentMaxWidth: CGFloat = 540

    @EnvironmentObject var state: AppState
    @ObservedObject private var updates = AppUpdates.shared
    @AppStorage(Analytics.enabledKey) private var usageAnalyticsEnabled = true
    @State private var localSection: SettingsSection
    private let bindsToState: Bool
    private let escapeCoordinator: SettingsEscapeCoordinator?
    private let updatePresentationOverride: AppUpdatePresentation?

    @State private var tabOrder = WindowTabOrder()
    @State private var fallbackEscapeCoordinator = SettingsEscapeCoordinator()
    @State private var pendingSectionSwitch: SettingsSection?
    @State private var showRecordingDetails = false
    @State private var showMCPDetails = false
    @State private var showModelFolder = false
    @State private var microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var dateReference: Date
    @State private var mcpCopyFeedback: String?
    @State private var mcpCopyFeedbackID = UUID()
#if PISA_APP_STORE
    @State private var mcpHTTPClientFormat: MCPHTTPClientFormat = .codex
#endif

    init(
        initialSection: SettingsSection = .general,
        dateReference: Date = Date(),
        escapeCoordinator: SettingsEscapeCoordinator? = nil,
        updatePresentationOverride: AppUpdatePresentation? = nil
    ) {
        _localSection = State(initialValue: initialSection)
        _dateReference = State(initialValue: dateReference)
        self.bindsToState = false
        self.escapeCoordinator = escapeCoordinator
        self.updatePresentationOverride = updatePresentationOverride
    }

    init(initialSection: String, escapeCoordinator: SettingsEscapeCoordinator? = nil) {
        self.init(initialSection: SettingsSection(sectionName: initialSection), escapeCoordinator: escapeCoordinator)
    }

    init(bindsToState: Bool, escapeCoordinator: SettingsEscapeCoordinator? = nil) {
        _localSection = State(initialValue: .general)
        _dateReference = State(initialValue: Date())
        self.bindsToState = bindsToState
        self.escapeCoordinator = escapeCoordinator
        self.updatePresentationOverride = nil
    }

    private var updatePresentation: AppUpdatePresentation {
        updatePresentationOverride ?? updates.presentation
    }

    private var section: SettingsSection {
        bindsToState ? state.settingsSection : localSection
    }

    private var activeEscapeCoordinator: SettingsEscapeCoordinator {
        escapeCoordinator ?? fallbackEscapeCoordinator
    }

    private var sectionBinding: Binding<SettingsSection> {
        Binding(
            get: { section },
            set: { updated in
                requestSectionSwitch(to: updated)
            }
        )
    }

    private func requestSectionSwitch(to updated: SettingsSection) {
        guard updated != section else { return }
        if activeEscapeCoordinator.hasUnsavedChanges(in: section) {
            pendingSectionSwitch = updated
            return
        }
        applySectionSwitch(to: updated)
    }

    private func applySectionSwitch(to updated: SettingsSection) {
        pendingSectionSwitch = nil
        if bindsToState { state.settingsSection = updated }
        else { localSection = updated }
    }

    private var dictionaryCount: Int {
        VocabularyDictionary.entries(in: state.preferences.vocabulary).count
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var hasCustomModelFolder: Bool {
        state.preferences.parakeetModelDisplayPath != nil || state.preferences.parakeetModelBookmark != nil
    }

    var body: some View {
        HStack(spacing: PisaDesign.Spacing.none) {
            sidebar
                .background(TabOrderRegion(order: tabOrder, role: .region(0)))
            Rectangle()
                .fill(PisaDesign.Colors.separator)
                .frame(width: 1)
                .ignoresSafeArea()
            detailPane
                .background(TabOrderRegion(order: tabOrder, role: .region(10)))
        }
        .environment(\.windowTabOrder, tabOrder)
        .background(TabOrderRegion(order: tabOrder, role: .installer))
        .textStyle(PisaDesign.Typography.detail)
        .controlSize(.large)
        .actionControls()
        .popupCanvas()
        .background(TitleBarZoom(titleBarOnly: true).allowsHitTesting(false))
        .background(SettingsInitialFocus().allowsHitTesting(false))
        .background(ClickToUnfocus(onEscape: { activeEscapeCoordinator.cancelInlineEdit?() ?? false }))
        .onAppear {
            activeEscapeCoordinator.activeSection = section
            updates.checkAutomatically()
            refreshMicrophoneStatus()
            syncModelFolderDisclosure()
        }
        .onChange(of: section) { _, updated in
            activeEscapeCoordinator.activeSection = updated
            if updated == .general { updates.checkAutomatically() }
            if updated == .recording { refreshMicrophoneStatus() }
            if updated == .storage { syncModelFolderDisclosure() }
        }
        .onChange(of: state.modelSetup.phase) { _, phase in
            if phase == .failed { showModelFolder = true }
        }
        .onChange(of: state.preferences.parakeetModelDisplayPath) { _, path in
            if path != nil { showModelFolder = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            dateReference = Date()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            dateReference = Date()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshMicrophoneStatus()
            dateReference = Date()
        }
        .alert(
            "Есть несохранённые изменения",
            isPresented: Binding(
                get: { pendingSectionSwitch != nil },
                set: { if !$0 { pendingSectionSwitch = nil } }
            ),
            presenting: pendingSectionSwitch
        ) { target in
            screenButton("Перейти без сохранения", role: .destructive) {
                applySectionSwitch(to: target)
            }
            screenButton("Остаться", role: .cancel) {
                pendingSectionSwitch = nil
            }
        } message: { _ in
            screenText("Если перейти в другой раздел, несохранённые правки потеряются")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.none) {
            SectionHeading("Настройки", style: .settingsSection)
                .padding(.horizontal, PisaDesign.Spacing.content)
                .padding(.top, PisaDesign.Spacing.content)
                .padding(.bottom, PisaDesign.Spacing.related)

            SettingsSectionPicker(
                selection: sectionBinding,
                counts: [
                    .voices: state.voiceProfiles.count,
                    .dictionary: dictionaryCount,
                ]
            )
            .padding(.horizontal, PisaDesign.Spacing.inline)

            Spacer(minLength: PisaDesign.Spacing.content)

            SettingsVersionButton(version: appVersion) {
                state.openAbout()
            }
            .measuredForInterfaceTest(.settingsVersionButton)
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .padding(.bottom, PisaDesign.Spacing.content)
        }
        .frame(width: Self.sidebarWidth, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Color.sidebarTint.ignoresSafeArea())
        .measuredForInterfaceTest(.settingsSidebar)
    }

    @ViewBuilder
    private var detailPane: some View {
        Group {
            if section == .voices {
                SavedVoicesSettings(dateReference: dateReference, escapeCoordinator: activeEscapeCoordinator)
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .measuredForInterfaceTest(.settingsContent(section.rawValue))
                    .padding(.horizontal, PisaDesign.Spacing.section)
                    .padding(.top, PisaDesign.Spacing.section)
                    .padding(.bottom, PisaDesign.Spacing.content)
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if section == .dictionary {
                VocabularyDictionaryView(escapeCoordinator: activeEscapeCoordinator)
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .measuredForInterfaceTest(.settingsContent(section.rawValue))
                    .padding(.horizontal, PisaDesign.Spacing.section)
                    .padding(.top, PisaDesign.Spacing.section)
                    .padding(.bottom, PisaDesign.Spacing.content)
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
                        SectionHeading(section.panelTitle, style: .settingsPanel)
                            .measuredForInterfaceTest(.settingsPanelHeading)
                        switch section {
                        case .general:
                            generalSettings
                        case .recording:
                            recordingSettings
                        case .exportAndMCP:
                            exportAndMCPSettings
                        case .storage:
                            storageAndModelSettings
                        case .voices, .dictionary:
                            EmptyView()
                        }
                    }
                    .frame(maxWidth: Self.systemContentMaxWidth, alignment: .leading)
                    .measuredForInterfaceTest(.settingsContent(section.rawValue))
                    .padding(.horizontal, PisaDesign.Spacing.section)
                    .padding(.top, PisaDesign.Spacing.section)
                    .padding(.bottom, PisaDesign.Spacing.section)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .scrollEdgeFade(.paper)
                .id(section)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.paper.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: .top)
    }

    // MARK: - 1. Основные

    private var generalSettings: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            LaunchAtLoginSettings(launchAtLogin: state.launchAtLogin)

            FormSection(
                "Оформление",
                subtitle: "Системная тема следует настройке macOS",
                headingStyle: .settingsSection
            ) {
                AppearancePicker()
            }

            FormSection(
                "Размер текста",
                subtitle: "Меняет масштаб интерфейса и расшифровок. Также работают ⌘+, ⌘− и ⌘0.",
                headingStyle: .settingsSection
            ) {
                TextScalePicker()
                    .measuredForInterfaceTest(.settingsTextScalePicker)
            }

#if !PISA_APP_STORE
            // Sparkle updates and any DMG beta-channel controls are excluded from Mac App Store builds.
            FormSection("Обновления Pisa", subtitle: "Новые версии загружаются с GitHub", headingStyle: .settingsSection) {
                let updatePresentation = self.updatePresentation
                settingsCheckboxGroup(.automaticUpdates) {
                    screenToggle("Устанавливать обновления автоматически", isOn: Binding(
                        get: { updates.installsAutomatically },
                        set: { updates.setAutomaticInstallation($0) }
                    )).disabled(!updatePresentation.isReady)
                } details: {
                    SupportingText("Если выключить, Pisa сообщит о новой версии и предложит установить её вручную", style: PisaDesign.Typography.caption)
                    HStack(spacing: PisaDesign.Spacing.related) {
                        screenButton(updatePresentation.settingsButtonTitle) { updates.check() }
                            .actionButton(size: .small)
                            .fixedSize(horizontal: true, vertical: false)
                            .disabled(!updatePresentation.canCheck)
                            .measuredForInterfaceTest(.settingsUpdateCheckButton)
                        if updatePresentation.isBusy {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityHidden(true)
                                .measuredForInterfaceTest(.settingsUpdateCheckProgress)
                        }
                    }
                }
            }

            FormSection("Статистика использования", headingStyle: .settingsSection) {
                settingsCheckboxGroup(.usageAnalytics) {
                    screenToggle("Отправлять обезличенную статистику", isOn: Binding(
                        get: { usageAnalyticsEnabled },
                        set: { enabled in
                            usageAnalyticsEnabled = enabled
                            Analytics.setEnabled(enabled)
                        }
                    ))
                } details: {
                    SupportingText(
                        "TelemetryDeck получает события запуска, записи, расшифровки и использования функций, длительность аудио, случайный идентификатор установки и версии Pisa и macOS. Аудио, расшифровки, названия, имена и пути не передаются.",
                        style: PisaDesign.Typography.caption
                    )
                }
            }
#endif
        }
    }

    // MARK: - 2. Запись и расшифровка

    private var recordingSettings: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            FormSection("Разрешения macOS", subtitle: "Нужны для записи вашего голоса и собеседников", headingStyle: .settingsSection) {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.none) {
                    microphonePermissionRow
                        .measuredForInterfaceTest(.settingsMicrophonePermission)
                    Divider()
                        .padding(.horizontal, PisaDesign.Spacing.content)
                    systemAudioPermissionRow
                        .measuredForInterfaceTest(.settingsSystemAudioPermission)
                }
                .plainSurface()
            }

            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                HStack(alignment: .center, spacing: PisaDesign.Spacing.inline) {
                    SectionHeading("Автозапись", style: .settingsSection)
                    SettingsStatusPill(title: "Экспериментально", tone: .neutral)
                }
                settingsCheckboxGroup(.automaticRecording) {
                    screenToggle("Автоматический старт и стоп", isOn: Binding(
                        get: { state.preferences.automaticRecording },
                        set: { state.setAutomatic($0) }
                    ))
                } details: {
                    SupportingText("Запускает запись через 3 секунды после начала звонка и останавливает через 45 секунд без микрофона. Ориентируется на использование микрофона другими приложениями, а не на громкость звука.", style: PisaDesign.Typography.caption)
                    // Keep the disclosure and its text together so the section's row spacing
                    // cannot add a second gap between the heading and its content.
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                        settingsDisclosureButton(
                            "Как работает и ограничения",
                            isExpanded: showRecordingDetails,
                            foreground: Color.moss
                        ) {
                            showRecordingDetails.toggle()
                        }
                        .measuredForInterfaceTest(.settingsRecordingDisclosure)
                        if showRecordingDetails {
                            SupportingText("Диктовка и тест микрофона тоже могут запустить запись. Звонки без доступа к микрофону не определяются. Отключение микрофона в приложении может вызвать автостоп. Если вы начали запись вручную до встречи, автостоп включится только после обнаружения звонка.", style: PisaDesign.Typography.caption)
                                .measuredForInterfaceTest(.settingsRecordingDetails)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            FormSection(
                "Язык встреч",
                subtitle: "Основной язык новых записей и повторной расшифровки. Для английского используется отдельный профиль без русских правил орфографии.",
                headingStyle: .settingsSection
            ) {
                SettingsSegmentedPicker(
                    title: "Язык встреч",
                    options: MeetingLanguage.allCases,
                    selected: state.preferences.meetingLanguage,
                    select: { state.setMeetingLanguage($0) },
                    label: { $0.displayName },
                    measurement: InterfaceLayoutElement.settingsMeetingLanguageOption
                )
            }

            FormSection("Расшифровка", headingStyle: .settingsSection) {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.content) {
                    if state.memoryPolicy.allowsBackgroundTranscription {
                        settingsCheckboxGroup(.backgroundTranscription) {
                            screenToggle("Расшифровывать во время записи", isOn: Binding(
                                get: { state.preferences.usesBackgroundTranscription(memoryPolicy: state.memoryPolicy) },
                                set: { state.setBackgroundTranscription($0) }
                            ))
                        } details: {
                            SupportingText("После остановки обрабатывается оставшийся хвост. Пауза распознавания не останавливает запись.", style: PisaDesign.Typography.caption)
                        }
                    } else {
                        SupportingText(
                            "На этом Mac 8 ГБ памяти, поэтому расшифровка во время записи и турбо‑режим отключены",
                            style: PisaDesign.Typography.caption
                        )
                        .measuredForInterfaceTest(.settingsConstrainedMemoryNote)
                    }

                    settingsCheckboxGroup(.quietProcessing) {
                        screenToggle("Тихая обработка", isOn: Binding(
                            get: { state.preferences.usesQuietProcessing },
                            set: { state.setQuietProcessing($0) }
                        ))
                    } details: {
                        SupportingText(
                            state.memoryPolicy.allowsBackgroundTranscription
                                ? "Меньше параллельной нагрузки и паузы между фрагментами. Расшифровка займёт больше времени, а турбо‑режим будет недоступен."
                                : "Меньше параллельной нагрузки и паузы между фрагментами. Расшифровка займёт больше времени.",
                            style: PisaDesign.Typography.caption
                        )
                    }
                }
            }
        }
    }

    private var microphonePermissionRow: some View {
        let badge: (String, SettingsStatusTone) = {
            switch microphoneStatus {
            case .authorized:
                return ("Выдано", .positive)
            case .denied, .restricted:
                return ("Нужен доступ", .warning)
            case .notDetermined:
                return ("Не запрашивалось", .neutral)
            @unknown default:
                return ("Не запрашивалось", .neutral)
            }
        }()

        return permissionCardRow(icon: "mic", title: "Микрофон", badgeTitle: badge.0, badgeTone: badge.1) {
            switch microphoneStatus {
            case .notDetermined:
                screenButton("Разрешить доступ") {
                    Task { @MainActor in
                        _ = await AVCaptureDevice.requestAccess(for: .audio)
                        refreshMicrophoneStatus()
                    }
                }
                .actionButton(size: .small)
                .fixedSize(horizontal: true, vertical: false)
            case .denied, .restricted:
                screenButton("Открыть настройки") {
                    NSWorkspace.shared.open(CapturePermission.microphone.settingsURL)
                }
                .actionButton(size: .small)
                .fixedSize(horizontal: true, vertical: false)
            case .authorized:
                EmptyView()
            @unknown default:
                EmptyView()
            }
        }
    }

    private var systemAudioPermissionRow: some View {
        let badge: (String, SettingsStatusTone) = {
            switch state.systemAudioPermission {
            case .granted:
                return ("Выдано", .positive)
            case .denied:
                return ("Нужен доступ", .warning)
            case .unknown:
                return ("Проверяется при записи", .neutral)
            }
        }()

        return permissionCardRow(icon: "speaker.wave.2", title: "Системный звук", badgeTitle: badge.0, badgeTone: badge.1) {
            switch state.systemAudioPermission {
            case .unknown:
                screenButton(state.checkingSystemAudioPermission ? "Проверяем…" : "Проверить доступ") {
                    state.checkSystemAudioPermission()
                }
                .actionButton(size: .small)
                .disabled(state.recording || state.starting || state.checkingSystemAudioPermission)
                .fixedSize(horizontal: true, vertical: false)
            case .denied:
                HStack(spacing: PisaDesign.Spacing.inline) {
                    screenButton(state.checkingSystemAudioPermission ? "Проверяем…" : "Проверить") {
                        state.checkSystemAudioPermission()
                    }
                    .actionButton(size: .small)
                    .disabled(state.recording || state.starting || state.checkingSystemAudioPermission)
                    .fixedSize(horizontal: true, vertical: false)

                    screenButton("Открыть настройки") {
                        NSWorkspace.shared.open(CapturePermission.systemAudio.settingsURL)
                    }
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                }
            case .granted:
                EmptyView()
            }
        }
    }

    private func permissionCardRow<Action: View>(
        icon: String,
        title: String,
        badgeTitle: String,
        badgeTone: SettingsStatusTone,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(alignment: .center, spacing: PisaDesign.Spacing.related) {
            Image(systemName: icon)
                .font(PisaDesign.Typography.Icon.regular)
                .foregroundStyle(Color.mutedInk)
                .frame(width: PisaDesign.Metrics.labelIconWidth, alignment: .center)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                screenText(title)
                    .textStyle(PisaDesign.Typography.detailStrong)
                SettingsStatusPill(title: badgeTitle, tone: badgeTone)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            action()
        }
        .padding(.horizontal, PisaDesign.Spacing.content)
        .padding(.vertical, PisaDesign.Spacing.related)
    }

    private func refreshMicrophoneStatus() {
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    // MARK: - 3. Экспорт и MCP

    private var exportAndMCPSettings: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            exportSettings
#if PISA_APP_STORE
            httpMCPSettings
#else
            mcpSettings
#endif
        }
    }

    private var exportSettings: some View {
        let hasFolder = state.preferences.exportBookmark != nil
        return FormSection("Автоэкспорт в Markdown", headingStyle: .settingsSection) {
            settingsCheckboxGroup(.autoExport) {
                screenToggle("Автоэкспорт расшифровок", isOn: Binding(
                    get: { state.preferences.exportBookmark != nil },
                    set: { enabled in
                        if enabled {
                            state.chooseExportFolder()
                        } else {
                            state.disableExportFolder()
                        }
                    }
                ))
            } details: {
                if hasFolder {
                    if let path = state.preferences.exportDisplayPath {
                        screenText(verbatim: path)
                            .textStyle(PisaDesign.Typography.footnoteCode)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .measuredForInterfaceTest(.exportPath)
                    }
                    if state.exportFolderUnavailable {
                        SupportingText("Папка недоступна. Выберите её заново, чтобы возобновить экспорт.", style: PisaDesign.Typography.caption)
                            .measuredForInterfaceTest(.exportUnavailableNotice)
                    }
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                        screenButton(state.exportFolderUnavailable ? "Выбрать папку…" : "Выбрать другую папку…") {
                            state.chooseExportFolder()
                        }
                        .actionButton(size: .small)
                        .measuredForInterfaceTest(.exportChooseFolder)
                        SupportingText("Если папка синхронизируется с облаком, расшифровки могут попасть туда", style: PisaDesign.Typography.caption)
                            .measuredForInterfaceTest(.exportCloudNotice)
                    }
                }
                SupportingText(
                    hasFolder
                        ? "Когда расшифровка готова, Pisa сохраняет текст, имена участников и временные метки в Markdown. После правок файл обновляется автоматически. Аудио остаётся в библиотеке."
                        : "При включении откроется выбор папки. Когда расшифровка готова, Pisa сохраняет текст, имена участников и временные метки в Markdown. Аудио остаётся в библиотеке.",
                    style: PisaDesign.Typography.caption
                )
            }
        }
        .onAppear { state.refreshExportFolderAccess() }
    }

    private var mcpSettings: some View {
        let configuration = MCPClientConfiguration.toml(commandPath: state.mcpPath)
        return FormSection("Доступ к встречам через MCP", headingStyle: .settingsSection) {
            settingsCheckboxGroup(.mcpAccess) {
                screenToggle("Разрешить MCP читать библиотеку", isOn: $state.preferences.mcpEnabled)
                    .onChange(of: state.preferences.mcpEnabled) { _, enabled in
                        state.saveMCPSetting()
                        if !enabled {
                            mcpCopyFeedback = nil
                        }
                    }
            } details: {
                SupportingText("Подключённый клиент может искать реплики и читать расшифровки. Облачная модель клиента может получить прочитанный текст.", style: PisaDesign.Typography.caption)
                    .measuredForInterfaceTest(.mcpAccessNotice)

                VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                    settingsDisclosureButton(
                        "Что доступно клиенту",
                        isExpanded: showMCPDetails,
                        foreground: Color.moss
                    ) {
                        showMCPDetails.toggle()
                    }
                    .measuredForInterfaceTest(.settingsMCPDisclosure)

                    if showMCPDetails {
                        SupportingText("Клиент также видит папки и сведения о полноте расшифровки. Ссылки открывают нужные фрагменты в Pisa. Аудиофайлы и изменение библиотеки через MCP недоступны. Сервер работает на этом Mac без сетевого порта, а выключатель отзывает доступ и у уже запущенного клиента.", style: PisaDesign.Typography.caption)
                    }
                }
            }

            if state.preferences.mcpEnabled {
                if state.mcpAgentStatus == .requiresApproval {
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                        SupportingText(
                            "Разрешите фоновую службу Pisa в настройках macOS: Основные → Объекты входа",
                            style: PisaDesign.Typography.caption
                        )
                        .measuredForInterfaceTest(.mcpApprovalNotice)

                        screenButton("Открыть «Объекты входа»") {
                            state.openMCPLoginItemsSettings()
                        }
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                        .measuredForInterfaceTest(.mcpOpenLoginItems)
                        .accessibilityIdentifier("mcp-open-login-items")
                    }
                }

                VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                    SupportingText("Добавьте локальный сервер в настройки клиента (TOML)", style: PisaDesign.Typography.caption)
                    screenText(verbatim: configuration)
                        .textStyle(PisaDesign.Typography.footnoteCode)
                        .foregroundStyle(PisaDesign.Colors.codeInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(PisaDesign.Spacing.related)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PisaDesign.Colors.codeSurface, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                                .strokeBorder(PisaDesign.Colors.border, lineWidth: 1)
                                .allowsHitTesting(false)
                        }

                    screenButton("Скопировать конфигурацию") {
                        copyMCPConfiguration(configuration)
                        showMCPFeedback("Скопировано")
                    }
                    .actionButton(size: .small)
                    .fixedSize(horizontal: true, vertical: false)
                    .measuredForInterfaceTest(.mcpCopyConfiguration)

                    if let mcpCopyFeedback {
                        screenText(mcpCopyFeedback)
                            .textStyle(PisaDesign.Typography.caption)
                            .foregroundStyle(Color.moss)
                            .fixedSize(horizontal: false, vertical: true)
                            .measuredForInterfaceTest(.mcpCopyFeedback)
                    }
                }
                .task(id: mcpCopyFeedbackID) {
                    guard mcpCopyFeedback != nil else { return }
                    try? await Task.sleep(for: .seconds(3))
                    if !Task.isCancelled { mcpCopyFeedback = nil }
                }
            }
        }
        .onAppear { state.refreshMCPAgentStatus() }
    }

    private func copyMCPConfiguration(_ configuration: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(configuration, forType: .string)
    }

    private func showMCPFeedback(_ text: String) {
        mcpCopyFeedback = text
        mcpCopyFeedbackID = UUID()
    }

#if PISA_APP_STORE
    private var httpMCPSettings: some View {
        FormSection("Доступ к встречам через MCP", headingStyle: .settingsSection) {
            settingsCheckboxGroup(.mcpAccess) {
                screenToggle("Разрешить MCP читать библиотеку", isOn: $state.preferences.mcpEnabled)
                    .onChange(of: state.preferences.mcpEnabled) { _, enabled in
                        state.saveMCPSetting()
                        if !enabled {
                            mcpCopyFeedback = nil
                        }
                    }
            } details: {
                SupportingText("Подключённый клиент может искать реплики и читать расшифровки, пока запущена Pisa. Облачная модель клиента может получить прочитанный текст.", style: PisaDesign.Typography.caption)
                    .measuredForInterfaceTest(.mcpAccessNotice)

                VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                    settingsDisclosureButton(
                        "Что доступно клиенту",
                        isExpanded: showMCPDetails,
                        foreground: Color.moss
                    ) {
                        showMCPDetails.toggle()
                    }
                    .measuredForInterfaceTest(.settingsMCPDisclosure)

                    if showMCPDetails {
                        SupportingText("Клиент также видит папки и сведения о полноте расшифровки. Ссылки pisa-store:// открывают нужные фрагменты в Pisa Store. Аудиофайлы и изменение библиотеки недоступны. Локальный HTTP-сервер работает только на 127.0.0.1 с Bearer-токеном и останавливается при выключении переключателя или выходе из Pisa.", style: PisaDesign.Typography.caption)
                    }
                }
            }

            if state.preferences.mcpEnabled {
                switch state.mcpHTTPStatus {
                case .running(let port):
                    let preview = MCPClientConfiguration.httpConfigurationPreview(for: mcpHTTPClientFormat, port: port)
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                        SettingsSegmentedPicker(
                            title: "Клиент MCP",
                            options: MCPHTTPClientFormat.allCases,
                            selected: mcpHTTPClientFormat,
                            select: { mcpHTTPClientFormat = $0 },
                            label: { $0.rawValue }
                        )

                        screenText(verbatim: preview)
                            .textStyle(PisaDesign.Typography.footnoteCode)
                            .foregroundStyle(PisaDesign.Colors.codeInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(PisaDesign.Spacing.related)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(PisaDesign.Colors.codeSurface, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                            .overlay {
                                RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                                    .strokeBorder(PisaDesign.Colors.border, lineWidth: 1)
                                    .allowsHitTesting(false)
                            }

                        HStack(spacing: PisaDesign.Spacing.content) {
                            screenButton("Скопировать") {
                                if let token = state.mcpHTTPToken {
                                    let configuration = MCPClientConfiguration.httpConfiguration(
                                        for: mcpHTTPClientFormat,
                                        port: port,
                                        token: token
                                    )
                                    copyMCPConfiguration(configuration)
                                    showMCPFeedback("Скопировано")
                                }
                            }
                            .actionButton(size: .small)
                            .fixedSize(horizontal: true, vertical: false)
                            .measuredForInterfaceTest(.mcpCopyConfiguration)

                            Button {
                                if state.rotateMCPHTTPToken() {
                                    showMCPFeedback("Токен обновлён — старые клиенты отключены")
                                }
                            } label: {
                                screenText("Сбросить токен")
                                    .textStyle(PisaDesign.Typography.captionMedium)
                                    .padding(.horizontal, PisaDesign.Spacing.inline)
                                    .padding(.vertical, PisaDesign.Spacing.compact)
                                    .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                            }
                            .shapeAwarePlainButton()
                            .foregroundStyle(Color.mutedInk)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, -PisaDesign.Spacing.inline)
                            .padding(.vertical, -PisaDesign.Spacing.compact)
                        }

                        SupportingText("При копировании в конфигурацию подставится секретный токен", style: PisaDesign.Typography.caption)

                        if let mcpCopyFeedback {
                            screenText(mcpCopyFeedback)
                                .textStyle(PisaDesign.Typography.caption)
                                .foregroundStyle(Color.moss)
                                .fixedSize(horizontal: false, vertical: true)
                                .measuredForInterfaceTest(.mcpCopyFeedback)
                        }
                    }
                    .task(id: mcpCopyFeedbackID) {
                        guard mcpCopyFeedback != nil else { return }
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled { mcpCopyFeedback = nil }
                    }

                case .portInUse(let port):
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                        SupportingText("Порт 127.0.0.1:\(port) уже занят другой программой", style: PisaDesign.Typography.caption)
                        screenButton("Выбрать другой порт") {
                            state.restartMCPHTTPOnNewPort()
                        }
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                case .starting:
                    SupportingText("Запускаем локальный сервер MCP…", style: PisaDesign.Typography.caption)

                case .error(let text):
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                        SupportingText(text, style: PisaDesign.Typography.caption)
                        screenButton("Выбрать другой порт") {
                            state.restartMCPHTTPOnNewPort()
                        }
                        .actionButton(size: .small)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                case .stopped:
                    SupportingText("Локальный сервер MCP остановлен", style: PisaDesign.Typography.caption)
                }
            }
        }
    }
#endif

    // MARK: - 4. Модели и хранилище

    private var storageAndModelSettings: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            modelCard
            StorageSettings()
        }
    }

    private var modelCard: some View {
        let setup = state.modelSetup
        let checksModels = setup.ready || setup.phase == .checking
        return FormSection("Модели распознавания", headingStyle: .settingsSection) {
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.compact) {
                    HStack(alignment: .center, spacing: PisaDesign.Spacing.inline) {
                        screenText("Parakeet v3")
                            .textStyle(PisaDesign.Typography.detailStrong)
                        SettingsStatusPill(title: modelStatus, tone: modelStatusTone)
                        Spacer(minLength: PisaDesign.Spacing.none)
                    }
                    SupportingText("Локальное распознавание с перепроверкой терминов", style: PisaDesign.Typography.caption)
                }
                .measuredForInterfaceTest(.settingsModelHeading)

                VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                    screenButton(checksModels ? "Проверить модели" : "Скачать модели") {
                        if checksModels {
                            setup.check(presentWhenNeeded: false)
                        } else {
                            setup.check(presentWhenNeeded: false)
                            setup.presented = true
                            state.focusMainWindow()
                        }
                    }
                    .actionButton(size: .small)
                    .disabled(setup.busy)
                    .measuredForInterfaceTest(.settingsModelAction)

                    if setup.phase == .failed, let error = setup.error {
                        SupportingText(error, style: PisaDesign.Typography.caption)
                            .foregroundStyle(Color.recordingRed)
                    }
                    if !checksModels, !setup.busy, let bytes = setup.missingDownloadBytes, bytes > 0 {
                        SupportingText("Размер загрузки — около \(modelDownloadSize(bytes))", style: PisaDesign.Typography.caption)
                            .measuredForInterfaceTest(.settingsModelDownloadSize)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) {
                    settingsDisclosureButton(
                        "Папка модели",
                        isExpanded: showModelFolder,
                        foreground: Color.ink
                    ) {
                        showModelFolder.toggle()
                    }
                    .measuredForInterfaceTest(.settingsModelFolder)

                    if showModelFolder {
                        if let path = state.modelURL()?.path ?? state.preferences.parakeetModelDisplayPath {
                            screenText(verbatim: path)
                                .textStyle(PisaDesign.Typography.footnoteCode)
                                .fixedSize(horizontal: false, vertical: true)
                                .foregroundStyle(Color.mutedInk)
                                .textSelection(.enabled)
                                .measuredForInterfaceTest(.settingsModelPath)
                        }
                        FlowLayout(
                            horizontalSpacing: PisaDesign.Spacing.inline,
                            verticalSpacing: PisaDesign.Spacing.inline
                        ) {
                            screenButton("Выбрать папку модели…") { state.chooseModel() }
                                .actionButton(size: .small)
                                .disabled(state.modelSetup.busy)
                                .fixedSize(horizontal: true, vertical: false)
                                .measuredForInterfaceTest(.settingsModelChooseFolder)

                            if hasCustomModelFolder {
                                screenButton("Использовать стандартную папку") { state.resetModelFolder() }
                                    .actionButton(size: .small)
                                    .disabled(state.modelSetup.busy)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }
                }
            }
            .padding(PisaDesign.Spacing.content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .plainSurface()
        }
        .onAppear {
            syncModelFolderDisclosure()
            if !setup.busy, !setup.ready, setup.missingDownloadBytes == nil {
                setup.check(presentWhenNeeded: false)
            }
        }
    }

    private func settingsDisclosureButton(
        _ title: String,
        isExpanded: Bool,
        foreground: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(PisaDesign.Typography.Icon.disclosure)
                    .frame(width: 12)
                screenText(title)
                    .textStyle(PisaDesign.Typography.captionMedium)
            }
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .padding(.vertical, PisaDesign.Spacing.compact)
            .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
        }
        .shapeAwarePlainButton()
        .foregroundStyle(foreground)
        .accessibilityValue(isExpanded ? "Развёрнуто" : "Свёрнуто")
        .padding(.horizontal, -PisaDesign.Spacing.inline)
        .padding(.vertical, -PisaDesign.Spacing.compact)
    }

    private func syncModelFolderDisclosure() {
        if hasCustomModelFolder || state.modelSetup.phase == .failed {
            showModelFolder = true
        }
    }

    private var modelStatus: String {
        switch state.modelSetup.phase {
        case .checking: return "Проверяем…"
        case .available: return "Нужны модели"
        case .downloading: return "Скачиваем…"
        case .ready: return "Готова"
        case .failed: return "Ошибка"
        }
    }

    private var modelStatusTone: SettingsStatusTone {
        switch state.modelSetup.phase {
        case .ready: return .positive
        case .available: return .warning
        case .failed: return .error
        case .checking, .downloading: return .neutral
        }
    }
}

enum SettingsStatusTone {
    case positive, warning, error, neutral

    var foreground: Color {
        switch self {
        case .positive: return PisaDesign.Colors.positiveStatusInk
        case .warning: return PisaDesign.Colors.warningStatusInk
        case .error: return PisaDesign.Colors.errorStatusInk
        case .neutral: return PisaDesign.Colors.neutralStatusInk
        }
    }

    var background: Color {
        switch self {
        case .positive: return PisaDesign.Colors.positiveStatusSurface
        case .warning: return PisaDesign.Colors.warningStatusSurface
        case .error: return PisaDesign.Colors.errorStatusSurface
        case .neutral: return PisaDesign.Colors.neutralBadge
        }
    }
}

struct SettingsStatusPill: View {
    let title: String
    let tone: SettingsStatusTone

    var body: some View {
        screenText(title)
            .textStyle(PisaDesign.Typography.footnoteMedium)
            .foregroundStyle(tone.foreground)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .padding(.vertical, PisaDesign.Spacing.hairline)
            .background(tone.background, in: Capsule())
    }
}

private struct AppearancePicker: View {
    @AppStorage(AppAppearance.preferenceKey) private var appearance = AppAppearance.system

    var body: some View {
        SettingsSegmentedPicker(
            title: "Оформление",
            options: AppAppearance.allCases,
            selected: appearance,
            select: {
                guard $0 != appearance else { return }
                appearance = $0
                Analytics.appearanceChanged($0)
            },
            label: label,
            measurement: InterfaceLayoutElement.settingsAppearanceOption
        )
    }

    private func label(for option: AppAppearance) -> String {
        switch option {
        case .system: return "Системная"
        case .light: return "Светлая"
        case .dark: return "Тёмная"
        }
    }
}

private struct TextScalePicker: View {
    @AppStorage("appTextSize") private var textSize = AppTextSize.normal
    private let options = [80, 90, 100, 110, 120]

    private var selected: Int {
        let clamped = AppTextSize.clamp(textSize)
        return options.min(by: { abs($0 - clamped) < abs($1 - clamped) }) ?? AppTextSize.normal
    }

    var body: some View {
        SettingsSegmentedPicker(
            title: "Размер текста",
            options: options,
            selected: selected,
            select: {
                guard $0 != textSize else { return }
                textSize = $0
                Analytics.textSizeChanged(percent: $0)
            },
            label: { "\($0)%" },
            measurement: InterfaceLayoutElement.settingsTextScaleOption
        )
    }
}

private struct SettingsSegmentedPicker<Option: Hashable>: View {
    let title: String
    let options: [Option]
    let selected: Option
    let select: (Option) -> Void
    let label: (Option) -> String
    var measurement: ((Option) -> InterfaceLayoutElement)? = nil
    @FocusState private var focusedOption: Option?

    @ViewBuilder
    private func measured<Content: View>(_ content: Content, for value: Option) -> some View {
        if let measurement {
            content.measuredForInterfaceTest(measurement(value))
        } else {
            content
        }
    }

    var body: some View {
        HStack(spacing: PisaDesign.Spacing.compact) {
            ForEach(options, id: \.self) { value in
                let isSelected = selected == value
                measured(
                    Button { select(value) } label: {
                        ZStack {
                            screenText(label(value))
                                .textStyle(PisaDesign.Typography.captionMedium)
                                .opacity(isSelected ? 0 : 1)
                                .accessibilityHidden(isSelected)
                            screenText(label(value))
                                .textStyle(PisaDesign.Typography.captionStrong)
                                .opacity(isSelected ? 1 : 0)
                                .accessibilityHidden(!isSelected)
                        }
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, PisaDesign.Spacing.inline)
                        .frame(maxWidth: .infinity, minHeight: PisaDesign.Metrics.smallHeight)
                        .foregroundStyle(Color.ink)
                        .background(isSelected ? PisaDesign.Colors.segmentedSelection : .clear,
                                    in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                        .overlay {
                            if isSelected {
                                RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                                    .strokeBorder(PisaDesign.Colors.border, lineWidth: 1)
                                    .allowsHitTesting(false)
                            }
                        }
                        .shadow(color: isSelected ? PisaDesign.Colors.ink.opacity(0.06) : .clear, radius: 1, y: 1)
                        .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
                    },
                    for: value
                )
                .shapeAwarePlainButton()
                .focused($focusedOption, equals: value)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .onMoveCommand { direction in
                    guard direction == .left || direction == .right,
                          let index = options.firstIndex(of: value) else { return }
                    let next = min(options.count - 1, max(0, index + (direction == .right ? 1 : -1)))
                    select(options[next])
                    focusedOption = options[next]
                }
            }
        }
        .padding(PisaDesign.Spacing.compact)
        .background(PisaDesign.Colors.secondary, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.surfaceRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(typographicText(title))
    }
}

private struct SettingsVersionButton: View {
    let version: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                BrandMark.headerIcon(size: 18)
                    .accessibilityHidden(true)
                screenText("Pisa \(version)")
                    .textStyle(PisaDesign.Typography.footnote)
                    .foregroundStyle(Color.mutedInk)
                    .lineLimit(1)
                Spacer(minLength: PisaDesign.Spacing.none)
            }
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .padding(.vertical, PisaDesign.Spacing.compact)
            .frame(maxWidth: .infinity, minHeight: PisaDesign.Metrics.smallHeight, alignment: .leading)
            .background(
                hovered ? PisaDesign.Colors.sidebarHover : .clear,
                in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.navigationRadius)
            )
            .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.navigationRadius))
        }
        .shapeAwarePlainButton(RoundedRectangle(cornerRadius: PisaDesign.Metrics.navigationRadius))
        .onHover { hovered = $0 }
        .screenHelp("О программе Pisa")
        .accessibilityLabel(typographicText("О программе Pisa, версия \(version)"))
    }
}

private struct LaunchAtLoginSettings: View {
    @ObservedObject var launchAtLogin: LaunchAtLogin

    var body: some View {
        FormSection("Запуск Pisa", headingStyle: .settingsSection) {
            settingsCheckboxGroup(.launchAtLogin) {
                screenToggle("Запускать при входе в macOS", isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                ))
            } details: {
                if let error = launchAtLogin.error {
                    SupportingText(error, style: PisaDesign.Typography.caption)
                } else if launchAtLogin.status == .requiresApproval {
                    SupportingText("Разрешите запуск Pisa в системных настройках macOS", style: PisaDesign.Typography.caption)
                } else {
                    SupportingText("Pisa откроется автоматически при входе в macOS", style: PisaDesign.Typography.caption)
                }
            }
        }
        .onAppear { launchAtLogin.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
    }
}

private func settingsCheckboxGroup<Checkbox: View, Details: View>(
    _ id: SettingsCheckbox,
    @ViewBuilder checkbox: () -> Checkbox,
    @ViewBuilder details: () -> Details
) -> some View {
    VStack(alignment: .leading, spacing: PisaDesign.Spacing.checkboxContent) {
        checkbox().measuredForInterfaceTest(.settingsCheckbox(id))
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.related, content: details)
            .measuredForInterfaceTest(.settingsCheckboxDetails(id))
    }
}

private struct StorageSettings: View {
    @EnvironmentObject private var state: AppState
    @State private var weeks = 2
    @State private var usage: LibraryStorageUsage?
    @State private var scanFailed = false
    @State private var refreshID = 0
    @State private var confirmation: AudioCleanupPlan?

    private var cleanupPlan: AudioCleanupPlan? {
        guard let usage, let cutoff = Calendar.current.date(byAdding: .day, value: -7 * weeks, to: .now) else { return nil }
        return state.audioCleanupPlan(olderThan: cutoff, usage: usage)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            FormSection("Место на Mac", headingStyle: .settingsSection) {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                    if let usage {
                        let recordings = state.meetings.count { meeting in
                            meeting.audioFiles.contains { usage.audioFiles[$0] != nil }
                        }
                        storageRow("Аудиозаписи · \(meetingCount(recordings))", bytes: usage.audioBytes)
                        storageRow("Расшифровки и данные встреч", bytes: usage.meetingBytes)
                        storageRow(
                            state.preferences.parakeetModelBookmark != nil ? "Файлы Pisa (модель в другой папке)" : "Модели и другие файлы Pisa",
                            bytes: usage.otherBytes
                        )
                        Divider()
                        storageRow("Всего", bytes: usage.totalBytes, emphasized: true)
                    } else if scanFailed {
                        SupportingText("Не удалось посчитать размер файлов", style: PisaDesign.Typography.caption)
                        screenButton("Повторить") { refreshID += 1 }.actionButton(size: .small)
                    } else {
                        SupportingText("Считаем размер файлов…", style: PisaDesign.Typography.caption)
                    }
                }
                .padding(PisaDesign.Spacing.content)
                .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
                .plainSurface()
            }

            FormSection("Очистка аудиозаписей", subtitle: "Удаляется звук обработанных встреч. Расшифровки и заметки остаются.", headingStyle: .settingsSection) {
                let plan = cleanupPlan
                let progress = state.audioCleanupProgress
                let isCleaning = progress != nil
                let canCleanUp = !isCleaning && plan?.filesByMeeting.isEmpty == false
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: PisaDesign.Spacing.related) { cleanupActions(canCleanUp: canCleanUp, isCleaning: isCleaning) }
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) { cleanupActions(canCleanUp: canCleanUp, isCleaning: isCleaning) }
                }
                if let progress {
                    VStack(alignment: .leading, spacing: PisaDesign.Spacing.inline) {
                        ProgressView(value: Double(progress.completedMeetings), total: Double(max(progress.totalMeetings, 1)))
                            .tint(Color.moss)
                            .measuredForInterfaceTest(.settingsStorageProgress)
                        SupportingText(cleanupProgressLabel(progress), style: PisaDesign.Typography.caption)
                            .monospacedDigit()
                            .measuredForInterfaceTest(.settingsStorageStatus)
                    }
                } else if let result = state.lastAudioCleanupResult {
                    if result.failedMeetings > 0 {
                        SupportingText("Не удалось полностью очистить аудио. Встреч с ошибками: \(result.failedMeetings). Освобождено \(storageSize(result.bytes)).", style: PisaDesign.Typography.caption)
                            .measuredForInterfaceTest(.settingsStorageStatus)
                    } else if result.meetings > 0 {
                        SupportingText("Освобождено \(storageSize(result.bytes)). Встреч очищено: \(result.meetings).", style: PisaDesign.Typography.caption)
                            .measuredForInterfaceTest(.settingsStorageStatus)
                    } else {
                        SupportingText("Подходящих аудиозаписей больше нет", style: PisaDesign.Typography.caption)
                            .measuredForInterfaceTest(.settingsStorageStatus)
                    }
                } else if let plan {
                    if plan.filesByMeeting.isEmpty {
                        SupportingText("Подходящих аудиозаписей нет", style: PisaDesign.Typography.caption)
                            .measuredForInterfaceTest(.settingsStorageStatus)
                    } else {
                        SupportingText("К удалению: \(meetingCount(plan.filesByMeeting.count)) · \(storageSize(plan.bytes))", style: PisaDesign.Typography.caption)
                            .measuredForInterfaceTest(.settingsStorageStatus)
                    }
                }
            }
        }
        .sheet(item: $confirmation) { plan in
            ConfirmationSheet(
                title: "Удалить старые аудиозаписи?",
                message: "К удалению: \(meetingCount(plan.filesByMeeting.count)) · \(storageSize(plan.bytes)). Аудио удалится навсегда. Расшифровки и заметки останутся.",
                actionTitle: "Удалить аудио",
                role: .destructive
            ) {
                guard let usage else { return }
                state.startAudioCleanup(plan, usage: usage)
            }
        }
        .onChange(of: state.audioCleanupRevision) { _, _ in refreshID += 1 }
        .onDisappear { if state.audioCleanupProgress == nil { state.clearAudioCleanupResult() } }
        .task(id: refreshID) { await refreshStorage() }
    }

    @ViewBuilder
    private func cleanupActions(canCleanUp: Bool, isCleaning: Bool) -> some View {
        NativeActionMenu {
            [1, 2, 4, 8, 12].map { value in
                NativeActionMenuItem(ageLabel(value)) {
                    weeks = value
                    state.clearAudioCleanupResult()
                }
            }
        } label: {
            HStack(spacing: PisaDesign.Spacing.inline) {
                screenText(ageLabel(weeks))
                Image(systemName: "chevron.down").font(PisaDesign.Typography.Icon.disclosure)
            }
        }
        .actionButton(size: .small)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isCleaning)
        .accessibilityLabel("Возраст аудиозаписей")
        .accessibilityValue(typographicText(ageLabel(weeks)))
        .measuredForInterfaceTest(.settingsStorageAge)

        screenButton(isCleaning ? "Удаляем…" : "Освободить место") { confirmation = cleanupPlan }
            .actionButton(size: .small)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!canCleanUp)
            .measuredForInterfaceTest(.settingsStorageAction)
    }

    private func cleanupProgressLabel(_ progress: AudioCleanupProgress) -> String {
        if progress.freedBytes > 0 {
            return "Удаляем аудио… \(progress.completedMeetings)\u{00a0}из\u{00a0}\(progress.totalMeetings) · освобождено \(storageSize(progress.freedBytes))"
        }
        return "Удаляем аудио… \(progress.completedMeetings)\u{00a0}из\u{00a0}\(progress.totalMeetings)"
    }

    private func storageRow(_ label: String, bytes: Int64, emphasized: Bool = false) -> some View {
        HStack(spacing: PisaDesign.Spacing.related) {
            screenText(label)
            Spacer(minLength: PisaDesign.Spacing.inline)
            screenText(storageSize(bytes))
                .monospacedDigit()
                .fixedSize()
        }
        .textStyle(emphasized ? PisaDesign.Typography.detailStrong : PisaDesign.Typography.detail)
    }

    private func refreshStorage() async {
        scanFailed = false
        let library = state.library
        let scan = Task.detached(priority: .utility) { try library.storageUsage() }
        let scanned = try? await withTaskCancellationHandler(operation: { try await scan.value }, onCancel: { scan.cancel() })
        guard !Task.isCancelled else { return }
        if let scanned {
            usage = scanned
        } else if usage == nil {
            scanFailed = true
        }
    }

    private func ageLabel(_ weeks: Int) -> String {
        "Старше \(weeks)\u{00a0}\(weeks == 1 ? "недели" : "недель")"
    }

    private func meetingCount(_ count: Int) -> String {
        let noun: String
        switch (count % 10, count % 100) {
        case (_, 11...14): noun = "встреч"
        case (1, _): noun = "встреча"
        case (2...4, _): noun = "встречи"
        default: noun = "встреч"
        }
        return "\(count)\u{00a0}\(noun)"
    }

    private func storageSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 Б" }
        let unit = bytes >= 1_000_000_000 ? (1_000_000_000.0, "ГБ")
            : bytes >= 1_000_000 ? (1_000_000.0, "МБ") : (1_000.0, "КБ")
        let amount = max(0.1, Double(bytes) / unit.0)
        let formatted = amount.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "ru_RU")))
        return "\(formatted)\u{00a0}\(unit.1)"
    }
}

// Clear only the initial window focus. Keyboard Tab navigation remains available.
private struct SettingsInitialFocus: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { FocusView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
    private final class FocusView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak window] in window?.makeFirstResponder(nil) }
        }
    }
}
