import SwiftUI
import AppKit

enum PisaDesign {
    enum Colors {
        // The light values keep the Bronegis-derived palette. Graphite uses sRGB
        // neutral samples approved for the dark appearance.
        private static let slateTintBase = NSColor(srgbRed: 0.14, green: 0.20, blue: 0.27, alpha: 1)
        private static let lightInk = NSColor(srgbRed: 0.08727, green: 0.09624, blue: 0.10585, alpha: 1)
        private static let lightMutedInk = NSColor(srgbRed: 0.29412, green: 0.31765, blue: 0.34510, alpha: 1)
        private static let lightActionInk = NSColor(srgbRed: 0.13376, green: 0.45195, blue: 0.13214, alpha: 1)
        private static let lightBrandAccent = NSColor(srgbRed: 0.26624, green: 0.72562, blue: 0.26006, alpha: 1)
        private static let lightRecording = NSColor(srgbRed: 0.74508, green: 0.13808, blue: 0.13777, alpha: 1)
        private static let lightBrandMark = NSColor(srgbRed: 0.192, green: 0.212, blue: 0.235, alpha: 1)

        static let nativeInk = adaptive(lightInk, dark: 0xEDF2F8)
        static let nativeMutedInk = adaptive(lightMutedInk, dark: 0xB1BFCE)
        static let nativeDisabledInk = adaptive(NSColor(srgbRed: 0.41569, green: 0.43922, blue: 0.47059, alpha: 1), dark: 0x9BA9B8)
        static let nativePaper = adaptive(.white, dark: 0x161B21)
        static let nativeBrandMarkInk = adaptive(lightBrandMark, dark: 0xD1DEEB)
        static let nativeBrandMarkTile = adaptive(0.965, 0.973, 0.980, dark: 0x252C33)
        static let nativeBrandMarkBorder = adaptive(0.859, 0.882, 0.910, dark: 0x3C4248)

        static let ink = Color(nsColor: nativeInk)
        static let mutedInk = Color(nsColor: nativeMutedInk)
        static let disabledInk = Color(nsColor: nativeDisabledInk)
        static let paper = Color(nsColor: nativePaper)
        static let brandMarkInk = Color(nsColor: nativeBrandMarkInk)
        static let actionInk = Color(nsColor: adaptive(lightActionInk, dark: 0x8FD694))
        static let brandAccent = Color(nsColor: adaptive(lightBrandAccent, dark: 0x72CE7A))
        static let brandAccentInk = Color(nsColor: adaptive(.white, dark: 0x132917))
        static let primaryHover = pair(0.21844, 0.65153, 0.21485, dark: 0x83DB8C)
        static let primaryPressed = pair(0.18, 0.59, 0.18, dark: 0x61BE6B)
        static let secondary = pair(0.95294, 0.96078, 0.96863, dark: 0x252C33)
        static let secondaryAction = pair(0.90, 0.92, 0.94, dark: 0x2C353D)
        static let secondaryHover = pair(0.86275, 0.89020, 0.92157, dark: 0x363F49)
        static let secondaryPressed = pair(0.81176, 0.84706, 0.88627, dark: 0x414B55)
        static let recording = Color(nsColor: adaptive(lightRecording, dark: 0xF48688))
        static let recordingInk = Color(nsColor: adaptive(.white, dark: 0x351418))
        static let recordingHover = pair(0.68, 0.11, 0.11, dark: 0xFF9A9C)
        static let recordingPressed = pair(0.60, 0.09, 0.09, dark: 0xE67479)
        static let disabledSurface = pair(0.96471, 0.97255, 0.98039, dark: 0x1C2024)
        static let sidebar = pair(0.93417, 0.94068, 0.94773, dark: 0x1D232A)
        static let selection = pair(0.85882, 0.88235, 0.90980, dark: 0x394959)
        static let segmentedSelection = Color(nsColor: adaptive(.white, dark: 0x394959))
        static let sidebarHover = Color(nsColor: adaptive(slateTintBase.withAlphaComponent(0.06), dark: 0x2C353D))
        static let separator = Color(nsColor: adaptive(slateTintBase.withAlphaComponent(0.10), dark: 0x2B3137))
        static let border = Color(nsColor: adaptive(slateTintBase.withAlphaComponent(0.12), dark: 0x3C4248))
        static let searchMatch = pair(1, 0.90, 0.50, dark: 0x62441E)
        static let searchInk = Color(nsColor: adaptive(lightInk, dark: 0xFFE1A0))
        static let codeSurface = Color(nsColor: adaptive(lightInk, dark: 0x10151B))
        static let codeInk = Color(nsColor: adaptive(.white, dark: 0xD1DEEB))

        static let positiveStatusInk = Color(nsColor: adaptive(lightActionInk, dark: 0xA4E0AD))
        static let positiveStatusSurface = Color(nsColor: adaptive(lightBrandAccent.withAlphaComponent(0.14), dark: 0x253D2D))
        static let warningStatusInk = pair(0.62, 0.36, 0.04, dark: 0xFFD180)
        static let warningStatusSurface = pair(0.96, 0.72, 0.18, alpha: 0.20, dark: 0x4B351C)
        static let errorStatusInk = Color(nsColor: adaptive(lightRecording, dark: 0xFFAFB0))
        static let errorStatusSurface = Color(nsColor: adaptive(lightRecording.withAlphaComponent(0.12), dark: 0x482731))
        static let neutralStatusInk = Color(nsColor: adaptive(lightMutedInk, dark: 0xC6D2DE))
        static let neutralBadge = Color(nsColor: adaptive(slateTintBase.withAlphaComponent(0.075), dark: 0x344456))

        static let waveformRemaining = Color(nsColor: adaptive(lightMutedInk.withAlphaComponent(0.36), dark: 0x788694))
        static let waveformLoading = Color(nsColor: adaptive(lightMutedInk.withAlphaComponent(0.28), dark: 0x8B9EB0))
        static let waveformLoadingMark = Color(nsColor: adaptive(lightActionInk.withAlphaComponent(0.57), dark: 0x8FD694))
        static let waveformLoadingSideMark = Color(nsColor: adaptive(lightActionInk.withAlphaComponent(0.40), dark: 0x788694))

        private static func pair(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, alpha: CGFloat = 1, dark: UInt32) -> Color {
            Color(nsColor: adaptive(red, green, blue, alpha: alpha, dark: dark))
        }

        private static func adaptive(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, alpha: CGFloat = 1, dark: UInt32) -> NSColor {
            adaptive(NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha), dark: dark)
        }

        private static func adaptive(_ light: NSColor, dark: UInt32) -> NSColor {
            let darkColor = NSColor(srgbRed: CGFloat((dark >> 16) & 0xFF) / 255,
                                    green: CGFloat((dark >> 8) & 0xFF) / 255,
                                    blue: CGFloat(dark & 0xFF) / 255, alpha: 1)
            return NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : light
            }
        }
    }
    enum Metrics {
        static let cornerRadius: CGFloat = 8
        static let regularHeight: CGFloat = 36
        static let smallHeight: CGFloat = 32
        static let surfaceRadius: CGFloat = 12
        static let selectionRadius: CGFloat = 10
        static let navigationRadius: CGFloat = 9
        static let navigationRowHeight: CGFloat = 18
        static let editorHeight: CGFloat = 180
        static let compactEditorHeight: CGFloat = 140
        static let labelIconWidth: CGFloat = 24
        static let elapsedWidth: CGFloat = 58
        static let elapsedHeight: CGFloat = 15
        static let progressHeight: CGFloat = 10
        static let progressValueWidth: CGFloat = 46
    }
    enum Spacing {
        static let none: CGFloat = 0
        static let hairline: CGFloat = 2
        static let compact: CGFloat = 4
        static let menuItemInset: CGFloat = 5
        static let textLine: CGFloat = 7
        static let inline: CGFloat = 8
        static let checkboxContent: CGFloat = 8
        static let related: CGFloat = 12
        static let content: CGFloat = 16
        static let section: CGFloat = 24
        static let sheetInset: CGFloat = 28
        static let page: CGFloat = 32
    }
}


extension AppAppearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var windowAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    @MainActor
    static var current: Self {
        Self(storedValue: UserDefaults.standard.string(forKey: preferenceKey))
    }

    @MainActor
    static func applyCurrent() {
        apply(current)
    }

    @MainActor
    static func apply(_ appearance: AppAppearance, updateWindow: ((NSAppearance?) -> Void)? = nil) {
        let target = appearance.windowAppearance
        if NSApp?.appearance?.name != target?.name {
            NSApp?.appearance = target
        }
        updateWindow?(target)
    }
}

private struct AppAppearanceModifier: ViewModifier {
    @AppStorage(AppAppearance.preferenceKey) private var appearance = AppAppearance.system
    let updateWindow: ((NSAppearance?) -> Void)?

    func body(content: Content) -> some View {
        content
            .onChange(of: appearance, initial: true) { _, appearance in
                AppAppearance.apply(appearance, updateWindow: updateWindow)
            }
    }
}

extension View {
    func pisaAppearance(updateWindow: ((NSAppearance?) -> Void)? = nil) -> some View {
        modifier(AppAppearanceModifier(updateWindow: updateWindow))
    }
}

extension Color {
    static let ink = PisaDesign.Colors.ink
    static let moss = PisaDesign.Colors.actionInk
    static let brandAccent = PisaDesign.Colors.brandAccent
    static let actionTint = PisaDesign.Colors.secondary
    static let recordingRed = PisaDesign.Colors.recording
    static let disabledInk = PisaDesign.Colors.disabledInk
    static let disabledTint = PisaDesign.Colors.disabledSurface
    static let paper = PisaDesign.Colors.paper
    static let sidebarTint = PisaDesign.Colors.sidebar
    static let selectionTint = PisaDesign.Colors.selection
    static let mutedInk = PisaDesign.Colors.mutedInk
}

enum ActionButtonRole { case primary, secondary, recording }
enum ActionButtonSize { case small, regular }

extension View {
    func popupCanvas() -> some View {
        foregroundStyle(Color.ink).tint(Color.brandAccent).background(Color.paper)
            .background(SlimScrollbars().allowsHitTesting(false))
            .focusEffectDisabled()
    }
    func plainSurface(radius: CGFloat = PisaDesign.Metrics.surfaceRadius) -> some View {
        background(PisaDesign.Colors.secondary, in: RoundedRectangle(cornerRadius: radius))
    }
    func plainSelection(_ selected: Bool, radius: CGFloat = PisaDesign.Metrics.selectionRadius) -> some View {
        background {
            if selected {
                RoundedRectangle(cornerRadius: radius).fill(Color.selectionTint)
                    .allowsHitTesting(false)
            }
        }
    }
    func settingsRowHighlight(_ highlighted: Bool = false) -> some View {
        modifier(SettingsRowHighlight(highlighted: highlighted))
    }
    func actionControls() -> some View { buttonStyle(ActionButtonStyle()).focusEffectDisabled() }
    func actionButton(_ role: ActionButtonRole = .secondary, size: ActionButtonSize = .regular) -> some View {
        buttonStyle(ActionButtonStyle(role: role, size: size))
            .controlKeyboardFocus()
    }
    func speakerChip() -> some View { actionButton(.secondary, size: .small) }
    func shapeAwarePlainButton<Outline: Shape>(_ shape: Outline = RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)) -> some View {
        buttonStyle(PlainControlStyle(shape: AnyShape(shape))).controlKeyboardFocus()
    }
    func controlKeyboardFocus() -> some View { modifier(ControlKeyboardFocus()) }
    func pointingHandCursor() -> some View { modifier(PointingHandCursor()) }
}

private struct SettingsRowHighlight: ViewModifier {
    let highlighted: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        let fill = highlighted ? Color.moss.opacity(0.14) : PisaDesign.Colors.secondary.opacity(hovered ? 1 : 0)
        content
            .background(fill, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

@MainActor
enum PointingHandCursorState {
    enum CursorAction: Equatable {
        case pointingHand
        case arrow
    }

    static var activeCount = 0

    static func acquire() -> CursorAction {
        activeCount += 1
        return .pointingHand
    }

    static func release(currentIsPointingHand: Bool) -> CursorAction? {
        activeCount = max(0, activeCount - 1)
        if activeCount > 0 {
            return .pointingHand
        }
        return currentIsPointingHand ? .arrow : nil
    }
}

private struct PointingHandCursor: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    @State private var isCursorActive = false

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                hovered = inside
                setCursorActive(hovered && enabled)
            }
            .onChange(of: enabled) { setCursorActive(hovered && enabled) }
            .onDisappear {
                hovered = false
                setCursorActive(false)
            }
    }

    @MainActor
    private func setCursorActive(_ shouldBeActive: Bool) {
        guard isCursorActive != shouldBeActive else { return }
        isCursorActive = shouldBeActive
        let action = shouldBeActive
            ? PointingHandCursorState.acquire()
            : PointingHandCursorState.release(currentIsPointingHand: NSCursor.current == NSCursor.pointingHand)
        switch action {
        case .pointingHand:
            NSCursor.pointingHand.set()
        case .arrow:
            NSCursor.arrow.set()
        case nil:
            break
        }
    }
}

private struct ControlFocusedKey: EnvironmentKey {
    static let defaultValue = false
}
extension EnvironmentValues {
    @Entry var showsControlKeyboardFocus = true

    var controlFocused: Bool {
        get { self[ControlFocusedKey.self] }
        set { self[ControlFocusedKey.self] = newValue }
    }
}
private struct ControlKeyboardFocus: ViewModifier {
    // Bind the control itself: macOS doesn't propagate its focus into a ButtonStyle label.
    @FocusState private var focused: Bool
    @Environment(\.showsControlKeyboardFocus) private var showsFocus
    func body(content: Content) -> some View {
        content.focused($focused)
            .environment(\.controlFocused, focused && showsFocus)
            .focusEffectDisabled()
    }
}

private struct ActionButtonStyle: ButtonStyle {
    var role: ActionButtonRole = .secondary
    var size: ActionButtonSize = .regular
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        ActionButtonContent(label: configuration.label, role: role, size: size,
                            enabled: enabled, pressed: configuration.isPressed)
    }
}

private struct ActionButtonContent<Label: View>: View {
    let label: Label
    let role: ActionButtonRole
    let size: ActionButtonSize
    let enabled: Bool
    let pressed: Bool
    @State private var hovered = false
    @Environment(\.controlFocused) private var focused
    private var background: Color {
        guard enabled else { return PisaDesign.Colors.disabledSurface }
        switch role {
        case .primary:
            return pressed ? PisaDesign.Colors.primaryPressed : (hovered || focused) ? PisaDesign.Colors.primaryHover : PisaDesign.Colors.brandAccent
        case .secondary:
            return (pressed || focused) ? PisaDesign.Colors.secondaryPressed : hovered ? PisaDesign.Colors.secondaryHover : PisaDesign.Colors.secondaryAction
        case .recording:
            return pressed ? PisaDesign.Colors.recordingPressed : (hovered || focused) ? PisaDesign.Colors.recordingHover : PisaDesign.Colors.recording
        }
    }
    private var foreground: Color {
        guard enabled else { return PisaDesign.Colors.disabledInk }
        switch role {
        case .primary: return PisaDesign.Colors.brandAccentInk
        case .secondary: return PisaDesign.Colors.ink
        case .recording: return PisaDesign.Colors.recordingInk
        }
    }
    var body: some View {
        label
            .textStyle(size == .small ? PisaDesign.Typography.smallButton : PisaDesign.Typography.button)
            .foregroundStyle(foreground)
            .padding(.horizontal, size == .small ? PisaDesign.Spacing.related : PisaDesign.Spacing.content)
            .frame(minHeight: size == .small ? PisaDesign.Metrics.smallHeight : PisaDesign.Metrics.regularHeight)
            .background(background, in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
            .focusEffectDisabled()
            .onHover { hovered = $0 }
            .pointingHandCursor()
    }
}

struct FormTextField: View {
    @Environment(\.isEnabled) private var enabled
    let title: String
    @Binding var text: String
    var compact = false
    var isFocused: Binding<Bool>?
    var accessibilityTitle: String?
    var onSubmit: (() -> Void)?
    var onCommand: ((Selector) -> Bool)?
    var caretEndRequest: UUID?

    var body: some View {
        SingleLineTextField(
            title: title,
            text: $text,
            compact: compact,
            fontStyle: compact ? PisaDesign.Typography.caption : nil,
            isFocused: isFocused,
            accessibilityTitle: accessibilityTitle,
            onSubmit: onSubmit,
            onCommand: onCommand,
            caretEndRequest: caretEndRequest
        )
        .padding(.horizontal, PisaDesign.Spacing.related)
        .frame(minHeight: compact ? PisaDesign.Metrics.smallHeight : PisaDesign.Metrics.regularHeight)
        .background(enabled ? PisaDesign.Colors.secondary : PisaDesign.Colors.disabledSurface,
                    in: RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
    }
}

/// A borderless AppKit field uses the same text inset for its cell and its
/// field editor. SwiftUI's plain field can round those baselines differently.
struct SingleLineTextField: NSViewRepresentable {
    @Environment(\.appTextScale) private var scale
    @Environment(\.isEnabled) private var enabled
    let title: String
    @Binding var text: String
    var compact = false
    var fontStyle: PisaDesign.Typography.Style? = nil
    var isFocused: Binding<Bool>?
    var accessibilityTitle: String?
    var onSubmit: (() -> Void)?
    var onCommand: ((Selector) -> Bool)?
    var caretEndRequest: UUID?

    func makeNSView(context: Context) -> NSTextField {
        let field = StationaryPlaceholderField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        let coordinator = context.coordinator
        coordinator.hostField = field
        field.onEditorAttached = { [weak coordinator] editor in
            coordinator?.configureEditor(editor)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.field = self
        coordinator.hostField = field
        if field.isEnabled != enabled { field.isEnabled = enabled }
        let font = AppTypography.singleLineField(scale: scale, compact: compact, style: fontStyle)
        if field.font != font { field.font = font }
        let textColor = enabled ? PisaDesign.Colors.nativeInk : PisaDesign.Colors.nativeDisabledInk
        if field.textColor != textColor { field.textColor = textColor }
        let placeholder = typographicText(title)
        if coordinator.appliedPlaceholder != placeholder || coordinator.appliedPlaceholderFont != font {
            // Draw the same placeholder under the transparent field editor, since
            // macOS 15 hides the standard placeholder as soon as editing starts.
            field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
                .font: font,
                .foregroundColor: NSColor.clear,
            ])
            coordinator.appliedPlaceholder = placeholder
            coordinator.appliedPlaceholderFont = font
        }
        field.needsDisplay = true
        let accessibility = typographicText(accessibilityTitle ?? title)
        if coordinator.appliedAccessibilityLabel != accessibility {
            field.setAccessibilityLabel(accessibility)
            coordinator.appliedAccessibilityLabel = accessibility
        }

        if let editor = field.currentEditor() as? NSTextView {
            coordinator.configureEditor(editor)
            if editor.string != text && !editor.hasMarkedText() && !coordinator.pendingMarkedSync {
                let oldLength = (editor.string as NSString).length
                let newLength = (text as NSString).length
                let previousSelection = editor.selectedRange()
                let wasAtEnd = previousSelection.length == 0 && previousSelection.location >= oldLength
                let insertion = wasAtEnd ? newLength : min(previousSelection.location, newLength)
                editor.string = text
                editor.setSelectedRange(NSRange(location: insertion, length: 0))
            }
            coordinator.applyCaretEndRequest(in: editor)
        } else if field.stringValue != text {
            field.stringValue = text
        }

        let requestedFocus = isFocused?.wrappedValue
        guard coordinator.requestedFocus != requestedFocus else { return }
        coordinator.requestedFocus = requestedFocus
        guard let requestedFocus else { return }
        // An initial request can arrive before SwiftUI attaches the field.
        DispatchQueue.main.async { [weak field, weak coordinator] in
            guard let field, let coordinator, coordinator.requestedFocus == requestedFocus,
                  let window = field.window else { return }
            if requestedFocus && field.isEnabled && field.currentEditor() == nil {
                field.selectText(nil)
                if let editor = field.currentEditor() as? NSTextView {
                    coordinator.configureEditor(editor)
                    coordinator.applyCaretEndRequest(in: editor)
                }
            } else if !requestedFocus, let editor = field.currentEditor(), window.firstResponder === editor {
                window.makeFirstResponder(nil)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let intrinsic = nsView.intrinsicContentSize
        return CGSize(width: proposal.width ?? intrinsic.width, height: intrinsic.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(field: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        private final class EditorTraits: NSObject {
            let inlinePredictionType: NSTextInputTraitType
            let automaticTextCompletion: Bool

            init(inlinePredictionType: NSTextInputTraitType, automaticTextCompletion: Bool) {
                self.inlinePredictionType = inlinePredictionType
                self.automaticTextCompletion = automaticTextCompletion
            }
        }

        private static let baselineEditorTraits = NSMapTable<NSTextView, EditorTraits>.weakToStrongObjects()

        var field: SingleLineTextField
        weak var hostField: NSTextField?
        var requestedFocus: Bool?
        var appliedPlaceholder: String?
        var appliedPlaceholderFont: NSFont?
        var appliedAccessibilityLabel: String?
        var pendingMarkedSync = false
        private var appliedCaretEndRequest: UUID?
        private weak var configuredEditor: NSTextView?

        init(field: SingleLineTextField) {
            self.field = field
            appliedCaretEndRequest = field.caretEndRequest
        }

        deinit {
            if Thread.isMainThread { restoreConfiguredEditor(from: hostField) }
        }

        func configureEditor(_ editor: NSTextView) {
            if Self.baselineEditorTraits.object(forKey: editor) == nil {
                Self.baselineEditorTraits.setObject(
                    EditorTraits(
                        inlinePredictionType: editor.inlinePredictionType,
                        automaticTextCompletion: editor.isAutomaticTextCompletionEnabled
                    ),
                    forKey: editor
                )
            }
            configuredEditor = editor
            if editor.inlinePredictionType != .no { editor.inlinePredictionType = .no }
            if editor.isAutomaticTextCompletionEnabled { editor.isAutomaticTextCompletionEnabled = false }
        }

        func restoreConfiguredEditor(from textField: NSTextField?) {
            guard let editor = configuredEditor else { return }
            configuredEditor = nil
            let activeDelegate = editor.delegate
            guard activeDelegate == nil || activeDelegate === (textField ?? hostField) || !((activeDelegate as AnyObject?) is StationaryPlaceholderField) else {
                return
            }
            guard let baseline = Self.baselineEditorTraits.object(forKey: editor) else { return }
            if editor.inlinePredictionType != baseline.inlinePredictionType {
                editor.inlinePredictionType = baseline.inlinePredictionType
            }
            if editor.isAutomaticTextCompletionEnabled != baseline.automaticTextCompletion {
                editor.isAutomaticTextCompletionEnabled = baseline.automaticTextCompletion
            }
        }

        func applyCaretEndRequest(in editor: NSTextView) {
            guard let request = field.caretEndRequest, request != appliedCaretEndRequest, !editor.hasMarkedText() else { return }
            let end = NSRange(location: editor.string.utf16.count, length: 0)
            editor.setSelectedRange(end)
            editor.scrollRangeToVisible(end)
            appliedCaretEndRequest = request
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            let textField = notification.object as? NSTextField
            textField?.needsDisplay = true
            if let editor = (notification.userInfo?["NSFieldEditor"] as? NSTextView) ?? (textField?.currentEditor() as? NSTextView) {
                configureEditor(editor)
            }
            reportFocus(true)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            let textField = notification.object as? NSTextField
            let editor = (notification.userInfo?["NSFieldEditor"] as? NSTextView) ?? (textField?.currentEditor() as? NSTextView)
            textField?.needsDisplay = true
            pendingMarkedSync = false
            if let editor, !editor.hasMarkedText(), field.text != editor.string {
                field.text = editor.string
            }
            restoreConfiguredEditor(from: textField)
            reportFocus(false)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let editor = notification.userInfo?["NSFieldEditor"] as? NSTextView else { return }
            let textField = notification.object as? NSTextField
            textField?.needsDisplay = true
            reportFocus(true)
            if editor.hasMarkedText() {
                pendingMarkedSync = true
                DispatchQueue.main.async { [weak self, weak editor, weak textField] in
                    guard let self, let editor, self.pendingMarkedSync, !editor.hasMarkedText() else { return }
                    self.pendingMarkedSync = false
                    textField?.needsDisplay = true
                    if self.field.text != editor.string { self.field.text = editor.string }
                }
                return
            }
            pendingMarkedSync = false
            if field.text != editor.string { field.text = editor.string }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            if field.onCommand?(command) == true { return true }
            guard command == #selector(NSResponder.insertNewline(_:)), let submit = field.onSubmit else { return false }
            submit()
            return true
        }

        private func reportFocus(_ focused: Bool) {
            guard let binding = field.isFocused else { return }
            requestedFocus = focused
            if binding.wrappedValue != focused { binding.wrappedValue = focused }
        }
    }
}

private final class StationaryPlaceholderField: NSTextField {
    var onEditorAttached: ((NSTextView) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, let editor = currentEditor() as? NSTextView {
            onEditorAttached?(editor)
        }
        return accepted
    }

    override func selectText(_ sender: Any?) {
        super.selectText(sender)
        if let editor = currentEditor() as? NSTextView {
            onEditorAttached?(editor)
        }
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if let editor = currentEditor() as? NSTextView {
            onEditorAttached?(editor)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard (currentEditor()?.string ?? stringValue).isEmpty,
              let placeholder = placeholderAttributedString?.string,
              let font, let cell else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: PisaDesign.Colors.nativeMutedInk,
            .paragraphStyle: style,
        ]
        let content = cell.titleRect(forBounds: bounds)
        let height = (placeholder as NSString).size(withAttributes: attributes).height
        let rect = NSRect(x: content.minX, y: content.midY - height / 2,
                          width: content.width, height: height)
        (placeholder as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                       attributes: attributes)
    }
}

struct AccentIconStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? Color.moss : Color.disabledInk)
            .modifier(ControlFocusFill())
            .brightness(enabled && configuration.isPressed ? -0.05 : 0)
            .focusEffectDisabled()
            .pointingHandCursor()
    }
}

private struct PlainControlStyle: ButtonStyle {
    var shape: AnyShape = AnyShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(ControlFocusFill(shape: shape))
            .brightness(configuration.isPressed ? -0.05 : 0)
            .focusEffectDisabled()
            .pointingHandCursor()
    }
}

private struct ControlFocusFill: ViewModifier {
    var shape: AnyShape = AnyShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
    @Environment(\.controlFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        content.overlay {
            if focused && enabled {
                shape
                    .fill(Color.moss.opacity(0.12))
                    .allowsHitTesting(false)
            }
        }
    }
}
