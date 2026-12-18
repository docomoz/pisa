import AppKit
import SwiftUI

struct NativeActionMenu<Label: View>: View {
    var items: () -> [NSMenuItem]
    @ViewBuilder var label: () -> Label
    @State private var anchor = NSView()
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: open, label: label)
            .background(Anchor(view: anchor).allowsHitTesting(false).accessibilityHidden(true))
            .onKeyPress(keys: [.return, .downArrow, .rightArrow]) { _ in
                guard enabled else { return .ignored }
                open()
                return .handled
            }
    }

    private func open() {
        guard anchor.window != nil else { return }
        let menu = nativeActionMenu(items: items(), minimumWidth: anchor.bounds.width)
        let location = NSPoint(x: anchor.bounds.minX, y: anchor.bounds.minY - PisaDesign.Spacing.compact)
        menu.popUp(positioning: nil, at: location, in: anchor)
        restorePointingCursor(over: anchor)
    }

    private struct Anchor: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ nsView: NSView, context: Context) {}
    }
}

struct SettingsRowMenu: View {
    let help: String
    let accessibilityTitle: String
    let items: () -> [NSMenuItem]

    var body: some View {
        NativeActionMenu(items: items) {
            Image(systemName: "ellipsis")
                .font(PisaDesign.Typography.Icon.medium)
                .foregroundStyle(Color.mutedInk)
                .frame(width: PisaDesign.Metrics.smallHeight, height: PisaDesign.Metrics.smallHeight)
                .contentShape(Rectangle())
        }
        .shapeAwarePlainButton()
        .fixedSize()
        .screenHelp(help)
        .accessibilityLabel(typographicText(accessibilityTitle))
    }
}

private func restorePointingCursor(over view: NSView) {
    guard NSApp.isActive, let window = view.window else { return }
    let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
    if view.bounds.intersection(view.visibleRect).contains(point) { NSCursor.pointingHand.set() }
}

@MainActor
func nativeActionMenu(items: [NSMenuItem], minimumWidth: CGFloat = 0) -> NSMenu {
    let menu = PointingActionMenu()
    menu.autoenablesItems = false
    menu.showsStateColumn = items.contains { $0.state != .off && $0.view == nil }
    let rowWidth = items.compactMap { ($0.view as? IconActionMenuRowView)?.preferredWidth }.max() ?? 0
    let targetWidth = max(minimumWidth, rowWidth)
    if targetWidth > 0 {
        menu.minimumWidth = targetWidth
        for item in items {
            if let row = item.view as? IconActionMenuRowView {
                row.frame.size.width = targetWidth
            }
        }
    }
    menu.items = items
    return menu
}

@MainActor
private final class PointingActionMenu: NSMenu, NSMenuDelegate {
    private var keyboardMonitor: Any?

    init() {
        super.init(title: "")
        delegate = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func menuWillOpen(_ menu: NSMenu) {
        clearRowHighlights(in: menu)
        guard menu.items.contains(where: { $0.view is IconActionMenuRowView }) else { return }
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak menu] event in
            guard self != nil, let menu,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  [36, 49, 76].contains(event.keyCode),
                  let item = menu.highlightedItem,
                  item.isEnabled,
                  let row = item.view as? IconActionMenuRowView else { return event }
            row.triggerMenuAction()
            return nil
        }
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for entry in menu.items {
            if let row = entry.view as? IconActionMenuRowView {
                row.menuHighlighted = entry === item && entry.isEnabled
            }
        }
        // Keyboard selection must not change the cursor under a stationary mouse.
        if NSApp.currentEvent?.type == .keyDown { return }
        if let item, item.isEnabled, !item.isSeparatorItem {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        clearRowHighlights(in: menu)
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        keyboardMonitor = nil
        if NSCursor.current == NSCursor.pointingHand { NSCursor.arrow.set() }
    }

    private func clearRowHighlights(in menu: NSMenu) {
        for entry in menu.items {
            if let row = entry.view as? IconActionMenuRowView {
                row.menuHighlighted = false
            }
        }
    }

    deinit {
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
    }
}

@MainActor
final class NativeActionMenuItem: NSMenuItem {
    private let perform: () -> Void

    init(_ title: String, enabled: Bool = true, perform: @escaping () -> Void) {
        self.perform = perform
        super.init(title: typographicText(title), action: nil, keyEquivalent: "")
        target = self
        action = #selector(activate)
        isEnabled = enabled
    }

    convenience init(_ title: String, icon: NSImage?, selected: Bool = false, enabled: Bool = true, perform: @escaping () -> Void) {
        self.init(title, enabled: enabled, perform: perform)
        image = icon
        state = selected ? .on : .off
        view = IconActionMenuRowView(title: self.title, icon: icon, selected: selected, enabled: enabled)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func activate() { perform() }
}

/// A native menu row with a leading icon column and a trailing selection checkmark.
@MainActor
final class IconActionMenuRowView: NSView {
    let iconView = NSImageView()
    let titleLabel: NSTextField
    let checkmarkView = NSImageView()
    let isSelected: Bool
    let rowEnabled: Bool
    let preferredWidth: CGFloat
    private let textHeight: CGFloat
    var menuHighlighted = false {
        didSet {
            guard oldValue != menuHighlighted else { return }
            applyHighlightColors()
            needsDisplay = true
        }
    }

    private static let iconSlotWidth: CGFloat = PisaDesign.Spacing.content
    private static let checkmarkSlotWidth: CGFloat = 14
    private static let maximumNaturalWidth: CGFloat = 320

    init(title: String, icon: NSImage?, selected: Bool, enabled: Bool) {
        isSelected = selected
        rowEnabled = enabled
        titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = AppTypography.menu
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.usesSingleLineMode = true
        titleLabel.cell?.truncatesLastVisibleLine = true

        let textSize = (title as NSString).size(withAttributes: [.font: AppTypography.menu])
        textHeight = ceil(textSize.height)
        let naturalWidth = ceil(
            PisaDesign.Spacing.related
                + Self.iconSlotWidth
                + PisaDesign.Spacing.inline
                + textSize.width + 4
                + PisaDesign.Spacing.related
                + Self.checkmarkSlotWidth
                + PisaDesign.Spacing.related
        )
        preferredWidth = min(naturalWidth, Self.maximumNaturalWidth)
        super.init(frame: NSRect(x: 0, y: 0, width: preferredWidth, height: PisaDesign.Spacing.section))

        autoresizingMask = [.width]
        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyDown
        iconView.imageAlignment = .alignCenter

        let checkmark = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        checkmark?.isTemplate = true
        checkmarkView.image = checkmark
        checkmarkView.imageScaling = .scaleProportionallyDown
        checkmarkView.imageAlignment = .alignCenter
        checkmarkView.isHidden = !selected

        for subview in [iconView, titleLabel, checkmarkView] {
            subview.setAccessibilityElement(false)
            addSubview(subview)
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityTitle(title)
        setAccessibilityValue(selected ? L("Выбрано") : nil)
        setAccessibilityEnabled(enabled)
        applyHighlightColors()
        layout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let inset = PisaDesign.Spacing.related
        iconView.frame = NSRect(
            x: inset,
            y: floor((bounds.height - Self.iconSlotWidth) / 2),
            width: Self.iconSlotWidth,
            height: Self.iconSlotWidth
        )
        checkmarkView.frame = NSRect(
            x: bounds.width - inset - Self.checkmarkSlotWidth,
            y: floor((bounds.height - Self.checkmarkSlotWidth) / 2),
            width: Self.checkmarkSlotWidth,
            height: Self.checkmarkSlotWidth
        )
        let titleX = iconView.frame.maxX + PisaDesign.Spacing.inline
        let titleMaxX = checkmarkView.frame.minX - PisaDesign.Spacing.related
        titleLabel.frame = NSRect(
            x: titleX,
            y: floor((bounds.height - textHeight) / 2),
            width: max(0, titleMaxX - titleX),
            height: textHeight
        )
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        triggerMenuAction()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyHighlightColors()
        needsDisplay = true
    }

    override func accessibilityPerformPress() -> Bool {
        triggerMenuAction()
        return true
    }

    func triggerMenuAction() {
        guard let item = enclosingMenuItem, item.isEnabled, let menu = item.menu else { return }
        let index = menu.index(of: item)
        guard index >= 0 else { return }
        var root = menu
        while let parent = root.supermenu { root = parent }
        root.cancelTracking()
        menu.performActionForItem(at: index)
    }

    private func applyHighlightColors() {
        let color: NSColor = menuHighlighted
            ? .selectedMenuItemTextColor
            : (rowEnabled ? .labelColor : .disabledControlTextColor)
        titleLabel.textColor = color
        iconView.contentTintColor = color
        checkmarkView.contentTintColor = color
    }

    override func draw(_ dirtyRect: NSRect) {
        if menuHighlighted {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(
                roundedRect: bounds.insetBy(dx: PisaDesign.Spacing.menuItemInset, dy: 0),
                xRadius: PisaDesign.Metrics.cornerRadius,
                yRadius: PisaDesign.Metrics.cornerRadius
            ).fill()
        }
    }
}

struct PopupKeyboardNavigation: ViewModifier {
    @Binding var showsFocus: Bool
    var supportsArrowKeys = false
    var closeOnEscape: (() -> Void)? = nil
    @State private var id = UUID()
    @State private var monitor: Any?
    private static var activePopups: [UUID] = []

    static var openedWithKeyboard: Bool {
        let type = NSApp.currentEvent?.type
        return type == .keyDown || type == .keyUp
    }

    func body(content: Content) -> some View {
        content
            .environment(\.showsControlKeyboardFocus, showsFocus)
            .onAppear {
                guard monitor == nil else { return }
                Self.activePopups.append(id)
                // Observe Tab before AppKit moves focus, then let it perform normal traversal.
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
                    [id, focus = $showsFocus, supportsArrowKeys, closeOnEscape] event in
                    guard Self.activePopups.last == id else { return event }
                    guard event.type == .keyDown else {
                        focus.wrappedValue = false
                        return event
                    }
                    guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
                    if event.keyCode == 53, let closeOnEscape {
                        closeOnEscape()
                        return nil
                    }
                    if event.keyCode == 48 { focus.wrappedValue = true }
                    if supportsArrowKeys && [125, 126].contains(event.keyCode) {
                        focus.wrappedValue = true
                        return Self.traversalEvent(from: event)
                    }
                    return event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                Self.activePopups.removeAll { $0 == id }
            }
    }

    private static func traversalEvent(from event: NSEvent) -> NSEvent? {
        let backwards = event.keyCode == 126
        let character = backwards ? "\u{19}" : "\t"
        return NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow,
            modifierFlags: backwards ? .shift : [], timestamp: event.timestamp,
            windowNumber: event.windowNumber, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: event.isARepeat, keyCode: 48) ?? event
    }
}

extension View {
    func popupContextMenu(onOpen: @escaping () -> Void = {}, items: @escaping () -> [NSMenuItem]) -> some View {
        modifier(NativeContextMenu(onOpen: onOpen, items: items))
    }
}

private struct NativeContextMenu: ViewModifier {
    let onOpen: () -> Void
    let items: () -> [NSMenuItem]
    @State private var anchor = SecondaryClickObserver.ClickView()

    func body(content: Content) -> some View {
        content
            .background(SecondaryClickObserver(view: anchor, onOpen: onOpen, items: items)
                .allowsHitTesting(false).accessibilityHidden(true))
            .accessibilityAction(named: Text(L("Показать действия"))) {
                anchor.open(at: NSPoint(x: anchor.bounds.minX, y: anchor.bounds.minY))
            }
    }
}

private struct SecondaryClickObserver: NSViewRepresentable {
    let view: ClickView
    var onOpen: () -> Void
    var items: () -> [NSMenuItem]

    func makeNSView(context: Context) -> ClickView { view }
    func updateNSView(_ view: ClickView, context: Context) {
        view.onOpen = onOpen
        view.items = items
    }

    final class ClickView: NSView {
        var onOpen: () -> Void = {}
        var items: () -> [NSMenuItem] = { [] }
        private var monitor: Any?

        func open(at point: NSPoint) {
            guard window != nil else { return }
            onOpen()
            nativeActionMenu(items: items()).popUp(positioning: nil, at: point, in: self)
            restorePointingCursor(over: self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                guard let self, event.window === self.window,
                      event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
                      bounds.width > 0, bounds.height > 0 else { return event }
                let point = convert(event.locationInWindow, from: nil)
                guard bounds.intersection(visibleRect).contains(point) else { return event }
                open(at: point)
                return nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
