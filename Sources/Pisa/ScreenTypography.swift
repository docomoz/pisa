import SwiftUI

/// All human-readable presentation goes through the same nonbreaking-spacing rules.
/// Editable values, persisted transcripts and copyable code/paths stay verbatim.
func screenText(_ value: String) -> Text { Text(typographicText(value)) }
func screenText(_ value: String, highlighting query: String) -> Text {
    screenText(verbatim: typographicText(value),
               highlighting: typographicText(query.trimmingCharacters(in: .whitespacesAndNewlines)))
}
func screenText(verbatim value: String, highlighting query: String) -> Text {
    guard !query.isEmpty else { return screenText(verbatim: value) }
    var attributed = AttributedString(value)
    for match in transcriptSearchRanges(in: value, query: query) {
        guard let stringRange = Range(match, in: value),
              let range = Range(stringRange, in: attributed) else { continue }
        attributed.applySearchHighlight(to: range)
    }
    return Text(attributed)
}
func screenText(searchMatch value: String) -> Text {
    var attributed = AttributedString(typographicText(value))
    attributed.applySearchHighlight(to: attributed.startIndex..<attributed.endIndex)
    return Text(attributed)
}

private extension AttributedString {
    mutating func applySearchHighlight(to range: Range<Index>) {
        self[range].backgroundColor = PisaDesign.Colors.searchMatch
        self[range].foregroundColor = PisaDesign.Colors.searchInk
    }
}

func screenText(verbatim value: String) -> Text { Text(verbatim: value) }
func screenText(_ date: Date, style: Text.DateStyle) -> Text { Text(date, style: style) }
func screenButton(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> Button<Text> {
    Button(role: role, action: action) { screenText(title) }
}
func screenLabel(_ title: String, systemImage: String) -> Label<Text, Image> {
    Label { screenText(title) } icon: { Image(systemName: systemImage) }
}
func screenToggle(_ title: String, isOn: Binding<Bool>, alignment: VerticalAlignment = .center) -> some View {
    FocusFillToggle(title: title, isOn: isOn, alignment: alignment)
}

private struct FocusFillToggle: View {
    let title: String
    @Binding var isOn: Bool
    let alignment: VerticalAlignment
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.showsControlKeyboardFocus) private var showsFocus
    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(alignment: alignment, spacing: PisaDesign.Spacing.inline) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(isOn ? Color.brandAccent : Color.paper)
                    .overlay {
                        if isOn {
                            Image(systemName: "checkmark")
                                .font(PisaDesign.Typography.Icon.checkmark)
                                .foregroundStyle(PisaDesign.Colors.brandAccentInk)
                        } else {
                            // This is the checkbox boundary, independent of keyboard focus.
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(Color.mutedInk.opacity(0.65), lineWidth: 1.5)
                        }
                    }
                    .frame(width: 18, height: 18)
                    .opacity(enabled ? 1 : 0.45)
                screenText(title)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(enabled ? Color.ink : Color.disabledInk)
            }
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .padding(.vertical, PisaDesign.Spacing.compact)
            .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius))
        }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .focused($focused)
            .background {
                if focused && enabled && showsFocus {
                    RoundedRectangle(cornerRadius: PisaDesign.Metrics.cornerRadius)
                        .fill(Color.moss.opacity(0.12)).allowsHitTesting(false)
                }
            }
            .focusEffectDisabled()
            .accessibilityRepresentation {
                Toggle(isOn: $isOn) { screenText(title) }.toggleStyle(.checkbox)
            }
            .padding(.horizontal, -PisaDesign.Spacing.inline)
            .padding(.vertical, -PisaDesign.Spacing.compact)
    }
}
extension View {
    func screenHelp(_ value: String) -> some View {
        let text = typographicText(value)
#if PISA_TESTS
        return help(text).recordScreenHelpForInterfaceTest(text)
#else
        return help(text)
#endif
    }
}
