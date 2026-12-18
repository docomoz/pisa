import AppKit
import SwiftUI

private final class AboutPanel: NSPanel {
#if PISA_TESTS
    override var canBecomeKey: Bool { AboutWindowController.headlessTestMode ? true : super.canBecomeKey }
    override var canBecomeMain: Bool { AboutWindowController.headlessTestMode ? true : super.canBecomeMain }
    override var isKeyWindow: Bool { AboutWindowController.headlessTestMode ? true : super.isKeyWindow }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        AboutWindowController.headlessTestMode ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
#endif

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isPlainEscape(event) {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if isPlainEscape(event) {
            close()
            return
        }
        if isPlainTab(event) {
            if event.modifierFlags.contains(.shift) {
                selectPreviousKeyView(nil)
            } else {
                selectNextKeyView(nil)
            }
            return
        }
        super.keyDown(with: event)
    }

    private func isPlainEscape(_ event: NSEvent) -> Bool {
        event.type == .keyDown &&
            event.keyCode == 53 &&
            event.modifierFlags.intersection([.command, .option, .control]).isEmpty
    }

    private func isPlainTab(_ event: NSEvent) -> Bool {
        event.type == .keyDown &&
            event.keyCode == 48 &&
            event.modifierFlags.intersection([.command, .option, .control]).isEmpty
    }
}

@MainActor
final class AboutWindowController: NSObject, NSWindowDelegate {
    static let windowIdentifier = NSUserInterfaceItemIdentifier("pisa-about")
#if PISA_TESTS
    static var headlessTestMode = false
#endif

    private var window: AboutPanel?
    private var hosting: NSHostingView<AnyView>?
    private var anchoredTopLeft: NSPoint?
    private var isSyncingSize = false
    var onClose: (() -> Void)?

    func show(openAuthorURL: (() -> Void)? = nil, previewAuthorHovered: Bool = false) {
        if let window {
            window.appearance = AppAppearance.current.windowAppearance
            hosting?.rootView = AnyView(
                makeRoot(for: window, openAuthorURL: openAuthorURL, previewAuthorHovered: previewAuthorHovered)
            )
            syncWindowSize()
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
            clearInitialFocus(in: window)
            return
        }

        let window = AboutPanel(
            contentRect: .zero,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = Self.windowIdentifier
        window.title = typographicText(L("О программе Pisa"))
        window.appearance = AppAppearance.current.windowAppearance
        window.backgroundColor = PisaDesign.Colors.nativePaper
        window.isOpaque = true
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.delegate = self

        let hosting = NSHostingView(
            rootView: AnyView(makeRoot(for: window, openAuthorURL: openAuthorURL, previewAuthorHovered: previewAuthorHovered))
        )
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.safeAreaRegions = []
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.setContentSize(hosting.fittingSize)
#if PISA_TESTS
        if Self.headlessTestMode {
            window.alphaValue = 0
            window.animationBehavior = .none
            window.collectionBehavior = [.transient, .ignoresCycle]
            window.setFrameOrigin(NSPoint(x: -32_000, y: -32_000))
        } else {
            window.center()
        }
#else
        window.center()
#endif

        self.window = window
        self.hosting = hosting
        self.anchoredTopLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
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
        clearInitialFocus(in: window)
    }

    func close() {
        window?.close()
    }

    func windowDidMove(_ notification: Notification) {
        guard !isSyncingSize, let window else { return }
        anchoredTopLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
    }

    func windowDidResize(_ notification: Notification) {
        guard !isSyncingSize, let window, let anchor = anchoredTopLeft else { return }
        let frame = window.frame
        if abs(frame.minX - anchor.x) > 0.5 || abs(frame.maxY - anchor.y) > 0.5 {
            isSyncingSize = true
            defer { isSyncingSize = false }
            window.setFrameOrigin(NSPoint(x: anchor.x, y: anchor.y - frame.height))
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard window != nil else { return }
        window = nil
        hosting = nil
        anchoredTopLeft = nil
        onClose?()
    }

    private func makeRoot(
        for window: NSWindow,
        openAuthorURL: (() -> Void)?,
        previewAuthorHovered: Bool
    ) -> some View {
        AboutWindowRoot(
            openAuthorURL: openAuthorURL,
            previewAuthorHovered: previewAuthorHovered,
            onTextSizeChange: { [weak self] in
                self?.syncWindowSize()
            },
            onAppearanceChange: { [weak window] in window?.appearance = $0 }
        )
        .onExitCommand { [weak window] in window?.close() }
    }

    private func clearInitialFocus(in window: NSWindow) {
        window.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak window] in
            window?.makeFirstResponder(nil)
        }
    }

    private func syncWindowSize() {
        guard let window, let hosting else { return }
        isSyncingSize = true
        defer { isSyncingSize = false }
        hosting.invalidateIntrinsicContentSize()
        hosting.layoutSubtreeIfNeeded()
        let fitting = hosting.fittingSize
        guard fitting.width > 0, fitting.height > 0 else { return }
        let anchor = anchoredTopLeft ?? NSPoint(x: window.frame.minX, y: window.frame.maxY)
        var newFrame = window.frameRect(forContentRect: NSRect(origin: .zero, size: fitting))
        newFrame.origin = NSPoint(x: anchor.x, y: anchor.y - newFrame.height)
        if abs(window.frame.width - newFrame.width) > 0.5 ||
            abs(window.frame.height - newFrame.height) > 0.5 ||
            abs(window.frame.minX - newFrame.minX) > 0.5 ||
            abs(window.frame.maxY - anchor.y) > 0.5 {
            window.setFrame(newFrame, display: true)
        }
        anchoredTopLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
    }
}

struct AboutWindowRoot: View {
    @AppStorage("appTextSize") private var textSize = AppTextSize.normal
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var interfaceLanguage = AppInterfaceLanguage.system
    var version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    var build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    var openAuthorURL: (() -> Void)? = nil
    var previewAuthorHovered: Bool = false
    var onTextSizeChange: (() -> Void)? = nil
    var onAppearanceChange: ((NSAppearance?) -> Void)? = nil

    var body: some View {
        let _ = interfaceLanguage
        AboutView(
            version: version,
            build: build,
            openAuthorURL: openAuthorURL,
            previewAuthorHovered: previewAuthorHovered
        )
            .environment(\.appTextScale, AppTextSize.factor(for: textSize))
            .environment(\.locale, PisaL10n.currentLocale)
            .pisaAppearance(updateWindow: onAppearanceChange)
            .focusEffectDisabled()
            .onChange(of: textSize) { _, _ in
                DispatchQueue.main.async {
                    onTextSizeChange?()
                }
            }
    }
}

struct AboutView: View {
    static let defaultWidth: CGFloat = 360

    @Environment(\.openURL) private var openURL
    @State private var authorHovered = false

    private let version: String
    private let build: String
    private let openAuthorURL: (() -> Void)?
    private let previewAuthorHovered: Bool

    init(
        version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
        openAuthorURL: (() -> Void)? = nil,
        previewAuthorHovered: Bool = false
    ) {
        self.version = version
        self.build = build
        self.openAuthorURL = openAuthorURL
        self.previewAuthorHovered = previewAuthorHovered
    }

    private var versionTitle: String {
        build.isEmpty ? Lfmt("Версия %@", version) : Lfmt("Версия %@ (%@)", version, build)
    }

    private var effectiveAuthorHovered: Bool {
        authorHovered || previewAuthorHovered
    }

    var body: some View {
        VStack(spacing: PisaDesign.Spacing.none) {
            identity
                .padding(.top, PisaDesign.Spacing.page)
                .padding(.horizontal, PisaDesign.Spacing.section)
            separator
                .padding(.top, PisaDesign.Spacing.section)
                .padding(.horizontal, PisaDesign.Spacing.section)
            colophon
                .padding(.top, PisaDesign.Spacing.content)
                .padding(.horizontal, PisaDesign.Spacing.section)
                .padding(.bottom, PisaDesign.Spacing.content)
        }
        .frame(width: Self.defaultWidth)
        .fixedSize(horizontal: false, vertical: true)
        .popupCanvas()
        .background(Color.paper.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: .top)
    }

    private var identity: some View {
        VStack(spacing: PisaDesign.Spacing.related) {
            VStack(spacing: PisaDesign.Spacing.inline) {
                AnimatedBrandMark(size: 88)
                    .accessibilityHidden(true)
                    .measuredForInterfaceTest(.aboutBrandMark)
                VStack(spacing: PisaDesign.Spacing.compact) {
                    SectionHeading("Pisa", style: .page)
                        .accessibilityAddTraits(.isHeader)
                        .measuredForInterfaceTest(.aboutHeading)
                    SupportingText(L("Запись и расшифровка встреч на Mac"), style: PisaDesign.Typography.detail)
                        .measuredForInterfaceTest(.aboutTagline)
                }
            }
            SettingsStatusPill(title: versionTitle, tone: .neutral)
                .measuredForInterfaceTest(.aboutVersionPill)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private var separator: some View {
        Rectangle()
            .fill(PisaDesign.Colors.separator)
            .frame(height: 1)
            .accessibilityHidden(true)
            .measuredForInterfaceTest(.aboutSeparator)
    }

    private var colophon: some View {
        VStack(spacing: PisaDesign.Spacing.hairline) {
            footer
            authorLink
        }
    }

    private var authorLink: some View {
        let shape = Capsule()
        return Button {
            if let openAuthorURL {
                openAuthorURL()
            } else {
                openURL(URL(string: "https://t.me/docomoz")!)
            }
        } label: {
            HStack(spacing: PisaDesign.Spacing.compact) {
                screenText(L("Максим Берёзкин"))
                    .textStyle(PisaDesign.Typography.footnote)
                    .foregroundStyle(effectiveAuthorHovered ? Color.ink : Color.mutedInk)
                screenText(verbatim: "·")
                    .textStyle(PisaDesign.Typography.footnote)
                    .foregroundStyle(Color.disabledInk)
                    .accessibilityHidden(true)
                screenText(verbatim: "t.me/docomoz")
                    .textStyle(PisaDesign.Typography.footnote)
                    .foregroundStyle(effectiveAuthorHovered ? Color.moss : Color.mutedInk)
                Image(systemName: "arrow.up.right")
                    .font(PisaDesign.Typography.Icon.disclosure)
                    .foregroundStyle(effectiveAuthorHovered ? Color.moss : Color.disabledInk)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .padding(.vertical, PisaDesign.Spacing.compact)
            .background(effectiveAuthorHovered ? PisaDesign.Colors.secondary : Color.clear, in: shape)
            .contentShape(shape)
        }
        .onHover { authorHovered = $0 }
        .measuredForInterfaceTest(.aboutAuthorCard)
        .shapeAwarePlainButton(shape)
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isLink)
        .accessibilityIdentifier("about-author-link")
    }

    private var footer: some View {
        HStack(spacing: PisaDesign.Spacing.compact) {
            screenText("For us by us")
                .textStyle(PisaDesign.Typography.footnote)
                .foregroundStyle(Color.mutedInk)
            Image(systemName: "heart.fill")
                .font(PisaDesign.Typography.Icon.small)
                .foregroundStyle(Color.brandAccent)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .measuredForInterfaceTest(.aboutFooter)
    }
}
