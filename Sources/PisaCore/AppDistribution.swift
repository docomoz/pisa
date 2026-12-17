import Foundation

public enum AppDistribution {
    #if PISA_APP_STORE
    public static let isAppStore = true
    #else
    public static let isAppStore = false
    #endif

    /// Sparkle updates (including any DMG beta-channel settings) are excluded from Mac App Store builds.
    public static var supportsSparkleUpdates: Bool { !isAppStore }

    /// Separate URL scheme avoids Launch Services collisions between DMG (`pisa://`) and MAS (`pisa-store://`).
    public static var urlScheme: String { isAppStore ? "pisa-store" : "pisa" }
}
