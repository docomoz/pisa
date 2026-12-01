import Foundation

struct SegmentAudioRange {
    let start: TimeInterval
    let end: TimeInterval
    var duration: TimeInterval { end - start }

    private init(lowerBound: TimeInterval, upperBound: TimeInterval) {
        start = lowerBound
        end = upperBound
    }

    static func paddedTurnBounds(start: TimeInterval, end: TimeInterval, offset: TimeInterval,
                                 previousTurnEnd: TimeInterval?, nextTurnStart: TimeInterval?,
                                 maxPadding: TimeInterval = 0.25, maxDuration: TimeInterval = 29.8) -> SegmentAudioRange? {
        guard start.isFinite, end.isFinite, offset.isFinite, end > start,
              maxPadding.isFinite, maxPadding >= 0, maxDuration.isFinite, maxDuration > 0,
              end - start <= maxDuration, end - start <= 30 else { return nil }
        let leftGap = previousTurnEnd.map { start - $0 } ?? (maxPadding * 2)
        let rightGap = nextTurnStart.map { $0 - end } ?? (maxPadding * 2)
        var leftPad = min(maxPadding, max(0, leftGap / 2))
        var rightPad = min(maxPadding, max(0, rightGap / 2))
        let spare = max(0, maxDuration - (end - start))
        let padding = leftPad + rightPad
        if padding > spare, padding > 0 {
            let scale = spare / padding
            leftPad *= scale
            rightPad *= scale
        }
        let lower = max(0, start - offset - leftPad)
        let upper = end - offset + rightPad
        guard lower.isFinite, upper.isFinite, upper > lower else { return nil }
        return SegmentAudioRange(lowerBound: lower, upperBound: upper)
    }

    init?(start: TimeInterval, end: TimeInterval, offset: TimeInterval, duration: TimeInterval) {
        guard start.isFinite, end.isFinite, offset.isFinite, duration.isFinite,
              duration > 0, end > start else { return nil }
        let lower = max(0, start - offset)
        let upper = min(duration, end - offset)
        guard lower.isFinite, upper.isFinite, upper > lower else { return nil }
        self.start = lower
        self.end = upper
    }
}
