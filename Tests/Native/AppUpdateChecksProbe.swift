import AppKit
import Combine
import CryptoKit
import Sparkle

enum PisaL10n {
    static func tr(_ key: String) -> String { key }
    static func fmt(_ key: String, _ args: CVarArg...) -> String {
        String(format: key, arguments: args)
    }
}

@main
enum AppUpdateChecksProbe {
    @MainActor
    static func main() throws {
        let scenario = CommandLine.arguments[1]
        if scenario == "fixture-key" {
            let key = Curve25519.Signing.PrivateKey()
            try key.rawRepresentation.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
            print(key.publicKey.rawRepresentation.base64EncodedString())
            return
        }
        if scenario == "sign-fixture" {
            let keyData = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: keyData)
            let archive = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3]))
            print(try key.signature(for: archive).base64EncodedString())
            return
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        UserDefaults.standard.register(defaults: ["SULastCheckTime": Date()])
        var foundUpdate = false
        var observedPhases: [AppUpdatePhase] = []
        let discovery = NotificationCenter.default.publisher(for: .SUUpdaterDidFindValidUpdate)
            .sink { _ in foundUpdate = true }
        defer { discovery.cancel() }
        let updates = AppUpdates.shared
        let phaseObserver = updates.$phase
            .sink { phase in
                if observedPhases.last != phase {
                    observedPhases.append(phase)
                    print("[\(scenario)] phase -> \(phase) (canCheck=\(updates.canCheck), canInstall=\(updates.canInstallUpdate))")
                }
            }
        defer { phaseObserver.cancel() }

        updates.start()
        require(updates.isReady, "Sparkle failed to start")

        switch scenario {
        case "activity":
            require(wait { updates.canCheck }, "The launch check did not finish")
            require(!updates.canInstallUpdate, "An up-to-date launch response should leave the update link hidden")
            require(updates.phase == .idle, "An up-to-date launch response should return phase to idle")
            require(!updates.isBusy, "An up-to-date launch response should not be busy")
            require(updates.settingsButtonTitle == "Проверить обновления…", "Unexpected settings button title after launch: \(updates.settingsButtonTitle)")
            require(updates.menuItemTitle == "Проверить обновления…", "Unexpected menu item title after launch: \(updates.menuItemTitle)")
            updates.checkAutomatically()
            updates.checkAutomatically()
        case "disabled":
            updates.checkAutomatically()
            require(updates.canCheck, "Automatic checks should respect Sparkle's opt-out")
            require(updates.phase == .idle, "Opted-out automatic check should remain idle")
            updates.check()
            require(wait { foundUpdate && updates.canCheck && app.windows.contains(where: \.isVisible) },
                    "The manual check should still find and show the update")
            require(!updates.canInstallUpdate, "A manually discovered update has not been downloaded")
            require(updates.phase == .idle, "Showing an undownloaded update prompt should return phase to idle")
            require(!updates.isBusy, "Showing an undownloaded update prompt should not be busy")
            return
        case "download":
            require(updates.installsAutomatically, "Automatic updates should be enabled by default when SUAutomaticallyUpdate is true")
            let markers = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            let downloadStarted = markers.appendingPathComponent("download-started")
            require(wait { FileManager.default.fileExists(atPath: downloadStarted.path) }, "The background download did not start")
            require(wait { updates.phase == .downloading(version: "2.0") }, "Background download did not enter downloading(2.0) phase")
            require(!updates.canCheck, "canCheck should be false while downloading")
            require(updates.isBusy, "isBusy should be true while downloading")
            require(!updates.canInstallUpdate, "The install link appeared during the download")
            require(updates.settingsButtonTitle == "Скачивание 2.0…", "Unexpected settings button title during download: \(updates.settingsButtonTitle)")
            require(updates.menuItemTitle == "Скачивание обновления 2.0…", "Unexpected menu item title during download: \(updates.menuItemTitle)")
            try Data().write(to: markers.appendingPathComponent("finish-download"))
            require(wait { updates.canInstallUpdate }, "The completed update did not enable the install link")
            require(updates.canCheck, "canCheck should be true when update is ready to install")
            require(!updates.isBusy, "isBusy should be false when update is ready to install")
            require(updates.phase == .readyToInstall(version: "2.0"), "Completed download should enter readyToInstall(2.0)")
            require(observedPhases.contains(.extracting(version: "2.0")), "Extracting phase was not observed")
            require(updates.settingsButtonTitle == "Установить обновление 2.0…", "Unexpected settings button title when ready: \(updates.settingsButtonTitle)")
            require(updates.menuItemTitle == "Установить обновление 2.0…", "Unexpected menu item title when ready: \(updates.menuItemTitle)")
            require(!app.windows.contains(where: \.isVisible), "The background download opened an update window")
            foundUpdate = false
            updates.check()
            require(wait { foundUpdate && updates.canCheck && app.windows.contains(where: \.isVisible) },
                    "The install link did not open Sparkle for the downloaded update")
            require(updates.phase == .readyToInstall(version: "2.0"), "Opening downloaded update prompt should preserve readyToInstall(2.0)")
            return
        case "failed-download":
            require(wait { foundUpdate && updates.canCheck }, "The failed download did not finish")
            require(!updates.canInstallUpdate, "A failed download should leave the install link hidden")
            require(updates.phase == .idle, "A failed download should return phase to idle")
            require(!updates.isBusy, "A failed download should not stay busy")
            require(updates.settingsButtonTitle == "Проверить обновления…", "Settings button title did not reset after failed download")
            require(updates.menuItemTitle == "Проверить обновления…", "Menu item title did not reset after failed download")
            return
        case "beta-channel":
            require(!updates.receivesBetaUpdates, "Beta updates must be disabled by default")
            require(wait { updates.canCheck }, "The initial stable-only check did not finish")
            require(!foundUpdate, "Stable-only channel must ignore beta-tagged updates")
            require(updates.phase == .idle, "Ignoring a beta update should leave phase in idle")
            updates.setReceivesBetaUpdates(true)
            require(updates.receivesBetaUpdates, "Beta updates toggle should turn on")
            require(UserDefaults.standard.bool(forKey: AppUpdateChannel.betaPreferenceKey),
                    "Beta updates preference should persist in UserDefaults")
            updates.checkAutomatically()
            require(wait { foundUpdate && updates.canCheck }, "Enabling beta updates should discover the beta-tagged update")
            require(!app.windows.contains(where: \.isVisible), "Beta channel background check should not open a visible window")
            foundUpdate = false
            updates.setReceivesBetaUpdates(false)
            require(!updates.receivesBetaUpdates, "Beta updates toggle should turn off")
            require(!UserDefaults.standard.bool(forKey: AppUpdateChannel.betaPreferenceKey),
                    "Disabling beta updates should persist false in UserDefaults")
            updates.checkAutomatically()
            require(wait { updates.canCheck }, "Post-opt-out check did not finish")
            require(!foundUpdate, "Disabling beta updates should ignore beta-tagged updates again")
            return
        default:
            break
        }

        require(wait { foundUpdate && updates.canCheck }, "The background check did not find the update")
        require(!updates.canInstallUpdate, "Finding an update before downloading it should leave the install link hidden")
        require(updates.phase == .idle, "Finding an undownloaded update should leave phase in idle")
        require(!updates.isBusy, "Finding an undownloaded update should not stay busy")
        // Sparkle may defer a scheduled alert until the user returns to the app.
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: app)
        require(wait { app.windows.contains(where: \.isVisible) },
                "Sparkle should show its update prompt when automatic downloads are disabled")
    }

    @MainActor
    private static func wait(for condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(12)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }

    private static func require(_ condition: Bool, _ message: String) {
        guard condition else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }
}
