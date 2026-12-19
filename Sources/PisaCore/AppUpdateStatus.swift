import Foundation

public enum AppUpdateChannel {
    public static let beta = "beta"
    public static let betaPreferenceKey = "betaUpdatesEnabled"

    public static func allowedChannels(receivesBetaUpdates: Bool) -> Set<String> {
        receivesBetaUpdates ? [beta] : []
    }
}

public enum AppUpdatePhase: Equatable, Sendable {
    case idle
    case checking
    case downloading(version: String?)
    case extracting(version: String?)
    case readyToInstall(version: String?)

    public var isBusy: Bool {
        switch self {
        case .checking, .downloading, .extracting:
            return true
        case .idle, .readyToInstall:
            return false
        }
    }
}

public struct AppUpdatePresentation: Equatable, Sendable {
    public let phase: AppUpdatePhase
    public let isReady: Bool
    public let canCheck: Bool
    public let canInstallUpdate: Bool

    public init(phase: AppUpdatePhase, isReady: Bool, canCheck: Bool, canInstallUpdate: Bool) {
        self.phase = phase
        self.isReady = isReady
        self.canCheck = canCheck
        self.canInstallUpdate = canInstallUpdate
    }

    public var effectivePhase: AppUpdatePhase {
        isReady ? phase : .idle
    }

    public var isBusy: Bool {
        isReady && !canCheck && effectivePhase.isBusy
    }

    public var settingsButtonTitle: String {
        title(includeUpdateNounWhenDownloading: false)
    }

    public var menuItemTitle: String {
        title(includeUpdateNounWhenDownloading: true)
    }

    private func title(includeUpdateNounWhenDownloading: Bool) -> String {
        switch effectivePhase {
        case .idle:
            return PisaL10n.tr("Проверить обновления…")
        case .checking:
            return PisaL10n.tr("Проверка обновлений…")
        case .downloading(let version):
            if let version = Self.normalizedVersion(version) {
                return includeUpdateNounWhenDownloading
                    ? PisaL10n.fmt("Скачивание обновления %@…", version)
                    : PisaL10n.fmt("Скачивание %@…", version)
            }
            return PisaL10n.tr("Скачивание обновления…")
        case .extracting:
            return PisaL10n.tr("Подготовка обновления…")
        case .readyToInstall(let version):
            guard canInstallUpdate else {
                return canCheck ? PisaL10n.tr("Проверить обновления…") : PisaL10n.tr("Подготовка обновления…")
            }
            if let version = Self.normalizedVersion(version) {
                return PisaL10n.fmt("Установить обновление %@…", version)
            }
            return PisaL10n.tr("Установить обновление…")
        }
    }

    public static func normalizedVersion(_ version: String?) -> String? {
        guard let trimmed = version?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
