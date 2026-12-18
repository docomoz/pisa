import Foundation

/// Concrete UI language used for rendering labels, dates, numbers, and exports.
public enum ResolvedInterfaceLanguage: String, Codable, CaseIterable, Hashable, Sendable {
    case russian = "ru"
    case english = "en"

    public var locale: Locale {
        switch self {
        case .russian: return Locale(identifier: "ru_RU")
        case .english: return Locale(identifier: "en_US")
        }
    }

    public var defaultMeetingLanguage: MeetingLanguage {
        switch self {
        case .russian: return .russian
        case .english: return .english
        }
    }

    public init(locale: Locale) {
        let code = locale.language.languageCode?.identifier.lowercased()
            ?? locale.identifier.lowercased()
        if code == "ru" || code.hasPrefix("ru_") || code.hasPrefix("ru-") {
            self = .russian
        } else {
            self = .english
        }
    }
}

/// User preference for the application interface language (system default or explicit override).
public enum AppInterfaceLanguage: String, Codable, CaseIterable, Hashable, Sendable {
    case system
    case russian = "ru"
    case english = "en"

    public static let preferenceKey = "appInterfaceLanguage"

    public func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> ResolvedInterfaceLanguage {
        switch self {
        case .russian:
            return .russian
        case .english:
            return .english
        case .system:
            if let first = preferredLanguages.first?.lowercased(),
               first == "ru" || first.hasPrefix("ru-") || first.hasPrefix("ru_") {
                return .russian
            }
            return .english
        }
    }

    public var resolvedLocale: Locale {
        resolved().locale
    }

    public var displayName: String {
        switch self {
        case .system: return PisaL10n.tr("Системный")
        case .russian: return PisaL10n.tr("Русский")
        case .english: return PisaL10n.tr("Английский")
        }
    }
}

/// Centralized, thread-safe localization helper shared by PisaCore, Pisa, PisaAppStore, PisaTests, and CLI helpers.
public enum PisaL10n {
    private static let lock = NSLock()
    private static var overrideLanguage: ResolvedInterfaceLanguage?
    private static var cachedBundles: [ResolvedInterfaceLanguage: Bundle] = [:]

    /// Current resolved UI language. Respects `withLanguage` / `setTestOverride`, stored user preference,
    /// and macOS preferred languages (defaulting to Russian in legacy XCTest runs without an override).
    public static var currentLanguage: ResolvedInterfaceLanguage {
        lock.lock()
        let testOverride = overrideLanguage
        lock.unlock()
        if let testOverride { return testOverride }

        if let stored = UserDefaults.standard.string(forKey: AppInterfaceLanguage.preferenceKey),
           let preference = AppInterfaceLanguage(rawValue: stored) {
            return preference.resolved()
        }

        if NSClassFromString("XCTestCase") != nil {
            return .russian
        }

        return AppInterfaceLanguage.system.resolved()
    }

    public static var currentLocale: Locale {
        currentLanguage.locale
    }

    public static func setTestOverride(_ language: ResolvedInterfaceLanguage?) {
        lock.lock()
        overrideLanguage = language
        lock.unlock()
    }

    public static func withLanguage<T>(_ language: ResolvedInterfaceLanguage, _ body: () throws -> T) rethrows -> T {
        lock.lock()
        let previous = overrideLanguage
        overrideLanguage = language
        lock.unlock()
        defer {
            lock.lock()
            overrideLanguage = previous
            lock.unlock()
        }
        return try body()
    }

    /// Look up a localized string for `key` in the active (or specified) language bundle.
    public static func tr(_ key: String, language: ResolvedInterfaceLanguage? = nil) -> String {
        let target = language ?? currentLanguage
        guard let bundle = lprojBundle(for: target) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: "Localizable")
    }

    /// Format a localized string with arguments using the target language's locale.
    public static func fmt(_ key: String, language: ResolvedInterfaceLanguage? = nil, _ args: CVarArg...) -> String {
        let target = language ?? currentLanguage
        let format = tr(key, language: target)
        return String(format: format, locale: target.locale, arguments: args)
    }

    /// Localize persisted canonical speaker markers (`"Я"`, `"Собеседники"`, `"Спикер N"`)
    /// without mutating stored meeting JSON or breaking voice profiles.
    public static func displaySpeakerName(_ speaker: String, language: ResolvedInterfaceLanguage? = nil) -> String {
        let target = language ?? currentLanguage
        guard target == .english else { return speaker }
        if speaker == "Я" { return "Me" }
        if speaker == TranscriptSegment.unidentifiedSpeaker { return "Participants" }
        if speaker == "Собеседник" { return "Participant" }
        if speaker.hasPrefix("Спикер ") {
            let suffix = speaker.dropFirst("Спикер ".count)
            if !suffix.isEmpty, suffix.allSatisfy(\.isNumber) {
                return "Speaker \(suffix)"
            }
        }
        return speaker
    }

    /// Localize built-in meeting source labels while preserving app names (`Zoom`, `Google Meet`, etc.).
    public static func displaySource(_ source: String, language: ResolvedInterfaceLanguage? = nil) -> String {
        let target = language ?? currentLanguage
        switch source {
        case "Системный звук", "System audio":
            return target == .english ? "System audio" : "Системный звук"
        case "Аудиофайл", "Audio file":
            return target == .english ? "Audio file" : "Аудиофайл"
        case "Микрофон", "Microphone":
            return target == .english ? "Microphone" : "Микрофон"
        default:
            return source
        }
    }

    public static func isAudioFileSource(_ source: String) -> Bool {
        source == "Аудиофайл" || source == "Audio file"
    }

    public static func participantCount(_ count: Int, language: ResolvedInterfaceLanguage? = nil) -> String {
        let target = language ?? currentLanguage
        if target == .english {
            return "\(count)\u{00a0}\(abs(count) == 1 ? "participant" : "participants")"
        }
        let ending: String
        switch (abs(count) % 100, abs(count) % 10) {
        case (11...14, _): ending = "участников"
        case (_, 1): ending = "участник"
        case (_, 2...4): ending = "участника"
        default: ending = "участников"
        }
        return "\(count)\u{00a0}\(ending)"
    }

    public static func lprojBundle(for language: ResolvedInterfaceLanguage) -> Bundle? {
        lock.lock()
        if let cached = cachedBundles[language] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let found = locateLprojBundle(for: language)
        if let found {
            lock.lock()
            cachedBundles[language] = found
            lock.unlock()
        }
        return found
    }

    private static func locateLprojBundle(for language: ResolvedInterfaceLanguage) -> Bundle? {
        let lproj = language.rawValue
        #if SWIFT_PACKAGE
        if let path = Bundle.module.path(forResource: lproj, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            return bundle
        }
        #else
        if let path = Bundle.main.path(forResource: lproj, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            return bundle
        }
        // Fallback for CLI helpers inside Pisa.app/Contents/Helpers/
        if let resourcesURL = Bundle.main.executableURL?
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/\(lproj).lproj", isDirectory: true),
           let bundle = Bundle(url: resourcesURL) {
            return bundle
        }
        #endif
        return nil
    }
}
