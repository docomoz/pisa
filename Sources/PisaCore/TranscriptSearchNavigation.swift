import Foundation

/// Search stops are transcript turns, even when a turn contains several occurrences.
public struct TranscriptSearchNavigation: Sendable {
    public struct Snippet: Sendable {
        public let text: String
        public let segmentCount: Int
        public let occurrenceCount: Int
    }

    public let segmentIDs: [UUID]
    public var count: Int { segmentIDs.count }

    public init(segments: [TranscriptSegment], query: String) {
        let query = typographicText(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !query.isEmpty else {
            segmentIDs = []
            return
        }
        segmentIDs = segments.compactMap { segment in
            let matches = !transcriptSearchRanges(in: typographicText(segment.displayText), query: query).isEmpty
                || !transcriptSearchRanges(in: typographicText(segment.speaker), query: query).isEmpty
            return matches ? segment.id : nil
        }
    }

    public func nextIndex(after index: Int?) -> Int? {
        guard count > 0 else { return nil }
        guard let index, segmentIDs.indices.contains(index), index < count - 1 else { return 0 }
        return index + 1
    }

    public func previousIndex(before index: Int?) -> Int? {
        guard count > 0 else { return nil }
        guard let index, segmentIDs.indices.contains(index), index > 0 else { return count - 1 }
        return index - 1
    }

    public static func snippet(in segments: [TranscriptSegment], query: String) -> Snippet? {
        let query = typographicText(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !query.isEmpty else { return nil }
        var firstExcerpt: String?
        var segmentCount = 0
        var occurrenceCount = 0

        for segment in segments {
            let displayText = typographicText(segment.displayText)
            let textRanges = transcriptSearchRanges(in: displayText, query: query)
            let speakerText = typographicText(segment.speaker)
            let speakerRanges = transcriptSearchRanges(in: speakerText, query: query)
            guard !textRanges.isEmpty || !speakerRanges.isEmpty else { continue }
            segmentCount += 1
            occurrenceCount += textRanges.count + speakerRanges.count
            if firstExcerpt == nil {
                if let first = textRanges.first {
                    firstExcerpt = excerpt(from: displayText, around: first)
                        .split(whereSeparator: \.isNewline).joined(separator: " ")
                } else {
                    let trimmedDisplay = displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let combined = (trimmedDisplay.isEmpty ? speakerText : "\(speakerText): \(displayText)")
                        .split(whereSeparator: \.isNewline).joined(separator: " ")
                    let matchRange = transcriptSearchRanges(in: combined, query: query).first
                        ?? NSRange(location: 0, length: 0)
                    firstExcerpt = excerpt(from: combined, around: matchRange)
                }
            }
        }

        guard let firstExcerpt else { return nil }
        return Snippet(text: firstExcerpt, segmentCount: segmentCount, occurrenceCount: occurrenceCount)
    }

    private static func excerpt(from text: String, around match: NSRange) -> String {
        let limit = 94
        let composed = (text as NSString).rangeOfComposedCharacterSequences(for: match)
        guard let range = Range(composed, in: text) else {
            return text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
        }
        // Reserve room for ellipses and favor the text following the match so
        // the search term can be seen even in a two-line sidebar card.
        let budget = limit - 2
        let before = text.distance(from: text.startIndex, to: range.lowerBound)
        let queryLength = text.distance(from: range.lowerBound, to: range.upperBound)
        let preferredPrefix = min(24, max(0, (budget - queryLength) / 3))
        guard before > preferredPrefix || text.count > limit else { return text }
        let prefix = min(before, preferredPrefix)
        let start = text.index(range.lowerBound, offsetBy: -prefix)
        let end = text.index(start, offsetBy: budget, limitedBy: text.endIndex) ?? text.endIndex
        let excerpt = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        return (start == text.startIndex ? "" : "…") + excerpt + (end == text.endIndex ? "" : "…")
    }
}
