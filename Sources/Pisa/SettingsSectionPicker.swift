import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general = "Основные"
    case recording = "Запись"
    case exportAndMCP = "Экспорт и MCP"
    case storage = "Хранилище"
    case people = "Люди"
    case dictionary = "Словарь"

    static let systemSections: [SettingsSection] = [.general, .recording, .exportAndMCP, .storage]
    static let referenceSections: [SettingsSection] = [.people, .dictionary]

    var id: String { rawValue }

    var sidebarTitle: String { rawValue }

    var panelTitle: String {
        switch self {
        case .general: return "Основные"
        case .recording: return "Запись и расшифровка"
        case .exportAndMCP: return "Экспорт и MCP"
        case .storage: return "Модели и хранилище"
        case .people: return "Люди"
        case .dictionary: return "Словарь распознавания"
        }
    }

    var iconName: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .recording: return "mic"
        case .exportAndMCP: return "link"
        case .storage: return "internaldrive"
        case .people: return "person.wave.2"
        case .dictionary: return "character.book.closed"
        }
    }

    var isListSection: Bool {
        self == .people || self == .dictionary
    }

    init(sectionName: String) {
        switch sectionName {
        case "Основные", "Обновления":
            self = .general
        case "Запись":
            self = .recording
        case "Экспорт и MCP", "Экспорт", "MCP":
            self = .exportAndMCP
        case "Хранилище", "Модель":
            self = .storage
        case "Люди", "Голоса":
            self = .people
        case "Словарь":
            self = .dictionary
        default:
            self = .general
        }
    }
}

struct SettingsSectionPicker: View {
    @Binding var selection: SettingsSection
    var counts: [SettingsSection: Int] = [:]
    @FocusState private var focused: SettingsSection?

    private let sections = SettingsSection.allCases

    var body: some View {
        VStack(alignment: .leading, spacing: PisaDesign.Spacing.hairline) {
            ForEach(SettingsSection.systemSections) { item in
                row(for: item)
            }
            Rectangle()
                .fill(PisaDesign.Colors.separator)
                .frame(height: 1)
                .padding(.vertical, PisaDesign.Spacing.inline)
                .padding(.horizontal, PisaDesign.Spacing.inline)
                .accessibilityHidden(true)
            ForEach(SettingsSection.referenceSections) { item in
                row(for: item)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Раздел настроек")
    }

    private func row(for item: SettingsSection) -> some View {
        SettingsSidebarRow(
            item: item,
            isSelected: selection == item,
            count: counts[item].flatMap { $0 > 0 ? $0 : nil },
            onSelect: { selection = item },
            onMove: { direction in
                guard direction == .up || direction == .down,
                      let index = sections.firstIndex(of: item) else { return }
                let next = min(sections.count - 1, max(0, index + (direction == .down ? 1 : -1)))
                selection = sections[next]
                focused = sections[next]
            },
            focused: $focused
        )
    }
}

private struct SettingsSidebarRow: View {
    let item: SettingsSection
    let isSelected: Bool
    let count: Int?
    let onSelect: () -> Void
    let onMove: (MoveCommandDirection) -> Void
    var focused: FocusState<SettingsSection?>.Binding
    @State private var hovered = false

    var body: some View {
        let labelView = ZStack(alignment: .leading) {
            screenText(item.sidebarTitle)
                .textStyle(PisaDesign.Typography.captionMedium)
                .opacity(isSelected ? 0 : 1)
                .accessibilityHidden(isSelected)
            screenText(item.sidebarTitle)
                .textStyle(PisaDesign.Typography.captionStrong)
                .opacity(isSelected ? 1 : 0)
                .accessibilityHidden(!isSelected)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)

        return Button(action: onSelect) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                Image(systemName: item.iconName)
                    .font(PisaDesign.Typography.Icon.regular)
                    .foregroundStyle(isSelected ? Color.ink : Color.mutedInk)
                    .frame(width: 18, height: PisaDesign.Metrics.navigationRowHeight)
                    .accessibilityHidden(true)
#if !PISA_CONTROLS_PROBE
                labelView.measuredForInterfaceTest(.settingsTabLabel(item.rawValue))
#else
                labelView
#endif
                Spacer(minLength: PisaDesign.Spacing.inline)
                if let count {
                    let badge = screenText("\(count)")
                        .textStyle(PisaDesign.Typography.footnote)
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.ink : Color.mutedInk)
                        .fixedSize()
#if !PISA_CONTROLS_PROBE
                    badge.measuredForInterfaceTest(.settingsTabCount(item.rawValue))
#else
                    badge
#endif
                }
            }
            .foregroundStyle(Color.ink)
            .padding(.horizontal, PisaDesign.Spacing.inline)
            .padding(.vertical, PisaDesign.Spacing.compact)
            .frame(maxWidth: .infinity, minHeight: PisaDesign.Metrics.smallHeight, alignment: .leading)
            .background {
                if !isSelected && hovered {
                    RoundedRectangle(cornerRadius: PisaDesign.Metrics.navigationRadius)
                        .fill(PisaDesign.Colors.sidebarHover)
                        .allowsHitTesting(false)
                }
            }
            .plainSelection(isSelected, radius: PisaDesign.Metrics.navigationRadius)
            .contentShape(RoundedRectangle(cornerRadius: PisaDesign.Metrics.navigationRadius))
        }
#if !PISA_CONTROLS_PROBE
        .measuredForInterfaceTest(.settingsTab(item.rawValue))
#endif
        .shapeAwarePlainButton(RoundedRectangle(cornerRadius: PisaDesign.Metrics.navigationRadius))
        .focused(focused, equals: item)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onMoveCommand(perform: onMove)
    }
}
