import Foundation

struct TranscriptPlaybackSync: Equatable {
    struct Segment: Equatable {
        let id: UUID
        let range: ClosedRange<TimeInterval>
        let speaker: String

        var isLocalSpeaker: Bool { speaker == "Я" }
    }

    struct SpeakerInterval {
        let range: ClosedRange<Double>
        let isLocalSpeaker: Bool
    }

    struct Projection {
        var speakerIntervals: [SpeakerInterval] = []
        var searchPositions: [Double] = []
    }

    private let segments: [Segment]
    private let maximumEnds: [TimeInterval]

    var isEmpty: Bool { segments.isEmpty }

    init(_ transcript: [TranscriptSegment]) {
        let sorted = transcript.compactMap { segment -> Segment? in
            guard segment.start.isFinite, segment.end.isFinite,
                  segment.end > segment.start, segment.end > 0 else { return nil }
            return Segment(id: segment.id, range: segment.start...segment.end, speaker: segment.speaker)
        }.sorted { $0.range.lowerBound < $1.range.lowerBound }
        segments = sorted
        var maximumEnd = 0.0
        maximumEnds = sorted.map { segment in
            maximumEnd = max(maximumEnd, segment.range.upperBound)
            return maximumEnd
        }
    }

    func activeSegmentID(at time: TimeInterval) -> UUID? {
        activeSegment(at: time)?.id
    }

    func activeSegment(at time: TimeInterval) -> Segment? {
        guard time.isFinite, time >= 0 else { return nil }
        var lower = 0
        var upper = segments.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if segments[middle].range.lowerBound <= time { lower = middle + 1 }
            else { upper = middle }
        }
        // Favor the most recently started turn. A longer turn may still be
        // active after a shorter overlapping turn has ended.
        var index = lower - 1
        while index >= 0 && maximumEnds[index] >= time {
            let segment = segments[index]
            if segment.range.upperBound >= time { return segment }
            index -= 1
        }
        return nil
    }

    func projection(duration: TimeInterval, matchingIDs: Set<UUID>) -> Projection {
        guard duration.isFinite, duration > 0 else { return Projection() }
        var result = Projection()
        for segment in segments {
            guard segment.range.lowerBound <= duration else { break }
            let start = max(0, segment.range.lowerBound) / duration
            let end = min(duration, segment.range.upperBound) / duration
            if start < end {
                result.speakerIntervals.append(SpeakerInterval(range: start...end, isLocalSpeaker: segment.isLocalSpeaker))
            }
            if matchingIDs.contains(segment.id) {
                result.searchPositions.append(start)
            }
        }
        return result
    }
}
