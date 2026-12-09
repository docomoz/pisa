import Foundation

protocol SearchableSegmentData {
    var speaker: String { get }
    var text: String { get }
}

protocol SearchableMeetingData {
    associatedtype Segment: SearchableSegmentData
    var id: UUID { get }
    var date: Date { get }
    var folderID: UUID? { get }
    var isTrashed: Bool { get }
    var searchableSegments: [Segment] { get }
}

extension TranscriptSegment: SearchableSegmentData {}
extension Meeting: SearchableMeetingData {
    var isTrashed: Bool { deletedAt != nil }
    var searchableSegments: [TranscriptSegment] { segments }
}

public struct MeetingSearchFilters: Sendable {
    private let dateFrom: Date?
    private let dateTo: Date?
    private let speaker: String?
    private let folderID: UUID?
    private let meetingID: UUID?

    /// The lower date bound is inclusive and the upper date bound is exclusive.
    public init(
        dateFrom: Date? = nil,
        dateTo: Date? = nil,
        speaker: String? = nil,
        folderID: UUID? = nil,
        meetingID: UUID? = nil
    ) {
        self.dateFrom = dateFrom
        self.dateTo = dateTo
        self.speaker = speaker.map(Self.normalizedSpeaker)
        self.folderID = folderID
        self.meetingID = meetingID
    }

    public func matches(_ meeting: Meeting) -> Bool {
        matchesAny(meeting)
    }

    public func matches(_ meeting: MCPSnapshotMeeting) -> Bool {
        matchesAny(meeting)
    }

    private func matchesAny<M: SearchableMeetingData>(_ meeting: M) -> Bool {
        matchesMeeting(meeting) && (speaker == nil || meeting.searchableSegments.contains { matchesSpeaker($0.speaker) })
    }

    fileprivate func matchesMeeting<M: SearchableMeetingData>(_ meeting: M) -> Bool {
        if let dateFrom, meeting.date < dateFrom { return false }
        if let dateTo, meeting.date >= dateTo { return false }
        if let folderID, meeting.folderID != folderID { return false }
        if let meetingID, meeting.id != meetingID { return false }
        return !meeting.isTrashed
    }

    fileprivate func matchesSpeaker(_ name: String) -> Bool {
        guard let speaker else { return true }
        return Self.normalizedSpeaker(name) == speaker
    }

    private static func normalizedSpeaker(_ name: String) -> String {
        foldedSearchText(name).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

public enum MeetingSearch {
    public enum Mode: String, Sendable {
        case allWords = "all_words"
        case exactPhrase = "exact_phrase"
    }

    public struct Hit: Sendable {
        public let meeting: Meeting
        public let segmentIndex: Int
        public let contextBefore: Range<Int>
        public let contextAfter: Range<Int>
    }

    public struct SnapshotHit: Sendable {
        public let meeting: MCPSnapshotMeeting
        public let segmentIndex: Int
        public let contextBefore: Range<Int>
        public let contextAfter: Range<Int>
    }

    /// Return matching segments with adjacent indexes in transcript order.
    public static func fragments(
        in meetings: [Meeting],
        query: String,
        mode: Mode = .allWords,
        filters: MeetingSearchFilters = .init(),
        contextCount: Int = 1
    ) -> [Hit] {
        searchFragments(in: meetings, query: query, mode: mode, filters: filters, contextCount: contextCount) {
            Hit(meeting: $0, segmentIndex: $1, contextBefore: $2, contextAfter: $3)
        }
    }

    /// Return matching segments with adjacent indexes in transcript order for sanitized snapshots.
    public static func fragments(
        in meetings: [MCPSnapshotMeeting],
        query: String,
        mode: Mode = .allWords,
        filters: MeetingSearchFilters = .init(),
        contextCount: Int = 1
    ) -> [SnapshotHit] {
        searchFragments(in: meetings, query: query, mode: mode, filters: filters, contextCount: contextCount) {
            SnapshotHit(meeting: $0, segmentIndex: $1, contextBefore: $2, contextAfter: $3)
        }
    }

    private static func searchFragments<M: SearchableMeetingData, ResultHit>(
        in meetings: [M],
        query: String,
        mode: Mode,
        filters: MeetingSearchFilters,
        contextCount: Int,
        makeHit: (M, Int, Range<Int>, Range<Int>) -> ResultHit
    ) -> [ResultHit] {
        let queryWords = words(in: query)
        guard !queryWords.isEmpty else { return [] }
        let requiredWords = Set(queryWords)
        let contextCount = min(max(contextCount, 0), 3)
        var matches: [(meeting: M, segmentIndex: Int, hit: ResultHit, phrase: Bool)] = []

        for meeting in meetings where filters.matchesMeeting(meeting) {
            let segments = meeting.searchableSegments
            for (index, segment) in segments.enumerated() where filters.matchesSpeaker(segment.speaker) {
                let segmentWords = words(in: segment.text)
                guard requiredWords.isSubset(of: Set(segmentWords)) else { continue }
                let phrase = queryWords.count == 1 || segmentWords.indices.contains {
                    segmentWords[$0...].starts(with: queryWords)
                }
                guard mode == .allWords || phrase else { continue }

                let before = max(0, index - contextCount)..<index
                let after = (index + 1)..<min(segments.count, index + 1 + contextCount)
                matches.append((meeting, index, makeHit(meeting, index, before, after), phrase))
            }
        }

        return matches.sorted { lhs, rhs in
            if lhs.phrase != rhs.phrase { return lhs.phrase }
            if lhs.meeting.date != rhs.meeting.date { return lhs.meeting.date > rhs.meeting.date }
            if lhs.meeting.id != rhs.meeting.id { return lhs.meeting.id.uuidString < rhs.meeting.id.uuidString }
            return lhs.segmentIndex < rhs.segmentIndex
        }.map(\.hit)
    }

    private static func words(in text: String) -> [Substring] {
        foldedSearchText(text).split { !$0.isLetter && !$0.isNumber }
    }
}

private func foldedSearchText(_ text: String) -> String {
    text.lowercased().precomposedStringWithCanonicalMapping.replacingOccurrences(of: "ё", with: "е")
}
