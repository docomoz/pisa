import SwiftUI

struct SectionHeading: View {
    enum Style {
        case section, dialog, window, page, feature, settingsSection, settingsPanel
        var textStyle: PisaDesign.Typography.Style {
            switch self {
            case .section: return PisaDesign.Typography.sectionTitle
            case .dialog: return PisaDesign.Typography.dialogTitle
            case .window: return PisaDesign.Typography.windowTitle
            case .page: return PisaDesign.Typography.pageTitle
            case .feature: return PisaDesign.Typography.footnoteMedium
            case .settingsSection: return PisaDesign.Typography.bodyStrong
            case .settingsPanel: return PisaDesign.Typography.dialogTitle
            }
        }
        var subtitleStyle: PisaDesign.Typography.Style {
            switch self {
            case .feature: return PisaDesign.Typography.micro
            case .settingsSection, .settingsPanel: return PisaDesign.Typography.caption
            default: return PisaDesign.Typography.body
            }
        }
        var spacing: CGFloat {
            switch self {
            case .feature: return PisaDesign.Spacing.textLine
            case .settingsSection: return PisaDesign.Spacing.compact
            default: return PisaDesign.Spacing.inline
            }
        }
    }
    let title: String
    var subtitle: String?
    var style: Style
    init(_ title: String, subtitle: String? = nil, style: Style = .section) {
        self.title = title; self.subtitle = subtitle; self.style = style
    }
    var body: some View {
        VStack(alignment: .leading, spacing: style.spacing) {
            screenText(title).textStyle(style.textStyle)
            if let subtitle {
                SupportingText(subtitle, style: style.subtitleStyle)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
}

struct SupportingText: View {
    let text: String
    let style: PisaDesign.Typography.Style
    init(_ text: String, style: PisaDesign.Typography.Style = PisaDesign.Typography.body) {
        self.text = text; self.style = style
    }
    var body: some View {
        screenText(text).textStyle(style).foregroundStyle(Color.mutedInk)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ConfirmationSheet: View {
    let title: String
    let message: String
    let actionTitle: String
    var role: ButtonRole? = nil
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var cancelFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.section) {
            SectionHeading(title, subtitle: message, style: .dialog)
            HStack(spacing: PisaDesign.Spacing.related) {
                screenButton("Отмена", role: .cancel) { dismiss() }
                    .actionButton().focused($cancelFocused)
                    .keyboardShortcut(.cancelAction)
                    .onKeyPress(.return) { dismiss(); return .handled }
                Spacer(minLength: PisaDesign.Spacing.none)
                screenButton(actionTitle, role: role) {
                    dismiss()
                    confirm()
                }.actionButton(role == .destructive ? .recording : .primary)
            }
        }.dialogContent().frame(width: 480)
            .defaultFocus($cancelFocused, true)
    }
}

struct FormSection<Content: View>: View {
    let title: String
    let subtitle: String?
    let headingStyle: SectionHeading.Style
    let content: Content
    init(_ title: String, subtitle: String? = nil, headingStyle: SectionHeading.Style = .section, @ViewBuilder content: () -> Content) {
        self.title = title; self.subtitle = subtitle; self.headingStyle = headingStyle; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: subtitle == nil ? PisaDesign.Spacing.related : PisaDesign.Spacing.content) {
            SectionHeading(title, subtitle: subtitle, style: headingStyle)
            VStack(alignment: .leading, spacing: PisaDesign.Spacing.related) { content }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SearchField: View {
    let title: String
    @Binding var text: String
    var compact = false
    var surface: Color? = nil
    var fontStyle: PisaDesign.Typography.Style? = nil
    var isFocused: Binding<Bool>? = nil
    var onSubmit: (() -> Void)? = nil
    var onCommand: ((Selector) -> Bool)? = nil
    var onClear: (() -> Void)? = nil

    private var resolvedStyle: PisaDesign.Typography.Style {
        fontStyle ?? (compact ? PisaDesign.Typography.footnote : PisaDesign.Typography.body)
    }

    var body: some View {
        HStack(spacing: PisaDesign.Spacing.inline) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.mutedInk)
            SingleLineTextField(
                title: title,
                text: $text,
                compact: compact,
                fontStyle: fontStyle,
                isFocused: isFocused,
                onSubmit: onSubmit,
                onCommand: onCommand
            )
            if !text.isEmpty {
                Button {
                    text = ""
                    onClear?()
                } label: { Image(systemName: "xmark.circle.fill") }
                    .shapeAwarePlainButton(Circle()).screenHelp("Очистить поиск")
            }
        }.textStyle(resolvedStyle)
            .padding(.horizontal, PisaDesign.Spacing.related)
            .padding(.vertical, compact ? (surface == nil ? PisaDesign.Spacing.related : PisaDesign.Spacing.none) : PisaDesign.Spacing.none)
            .frame(minHeight: compact ? (surface == nil ? nil : PisaDesign.Metrics.smallHeight) : PisaDesign.Metrics.regularHeight)
            .background(surface ?? (compact ? PisaDesign.Colors.paper : PisaDesign.Colors.secondary),
                        in: RoundedRectangle(cornerRadius: compact && surface == nil ? PisaDesign.Metrics.surfaceRadius : PisaDesign.Metrics.cornerRadius))
    }
}

struct FormTextEditor: View {
    @Binding var text: String
    var outlined = false
    var height: CGFloat = PisaDesign.Metrics.editorHeight
    var body: some View {
        TextEditor(text: $text).textStyle(PisaDesign.Typography.body)
            .scrollContentBackground(.hidden)
            .frame(height: height)
            .padding(PisaDesign.Spacing.related)
            .plainSurface(radius: PisaDesign.Metrics.cornerRadius)
            .overlay {
                if outlined {
                    RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                        .strokeBorder(Color.mutedInk.opacity(0.25), lineWidth: 1).allowsHitTesting(false)
                }
            }
    }
}

struct AlignedIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: PisaDesign.Spacing.inline) {
            configuration.icon.frame(width: PisaDesign.Metrics.labelIconWidth, alignment: .leading)
            configuration.title
        }
    }
}

struct FlowLayout: Layout {
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxUsedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            let width = maxWidth.isFinite ? min(size.width, maxWidth) : size.width
            if x > 0 && x + horizontalSpacing + width > maxWidth + 0.5 {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            if x > 0 { x += horizontalSpacing }
            x += width
            rowHeight = max(rowHeight, size.height)
            maxUsedWidth = max(maxUsedWidth, x)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : maxUsedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            let width = min(size.width, bounds.width)
            if x > bounds.minX && x + horizontalSpacing + width > bounds.maxX + 0.5 {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            if x > bounds.minX { x += horizontalSpacing }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: width, height: size.height))
            x += width
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct Eyebrow: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        screenText(title).textStyle(PisaDesign.Typography.overline)
            .foregroundStyle(Color.mutedInk)
    }
}

struct AudioPlayIndicator: View {
    let isPlaying: Bool
    var size: CGFloat = 30
    var isEnabled = true

    var body: some View {
        Image(systemName: isPlaying ? "stop.fill" : "play.fill")
            .font(PisaDesign.Typography.Icon.small)
            .foregroundStyle(!isEnabled ? Color.disabledInk : (isPlaying ? Color.paper : Color.moss))
            .frame(width: size, height: size)
            .background(
                !isEnabled ? PisaDesign.Colors.disabledSurface : (isPlaying ? Color.moss : Color.moss.opacity(0.12)),
                in: Circle()
            )
    }
}

struct AudioPlayButton: View {
    let isPlaying: Bool
    var size: CGFloat = 30
    let help: String
    let accessibility: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            AudioPlayIndicator(isPlaying: isPlaying, size: size, isEnabled: isEnabled)
                .contentShape(Circle())
        }
        .shapeAwarePlainButton(Circle())
        .screenHelp(help)
        .accessibilityLabel(typographicText(accessibility))
    }
}

private struct ScrollEdgeFadeEdges: Equatable {
    var top = false
    var bottom = false
}

struct ScrollEdgeFade<TopModifier: ViewModifier, BottomModifier: ViewModifier>: ViewModifier {
    let color: Color
    let topModifier: TopModifier
    let bottomModifier: BottomModifier
    @State private var edges = ScrollEdgeFadeEdges()

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: ScrollEdgeFadeEdges.self) { geometry in
                let offsetY = geometry.contentOffset.y
                let contentHeight = geometry.contentSize.height
                let containerHeight = geometry.containerSize.height
                let topInset = geometry.contentInsets.top
                let bottomInset = geometry.contentInsets.bottom
                return ScrollEdgeFadeEdges(
                    top: offsetY + topInset > 1,
                    bottom: contentHeight > containerHeight + 1
                        && offsetY + containerHeight - bottomInset < contentHeight - 1
                )
            } action: { _, updated in
                if edges != updated { edges = updated }
            }
            .overlay {
                VStack(spacing: PisaDesign.Spacing.none) {
                    if edges.top {
                        LinearGradient(colors: [color, color.opacity(0)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: PisaDesign.Spacing.related)
                            .modifier(topModifier)
                    }
                    Spacer(minLength: PisaDesign.Spacing.none)
                    if edges.bottom {
                        LinearGradient(colors: [color.opacity(0), color],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: PisaDesign.Spacing.related)
                            .modifier(bottomModifier)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

extension View {
    func scrollEdgeFade(_ color: Color) -> some View {
        modifier(ScrollEdgeFade(color: color, topModifier: EmptyModifier(), bottomModifier: EmptyModifier()))
    }

    func scrollEdgeFade<TopModifier: ViewModifier, BottomModifier: ViewModifier>(
        _ color: Color,
        topModifier: TopModifier,
        bottomModifier: BottomModifier
    ) -> some View {
        modifier(ScrollEdgeFade(color: color, topModifier: topModifier, bottomModifier: bottomModifier))
    }

    func dialogContent() -> some View {
        textStyle(PisaDesign.Typography.body).controlSize(.large).actionControls()
            .padding(PisaDesign.Spacing.sheetInset).popupCanvas()
    }
}
