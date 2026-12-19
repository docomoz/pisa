import Combine
import Foundation
#if !PISA_APP_STORE
import Sparkle
#endif

#if PISA_APP_STORE
@MainActor
final class AppUpdates: NSObject, ObservableObject {
    static let shared = AppUpdates()

    @Published private(set) var isReady = false
    @Published private(set) var canCheck = false
    @Published private(set) var installsAutomatically = false
    @Published private(set) var receivesBetaUpdates = false
    @Published private(set) var phase: AppUpdatePhase = .idle

    var canInstallUpdate: Bool { false }
    var presentation: AppUpdatePresentation {
        AppUpdatePresentation(phase: .idle, isReady: false, canCheck: false, canInstallUpdate: false)
    }
    var settingsButtonTitle: String { presentation.settingsButtonTitle }
    var menuItemTitle: String { presentation.menuItemTitle }
    var isBusy: Bool { false }

    func start() {}
    func checkAutomatically() {}
    func check() {}
    func setAutomaticInstallation(_ enabled: Bool) {}
    func setReceivesBetaUpdates(_ enabled: Bool) {}
}
#else
@MainActor
final class AppUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = AppUpdates()

    @Published private(set) var isReady = false
    @Published private(set) var canCheck = false
    @Published private(set) var installsAutomatically = false
    @Published private(set) var receivesBetaUpdates: Bool
    @Published private var hasDownloadedUpdate = false
    @Published private(set) var phase: AppUpdatePhase = .idle
    private let defaults: UserDefaults
    private var sessionInProgress = false
    private var isShowingUpdatePrompt = false
    private var sessionTerminalStateReached = false
    private var controller: SPUStandardUpdaterController?
    private var observations: Set<AnyCancellable> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.receivesBetaUpdates = defaults.bool(forKey: AppUpdateChannel.betaPreferenceKey)
        super.init()
    }

    var canInstallUpdate: Bool { hasDownloadedUpdate && canCheck }

    var presentation: AppUpdatePresentation {
        AppUpdatePresentation(
            phase: phase,
            isReady: isReady,
            canCheck: canCheck,
            canInstallUpdate: canInstallUpdate
        )
    }

    var settingsButtonTitle: String { presentation.settingsButtonTitle }
    var menuItemTitle: String { presentation.menuItemTitle }
    var isBusy: Bool { presentation.isBusy }

    func start() {
        guard controller == nil else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: self
        )
        let updater = controller.updater
        do {
            try updater.start()
        } catch {
            NSLog("Pisa could not start the updater: %@", error.localizedDescription)
            return
        }

        self.controller = controller
        isReady = true
        updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] canCheck in
                guard let self else { return }
                self.canCheck = canCheck
                self.syncPhaseWithUpdaterState(sessionStarted: false)
            }
            .store(in: &observations)
        updater.publisher(for: \.sessionInProgress)
            .sink { [weak self] inProgress in
                guard let self else { return }
                let sessionStarted = !self.sessionInProgress && inProgress
                self.sessionInProgress = inProgress
                if sessionStarted {
                    self.sessionTerminalStateReached = false
                }
                self.syncPhaseWithUpdaterState(sessionStarted: sessionStarted)
            }
            .store(in: &observations)
        updater.publisher(for: \.automaticallyDownloadsUpdates)
            .sink { [weak self] in self?.installsAutomatically = $0 }
            .store(in: &observations)

        // Check before Sparkle schedules its first check using the last session's timestamp.
        checkAutomatically()
    }

    func checkAutomatically() {
        guard let updater = controller?.updater, updater.automaticallyChecksForUpdates,
              !updater.sessionInProgress else { return }
        // Keep Sparkle's automatic downloads available during checks triggered by app activity.
        updater.checkForUpdatesInBackground()
        if updater.sessionInProgress && !canCheck && !hasDownloadedUpdate && !isShowingUpdatePrompt && phase == .idle {
            phase = .checking
        }
    }

    func check() {
        guard canCheck else { return }
        controller?.checkForUpdates(nil)
        if let updater = controller?.updater, updater.sessionInProgress && !canCheck && !hasDownloadedUpdate && !isShowingUpdatePrompt && phase == .idle {
            phase = .checking
        }
    }

    func setAutomaticInstallation(_ enabled: Bool) {
        guard let updater = controller?.updater, updater.automaticallyDownloadsUpdates != enabled else { return }
        updater.automaticallyDownloadsUpdates = enabled
#if !PISA_UPDATE_PROBE
        Analytics.setting(.autoUpdates, enabled: enabled)
#endif
    }

    func setReceivesBetaUpdates(_ enabled: Bool) {
        guard receivesBetaUpdates != enabled else { return }
        receivesBetaUpdates = enabled
        defaults.set(enabled, forKey: AppUpdateChannel.betaPreferenceKey)
#if !PISA_UPDATE_PROBE
        Analytics.setting(.betaUpdates, enabled: enabled)
#endif
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        AppUpdateChannel.allowedChannels(receivesBetaUpdates: receivesBetaUpdates)
    }

    private func syncPhaseWithUpdaterState(sessionStarted: Bool) {
        guard isReady else {
            phase = .idle
            return
        }
        if (sessionStarted || (sessionInProgress && !canCheck))
            && !sessionTerminalStateReached
            && phase == .idle
            && !hasDownloadedUpdate
            && !isShowingUpdatePrompt {
            phase = .checking
        } else if canCheck && !sessionInProgress {
            sessionTerminalStateReached = false
            if !hasDownloadedUpdate && !isShowingUpdatePrompt && phase != .idle {
                phase = .idle
            }
        }
    }

    private func displayVersion(of item: SUAppcastItem) -> String? {
        AppUpdatePresentation.normalizedVersion(item.displayVersionString)
            ?? AppUpdatePresentation.normalizedVersion(item.versionString)
    }

    private func resetToIdleAfterFailureOrNoUpdate() {
        hasDownloadedUpdate = false
        isShowingUpdatePrompt = false
        sessionTerminalStateReached = true
        phase = .idle
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        hasDownloadedUpdate = false
        isShowingUpdatePrompt = false
        sessionTerminalStateReached = false
        phase = .downloading(version: displayVersion(of: item))
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        phase = .extracting(version: displayVersion(of: item))
    }

    func updater(_ updater: SPUUpdater, willExtractUpdate item: SUAppcastItem) {
        phase = .extracting(version: displayVersion(of: item))
    }

    func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: any Error) {
        resetToIdleAfterFailureOrNoUpdate()
    }

    func userDidCancelDownload(_ updater: SPUUpdater) {
        resetToIdleAfterFailureOrNoUpdate()
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void) -> Bool {
        hasDownloadedUpdate = true
        isShowingUpdatePrompt = false
        sessionTerminalStateReached = true
        phase = .readyToInstall(version: displayVersion(of: item))
        // Let Sparkle finish the background session so the update can be opened with check().
        return false
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        resetToIdleAfterFailureOrNoUpdate()
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        resetToIdleAfterFailureOrNoUpdate()
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        resetToIdleAfterFailureOrNoUpdate()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        resetToIdleAfterFailureOrNoUpdate()
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        isShowingUpdatePrompt = false
        sessionTerminalStateReached = true
        if hasDownloadedUpdate && error == nil {
            if case .readyToInstall = phase {
                return
            }
        }
        if error != nil {
            hasDownloadedUpdate = false
        }
        if !hasDownloadedUpdate {
            phase = .idle
        }
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        if choice == .skip || choice == .install {
            hasDownloadedUpdate = false
            isShowingUpdatePrompt = false
            sessionTerminalStateReached = true
            phase = .idle
        } else if choice == .dismiss {
            isShowingUpdatePrompt = false
            if !hasDownloadedUpdate {
                phase = .idle
            }
        }
    }
}

// Sparkle calls its user-driver delegate on the main thread.
extension AppUpdates: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus _: Bool) -> Bool {
        !installsAutomatically || update.isCriticalUpdate || update.isInformationOnlyUpdate || update.isMajorUpgrade
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        let downloaded = !update.isInformationOnlyUpdate && (state.stage == .downloaded || state.stage == .installing)
        hasDownloadedUpdate = downloaded
        isShowingUpdatePrompt = handleShowingUpdate
        if downloaded {
            phase = .readyToInstall(version: displayVersion(of: update))
        } else {
            phase = .idle
        }
    }

    func standardUserDriverWillFinishUpdateSession() {
        isShowingUpdatePrompt = false
        if !hasDownloadedUpdate {
            phase = .idle
        }
    }
}
#endif
