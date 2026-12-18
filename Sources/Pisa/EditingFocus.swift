import SwiftUI
import AppKit

/// Let a click on non-editable content end field editing without consuming the click.
struct ClickToUnfocus: NSViewRepresentable {
    var excludedRect: CGRect? = nil
    var onEscape: (() -> Bool)?

    func makeNSView(context: Context) -> FocusObserver { FocusObserver() }
    func updateNSView(_ nsView: FocusObserver, context: Context) {
        nsView.excludedRect = excludedRect
        nsView.onEscape = onEscape
    }

    final class FocusObserver: NSView {
        var excludedRect: CGRect?
        var onEscape: (() -> Bool)?
        private var monitor: Any?
        // Match SwiftUI's top-down GeometryReader coordinates for excludedRect.
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                if event.type == .keyDown {
                    if event.keyCode == 53, window.firstResponder is NSTextView {
                        if self.onEscape?() != true { window.makeFirstResponder(nil) }
                        return nil
                    }
                    return event
                }
                let point = convert(event.locationInWindow, from: nil)
                if excludedRect?.contains(point) == true { return event }
                var hit = window.contentView?.hitTest(event.locationInWindow)
                while let view = hit {
                    if view is NSTextField || (view as? NSTextView)?.isEditable == true { return event }
                    hit = view.superview
                }
                window.makeFirstResponder(nil)
                return event
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

extension EnvironmentValues {
    @Entry var windowTabOrder: WindowTabOrder? = nil
}

/// Review sheets and Settings have a logical column order independent of AppKit's
/// window-wide geometric traversal. The links still belong to AppKit so the
/// shared field editor, including IME and text commands, can use them normally.
@MainActor
final class WindowTabOrder {
#if PISA_TESTS
    static var disabledForTesting = false
#endif

    private weak var window: NSWindow?
    private weak var initialResponder: NSView?
    private var automaticOrder = true
    private var ordered: [NSView] = []
    private var orderedEntries: [OrderedEntry] = []
    private var ranks: [ObjectIdentifier: Int] = [:]
    private var regions: [Region] = []
    private var textEditorMarkers: [TabOrderRegion.Marker] = []
    private var monitor: Any?
    private var scheduled = false

    func update(for command: Selector) {
        guard command == #selector(NSResponder.insertTab(_:)) ||
              command == #selector(NSResponder.insertBacktab(_:)) else { return }
        synchronize()
        guard let editor = window?.firstResponder as? NSTextView,
              let field = editor.delegate as? NSTextField else { return }
        neighbor(of: field, backwards: command == #selector(NSResponder.insertBacktab(_:)))?.reveal()
    }

    func moveFromEditingField(for command: Selector) -> Bool {
        let backwards = command == #selector(NSResponder.insertBacktab(_:))
        guard backwards || command == #selector(NSResponder.insertTab(_:)),
              let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor, !editor.hasMarkedText(),
              let field = editor.delegate as? NSTextField else { return false }
        synchronize()
        return move(from: field, backwards: backwards)
    }

    /// The suggestion target is intentionally outside the ordinary cycle.
    func continueFromSuggestions(after field: NSTextField) -> Bool {
        synchronize()
        return move(from: field, backwards: false)
    }

    /// The dictionary's result target spans the result viewport but is
    /// mounted as a sibling of its scroll view. The whole table and its
    /// input belong to one region, followed by the status banner or sidebar.
    func continueAfterResults(containing target: NSView) -> Bool {
        synchronize()
        guard let rank = regionRank(for: target),
              let last = ordered.last(where: { ranks[ObjectIdentifier($0)] == rank }) else { return false }
        return move(from: last, backwards: false)
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    fileprivate func attach(to window: NSWindow?) {
        guard self.window !== window || (window == nil && monitor != nil) else { return }
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if let previous = self.window {
            for item in ordered { item.nextKeyView = nil }
            previous.initialFirstResponder = initialResponder
            previous.autorecalculatesKeyViewLoop = automaticOrder
            if automaticOrder { previous.recalculateKeyViewLoop() }
        }
        ordered.removeAll()
        orderedEntries.removeAll()
        ranks.removeAll()
        regions.removeAll()
        textEditorMarkers.removeAll()
#if PISA_TESTS
        guard !Self.disabledForTesting else { self.window = nil; return }
#endif
        self.window = window
        guard let window else { return }
        initialResponder = window.initialFirstResponder
        automaticOrder = window.autorecalculatesKeyViewLoop
        window.autorecalculatesKeyViewLoop = false
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleTab(event) == true ? nil : event
        }
        scheduleUpdate()
    }

    fileprivate func scheduleUpdate() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.synchronize()
        }
    }

    private func handleTab(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, event.keyCode == 48,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        synchronize()
        let responder = window.firstResponder
        let backwards = event.modifierFlags.contains(.shift)
        if let editor = responder as? NSTextView {
            guard !editor.hasMarkedText() else { return false }
            if !editor.isEditable || (editor.isFieldEditor && (editor.delegate as? NSTextField)?.isEditable != true) {
                let anchor = (editor.isFieldEditor ? (editor.delegate as? NSView) : nil) ?? editor
                return moveFromDetachedView(anchor, backwards: backwards)
            }
            guard !editor.isFieldEditor,
                  textEditorMarkers.contains(where: { marksTextEditor($0, editor: editor) }) else { return false }
            return move(from: editor, backwards: backwards)
        }
        if responder is ListKeyboardFocus.Target { return false }
        if responder === window {
            guard let target = backwards ? ordered.last : ordered.first else { return false }
            target.reveal()
            return window.makeFirstResponder(target)
        }
        guard let view = responder as? NSView else { return false }
        return moveFromDetachedView(view, backwards: backwards)
    }

    private func focusOrderedTarget(_ target: NSView, in window: NSWindow, backwards: Bool) -> Bool {
        target.reveal()
        if let index = ordered.firstIndex(where: { $0 === target }), ordered.count > 1 {
            if backwards {
                let next = ordered[(index + 1) % ordered.count]
                if next.previousValidKeyView === target {
                    window.selectKeyView(preceding: next)
                }
            } else {
                let prev = ordered[(index + ordered.count - 1) % ordered.count]
                if prev.nextValidKeyView === target {
                    window.selectKeyView(following: prev)
                }
            }
            let responder = window.firstResponder
            let control = (responder as? NSTextView)?.delegate as? NSTextField
            if responder === target || control === target { return true }
        }
        return window.makeFirstResponder(target)
    }

    private func moveFromDetachedView(_ anchor: NSView, backwards: Bool) -> Bool {
        guard let window else { return false }
        if ordered.contains(where: { $0 === anchor }) {
            return move(from: anchor, backwards: backwards)
        }
        guard let target = nearestTarget(from: anchor, backwards: backwards) else { return false }
        let moved = focusOrderedTarget(target, in: window, backwards: backwards)
        if moved {
            // Detached SwiftUI text-interaction views can asynchronously clear
            // firstResponder on the next run-loop tick after resigning focus.
            DispatchQueue.main.async { [weak self, weak window, weak target] in
                guard let self, let window, let target,
                      window.firstResponder === window,
                      self.ordered.contains(where: { $0 === target }) else { return }
                _ = self.focusOrderedTarget(target, in: window, backwards: backwards)
            }
        }
        return moved
    }

    private func nearestTarget(from anchor: NSView, backwards: Bool) -> NSView? {
        guard !orderedEntries.isEmpty else { return nil }
        guard let anchorRank = regionRank(for: anchor) else {
            return backwards ? orderedEntries.last?.view : orderedEntries.first?.view
        }
        let rect = anchor.convert(anchor.bounds, to: nil)
        let anchorRowY = rect.midY
        let anchorLeadingX = rect.minX

        func isAfter(_ entry: OrderedEntry) -> Bool {
            if entry.rank != anchorRank { return entry.rank > anchorRank }
            if abs(entry.rowY - anchorRowY) > 8 { return entry.rowY < anchorRowY }
            return entry.leadingX > anchorLeadingX
        }

        if backwards {
            return orderedEntries.last(where: { !isAfter($0) })?.view ?? orderedEntries.last?.view
        } else {
            return orderedEntries.first(where: { isAfter($0) })?.view ?? orderedEntries.first?.view
        }
    }

    private func neighbor(of view: NSView, backwards: Bool) -> NSView? {
        guard let index = ordered.firstIndex(where: { $0 === view }) else { return nil }
        return ordered[(index + (backwards ? ordered.count - 1 : 1)) % ordered.count]
    }

    private func move(from view: NSView, backwards: Bool) -> Bool {
        guard let window, let target = neighbor(of: view, backwards: backwards) else { return false }
        target.reveal()
        if backwards, view.previousValidKeyView === target {
            window.selectKeyView(preceding: view)
        } else if !backwards, view.nextValidKeyView === target {
            window.selectKeyView(following: view)
        }
        let responder = window.firstResponder
        let control = (responder as? NSTextView)?.delegate as? NSTextField
        if responder === target || control === target { return true }
        // A newly focused SwiftUI proxy can still carry an old backlink until
        // its hosting view catches up. The ordered neighbor is already valid.
        return window.makeFirstResponder(target)
    }

    private struct Region {
        let rank: Int
        let rect: CGRect
    }

    private func regionRank(for view: NSView) -> Int? {
        let regionView = (view as? NSScrollView) ?? view.enclosingScrollView ?? view
        let rect = regionView.convert(regionView.bounds, to: nil)
        return regions.first { $0.rect.contains(CGPoint(x: rect.midX, y: rect.midY)) }?.rank
    }

    private func marksTextEditor(_ marker: NSView, editor: NSTextView) -> Bool {
        let viewport = editor.enclosingScrollView ?? editor
        if let scroll = editor.enclosingScrollView, marker.isDescendant(of: scroll) { return true }
        let rect = viewport.convert(viewport.bounds, to: nil)
        return marker.convert(marker.bounds, to: nil).contains(CGPoint(x: rect.midX, y: rect.midY))
    }

    private struct OrderedEntry {
        let view: NSView
        let rank: Int
        let rowY: CGFloat
        let leadingX: CGFloat
    }

    private struct Entry {
        let view: NSView
        let rowY: CGFloat
        let leadingX: CGFloat
        let groupOrder: Int
        let rank: Int
        let index: Int
    }

    private func synchronize() {
        guard let window, let content = window.contentView else { return }
        var views: [NSView] = []
        func collect(_ view: NSView) {
            guard !view.isHidden, view.alphaValue > 0.01 else { return }
            views.append(view)
            view.subviews.forEach(collect)
        }
        collect(content)

        let markers = views.compactMap { $0 as? TabOrderRegion.Marker }.filter { $0.order === self }
        regions = markers.compactMap { marker -> Region? in
            guard case .region(let rank) = marker.role else { return nil }
            return Region(rank: rank, rect: marker.convert(marker.bounds, to: nil))
        }.sorted { $0.rank > $1.rank } // Nested columns and banners take precedence.
        textEditorMarkers = markers.filter { $0.role == .tabExitsTextEditor }
        let excludedScrollViews = Set(markers.filter { $0.role == .excludeScrollView }.compactMap { marker in
            marker.enclosingScrollView.map(ObjectIdentifier.init)
        })
        let groups = markers.filter { $0.role == .group }.map { marker in
            (rect: marker.convert(marker.bounds, to: nil), rank: regionRank(for: marker))
        }
        let groupItems = markers.compactMap { marker -> (index: Int, rect: CGRect)? in
            guard case .groupItem(let index) = marker.role else { return nil }
            return (index, marker.convert(marker.bounds, to: nil))
        }
        let markedEditors = views.compactMap { view -> NSTextView? in
            guard let editor = view as? NSTextView, editor.isEditable, !editor.isFieldEditor,
                  textEditorMarkers.contains(where: { marksTextEditor($0, editor: editor) }) else { return nil }
            return editor
        }

        let entries = views.enumerated().compactMap { index, view -> Entry? in
            guard view.canBecomeKeyView, !view.bounds.isEmpty, !(view is NSScroller),
                  (view as? NSControl)?.isEnabled != false,
                  (view as? NSTextView)?.isFieldEditor != true,
                  (view as? NSTextView)?.isEditable != false,
                  (view as? NSTextField)?.isEditable != false,
                  view.accessibilityRole() != .staticText,
                  !markedEditors.contains(where: { $0 !== view && $0.isDescendant(of: view) }) else { return nil }
            let scroll = (view as? NSScrollView) ?? view.enclosingScrollView
            if let scroll, excludedScrollViews.contains(ObjectIdentifier(scroll)) { return nil }
            guard let rank = regionRank(for: view) else { return nil }
            let rect = view.convert(view.bounds, to: nil)
            // A card can follow its content order even when its trailing actions
            // sit above a link. Its position relative to other cards stays visual.
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let group = groups.first { $0.rank == rank && $0.rect.contains(center) }
            let item = group.flatMap { group in
                groupItems.first { $0.rect.contains(center) && group.rect.contains($0.rect) }
            }
            return Entry(view: view, rowY: item == nil ? rect.midY : group?.rect.midY ?? rect.midY,
                         leadingX: item == nil ? rect.minX : group?.rect.minX ?? rect.minX,
                         groupOrder: item?.index ?? 0, rank: rank, index: index)
        }

        // Build visual rows before sorting by X. A pairwise Y tolerance is
        // non-transitive when three items overlap adjacent row boundaries.
        var nextEntries: [OrderedEntry] = []
        for rank in Set(entries.map(\.rank)).sorted() {
            let column = entries.filter { $0.rank == rank }.sorted {
                $0.rowY == $1.rowY ? $0.index < $1.index : $0.rowY > $1.rowY
            }
            var row: [Entry] = []
            func appendRow() {
                nextEntries += row.sorted {
                    if $0.leadingX != $1.leadingX { return $0.leadingX < $1.leadingX }
                    if $0.groupOrder != $1.groupOrder { return $0.groupOrder < $1.groupOrder }
                    return $0.index < $1.index
                }.map {
                    OrderedEntry(view: $0.view, rank: $0.rank, rowY: $0.rowY, leadingX: $0.leadingX)
                }
            }
            for entry in column {
                if let top = row.first, top.rowY - entry.rowY > 8 {
                    appendRow()
                    row.removeAll(keepingCapacity: true)
                }
                row.append(entry)
            }
            appendRow()
        }

        let next = nextEntries.map(\.view)
        let retained = Set(next.map(ObjectIdentifier.init))
        for item in ordered where !retained.contains(ObjectIdentifier(item)) { item.nextKeyView = nil }
        ordered = next
        orderedEntries = nextEntries
        ranks = Dictionary(uniqueKeysWithValues: entries.map { (ObjectIdentifier($0.view), $0.rank) })
        for (index, item) in ordered.enumerated() {
            let following = ordered[(index + 1) % ordered.count]
            if item.nextKeyView !== following { item.nextKeyView = following }
        }
        if window.initialFirstResponder !== ordered.first { window.initialFirstResponder = ordered.first }
    }
}

private extension NSView {
    func reveal() {
        if enclosingScrollView != nil { scrollToVisible(bounds) }
    }
}

struct TabOrderRegion: NSViewRepresentable {
    enum Role: Equatable {
        case installer
        case region(Int)
        case group
        case groupItem(Int)
        case excludeScrollView
        case tabExitsTextEditor
    }

    let order: WindowTabOrder?
    let role: Role

    func makeNSView(context: Context) -> Marker {
        let view = Marker()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: Marker, context: Context) {
        if view.role == .installer, role != .installer || view.order !== order {
            view.order?.attach(to: nil)
        }
        view.order = order
        view.role = role
        if role == .installer { order?.attach(to: view.window) }
        order?.scheduleUpdate()
    }

    static func dismantleNSView(_ view: Marker, coordinator: ()) {
        if view.role == .installer { view.order?.attach(to: nil) }
    }

    final class Marker: NSView {
        weak var order: WindowTabOrder?
        var role: Role = .excludeScrollView
        override var canBecomeKeyView: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if role == .installer { order?.attach(to: window) }
            order?.scheduleUpdate()
        }
    }
}

struct FormSuggestionSelection {
    private(set) var isOpen = false
    private(set) var selectedIndex: Int?

    mutating func open() {
        isOpen = true
        selectedIndex = nil
    }

    mutating func close() {
        self = FormSuggestionSelection()
    }

    mutating func dismiss(matches: [String]) -> Bool {
        close()
        return !matches.isEmpty
    }

    func selected(in matches: [String]) -> String? {
        guard let selectedIndex, matches.indices.contains(selectedIndex) else { return nil }
        return matches[selectedIndex]
    }

    mutating func activate(matches: [String]) -> Bool {
        guard !matches.isEmpty else { return false }
        if selected(in: matches) == nil { selectedIndex = 0 }
        return true
    }

    mutating func handle(_ command: Selector, matches: [String]) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)):
            guard !matches.isEmpty else { return false }
            selectedIndex = min((selectedIndex ?? -1) + 1, matches.count - 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            guard let selectedIndex, matches.indices.contains(selectedIndex) else { return false }
            self.selectedIndex = max(selectedIndex - 1, 0)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            return dismiss(matches: matches)
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            close()
            return false
        default:
            return false
        }
    }
}

struct FormSuggestionFieldBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct FormSuggestionOverlayBounds: PreferenceKey {
    struct Value {
        var field: Anchor<CGRect>?
        var dismissalExcluded: Anchor<CGRect>?
    }

    static var defaultValue: Value { Value() }

    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.field = next.field ?? value.field
        value.dismissalExcluded = next.dismissalExcluded ?? value.dismissalExcluded
    }
}

/// An explicit keyboard target for a list entered from an AppKit field editor.
struct ListKeyboardFocus: NSViewRepresentable {
    @Binding var isFocused: Bool
    var resumesEditing = false
    var tabOrder: WindowTabOrder?
    var onTabForward: ((NSView) -> Bool)?
    let onCommand: (Selector) -> Bool

    func makeNSView(context: Context) -> Target {
        let view = Target()
        view.focusRingType = .none
        return view
    }

    func updateNSView(_ view: Target, context: Context) {
        view.focused = $isFocused
        view.resumesEditing = resumesEditing
        view.tabOrder = tabOrder
        view.onTabForward = onTabForward
        view.onCommand = onCommand
        guard isFocused, view.window?.firstResponder !== view else { return }
        DispatchQueue.main.async { [weak view] in
            guard let view, let window = view.window, window.firstResponder !== view,
                  view.focused?.wrappedValue == true else { return }
            let editor = window.firstResponder as? NSTextView
            view.originatingField = editor?.delegate as? NSTextField
            view.originatingSelection = editor?.selectedRange()
            window.makeFirstResponder(view)
        }
    }

    final class Target: NSView {
        var focused: Binding<Bool>?
        var resumesEditing = false
        weak var tabOrder: WindowTabOrder?
        var onTabForward: ((NSView) -> Bool)?
        var onCommand: ((Selector) -> Bool)?
        weak var originatingField: NSTextField?
        var originatingSelection: NSRange?

        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            focused?.wrappedValue = false
            return true
        }

        override func keyDown(with event: NSEvent) {
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
                handleUnhandledKey(event)
                return
            }
            let command: Selector
            switch event.keyCode {
            case 125: command = #selector(NSResponder.moveDown(_:))
            case 126: command = #selector(NSResponder.moveUp(_:))
            case 36, 76: command = #selector(NSResponder.insertNewline(_:))
            case 51 where !resumesEditing: command = #selector(NSResponder.deleteBackward(_:))
            case 117 where !resumesEditing: command = #selector(NSResponder.deleteForward(_:))
            case 53: command = #selector(NSResponder.cancelOperation(_:))
            case 48:
                command = event.modifierFlags.contains(.shift)
                    ? #selector(NSResponder.insertBacktab(_:)) : #selector(NSResponder.insertTab(_:))
            default:
                handleUnhandledKey(event)
                return
            }
            if onCommand?(command) == true { return }
            guard command == #selector(NSResponder.insertTab(_:)) else {
                super.keyDown(with: event)
                return
            }
            if onTabForward?(self) == true { return }
            if let originatingField, let window, originatingField.window === window {
                if tabOrder?.continueFromSuggestions(after: originatingField) != true {
                    window.selectKeyView(following: originatingField)
                }
            } else { window?.selectNextKeyView(self) }
        }

        private func handleUnhandledKey(_ event: NSEvent) {
            guard resumesEditing, event.characters?.isEmpty == false, let window, let field = originatingField,
                  field.window === window, field.isEnabled, field.isEditable else {
                super.keyDown(with: event)
                return
            }
            // Tab moves focus to the list. Continue typing in the original editor, with its selection restored.
            field.selectText(nil)
            guard let editor = field.currentEditor() as? NSTextView, window.firstResponder === editor else {
                super.keyDown(with: event)
                return
            }
            if let selection = originatingSelection {
                let length = editor.string.utf16.count
                let start = min(selection.location, length)
                editor.setSelectedRange(NSRange(location: start, length: min(selection.length, length - start)))
            }
            editor.keyDown(with: event)
        }
    }
}

struct FormSuggestionOverlay: View {
    let anchor: Anchor<CGRect>?
    var dismissalExcludedAnchor: Anchor<CGRect>? = nil
    let matches: [String]
    @Binding var selection: FormSuggestionSelection
    let element: (String) -> InterfaceLayoutElement
    let choose: (String) -> Void
    var keyboardFocus: Binding<Bool>?
    var onListCommand: ((Selector) -> Bool)?
    var tabOrder: WindowTabOrder?

    var body: some View {
        GeometryReader { geometry in
            if let anchor, !matches.isEmpty {
                let field = geometry[anchor]
                let top = field.maxY + PisaDesign.Spacing.compact
                let availableHeight = geometry.size.height - top - 2 * PisaDesign.Spacing.compact
                if field.minY >= 0, availableHeight >= PisaDesign.Metrics.regularHeight {
                    let excludedRectInList = dismissalExcludedAnchor.map { excludedAnchor in
                        let excluded = geometry[excludedAnchor]
                        return CGRect(
                            x: excluded.minX - field.minX,
                            y: excluded.minY - top,
                            width: excluded.width,
                            height: excluded.height
                        )
                    }
                    list(maxContentHeight: availableHeight)
                        .frame(width: field.width)
                        .background {
                            SuggestionClickDismissal(excludedRect: excludedRectInList) {
                                selection.close()
                                keyboardFocus?.wrappedValue = false
                            }
                        }
                        .offset(x: field.minX, y: top)
                }
            }
        }
    }

    @ViewBuilder private func list(maxContentHeight: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        let list = ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: PisaDesign.Spacing.none) {
                    ForEach(Array(matches.enumerated()), id: \.element) { index, match in
                        FormSuggestionRow(text: match, selected: index == selection.selectedIndex) { choose(match) }
                            .id(index)
                            .measuredForInterfaceTest(element(match))
                    }
                }
                .background {
                    if let tabOrder { TabOrderRegion(order: tabOrder, role: .excludeScrollView) }
                }
            }
            .frame(height: min(CGFloat(matches.count) * PisaDesign.Metrics.regularHeight,
                               PisaDesign.Metrics.editorHeight, maxContentHeight))
            .padding(PisaDesign.Spacing.compact)
            .background {
                shape.fill(Color.paper)
                    .shadow(color: Color.ink.opacity(0.12), radius: PisaDesign.Spacing.inline, y: PisaDesign.Spacing.hairline)
            }
            .overlay {
                shape.strokeBorder(PisaDesign.Colors.secondaryAction, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .onChange(of: selection.selectedIndex) { _, index in
                if let index { proxy.scrollTo(index) }
            }
        }
        .background(SlimScrollbars().allowsHitTesting(false))
        if let keyboardFocus, let onListCommand {
            list.background(ListKeyboardFocus(isFocused: keyboardFocus, resumesEditing: true,
                                               tabOrder: tabOrder, onCommand: onListCommand))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(typographicText(L("Подсказки")))
        } else {
            list
        }
    }
}

/// Observe clicks without taking them away from the input or surrounding controls.
private struct SuggestionClickDismissal: NSViewRepresentable {
    var excludedRect: CGRect? = nil
    let dismiss: () -> Void

    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) {
        view.excludedRect = excludedRect
        view.dismiss = dismiss
    }

    final class Observer: NSView {
        var excludedRect: CGRect?
        var dismiss: (() -> Void)?
        private var monitor: Any?

        // Match SwiftUI's top-down GeometryReader coordinates for excludedRect.
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let window, event.window === window else { return event }
                let point = convert(event.locationInWindow, from: nil)
                if !bounds.intersection(visibleRect).contains(point),
                   excludedRect?.contains(point) != true {
                    dismiss?()
                }
                return event
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

private struct FormSuggestionRow: View {
    let text: String
    let selected: Bool
    let choose: () -> Void
    @State private var hovered = false

    private var fill: Color {
        if selected { return Color.moss.opacity(0.14) }
        return hovered ? PisaDesign.Colors.secondaryHover : .clear
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
        Button(action: choose) {
            screenText(text)
                .lineLimit(1)
                .padding(.horizontal, PisaDesign.Spacing.inline)
                .frame(maxWidth: .infinity, minHeight: PisaDesign.Metrics.regularHeight, alignment: .leading)
                .background(fill, in: shape)
                .contentShape(shape)
        }
        .shapeAwarePlainButton()
        .focusable(false)
        .onHover { hovered = $0 }
        .screenHelp(text)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
