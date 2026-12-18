import Foundation

struct SpeakerTalkTime {
    let speaker: String
    let seconds: Double
    let segmentCount: Int
    let share: Double

    var durationLabel: String {
        let target = PisaL10n.currentLanguage
        let secUnit = target == .english ? "s" : "с"
        let minUnit = target == .english ? "min" : "мин"
        let hourUnit = target == .english ? "hr" : "ч"
        guard seconds < Double(Int.max) else { return "—" }
        let wholeSeconds = Int(seconds)
        if wholeSeconds < 60 { return "\(wholeSeconds)\u{00A0}\(secUnit)" }
        let minutes = wholeSeconds / 60
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 { return "\(minutes)\u{00A0}\(minUnit)" }
        if remainder == 0 { return "\(hours)\u{00A0}\(hourUnit)" }
        return "\(hours)\u{00A0}\(hourUnit)\u{00A0}\(remainder)\u{00A0}\(minUnit)"
    }

    var percentageLabel: String { "\(Int((share * 100).rounded()))%" }

    static func calculate(in segments: [TranscriptSegment], preferredOrder: [String]? = nil) -> [Self] {
        var totals: [String: (seconds: Double, count: Int)] = [:]
        var totalSeconds = 0.0
        for segment in segments where segment.speaker != TranscriptSegment.unidentifiedSpeaker {
            let interval = segment.end - segment.start
            let seconds = interval.isFinite ? max(0, interval) : 0
            totals[segment.speaker, default: (0, 0)].seconds += seconds
            totals[segment.speaker, default: (0, 0)].count += 1
            totalSeconds += seconds
        }

        let order = Dictionary((preferredOrder ?? []).enumerated().map { ($0.element, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
        let locale = PisaL10n.currentLocale
        return totals.map { speaker, total in
            Self(speaker: speaker, seconds: total.seconds, segmentCount: total.count,
                 share: totalSeconds > 0 && totalSeconds.isFinite ? total.seconds / totalSeconds : 0)
        }.sorted { lhs, rhs in
            let leftRank = order[lhs.speaker] ?? Int.max
            let rightRank = order[rhs.speaker] ?? Int.max
            if leftRank != rightRank { return leftRank < rightRank }
            if lhs.seconds != rhs.seconds { return lhs.seconds > rhs.seconds }
            let comparison = lhs.speaker.compare(rhs.speaker, locale: locale)
            if comparison == .orderedSame { return lhs.speaker < rhs.speaker }
            return comparison == .orderedAscending
        }
    }

    static func filter(_ segments: [TranscriptSegment], selectedSpeaker: String?,
                       matching matches: (TranscriptSegment) -> Bool = { _ in true }) -> [TranscriptSegment] {
        segments.filter { (selectedSpeaker == nil || $0.speaker == selectedSpeaker) && matches($0) }
    }
}
