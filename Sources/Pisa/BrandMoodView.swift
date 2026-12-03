import SwiftUI
import AppKit

/// A small, independently timed bit of personality in the title bar.
struct BrandMoodView: View {
    private static let colors: [Color] = [
        moodColor(light: (0.22, 0.35, 0.63), dark: (0.70, 0.79, 1.00)),
        moodColor(light: (0.40, 0.29, 0.59), dark: (0.83, 0.73, 0.98)),
        moodColor(light: (0.56, 0.25, 0.37), dark: (1.00, 0.72, 0.80)),
        moodColor(light: (0.24, 0.42, 0.32), dark: (0.66, 0.87, 0.72)),
        moodColor(light: (0.51, 0.33, 0.18), dark: (0.95, 0.78, 0.61)),
        moodColor(light: (0.18, 0.40, 0.43), dark: (0.62, 0.86, 0.88)),
        moodColor(light: (0.51, 0.28, 0.22), dark: (0.98, 0.75, 0.69))
    ]

    var isTranscribing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mood: BrandMood
    @State private var colorIndex = Int.random(in: 0..<Self.colors.count)
    @State private var timerKey = UUID()

    init(isTranscribing: Bool = false) {
        self.isTranscribing = isTranscribing
        let hour = Calendar.current.component(.hour, from: Date())
        let context = BrandMoodContext.local(isTranscribing: isTranscribing, hour: hour)
        _mood = State(initialValue: BrandMoodCatalog.mood(context: context))
    }

    var body: some View {
        Button(action: advanceMood) {
            HStack(spacing: PisaDesign.Spacing.inline) {
                screenText("Pisa").textStyle(PisaDesign.Typography.detailStrong).fixedSize()
                screenText("\(mood.phrase) \(mood.emoji)")
                    .textStyle(PisaDesign.Typography.detail).foregroundStyle(Self.colors[colorIndex])
                    .lineLimit(1).truncationMode(.tail).contentTransition(.opacity)
            }
            .contentShape(Rectangle())
        }
        .shapeAwarePlainButton()
        .screenHelp("Pisa \(mood.phrase) \(mood.emoji) · Нажмите, чтобы сменить настроение")
        .accessibilityLabel(typographicText("Pisa \(mood.phrase) \(mood.emoji)"))
        .accessibilityHint(typographicText("Нажмите, чтобы сменить настроение"))
        .measuredForInterfaceTest(.brandMood)
        .onChange(of: isTranscribing) { _, active in
            if active { advanceMood() }
        }
        .task(id: timerKey) {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: UInt64.random(in: 60...120) * 1_000_000_000) } catch { return }
                setNextMood()
            }
        }
    }

    private func advanceMood() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { setNextMood() }
        timerKey = UUID()
    }

    private func setNextMood() {
        let hour = Calendar.current.component(.hour, from: Date())
        let context = BrandMoodContext.local(isTranscribing: isTranscribing, hour: hour)
        mood = BrandMoodCatalog.mood(context: context, excluding: mood)
        colorIndex = Self.nextIndex(after: colorIndex, count: Self.colors.count)
    }

    private static func nextIndex(after current: Int, count: Int) -> Int {
        let candidate = Int.random(in: 0..<(count - 1))
        return candidate >= current ? candidate + 1 : candidate
    }

    private static func moodColor(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let components = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: components.0, green: components.1, blue: components.2, alpha: 1)
        })
    }
}
