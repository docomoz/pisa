import AppKit
import Combine
import os
import ServiceManagement

private final class LoginItemProbe: LoginItemRegistration {
    struct State {
        var status: SMAppService.Status = .notRegistered
        var registrationResult: SMAppService.Status = .enabled
        var rejectsRegistration = false
        var completedWrites = 0
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    var status: SMAppService.Status { state.withLock { $0.status } }

    func register() throws {
        Thread.sleep(forTimeInterval: 0.06)
        try state.withLock {
            if $0.rejectsRegistration { throw CocoaError(.fileWriteNoPermission) }
            $0.status = $0.registrationResult
            $0.completedWrites += 1
        }
    }

    func unregister() throws {
        Thread.sleep(forTimeInterval: 0.06)
        state.withLock {
            $0.status = .notRegistered
            $0.completedWrites += 1
        }
    }
}

// Keep the real status-menu controller; replace audio and library services for this layout probe.
@MainActor
final class AppState: ObservableObject {
    struct Preferences { var automaticRecording = false }
    @Published var recording = false
    @Published var recordingStarted: Date?
    @Published var starting = false
    @Published var demo = false
    @Published var canToggleManualRecording = true
    @Published var preferences = Preferences()
    let launchAtLogin: LaunchAtLogin
    var processingID: UUID?
    var message: String?
    var quitBlocker: QuitBlocker?
    init(launchAtLogin: LaunchAtLogin) { self.launchAtLogin = launchAtLogin }
    func setAutomatic(_ enabled: Bool) { preferences.automaticRecording = enabled }
    func toggleManualRecording() { recording.toggle() }
    func activeQuitBlocker() -> QuitBlocker? {
        QuitBlocker.evaluate(
            recording: recording,
            starting: starting,
            recordingMeetingID: nil,
            savingMeetingID: nil,
            processingID: processingID,
            isStoppingProcessing: false,
            meetingTitle: { _ in nil },
            meetingStatus: { _ in processingID != nil ? .processing : nil }
        )
    }
    func presentQuitBlocker(_ blocker: QuitBlocker) { quitBlocker = blocker }
}

enum BrandMark { static var menuIcon: NSImage { NSImage(size: NSSize(width: 16, height: 16)) } }

private final class MenuProbeWindow: NSWindow {
    var pointerLocation = NSPoint(x: -100, y: -100)
    override var mouseLocationOutsideOfEventStream: NSPoint { pointerLocation }
}

@main
enum StatusBarMenuProbe {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        guard NSScreen.main != nil else {
            fputs("BLOCKED: status menu probe requires a macOS WindowServer session\n", stderr)
            exit(77)
        }
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let loginItem = LoginItemProbe()
        var settingsOpens = 0
        let launchAtLogin = LaunchAtLogin(service: loginItem, openSettings: { settingsOpens += 1 })
        let state = AppState(launchAtLogin: launchAtLogin)
        var mainWindowOpens = 0
        let controller = StatusBarController(state: state, openMain: { mainWindowOpens += 1 })
        defer { controller.invalidate() }
        let menu = Mirror(reflecting: controller).children.compactMap { $0.value as? NSMenu }.first!
        let automatic = menu.items.first { $0.title == "Автоматическая запись" }!
        guard menu.items.count >= 3, menu.items[0].title == "Открыть Pisa",
              menu.items[1].title.replacingOccurrences(of: "\u{00A0}", with: " ") == "Запускать при входе",
              let loginControl = menu.items[1].view as? NSButton,
              let loginAction = loginControl.action,
              menu.items[2].isSeparatorItem else {
            fputs("FAIL: the login checkbox must follow Open Pisa, before the first separator\n", stderr)
            exit(1)
        }
        func wait(in mode: RunLoop.Mode = .default, for condition: () -> Bool) -> Bool {
            let timer = Timer(timeInterval: 0.01, repeats: true) { _ in }
            RunLoop.main.add(timer, forMode: mode)
            defer { timer.invalidate() }
            let deadline = Date().addingTimeInterval(3)
            while !condition(), Date() < deadline {
                RunLoop.main.run(mode: mode, before: deadline)
            }
            return condition()
        }
        func clickLogin() {
            let start = ContinuousClock.now
            NSApp.sendAction(loginAction, to: loginControl.target, from: loginControl)
            let elapsed = start.duration(to: .now)
            print("LOGIN_MENU_CLICK \(elapsed)")
            guard elapsed < .milliseconds(200) else {
                fputs("FAIL: the menu click waited \(elapsed) for the system login item\n", stderr)
                exit(1)
            }
        }
        controller.menuWillOpen(menu)
        let loginMenuSize = menu.size
        for expected in [true, false] {
            clickLogin()
            guard launchAtLogin.isEnabled == expected,
                  loginControl.state == (expected ? .on : .off), menu.size == loginMenuSize,
                  !state.preferences.automaticRecording,
                  wait(in: .eventTracking, for: { launchAtLogin.status == (expected ? .enabled : .notRegistered) }) else {
                fputs("FAIL: the login checkbox must toggle the system setting in place\n", stderr)
                exit(1)
            }
        }
        controller.menuDidClose(menu)
        loginItem.state.withLock { $0.status = .enabled }
        controller.menuWillOpen(menu)
        guard wait(for: { loginControl.state == .on }) else {
            fputs("FAIL: reopening the menu must read changes made in System Settings\n", stderr)
            exit(1)
        }
        launchAtLogin.setEnabled(false)
        guard loginControl.state == .off, wait(for: { launchAtLogin.status == .notRegistered }) else {
            fputs("FAIL: changes from the settings toggle must update the menu checkbox\n", stderr)
            exit(1)
        }
        loginItem.state.withLock { $0.registrationResult = .requiresApproval }
        clickLogin()
        guard loginControl.state == .on,
              wait(in: .eventTracking, for: { settingsOpens == 1 }),
              loginControl.state == .off, !launchAtLogin.isEnabled else {
            fputs("FAIL: pending system approval must leave the checkbox off and open Login Items\n", stderr)
            exit(1)
        }
        launchAtLogin.setEnabled(false)
        guard wait(for: { launchAtLogin.status == .notRegistered }) else {
            fputs("FAIL: a pending login item can be unregistered\n", stderr)
            exit(1)
        }
        let writes = loginItem.state.withLock { $0.completedWrites }
        clickLogin()
        clickLogin()
        var canQuit = false
        Task { @MainActor in
            await launchAtLogin.waitForPendingChange()
            canQuit = true
        }
        guard loginControl.state == .off, launchAtLogin.hasPendingChange,
              wait(for: { canQuit }), loginItem.state.withLock({ $0.completedWrites == writes + 2 }),
              loginItem.status == .notRegistered, loginControl.state == .off, settingsOpens == 1 else {
            fputs("FAIL: a quick reversal must apply the last click before quit and skip obsolete approval\n", stderr)
            exit(1)
        }
        loginItem.state.withLock { $0.rejectsRegistration = true }
        clickLogin()
        guard loginControl.state == .on,
              wait(in: .eventTracking, for: { mainWindowOpens == 1 }),
              !launchAtLogin.isEnabled, state.message == launchAtLogin.error, loginControl.state == .off else {
            fputs("FAIL: a menu error must restore the checkmark and open the app with the error\n", stderr)
            exit(1)
        }
        controller.menuDidClose(menu)
        launchAtLogin.setEnabled(true)
        guard launchAtLogin.isEnabled, wait(for: { launchAtLogin.error != nil }),
              !launchAtLogin.isEnabled, loginControl.state == .off, mainWindowOpens == 1 else {
            fputs("FAIL: registration failure must keep the previous setting and report the error\n", stderr)
            exit(1)
        }

        func measure(_ enabled: Bool) -> NSSize {
            state.setAutomatic(enabled)
            controller.menuWillOpen(menu)
            menu.update()
            let size = menu.size
            controller.menuDidClose(menu)
            return size
        }
        let off = measure(false)
        let on = measure(true)
        let offAgain = measure(false)
        print("MENU_SIZES off=\(off) on=\(on) offAgain=\(offAgain)")
        guard off == on, on == offAgain else {
            fputs("FAIL: toggling automatic recording changes the menu geometry\n", stderr)
            exit(1)
        }
        guard let control = automatic.view as? NSButton, let action = control.action else {
            fputs("FAIL: automatic recording must remain interactive inside the menu\n", stderr)
            exit(1)
        }
        // NSMenu.popUp runs a native tracking loop that cannot be dismissed
        // reliably by a timer on hosted CI desktops. Exercise the controller's
        // open-state setup directly; the remainder of this probe covers row
        // selection, pointer transitions, clicks, and local screenshots.
        for enabled in [false, true] {
            state.setAutomatic(enabled)
            controller.menuWillOpen(menu)
            menu.update()
            guard menu.highlightedItem == nil else {
                fputs("FAIL: opening the menu highlights a row before the pointer enters it\n", stderr)
                exit(1)
            }
            controller.menuDidClose(menu)
        }
        state.setAutomatic(false)
        controller.menuWillOpen(menu)
        let window = MenuProbeWindow(contentRect: control.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let material = NSVisualEffectView(frame: control.bounds)
        material.material = .menu
        material.state = .active
        material.appearance = NSAppearance(named: .vibrantLight)
        window.contentView = material
        material.addSubview(control)
        func paintedSelection() -> Bool {
            control.layoutSubtreeIfNeeded()
            let bitmap = control.bitmapImageRepForCachingDisplay(in: control.bounds)!
            control.cacheDisplay(in: control.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / control.bounds.width
            let pixel = bitmap.colorAt(x: Int(PisaDesign.Spacing.inline * scale), y: bitmap.pixelsHigh / 2)!
            return pixel.alphaComponent > 0.9
        }

        // Only the menu's current item may paint the selection background as the
        // pointer moves through items and separators.
        let normalItem = menu.items.first { !$0.isSeparatorItem && $0 !== automatic }!
        let transitions: [(NSMenuItem?, Bool)] = [
            (automatic, true), (normalItem, false), (nil, false),
            (automatic, true), (nil, false), (normalItem, false), (automatic, true)
        ]
        let originalFrame = control.frame
        for (item, expectedSelection) in transitions {
            controller.menu(menu, willHighlight: item)
            guard paintedSelection() == expectedSelection, control.frame == originalFrame, menu.size == off else {
                fputs("FAIL: mouse selection jumps back to the focused checkbox or changes row geometry\n", stderr)
                exit(1)
            }
        }
        controller.menuDidClose(menu)

        // AppKit clears its selection after a control click. The row must remain
        // visibly hovered while the pointer stays on it, without requiring a move.
        window.pointerLocation = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
        for enabled in [true, false] {
            controller.menu(menu, willHighlight: automatic)
            NSApp.sendAction(action, to: control.target, from: control)
            controller.menu(menu, willHighlight: nil)
            guard paintedSelection(), state.preferences.automaticRecording == enabled else {
                fputs("FAIL: clicking with a stationary pointer removes the menu row highlight\n", stderr)
                exit(1)
            }
        }
        controller.menu(menu, willHighlight: normalItem)
        guard !paintedSelection() else {
            fputs("FAIL: another menu selection must take precedence over the checkbox pointer\n", stderr)
            exit(1)
        }
        controller.menu(menu, willHighlight: automatic)
        controller.menu(menu, willHighlight: nil)
        window.pointerLocation = NSPoint(x: -100, y: -100)
        // Once AppKit has cleared its selection, moving straight to a separator
        // sends no further delegate callback. The row must handle pointer exit.
        let exitEvent = NSEvent.enterExitEvent(with: .mouseExited, location: window.pointerLocation,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil)!
        control.mouseExited(with: exitEvent)
        guard !paintedSelection() else {
            fputs("FAIL: leaving the checkbox must clear its retained click highlight\n", stderr)
            exit(1)
        }
        var indicatorsVisible = true
        for expected in [true, false] {
            NSApp.sendAction(action, to: control.target, from: control)
            guard state.preferences.automaticRecording == expected,
                  control.state == (expected ? .on : .off), menu.size == off else {
                fputs("FAIL: checkbox activation must update the setting and checkmark without changing menu geometry\n", stderr)
                exit(1)
            }
            for selected in [false, true] {
                controller.menu(menu, willHighlight: selected ? automatic : nil)
                control.needsDisplay = true
                control.layoutSubtreeIfNeeded()
                let bitmap = control.bitmapImageRepForCachingDisplay(in: control.bounds)!
                control.cacheDisplay(in: control.bounds, to: bitmap)
                do {
                    let checkbox = control.subviews.first { !($0 is NSTextField) }!
                    let rect = checkbox.convert(checkbox.bounds.insetBy(dx: 2, dy: 2), to: control)
                    let scale = CGFloat(bitmap.pixelsWide) / control.bounds.width
                    var visiblePixels = 0
                    for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
                        for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                            if let color = bitmap.colorAt(x: x, y: bitmap.pixelsHigh - y - 1)?.usingColorSpace(.sRGB) {
                                let channel = min(color.redComponent, color.greenComponent, color.blueComponent)
                                let visible = selected
                                    ? color.alphaComponent > 0.9 && channel > 0.85
                                    : channel * color.alphaComponent + 1 - color.alphaComponent < 0.75
                                if visible { visiblePixels += 1 }
                            }
                        }
                    }
                    print("INDICATOR_VISIBLE_PIXELS on=\(expected) selected=\(selected) count=\(visiblePixels)")
                    indicatorsVisible = indicatorsVisible && visiblePixels >= 10
                }
                if let index = CommandLine.arguments.firstIndex(of: "--render"), CommandLine.arguments.indices.contains(index + 1) {
                    let directory = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
                    try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let image = NSImage(size: control.bounds.size)
                    image.lockFocus()
                    NSColor.white.setFill()
                    control.bounds.fill()
                    let cached = NSImage(size: control.bounds.size)
                    cached.addRepresentation(bitmap)
                    cached.draw(in: control.bounds, from: .zero, operation: .sourceOver, fraction: 1)
                    image.unlockFocus()
                    let opaque = NSBitmapImageRep(data: image.tiffRepresentation!)!
                    let name = "automatic-\(expected ? "on" : "off")-\(selected ? "selected" : "normal").png"
                    try! opaque.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name))
                }
            }
        }
        guard indicatorsVisible else {
            fputs("FAIL: checkbox indicator must remain visible in every checked and selected state\n", stderr)
            exit(1)
        }
        state.recording = true
        state.recordingStarted = Date()
        controller.menuWillOpen(menu)
        menu.update()
        guard menu.size == off, menu.items.contains(where: { $0.title == "Остановить запись" }) else {
            fputs("FAIL: starting a recording must preserve menu geometry and expose the stop action\n", stderr)
            exit(1)
        }
        controller.menuDidClose(menu)
        for recording in [false, true] {
            state.recording = recording
            for enabled in [false, true] {
                state.canToggleManualRecording = enabled
                controller.menuWillOpen(menu)
                let title = recording ? "Остановить запись" : "Начать запись"
                guard menu.items.first(where: { $0.title == title })?.isEnabled == enabled,
                      automatic.isEnabled, menu.size == off else {
                    fputs("FAIL: the manual recording lock must disable only the recording action without changing menu geometry\n", stderr)
                    exit(1)
                }
                controller.menuDidClose(menu)
            }
        }
        print("STATUS_MENU_LAYOUT_OK launch_at_login opens_without_selection pointer_transitions repeated_toggle fixed_geometry synchronized_checkmark recording_layout")
    }
}
