import AppKit

private final class RefuseTermination: NSObject, NSApplicationDelegate {
    var calls = 0
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        calls += 1
        return .terminateCancel
    }
}

private final class OffscreenTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main
struct QuitShortcutProbe {
    @MainActor static func main() {
        let app = NSApplication.shared
        guard NSScreen.main != nil else {
            fputs("BLOCKED: quit shortcut probe requires a macOS WindowServer session\n", stderr)
            exit(77)
        }
        let frontmostBefore = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        app.setActivationPolicy(.accessory)
        app.finishLaunching()

        let window = OffscreenTestWindow(
            contentRect: NSRect(x: -32_000, y: -32_000, width: 400, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.animationBehavior = .none
        window.collectionBehavior = [.transient, .ignoresCycle]

        let sheet = OffscreenTestWindow(
            contentRect: NSRect(x: -32_000, y: -32_000, width: 200, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        sheet.alphaValue = 0
        sheet.animationBehavior = .none
        sheet.collectionBehavior = [.transient, .ignoresCycle]

        window.orderBack(nil)
        window.beginSheet(sheet)
        var quits = 0
        let monitor = QuitShortcut.install { quits += 1 }
        func send(_ text: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: keyCode)!
            app.sendEvent(event)
        }
        send("q", keyCode: 12, modifiers: .command)
        send("й", keyCode: 12, modifiers: .command)
        precondition(quits == 2, "Command-Q must be handled in a sheet for both keyboard layouts")
        send("q", keyCode: 12, modifiers: [.command, .shift])
        send("q", keyCode: 12, modifiers: [.command, .option])
        send("q", keyCode: 12, modifiers: [.command, .control])
        send("w", keyCode: 13, modifiers: .command)
        send("q", keyCode: 12, modifiers: [])
        precondition(quits == 2, "Other shortcuts must not quit")
        let delegate = RefuseTermination()
        app.delegate = delegate
        precondition(sheet.preventsApplicationTerminationWhenModal)
        QuitShortcut.terminate(app)
        precondition(delegate.calls == 1, "Modal quit must reach the application termination guard")
        precondition(sheet.preventsApplicationTerminationWhenModal, "A refused quit must restore the modal window's original setting")
        NSEvent.removeMonitor(monitor)
        window.endSheet(sheet)
        window.close()
        precondition(!app.isActive, "Offscreen quit shortcut probe must not activate the application")
        precondition(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == frontmostBefore,
                     "Offscreen quit shortcut probe must not steal frontmost application focus")
        print("QUIT_SHORTCUT_TEST_OK")
    }
}
