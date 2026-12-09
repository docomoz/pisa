import Accelerate
import CryptoKit
import Foundation

enum MeetingSpeechText {
    // Match any letter outside the Latin and Cyrillic scripts.
    private static let foreignLetters = try! NSRegularExpression(pattern: #"[^\P{L}\p{Latin}\p{Cyrillic}]"#)

    static func accepts(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: CharacterSet.letters.contains)
            && !containsForeignLetters(text)
    }

    static func containsForeignLetters(_ text: String) -> Bool {
        foreignLetters.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil
    }
}

struct SkippedDecodableElement: Decodable {}

enum PreservedJSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([PreservedJSONValue])
    case object([String: PreservedJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int64.self) {
            self = .int(int)
        } else if let double = try? container.decode(Double.self) {
            self = .double(double)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([PreservedJSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: PreservedJSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }
}

struct UnparsedSegmentRecord: Hashable, Sendable {
    let originalIndex: Int
    let rawValue: PreservedJSONValue
}

private enum DecodedSegmentElement: Decodable {
    case segment(TranscriptSegment)
    case raw(PreservedJSONValue)

    init(from decoder: Decoder) throws {
        do {
            self = .segment(try TranscriptSegment(from: decoder))
        } catch {
            self = .raw(try PreservedJSONValue(from: decoder))
        }
    }
}

struct LossyDecodableArray<Element: Decodable>: Decodable {
    let elements: [Element]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var decoded: [Element] = []
        while !container.isAtEnd {
            let indexBefore = container.currentIndex
            do {
                decoded.append(try container.decode(Element.self))
            } catch {
                _ = try? container.decode(SkippedDecodableElement.self)
                if container.currentIndex == indexBefore { break }
            }
        }
        self.elements = decoded
    }
}

public struct TranscriptSegment: Codable, Identifiable, Equatable, Sendable {
    public static let skipEmbeddingsUserInfoKey = CodingUserInfoKey(rawValue: "PisaCore.TranscriptSegment.skipEmbeddings")!
    static let unidentifiedSpeaker = "Собеседники"

    public var id: UUID = UUID()
    public var start: Double
    public var end: Double
    public var speaker: String
    public var embedding: [Float]?
    /// Seconds of audio used for the speaker embedding. Older segments have no measurement.
    public var embeddingDuration: Double?
    /// Evidence of sustained competing voices in the transcript turn, even if its embedding used clean audio.
    public var speakerEvidenceIsMixed: Bool?
    /// A disputed or context-dependent reading cannot establish language for
    /// neighboring turns, including after a live window is saved and restored.
    public var independentRecognitionLanguage: Bool?
    public var audioFile: String?
    public var text: String
    public var displayText: String {
        guard let index = text.firstIndex(where: { $0.isLetter }) else { return text }
        return String(text[..<index]) + text[index].uppercased() + text[text.index(after: index)...]
    }
    public init(start: Double, end: Double, speaker: String, text: String) {
        self.start = start; self.end = end; self.speaker = speaker; self.text = text
    }

    private enum CodingKeys: String, CodingKey {
        case id, start, end, speaker, embedding, embeddingDuration
        case speakerEvidenceIsMixed, independentRecognitionLanguage, audioFile, text
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let start = try container.decode(Double.self, forKey: .start)
        let end = try container.decode(Double.self, forKey: .end)
        let speaker = try container.decode(String.self, forKey: .speaker)
        let text = try container.decode(String.self, forKey: .text)
        self.start = start
        self.end = end
        self.speaker = speaker
        self.text = text
        self.id = (try? container.decode(UUID.self, forKey: .id))
            ?? Self.deterministicID(start: start, end: end, speaker: speaker, text: text)
        let skipEmbeddings = (decoder.userInfo[Self.skipEmbeddingsUserInfoKey] as? Bool) == true
        self.embedding = skipEmbeddings ? nil : ((try? container.decodeIfPresent([Float].self, forKey: .embedding)) ?? nil)
        self.embeddingDuration = (try? container.decodeIfPresent(Double.self, forKey: .embeddingDuration)) ?? nil
        self.speakerEvidenceIsMixed = (try? container.decodeIfPresent(Bool.self, forKey: .speakerEvidenceIsMixed)) ?? nil
        self.independentRecognitionLanguage = (try? container.decodeIfPresent(Bool.self, forKey: .independentRecognitionLanguage)) ?? nil
        self.audioFile = (try? container.decodeIfPresent(String.self, forKey: .audioFile)) ?? nil
    }

    static func deterministicID(
        start: Double,
        end: Double,
        speaker: String,
        text: String,
        occurrence: Int = 0
    ) -> UUID {
        var data = Data("pisa.segment.v1\0".utf8)
        var startBits = (start == 0 ? 0.0 : start).bitPattern.littleEndian
        var endBits = (end == 0 ? 0.0 : end).bitPattern.littleEndian
        withUnsafeBytes(of: &startBits) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &endBits) { data.append(contentsOf: $0) }
        data.append(contentsOf: speaker.utf8)
        data.append(0)
        data.append(contentsOf: text.utf8)
        if occurrence > 0 {
            data.append(0)
            data.append(contentsOf: "dup:\(occurrence)".utf8)
        }
        let digest = Array(SHA256.hash(data: data))
        var bytes = (
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11],
            digest[12], digest[13], digest[14], digest[15]
        )
        // RFC 4122 version 5 (SHA-based) and variant 1 bits.
        bytes.6 = (bytes.6 & 0x0F) | 0x50
        bytes.8 = (bytes.8 & 0x3F) | 0x80
        return UUID(uuid: bytes)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(start, forKey: .start)
        try container.encode(end, forKey: .end)
        try container.encode(speaker, forKey: .speaker)
        try container.encodeIfPresent(embedding, forKey: .embedding)
        try container.encodeIfPresent(embeddingDuration, forKey: .embeddingDuration)
        try container.encodeIfPresent(speakerEvidenceIsMixed, forKey: .speakerEvidenceIsMixed)
        try container.encodeIfPresent(independentRecognitionLanguage, forKey: .independentRecognitionLanguage)
        try container.encodeIfPresent(audioFile, forKey: .audioFile)
        try container.encode(text, forKey: .text)
    }
}
public enum MeetingStatus: String, Codable, Sendable { case recorded, processing, ready, failed }
public enum MeetingTitleOrigin: String, Codable, Sendable {
    case generated, custom

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = MeetingTitleOrigin(rawValue: rawValue) ?? .custom
    }
}
enum MeetingAudioArchiveState: String, Codable, Sendable { case waitingForTranscription, pending, complete }

public struct Meeting: Codable, Identifiable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public enum InterruptedTranscriptionProgress: Equatable, Sendable {
        case savedAudio(Double)
        case batch(Double)
    }

    public var schemaVersion: Int = Meeting.currentSchemaVersion
    public var id: UUID = UUID()
    public var title: String
    public var date: Date = Date()
    public var source: String
    public var duration: Double = 0
    public var status: MeetingStatus = .recorded
    public var segments: [TranscriptSegment] = []
    private var unparsedSegments: [UnparsedSegmentRecord] = []
    /// End of the prefix whose live draft was saved atomically with segments.
    public var liveCommittedUntil: Double?
    /// Last reported pipeline progress for an interrupted batch attempt.
    public var interruptedBatchProgress: Double?
    // Only recordings created by versions with AAC archiving have this field.
    var audioArchive: MeetingAudioArchiveState?

    mutating func finishTranscription() {
        status = .ready
        error = nil
        liveCommittedUntil = nil
        interruptedBatchProgress = nil
        unparsedSegments.removeAll()
        if audioArchive == .waitingForTranscription { audioArchive = .pending }
    }
    public var interruptedTranscriptionProgress: InterruptedTranscriptionProgress? {
        guard status == .failed else { return nil }
        if let interruptedBatchProgress, (0...1).contains(interruptedBatchProgress) {
            // A batch still has to save the transcript after its pipeline reaches 100%.
            return .batch(min(interruptedBatchProgress, 0.99))
        }
        return LiveTranscriptionSchedule.audioProgress(committed: liveCommittedUntil, duration: duration)
            .map(InterruptedTranscriptionProgress.savedAudio)
    }
    public var audioFiles: [String] = []
    public var audioOffsets: [String: Double] = [:]
    public var error: String?
    public var notes: String = ""
    public var noteAnchors: [MeetingNoteAnchor] = []
    public var exportedAt: Date?
    public var folderID: UUID?
    public var deletedAt: Date?
    public var automaticTitle: String?
    public var titleOrigin: MeetingTitleOrigin?
    public var hasAutomaticTitle: Bool {
        guard titleOrigin == nil else { return false }
        if let automaticTitle { return title == automaticTitle }
        func normalized(_ text: String) -> String { text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
        let stamps = [meetingDateLabel(date, showsRelativeDay: false), date.formatted(date: .abbreviated, time: .shortened), date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: "ru_RU")))]
        return ["Встреча", "Созвон", "Запись"].contains { prefix in
            stamps.contains { normalized(prefix + " · " + $0) == normalized(title) }
        }
    }
    private var defaultTitlePrefix: String { source == "Аудиофайл" ? "Запись" : "Созвон" }
    public var defaultTitle: String { defaultTitlePrefix + " · " + meetingDateLabel(date, showsRelativeDay: false) }
    public var headingTitle: String { hasAutomaticTitle ? defaultTitlePrefix : title }
    @discardableResult public mutating func refreshAutomaticTitle() -> Bool {
        guard hasAutomaticTitle else { return false }
        let changed = title != defaultTitle || automaticTitle != defaultTitle
        title = defaultTitle; automaticTitle = title
        return changed
    }
    public var needsGeneratedTitle: Bool {
        status == .ready && liveCommittedUntil == nil &&
        (hasAutomaticTitle || titleOrigin == .generated) &&
        segments.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    @discardableResult public mutating func applyGeneratedTitle(_ value: String) -> Bool {
        guard needsGeneratedTitle, let clean = MeetingTitleComposer.cleanTitle(value) else { return false }
        title = clean; titleOrigin = .generated; automaticTitle = nil
        return true
    }
    @discardableResult public mutating func rename(to value: String, resetIfEmpty: Bool = false) -> Bool {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            guard resetIfEmpty, !hasAutomaticTitle else { return false }
            title = defaultTitle; titleOrigin = nil; automaticTitle = title
        } else {
            title = clean; titleOrigin = .custom; automaticTitle = nil
        }
        return true
    }
    public init(title: String, source: String, noteAnchors: [MeetingNoteAnchor] = []) {
        self.title = title
        self.source = source
        self.noteAnchors = noteAnchors
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, title, date, source, duration, status, segments
        case liveCommittedUntil, interruptedBatchProgress, audioArchive
        case audioFiles, audioOffsets, error, notes, noteAnchors, exportedAt, folderID, deletedAt
        case automaticTitle, titleOrigin
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.date = try container.decode(Date.self, forKey: .date)
        self.schemaVersion = (try? container.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? Self.currentSchemaVersion
        self.title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? ""
        self.source = (try? container.decodeIfPresent(String.self, forKey: .source)) ?? ""
        self.duration = (try? container.decodeIfPresent(Double.self, forKey: .duration)) ?? 0

        if container.contains(.segments), try !container.decodeNil(forKey: .segments) {
            var unkeyed = try container.nestedUnkeyedContainer(forKey: .segments)
            var decodedSegments: [TranscriptSegment] = []
            var seenIDs = Set<UUID>()
            var unparsed: [UnparsedSegmentRecord] = []
            var index = 0
            while !unkeyed.isAtEnd {
                switch try unkeyed.decode(DecodedSegmentElement.self) {
                case .segment(var segment):
                    if seenIDs.contains(segment.id) {
                        var occurrence = 1
                        var candidate = TranscriptSegment.deterministicID(
                            start: segment.start,
                            end: segment.end,
                            speaker: segment.speaker,
                            text: segment.text,
                            occurrence: occurrence
                        )
                        while seenIDs.contains(candidate) {
                            occurrence += 1
                            candidate = TranscriptSegment.deterministicID(
                                start: segment.start,
                                end: segment.end,
                                speaker: segment.speaker,
                                text: segment.text,
                                occurrence: occurrence
                            )
                        }
                        segment.id = candidate
                    }
                    seenIDs.insert(segment.id)
                    decodedSegments.append(segment)
                case .raw(let rawValue):
                    unparsed.append(UnparsedSegmentRecord(originalIndex: index, rawValue: rawValue))
                }
                index += 1
            }
            self.segments = decodedSegments
            self.unparsedSegments = unparsed
        } else {
            self.segments = []
            self.unparsedSegments = []
        }

        if let rawStatus = try? container.decodeIfPresent(String.self, forKey: .status) {
            self.status = MeetingStatus(rawValue: rawStatus) ?? (self.segments.isEmpty ? .failed : .ready)
        } else if container.contains(.status), (try? container.decodeNil(forKey: .status)) == false {
            self.status = self.segments.isEmpty ? .failed : .ready
        } else {
            self.status = .recorded
        }

        self.liveCommittedUntil = (try? container.decodeIfPresent(Double.self, forKey: .liveCommittedUntil)) ?? nil
        self.interruptedBatchProgress = (try? container.decodeIfPresent(Double.self, forKey: .interruptedBatchProgress)) ?? nil
        self.audioArchive = (try? container.decodeIfPresent(MeetingAudioArchiveState.self, forKey: .audioArchive)) ?? nil
        if container.contains(.audioFiles), (try !container.decodeNil(forKey: .audioFiles)) {
            self.audioFiles = try container.decode([String].self, forKey: .audioFiles)
        } else {
            self.audioFiles = []
        }
        self.audioOffsets = (try? container.decodeIfPresent([String: Double].self, forKey: .audioOffsets)) ?? [:]
        self.error = (try? container.decodeIfPresent(String.self, forKey: .error)) ?? nil
        self.notes = (try? container.decodeIfPresent(String.self, forKey: .notes)) ?? ""
        self.noteAnchors = try container.decodeIfPresent([MeetingNoteAnchor].self, forKey: .noteAnchors) ?? []
        self.exportedAt = (try? container.decodeIfPresent(Date.self, forKey: .exportedAt)) ?? nil
        self.folderID = (try? container.decodeIfPresent(UUID.self, forKey: .folderID)) ?? nil
        if container.contains(.deletedAt), try !container.decodeNil(forKey: .deletedAt) {
            self.deletedAt = try container.decode(Date.self, forKey: .deletedAt)
        } else {
            self.deletedAt = nil
        }
        self.automaticTitle = (try? container.decodeIfPresent(String.self, forKey: .automaticTitle)) ?? nil
        if let titleOrigin = try? container.decodeIfPresent(MeetingTitleOrigin.self, forKey: .titleOrigin) {
            self.titleOrigin = titleOrigin
        } else if container.contains(.titleOrigin), (try? container.decodeNil(forKey: .titleOrigin)) == false {
            self.titleOrigin = .custom
        } else {
            self.titleOrigin = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(max(schemaVersion, Self.currentSchemaVersion), forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(date, forKey: .date)
        try container.encode(source, forKey: .source)
        try container.encode(duration, forKey: .duration)
        try container.encode(status, forKey: .status)
        if unparsedSegments.isEmpty {
            try container.encode(segments, forKey: .segments)
        } else {
            var unkeyedContainer = container.nestedUnkeyedContainer(forKey: .segments)
            var parsedIndex = 0
            var unparsedIndex = 0
            var outputIndex = 0
            let sortedUnparsed = unparsedSegments.sorted { $0.originalIndex < $1.originalIndex }
            while parsedIndex < segments.count || unparsedIndex < sortedUnparsed.count {
                if unparsedIndex < sortedUnparsed.count,
                   (sortedUnparsed[unparsedIndex].originalIndex <= outputIndex || parsedIndex >= segments.count) {
                    try unkeyedContainer.encode(sortedUnparsed[unparsedIndex].rawValue)
                    unparsedIndex += 1
                } else {
                    try unkeyedContainer.encode(segments[parsedIndex])
                    parsedIndex += 1
                }
                outputIndex += 1
            }
        }
        try container.encodeIfPresent(liveCommittedUntil, forKey: .liveCommittedUntil)
        try container.encodeIfPresent(interruptedBatchProgress, forKey: .interruptedBatchProgress)
        try container.encodeIfPresent(audioArchive, forKey: .audioArchive)
        try container.encode(audioFiles, forKey: .audioFiles)
        try container.encode(audioOffsets, forKey: .audioOffsets)
        try container.encodeIfPresent(error, forKey: .error)
        try container.encode(notes, forKey: .notes)
        if !noteAnchors.isEmpty {
            try container.encode(noteAnchors, forKey: .noteAnchors)
        }
        try container.encodeIfPresent(exportedAt, forKey: .exportedAt)
        try container.encodeIfPresent(folderID, forKey: .folderID)
        try container.encodeIfPresent(deletedAt, forKey: .deletedAt)
        try container.encodeIfPresent(automaticTitle, forKey: .automaticTitle)
        try container.encodeIfPresent(titleOrigin, forKey: .titleOrigin)
    }

    public var speakers: [String] { Array(Set(segments.map(\.speaker))).sorted() }
    var participantNames: [String] { speakers.filter { $0 != TranscriptSegment.unidentifiedSpeaker } }
    public var searchableText: String { ([title, source, notes] + segments.map { "\($0.speaker) \($0.text)" }).joined(separator: " ") }
}
public struct SystemMemoryPolicy: Sendable, Equatable {
    public static let constrainedThresholdBytes: UInt64 = 12 * 1024 * 1024 * 1024
    public static let current = SystemMemoryPolicy(physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory)

    public let physicalMemoryBytes: UInt64

    public init(physicalMemoryBytes: UInt64) {
        self.physicalMemoryBytes = physicalMemoryBytes
    }

    public var isConstrained: Bool { physicalMemoryBytes < Self.constrainedThresholdBytes }
    public var allowsBackgroundTranscription: Bool { !isConstrained }
    public var allowsTurboTranscription: Bool { !isConstrained }
    public var defaultBackgroundTranscription: Bool { allowsBackgroundTranscription }
    public var keepPrimaryModelResidentInLive: Bool { !isConstrained }
    public var prefersSequentialBatchModels: Bool { isConstrained }
    public var mlxSessionCacheLimitBytes: Int { isConstrained ? 16 * 1024 * 1024 : 256 * 1024 * 1024 }
    public var mlxPrimaryCacheLimitBytes: Int { isConstrained ? 16 * 1024 * 1024 : 64 * 1024 * 1024 }
    public var mlxVerifierCacheLimitBytes: Int { isConstrained ? 8 * 1024 * 1024 : 32 * 1024 * 1024 }
    public var mlxTitleCacheLimitBytes: Int { isConstrained ? 16 * 1024 * 1024 : 128 * 1024 * 1024 }
    public var verificationCacheClipLimit: Int { isConstrained ? 1 : 4 }
    public var verificationCacheSampleBudget: Int { isConstrained ? 24 * 16_000 : 48 * 16_000 }
}
public struct Preferences: Codable, Sendable {
    public static let currentSchemaVersion = 1
    public var schemaVersion: Int = Preferences.currentSchemaVersion
    public var automaticRecording = false
    public var mcpEnabled = true
    public var exportBookmark: Data?
    public var exportDisplayPath: String?
    public var modelBookmark: Data?
    public var modelDisplayPath: String?
    // Legacy model fields continue to select the Qwen contextual verifier.
    public var parakeetModelBookmark: Data?
    public var parakeetModelDisplayPath: String?
    public var vocabulary = ""
    // Retain manually entered variants when saving preferences from older builds.
    private var storedVocabularyVariants: [String: [String]]?
    public var keepAudio = true
    public var quietProcessing: Bool? = false
    public var usesQuietProcessing: Bool { quietProcessing ?? true }
    public var backgroundTranscription: Bool?
    public func usesBackgroundTranscription(memoryPolicy: SystemMemoryPolicy = .current) -> Bool {
        guard memoryPolicy.allowsBackgroundTranscription else { return false }
        return backgroundTranscription ?? memoryPolicy.defaultBackgroundTranscription
    }
    public var usesBackgroundTranscription: Bool { usesBackgroundTranscription() }
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, automaticRecording, mcpEnabled
        case exportBookmark, exportDisplayPath, modelBookmark, modelDisplayPath
        case parakeetModelBookmark, parakeetModelDisplayPath, vocabulary
        case storedVocabularyVariants, keepAudio, quietProcessing, backgroundTranscription
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? container.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? Self.currentSchemaVersion
        self.automaticRecording = try container.decodeIfPresent(Bool.self, forKey: .automaticRecording) ?? false
        self.mcpEnabled = try container.decodeIfPresent(Bool.self, forKey: .mcpEnabled) ?? true
        self.exportBookmark = (try? container.decodeIfPresent(Data.self, forKey: .exportBookmark)) ?? nil
        self.exportDisplayPath = (try? container.decodeIfPresent(String.self, forKey: .exportDisplayPath)) ?? nil
        self.modelBookmark = (try? container.decodeIfPresent(Data.self, forKey: .modelBookmark)) ?? nil
        self.modelDisplayPath = (try? container.decodeIfPresent(String.self, forKey: .modelDisplayPath)) ?? nil
        self.parakeetModelBookmark = (try? container.decodeIfPresent(Data.self, forKey: .parakeetModelBookmark)) ?? nil
        self.parakeetModelDisplayPath = (try? container.decodeIfPresent(String.self, forKey: .parakeetModelDisplayPath)) ?? nil
        self.vocabulary = try container.decodeIfPresent(String.self, forKey: .vocabulary) ?? ""
        self.storedVocabularyVariants = (try? container.decodeIfPresent([String: [String]].self, forKey: .storedVocabularyVariants)) ?? nil
        self.keepAudio = try container.decodeIfPresent(Bool.self, forKey: .keepAudio) ?? true
        self.quietProcessing = (try? container.decodeIfPresent(Bool.self, forKey: .quietProcessing)) ?? nil
        self.backgroundTranscription = (try? container.decodeIfPresent(Bool.self, forKey: .backgroundTranscription)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(max(schemaVersion, Self.currentSchemaVersion), forKey: .schemaVersion)
        try container.encode(automaticRecording, forKey: .automaticRecording)
        try container.encode(mcpEnabled, forKey: .mcpEnabled)
        try container.encodeIfPresent(exportBookmark, forKey: .exportBookmark)
        try container.encodeIfPresent(exportDisplayPath, forKey: .exportDisplayPath)
        try container.encodeIfPresent(modelBookmark, forKey: .modelBookmark)
        try container.encodeIfPresent(modelDisplayPath, forKey: .modelDisplayPath)
        try container.encodeIfPresent(parakeetModelBookmark, forKey: .parakeetModelBookmark)
        try container.encodeIfPresent(parakeetModelDisplayPath, forKey: .parakeetModelDisplayPath)
        try container.encode(vocabulary, forKey: .vocabulary)
        try container.encodeIfPresent(storedVocabularyVariants, forKey: .storedVocabularyVariants)
        try container.encode(keepAudio, forKey: .keepAudio)
        try container.encodeIfPresent(quietProcessing, forKey: .quietProcessing)
        try container.encodeIfPresent(backgroundTranscription, forKey: .backgroundTranscription)
    }
}
public enum PisaError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case .message(let s) = self { return s }; return nil }
}
/// Use relative days for display and include the year from the first calendar anniversary.
public func meetingDateLabel(_ date: Date, now: Date = Date(), calendar: Calendar = .current, showsRelativeDay: Bool = true, compact: Bool = false) -> String {
    var timeStyle = Date.FormatStyle().hour().minute().locale(Locale(identifier: "ru_RU"))
    timeStyle.calendar = calendar
    timeStyle.timeZone = calendar.timeZone
    if showsRelativeDay {
        if calendar.isDate(date, inSameDayAs: now) {
            return typographicText("Сегодня в \(date.formatted(timeStyle))")
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return typographicText("Вчера в \(date.formatted(timeStyle))")
        }
    }
    let anniversary = calendar.date(byAdding: .year, value: 1, to: date) ?? .distantFuture
    var style = compact ? timeStyle.day(.twoDigits).month(.twoDigits) : timeStyle.day().month(.wide)
    if anniversary <= now { style = style.year() }
    return typographicText(date.formatted(style))
}
/// Elapsed clock: MM:SS before an hour, then HH:MM:SS.
public func recordingTimecode(_ seconds: Double) -> String {
    let t = seconds.isFinite ? Int(min(max(0, seconds), Double(Int.max / 2))) : 0
    return t >= 3600 ? String(format: "%02d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
}
public func timecode(_ seconds: Double) -> String {
    let t = seconds.isFinite ? Int(min(max(0, seconds), Double(Int.max / 2))) : 0
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
}

/// Finished sidebar entries use whole minutes, rounded up; live timers remain exact.
public func sidebarDuration(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "—" }
    guard seconds > 0 else { return "0\u{00A0}мин" }
    let rounded = max(1, ceil(seconds / 60))
    guard rounded < Double(Int.max) else { return "—" }
    let minutes = Int(rounded)
    let hours = minutes / 60, remainder = minutes % 60
    if hours == 0 { return "\(minutes)\u{00A0}мин" }
    if remainder == 0 { return "\(hours)\u{00A0}ч" }
    return "\(hours)\u{00A0}ч\u{00A0}\(remainder)\u{00A0}мин"
}

public func voiceMeetingCount(_ count: Int) -> String {
    let ending: String
    switch (abs(count) % 100, abs(count) % 10) {
    case (11...14, _): ending = "встреч"
    case (_, 1): ending = "встреча"
    case (_, 2...4): ending = "встречи"
    default: ending = "встреч"
    }
    return "\(count)\u{00a0}\(ending)"
}

public func voiceSampleCount(_ count: Int, capitalizedWhenEmpty: Bool = false) -> String {
    guard count > 0 else {
        return capitalizedWhenEmpty ? "Без образцов голоса" : "без образцов голоса"
    }
    let ending: String
    switch (count % 100, count % 10) {
    case (11...14, _): ending = "образцов голоса"
    case (_, 1): ending = "образец голоса"
    case (_, 2...4): ending = "образца голоса"
    default: ending = "образцов голоса"
    }
    return "\(count)\u{00a0}\(ending)"
}

public func voiceProfileStatsSubtitle(meetings: Int, sampleCount: Int) -> String {
    if meetings > 0 {
        return "\(voiceMeetingCount(meetings))\u{00a0}· \(voiceSampleCount(sampleCount))"
    }
    return voiceSampleCount(sampleCount, capitalizedWhenEmpty: true)
}

/// Signal debouncing is independent of the UI, so muted/reconnect cases can be tested.
public struct CallDetector: Sendable {
    public enum Action: Equatable, Sendable { case start, stop, none }
    public var startDelay: TimeInterval = 3
    public var stopDelay: TimeInterval = 45
    private var activeSince: Date?
    private var inactiveSince: Date?
    private var recording = false
    private var suppressed = false
    public init() {}
    public mutating func manuallyStopped() { recording = false; suppressed = true; activeSince = nil }
    public mutating func cancelPendingStart() { recording = false; activeSince = nil }
    public mutating func reset() { activeSince = nil; inactiveSince = nil; recording = false; suppressed = false }
    public mutating func update(active: Bool, now: Date, canStart: Bool = true) -> Action {
        if active {
            inactiveSince = nil
            guard !suppressed else { return .none }
            if activeSince == nil { activeSince = now }
            if !recording, canStart, now.timeIntervalSince(activeSince!) >= startDelay { recording = true; return .start }
        } else {
            activeSince = nil
            if inactiveSince == nil { inactiveSince = now }
            if now.timeIntervalSince(inactiveSince!) >= stopDelay {
                suppressed = false
                if recording { recording = false; return .stop }
            }
        }
        return .none
    }
}

public struct VoiceProfile: Codable, Identifiable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public var schemaVersion: Int = VoiceProfile.currentSchemaVersion
    public var id: UUID = UUID()
    public var name: String
    public var samples: [[Float]]
    public var model = "titanet-large-v1"
    public var examples: [VoiceExample]?
    public init(name: String, samples: [[Float]]) { self.name = name; self.samples = samples }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, samples, model, examples
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? container.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? Self.currentSchemaVersion
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.samples = (try? container.decodeIfPresent([[Float]].self, forKey: .samples)) ?? []
        self.model = (try? container.decodeIfPresent(String.self, forKey: .model)) ?? "titanet-large-v1"
        if container.contains(.examples), (try? container.decodeNil(forKey: .examples)) == false {
            self.examples = try? container.decode(LossyDecodableArray<VoiceExample>.self, forKey: .examples).elements
        } else {
            self.examples = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(max(schemaVersion, Self.currentSchemaVersion), forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(samples, forKey: .samples)
        try container.encode(model, forKey: .model)
        try container.encodeIfPresent(examples, forKey: .examples)
    }

    /// The corrected name may resolve an identity conflict on the next audio assessment.
    mutating func requestIdentityRevalidation() {
        guard var examples else { return }
        for index in examples.indices where examples[index].exclusionReason == .identityConflict {
            examples[index].embeddingRevision = nil
        }
        self.examples = examples
    }

    /// Apply completed work to the current examples, which can change while the audio is read.
    mutating func refreshExampleEmbeddings(_ refreshed: [UUID: VoiceExample]) -> Bool {
        guard var examples, !refreshed.isEmpty else { return false }
        var sampleIndices: [[Float]: [Int]] = [:]
        for index in samples.indices.reversed() { sampleIndices[samples[index], default: []].append(index) }
        var changed = false
        for index in examples.indices {
            let current = examples[index]
            let sampleIndex = sampleIndices[current.embedding]?.popLast()
            guard current.needsEmbeddingRefresh, let replacement = refreshed[current.id],
                  replacement.file == current.file, replacement.meetingID == current.meetingID,
                  replacement.segmentID == current.segmentID,
                  replacement.embeddingRevision == VoiceExample.currentEmbeddingRevision,
                  VoiceMatcher.similarity(replacement.embedding, replacement.embedding) > 0 else { continue }
            examples[index] = replacement
            if let sampleIndex {
                samples[sampleIndex] = replacement.embedding
            } else {
                samples.append(replacement.embedding)
            }
            changed = true
        }
        if changed { self.examples = examples }
        return changed
    }
}
public struct VoiceMatcher {
    private struct Sample {
        var vector: [Float]
        var example: VoiceExample?
        var competitorSimilarity: Float = -1
    }
    private struct Candidate {
        let name: String
        var samples: [Sample]
        var corroborators: [[Int]]
    }
    private let candidates: [Candidate]

    public init(profiles: [VoiceProfile]) {
        self.init(profiles: profiles, legacyEvidenceForExclusion: false)
    }
    /// Legacy evidence may conservatively reject enrollment, but never lowers
    /// the confidence required to assign a name during recognition.
    static func enrollmentConflict(_ embedding: [Float], name: String, profiles: [VoiceProfile]) -> String? {
        VoiceMatcher(profiles: profiles.filter { $0.name != name }, legacyEvidenceForExclusion: true)
            .identify(embedding, requiringCorroboration: true)
    }
    private init(profiles: [VoiceProfile], legacyEvidenceForExclusion: Bool) {
        var candidates: [Candidate] = []
        for (name, voices) in Dictionary(grouping: profiles, by: \.name) {
            var samples: [Sample] = []
            for voice in voices {
                var examplesByEmbedding: [[Float]: [VoiceExample]] = [:]
                for example in (voice.examples ?? []).reversed() {
                    examplesByEmbedding[example.embedding, default: []].append(example)
                }
                for vector in voice.samples where Self.similarity(vector, vector) > 0 {
                    let example = examplesByEmbedding[vector]?.popLast()
                    // Consume excluded examples too, so their paired vectors
                    // cannot reenter matching as unpaired legacy training.
                    guard example?.excludedFromRecognition != true else { continue }
                    let verified = legacyEvidenceForExclusion || example?.embeddingRevision == VoiceExample.currentEmbeddingRevision ? example : nil
                    samples.append(Sample(vector: vector, example: verified))
                }
            }
            guard !samples.isEmpty else { continue }
            let verified = samples.indices.filter { samples[$0].example != nil }
            let corroborated = verified.contains { index in
                verified.contains { Self.independent(samples[index], samples[$0]) &&
                    Self.similarity(samples[index].vector, samples[$0].vector) >= 0.55 }
            }
            if corroborated {
                // A coherent pair can protect its profile from a disconnected clip.
                // Preserve all clips in storage and keep legacy vectors eligible.
                samples = samples.indices.filter { index in
                    samples[index].example == nil || verified.contains { peer in
                        index != peer && Self.similarity(samples[index].vector, samples[peer].vector) >= 0.45
                    }
                }.map { samples[$0] }
            }
            let corroborators = samples.indices.map { index in
                samples.indices.filter { other in
                    Self.independent(samples[index], samples[other]) &&
                        Self.similarity(samples[index].vector, samples[other].vector) >= 0.55
                }
            }
            candidates.append(Candidate(name: name, samples: samples, corroborators: corroborators))
        }
        for candidate in candidates.indices {
            let competitors = candidates.indices.filter { $0 != candidate }.flatMap { candidates[$0].samples }
            for index in candidates[candidate].samples.indices where candidates[candidate].samples[index].example != nil {
                let vector = candidates[candidate].samples[index].vector
                candidates[candidate].samples[index].competitorSimilarity = competitors.map { Self.similarity(vector, $0.vector) }.max() ?? -1
            }
        }
        self.candidates = candidates
    }

    private static func independent(_ first: Sample, _ second: Sample) -> Bool {
        guard let first = first.example, let second = second.example else { return false }
        return first.meetingID != second.meetingID && first.file != second.file && first.embedding != second.embedding
    }

    public static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return -1 }
        var dot: Float = 0, aa: Float = 0, bb: Float = 0
        if a.count >= 16 {
            let n = vDSP_Length(a.count)
            vDSP_dotpr(a, 1, b, 1, &dot, n)
            vDSP_svesq(a, 1, &aa, n)
            vDSP_svesq(b, 1, &bb, n)
        } else {
            for i in a.indices { dot += a[i] * b[i]; aa += a[i] * a[i]; bb += b[i] * b[i] }
        }
        let product = aa * bb
        guard dot.isFinite, product.isFinite, product > 0 else { return -1 }
        return dot / product.squareRoot()
    }
    public static func identify(_ embedding: [Float], profiles: [VoiceProfile]) -> String? {
        VoiceMatcher(profiles: profiles).identify(embedding)
    }
    public func identify(_ embedding: [Float]) -> String? {
        identify(embedding, requiringCorroboration: false)
    }
    public func hasProfile(named name: String) -> Bool {
        candidates.contains { $0.name == name }
    }
    /// Cluster context cannot override a closer saved identity on this turn.
    func supportsInheritedName(_ name: String, embedding: [Float]) -> Bool {
        let scores = candidates.map { candidate in
            (candidate.name, candidate.samples.map { Self.similarity(embedding, $0.vector) }.max() ?? -1)
        }
        guard let own = scores.first(where: { $0.0 == name })?.1, own >= 0.50 else { return false }
        let other = scores.filter { $0.0 != name }.map(\.1).max() ?? -1
        return own - other >= 0.04
    }

    func identify(_ embedding: [Float], requiringCorroboration: Bool) -> String? {
        let scores = candidates.map { $0.samples.map { Self.similarity(embedding, $0.vector) } }
        let bestByCandidate = scores.map { $0.max() ?? -1 }
        guard let winner = candidates.indices.max(by: { bestByCandidate[$0] < bestByCandidate[$1] }) else { return nil }
        let best = bestByCandidate[winner]
        let competing = candidates.indices.filter { $0 != winner }.map { bestByCandidate[$0] }.max() ?? -1
        guard best >= 0.60, best - competing >= 0.06 else { return nil }

        let candidate = candidates[winner]
        for index in candidate.samples.indices where scores[winner][index] == best {
            let sample = candidate.samples[index]
            // A close match to an enrollment shared acoustically with another
            // identity still needs a distinctive second sample.
            if !requiringCorroboration && best >= 0.78 && sample.competitorSimilarity < 0.70 { return candidate.name }
            guard best - competing >= 0.10, best - sample.competitorSimilarity >= 0.03 else { continue }
            if candidate.corroborators[index].contains(where: { other in
                let support = scores[winner][other]
                return support >= 0.50 && support - competing >= 0.04 &&
                    support - candidate.samples[other].competitorSimilarity >= 0.01
            }) {
                return candidate.name
            }
        }
        return nil
    }
}

/// Presentation-only spacing; original transcript remains editable without substitutions.
private let typographyRegex = try? NSRegularExpression(pattern: "(?i)(?<![\\p{L}\\p{N}])([а-яё]{1,2}|без|для|при|под|над|или|что|как|чем|про|из-за|из-под)[ \\t]+")
private let typographyNumberRegex = try? NSRegularExpression(pattern: "(?i)(?<![\\p{L}\\p{N}])([0-9]+(?:[.,][0-9]+)?)[ \\t\\u00a0]+(января|февраля|марта|апреля|мая|июня|июля|августа|сентября|октября|ноября|декабря|секунд[а-яё]*|минут[а-яё]*|час[а-яё]*|дн[а-яё]*|дней|месяц[а-яё]*|год[а-яё]*|года|лет|мс|КБ|МБ|ГБ|кГц|Гц|г\\.)(?![\\p{L}\\p{N}])")
private let typographyPercentRegex = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}/=])([0-9]+(?:[.,][0-9]+)?)[ \t\u00a0\u202f]+%(?![0-9A-Fa-f]{2})"#)
private let typographyCurrencyRegex = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}/=])([0-9]+(?:[.,][0-9]+)?)[ \t\u00a0]*₽(?![0-9A-Fa-f]{2})"#)
private let typographyDollarRegex = try? NSRegularExpression(pattern: #"(?i)(`+)[\s\S]*?\1|(?<![^\s«(])(?:за|от|до|по)(?=\$[0-9]+(?:[.,][0-9]+)?[.,!?;:»)]*(?!\S))"#)
public func typographicText(_ value: String) -> String {
    var text = value
    for (regex, template) in [(typographyRegex, "$1\u{00a0}"), (typographyNumberRegex, "$1\u{00a0}$2"),
                              (typographyPercentRegex, "$1%"), (typographyCurrencyRegex, "$1\u{00a0}₽")] {
        if let regex { text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template) }
    }
    if text.contains("$"), let typographyDollarRegex {
        // The first alternative consumes backtick-quoted code without editing it.
        let revised = NSMutableString(string: text)
        let matches = typographyDollarRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() where match.range(at: 1).location == NSNotFound {
            revised.insert("\u{00a0}", at: NSMaxRange(match.range))
        }
        text = revised as String
    }
    return text
}

/// UTF-16 ranges can be applied to both plain and typographically spaced text.
public func transcriptSearchRanges(in text: String, query: String) -> [NSRange] {
    guard !query.isEmpty else { return [] }
    let searchable = normalizedTranscriptSearchText(text) as NSString
    let needle = normalizedTranscriptSearchText(query)
    var remaining = NSRange(location: 0, length: searchable.length)
    var matches: [NSRange] = []
    while remaining.length > 0 {
        let match = searchable.range(of: needle, options: .caseInsensitive, range: remaining, locale: .current)
        guard match.location != NSNotFound, match.length > 0 else { break }
        matches.append(match)
        let next = NSMaxRange(match)
        remaining = NSRange(location: next, length: searchable.length - next)
    }
    return matches
}

// Each literal replacement preserves UTF-16 offsets for the displayed text.
func normalizedTranscriptSearchText(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{00a0}", with: " ", options: .literal)
        .replacingOccurrences(of: "\u{202f}", with: " ", options: .literal)
        .replacingOccurrences(of: "ё", with: "е", options: .literal)
        .replacingOccurrences(of: "Ё", with: "Е", options: .literal)
}

/// UI meters advance only from successfully written audio buffers, never synthetic activity.
public struct AudioMeterTrack: Sendable {
    public var history = [Float](repeating: 0, count: 512)
    public var historyTimes = [Double](repeating: 0, count: 512)
    public var seconds: Double = 0
    public var lastWrite: Double?
    public var level: Float = 0
    public init() {}
    public mutating func update(peak: Float, seconds: Double, lastWrite: Double?, now: Double) {
        self.seconds = seconds; self.lastWrite = lastWrite
        level = Self.displayLevel(peak)
        if !isFresh(now: now) { level = 0 }
        history.removeFirst(); history.append(level)
        historyTimes.removeFirst(); historyTimes.append(now)
    }
    public func isFresh(now: Double) -> Bool { lastWrite.map { now - $0 < 3 } ?? false }
    public static func displayLevel(_ amplitude: Float) -> Float {
        guard amplitude.isFinite, amplitude > 0 else { return 0 }
        return min(1, max(0, (20 * log10(amplitude) + 60) / 60))
    }
}


public struct MeetingFolder: Codable, Identifiable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public var schemaVersion: Int = MeetingFolder.currentSchemaVersion
    public var id = UUID()
    public var name: String
    public var symbol: String?
    public var iconName: String { symbol ?? "folder" }
    public init(name: String, symbol: String? = nil) { self.name = name; self.symbol = symbol }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, symbol
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? container.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? Self.currentSchemaVersion
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.symbol = (try? container.decodeIfPresent(String.self, forKey: .symbol)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(max(schemaVersion, Self.currentSchemaVersion), forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(symbol, forKey: .symbol)
    }
}
public struct VoiceExample: Codable, Identifiable, Equatable, Sendable {
    public enum ExclusionReason: String, Codable, Sendable {
        case overlappingSpeech, identityConflict
    }

    static let currentEmbeddingRevision = 2
    public var id = UUID()
    public var file: String
    public var meetingID: UUID
    public var segmentID: UUID
    public var embedding: [Float]
    var embeddingRevision: Int?
    public var excludedFromRecognition: Bool?
    public var exclusionReason: ExclusionReason?
    public var needsEmbeddingRefresh: Bool { (embeddingRevision ?? 0) < Self.currentEmbeddingRevision }

    public init(file: String, meetingID: UUID, segmentID: UUID, embedding: [Float]) {
        self.file = file; self.meetingID = meetingID; self.segmentID = segmentID; self.embedding = embedding
    }

    private enum CodingKeys: String, CodingKey {
        case id, file, meetingID, segmentID, embedding
        case embeddingRevision, excludedFromRecognition, exclusionReason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.file = try container.decode(String.self, forKey: .file)
        self.meetingID = try container.decode(UUID.self, forKey: .meetingID)
        self.segmentID = try container.decode(UUID.self, forKey: .segmentID)
        self.embedding = try container.decode([Float].self, forKey: .embedding)
        self.embeddingRevision = (try? container.decodeIfPresent(Int.self, forKey: .embeddingRevision)) ?? nil
        self.excludedFromRecognition = (try? container.decodeIfPresent(Bool.self, forKey: .excludedFromRecognition)) ?? nil
        self.exclusionReason = (try? container.decodeIfPresent(ExclusionReason.self, forKey: .exclusionReason)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(file, forKey: .file)
        try container.encode(meetingID, forKey: .meetingID)
        try container.encode(segmentID, forKey: .segmentID)
        try container.encode(embedding, forKey: .embedding)
        try container.encodeIfPresent(embeddingRevision, forKey: .embeddingRevision)
        try container.encodeIfPresent(excludedFromRecognition, forKey: .excludedFromRecognition)
        try container.encodeIfPresent(exclusionReason, forKey: .exclusionReason)
    }

    func withCurrentEmbedding(_ embedding: [Float]) -> Self {
        var updated = self
        updated.embedding = embedding
        updated.embeddingRevision = Self.currentEmbeddingRevision
        return updated
    }
}

/// MeetingView's visibility decisions, independent of SwiftUI and audio I/O.
/// Keep saved audio reachable after interruption and transcript tools hidden until ready.
/// Regression history: e891567, 6f77960 and 1b6b5fb.
struct MeetingPresentation: Equatable, Sendable {
    let isRecording: Bool
    let isSaving: Bool
    let isQueued: Bool
    let isLivePaused: Bool
    let isTranscribing: Bool
    let showsTranscriptTools: Bool
    let showsAutomaticPlayer: Bool
    let showsTranscriptStatus: Bool
    /// Permission to inspect saved tracks; the view still checks their actual availability.
    let allowsSavedAudio: Bool

    init(meeting: Meeting, recordingID: UUID?, savingID: UUID?, processingID: UUID?, isQueued: Bool, isLivePaused: Bool = false) {
        isRecording = recordingID == meeting.id
        isSaving = savingID == meeting.id
        self.isQueued = isQueued
        self.isLivePaused = isRecording && isLivePaused && !isQueued
        isTranscribing = meeting.status == .processing && processingID == meeting.id
        showsTranscriptTools = meeting.status == .ready && !isRecording && !isSaving && !isQueued
        showsAutomaticPlayer = !showsTranscriptTools && meeting.segments.isEmpty
        showsTranscriptStatus = isSaving || isTranscribing || self.isLivePaused || isQueued || (meeting.status == .failed && !meeting.segments.isEmpty)
        allowsSavedAudio = !isRecording && !isSaving
    }
}

enum QuitBlocker: Equatable, Sendable {
    case recording(meetingID: UUID?, title: String?)
    case saving(meetingID: UUID?, title: String?)
    case processing(meetingID: UUID, title: String?, isStopping: Bool)

    static func evaluate(
        recording: Bool,
        starting: Bool,
        recordingMeetingID: UUID?,
        savingMeetingID: UUID?,
        processingID: UUID?,
        isStoppingProcessing: Bool,
        meetingTitle: (UUID) -> String?,
        meetingStatus: (UUID) -> MeetingStatus?
    ) -> QuitBlocker? {
        if recording {
            return .recording(meetingID: recordingMeetingID, title: recordingMeetingID.flatMap(meetingTitle))
        }
        if starting {
            let id = savingMeetingID ?? recordingMeetingID
            return .saving(meetingID: id, title: id.flatMap(meetingTitle))
        }
        guard let processingID else { return nil }
        let status = meetingStatus(processingID)
        if status == nil || status == .ready {
            return nil
        }
        return .processing(meetingID: processingID, title: meetingTitle(processingID), isStopping: isStoppingProcessing)
    }

    var message: String {
        switch self {
        case .recording:
            return "Сначала завершите запись, чтобы сохранить аудио"
        case .saving:
            return "Подождите немного: запись ещё сохраняется"
        case .processing(_, let title, false):
            let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty {
                return "Сейчас расшифровывается «\(trimmed)». Остановите обработку, чтобы выйти без потери результата."
            }
            return "Сейчас идёт расшифровка встречи. Остановите обработку, чтобы выйти без потери результата."
        case .processing(_, let title, true):
            let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty {
                return "Обработка «\(trimmed)» ещё останавливается. Можно подождать или закрыть Pisa сейчас — аудио сохранено."
            }
            return "Обработка ещё останавливается. Можно подождать или закрыть Pisa сейчас — аудио сохранено."
        }
    }
}

public enum MeetingNoteToken: Equatable, Sendable {
    case text(String)
    case timecode(display: String, seconds: TimeInterval)
}

public struct MeetingNoteAnchor: Codable, Equatable, Hashable, Sendable {
    public var lineIndex: Int
    public var start: TimeInterval
    public var end: TimeInterval

    public init(lineIndex: Int, start: TimeInterval, end: TimeInterval) {
        self.lineIndex = lineIndex
        let clampedStart = start.isFinite ? max(0, start) : 0
        let clampedEnd = end.isFinite ? max(clampedStart, end) : clampedStart
        self.start = clampedStart
        self.end = clampedEnd
    }
}

public struct NoteAnchorTarget: Equatable, Sendable {
    public let segmentID: UUID
    public let seekTime: TimeInterval
    public let highlightedSegmentIDs: [UUID]

    public init(segmentID: UUID, seekTime: TimeInterval, highlightedSegmentIDs: [UUID]) {
        self.segmentID = segmentID
        self.seekTime = seekTime
        self.highlightedSegmentIDs = highlightedSegmentIDs
    }
}

public struct NoteTimestampTarget: Equatable, Sendable {
    public let segmentID: UUID
    public let seekTime: TimeInterval

    public init(segmentID: UUID, seekTime: TimeInterval) {
        self.segmentID = segmentID
        self.seekTime = seekTime
    }
}

public struct NoteTextInsertionEdit: Equatable, Sendable {
    /// Диапазон в UTF-16 (`NSString`), который нужно заменить через `shouldChangeText` / `replaceCharacters`.
    public let replacementRange: NSRange
    /// Строка подстановки.
    public let replacementString: String
    /// Итоговый полный текст после подстановки.
    public let resultingText: String
    /// Новая позиция каретки (UTF-16 offset, `length == 0`) после вставки.
    public let newCursorLocation: Int

    public init(replacementRange: NSRange, replacementString: String, resultingText: String, newCursorLocation: Int) {
        self.replacementRange = replacementRange
        self.replacementString = replacementString
        self.resultingText = resultingText
        self.newCursorLocation = newCursorLocation
    }
}

public enum MeetingNotes {
    public static let anchorFreezeWindow: TimeInterval = 25
    public static let anchorReactionLookback: TimeInterval = 6

    private static let bracketedTimecodeRegex = try! NSRegularExpression(
        pattern: #"\[([0-9]{1,3}:[0-9]{2}(?::[0-9]{2})?)\]"#
    )

    public static func hasContent(_ notes: String) -> Bool {
        !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func normalizedLineBreaks(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    public static func normalized(_ notes: String) -> String {
        guard hasContent(notes) else { return "" }
        var result = normalizedLineBreaks(notes)
        while let last = result.unicodeScalars.last,
              CharacterSet.whitespacesAndNewlines.contains(last) {
            result.unicodeScalars.removeLast()
        }
        return result
    }

    public static func parseTimecode(_ text: String) -> TimeInterval? {
        let raw: Substring
        if text.hasPrefix("[") || text.hasSuffix("]") {
            guard text.hasPrefix("["), text.hasSuffix("]"), text.count >= 2 else { return nil }
            raw = text.dropFirst().dropLast()
        } else {
            raw = text[...]
        }
        guard !raw.isEmpty else { return nil }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        for part in parts {
            guard !part.isEmpty,
                  part.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) else {
                return nil
            }
        }
        if parts.count == 2 {
            guard parts[0].count <= 3, parts[1].count == 2,
                  let minutes = Int(parts[0]), (0...999).contains(minutes),
                  let seconds = Int(parts[1]), (0...59).contains(seconds) else {
                return nil
            }
            return TimeInterval(minutes * 60 + seconds)
        } else {
            guard parts[0].count <= 2, parts[1].count == 2, parts[2].count == 2,
                  let hours = Int(parts[0]), (0...99).contains(hours),
                  let minutes = Int(parts[1]), (0...59).contains(minutes),
                  let seconds = Int(parts[2]), (0...59).contains(seconds) else {
                return nil
            }
            return TimeInterval(hours * 3600 + minutes * 60 + seconds)
        }
    }

    public static func tokenize(_ line: String) -> [MeetingNoteToken] {
        guard !line.isEmpty else { return [] }
        let fullRange = NSRange(line.startIndex..<line.endIndex, in: line)
        let matches = bracketedTimecodeRegex.matches(in: line, range: fullRange)
        guard !matches.isEmpty else { return [.text(line)] }

        var tokens: [MeetingNoteToken] = []
        var textStart = line.startIndex
        for match in matches {
            guard let matchRange = Range(match.range, in: line),
                  let innerRange = Range(match.range(at: 1), in: line) else { continue }
            let display = String(line[innerRange])
            guard let seconds = parseTimecode(display) else { continue }
            if textStart < matchRange.lowerBound {
                tokens.append(.text(String(line[textStart..<matchRange.lowerBound])))
            }
            tokens.append(.timecode(display: display, seconds: seconds))
            textStart = matchRange.upperBound
        }
        if textStart < line.endIndex {
            tokens.append(.text(String(line[textStart..<line.endIndex])))
        }
        return tokens
    }

    private static func isHorizontalWhitespace(_ ch: unichar) -> Bool {
        ch == 0x0020 || ch == 0x0009
    }

    private static func isNewline(_ ch: unichar) -> Bool {
        ch == 0x000A || ch == 0x000D
    }

    private static func isBoundaryWhitespace(_ ch: unichar) -> Bool {
        isHorizontalWhitespace(ch) || isNewline(ch)
    }

    static func strippingLeadingTimecodes(from line: String) -> String {
        var rest = line[...]
        var strippedAny = false
        while true {
            while let first = rest.first, first == " " || first == "\t" {
                rest = rest.dropFirst()
            }
            guard rest.first == "[", let closeIndex = rest.firstIndex(of: "]") else {
                break
            }
            let bracketed = rest[rest.startIndex...closeIndex]
            if parseTimecode(String(bracketed)) != nil {
                rest = rest[rest.index(after: closeIndex)...]
                strippedAny = true
            } else {
                break
            }
        }
        guard strippedAny else {
            return line.trimmingCharacters(in: .whitespaces)
        }
        return String(rest).trimmingCharacters(in: .whitespaces)
    }

    public static func timecodeInsertionEdit(
        in text: String,
        selectedRange: NSRange,
        formattedTimecode: String
    ) -> NoteTextInsertionEdit {
        let nsText = text as NSString
        let totalLength = nsText.length
        let rawLocation = selectedRange.location == NSNotFound ? totalLength : selectedRange.location
        let clampedLocation = min(max(0, rawLocation), totalLength)
        let clampedLength = min(max(0, selectedRange.length), totalLength - clampedLocation)
        let clampedRange = NSRange(location: clampedLocation, length: clampedLength)
        let tag = "[\(formattedTimecode)]"

        // Case 1: Non-empty selection — never delete selected text; insert before it (or before its word).
        if clampedRange.length > 0 {
            var insertLoc = clampedRange.location
            if insertLoc > 0,
               insertLoc < totalLength,
               !isBoundaryWhitespace(nsText.character(at: insertLoc - 1)),
               !isBoundaryWhitespace(nsText.character(at: insertLoc)) {
                while insertLoc > 0 && !isBoundaryWhitespace(nsText.character(at: insertLoc - 1)) {
                    insertLoc -= 1
                }
            }
            let prefix = (insertLoc > 0 && !isBoundaryWhitespace(nsText.character(at: insertLoc - 1))) ? " " : ""
            let replacementRange = NSRange(location: insertLoc, length: 0)
            let replacementString = prefix + tag + " "
            let resultingText = nsText.replacingCharacters(in: replacementRange, with: replacementString)
            let newCursorLocation = insertLoc + (replacementString as NSString).length
            return NoteTextInsertionEdit(
                replacementRange: replacementRange,
                replacementString: replacementString,
                resultingText: resultingText,
                newCursorLocation: newCursorLocation
            )
        }

        // Case 2 & 3: Collapsed caret on an explicit line delimited by newline characters.
        let loc = clampedRange.location
        var lineStart = loc
        while lineStart > 0 && !isNewline(nsText.character(at: lineStart - 1)) {
            lineStart -= 1
        }
        var lineEnd = loc
        while lineEnd < totalLength && !isNewline(nsText.character(at: lineEnd)) {
            lineEnd += 1
        }

        let lineHasNonWhitespace = (lineStart..<lineEnd).contains { !isHorizontalWhitespace(nsText.character(at: $0)) }
        if !lineHasNonWhitespace {
            let replacementRange = NSRange(location: lineStart, length: lineEnd - lineStart)
            let replacementString = "\(tag) "
            let resultingText = nsText.replacingCharacters(in: replacementRange, with: replacementString)
            let newCursorLocation = lineStart + (replacementString as NSString).length
            return NoteTextInsertionEdit(
                replacementRange: replacementRange,
                replacementString: replacementString,
                resultingText: resultingText,
                newCursorLocation: newCursorLocation
            )
        }

        let hasNonWhitespaceAfterLoc = (loc..<lineEnd).contains { !isHorizontalWhitespace(nsText.character(at: $0)) }
        if !hasNonWhitespaceAfterLoc {
            var contentEnd = loc
            while contentEnd > lineStart && isHorizontalWhitespace(nsText.character(at: contentEnd - 1)) {
                contentEnd -= 1
            }
            let replacementRange = NSRange(location: contentEnd, length: lineEnd - contentEnd)
            let replacementString = "\n\(tag) "
            let resultingText = nsText.replacingCharacters(in: replacementRange, with: replacementString)
            let newCursorLocation = contentEnd + (replacementString as NSString).length
            return NoteTextInsertionEdit(
                replacementRange: replacementRange,
                replacementString: replacementString,
                resultingText: resultingText,
                newCursorLocation: newCursorLocation
            )
        }

        // Case 3a: Caret strictly inside a word -> move left to the beginning of the word.
        if loc > lineStart,
           !isHorizontalWhitespace(nsText.character(at: loc - 1)),
           !isHorizontalWhitespace(nsText.character(at: loc)) {
            var wordStart = loc
            while wordStart > lineStart && !isHorizontalWhitespace(nsText.character(at: wordStart - 1)) {
                wordStart -= 1
            }
            let needsLeadingSpace = wordStart > lineStart && !isHorizontalWhitespace(nsText.character(at: wordStart - 1))
            let replacementRange = NSRange(location: wordStart, length: 0)
            let replacementString = (needsLeadingSpace ? " " : "") + tag + " "
            let resultingText = nsText.replacingCharacters(in: replacementRange, with: replacementString)
            let newCursorLocation = wordStart + (replacementString as NSString).length
            return NoteTextInsertionEdit(
                replacementRange: replacementRange,
                replacementString: replacementString,
                resultingText: resultingText,
                newCursorLocation: newCursorLocation
            )
        }

        // Case 3b: Start of line before text or around whitespace between words -> collapse adjacent spaces.
        var spaceStart = loc
        while spaceStart > lineStart && isHorizontalWhitespace(nsText.character(at: spaceStart - 1)) {
            spaceStart -= 1
        }
        var spaceEnd = loc
        while spaceEnd < lineEnd && isHorizontalWhitespace(nsText.character(at: spaceEnd)) {
            spaceEnd += 1
        }
        let leading = spaceStart > lineStart ? " " : ""
        let replacementRange = NSRange(location: spaceStart, length: spaceEnd - spaceStart)
        let replacementString = leading + tag + " "
        let resultingText = nsText.replacingCharacters(in: replacementRange, with: replacementString)
        let newCursorLocation = spaceStart + (replacementString as NSString).length
        return NoteTextInsertionEdit(
            replacementRange: replacementRange,
            replacementString: replacementString,
            resultingText: resultingText,
            newCursorLocation: newCursorLocation
        )
    }

    public static func occurrenceCount(in notes: String, query: String) -> Int {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        let normalizedNotes = normalized(notes)
        guard !normalizedNotes.isEmpty else { return 0 }
        return transcriptSearchRanges(in: normalizedNotes, query: trimmed).count
    }

    public static func matchingLineIndices(in notes: String, query: String) -> [Int] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let normalizedNotes = normalized(notes)
        guard !normalizedNotes.isEmpty else { return [] }
        let lines = normalizedNotes.components(separatedBy: "\n")
        return lines.indices.filter { !transcriptSearchRanges(in: lines[$0], query: trimmed).isEmpty }
    }

    public static func resolveTarget(
        for seconds: TimeInterval,
        in segments: [TranscriptSegment]
    ) -> NoteTimestampTarget? {
        guard !segments.isEmpty else { return nil }
        let ordered = orderedSegments(segments)
        return resolveTarget(for: seconds, inOrderedSegments: ordered)
    }

    public static func reconciledAnchors(
        oldText: String,
        newText: String,
        existingAnchors: [MeetingNoteAnchor],
        recordingElapsed: TimeInterval?,
        freezeWindow: TimeInterval = anchorFreezeWindow
    ) -> [MeetingNoteAnchor] {
        let oldLines = normalizedLineBreaks(oldText)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        let newLines = normalizedLineBreaks(newText)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        var oldByLine: [Int: MeetingNoteAnchor] = [:]
        for anchor in existingAnchors where oldByLine[anchor.lineIndex] == nil {
            oldByLine[anchor.lineIndex] = anchor
        }

        let minCount = min(oldLines.count, newLines.count)
        var prefixCount = 0
        while prefixCount < minCount && oldLines[prefixCount] == newLines[prefixCount] {
            prefixCount += 1
        }

        var suffixCount = 0
        while suffixCount < (minCount - prefixCount)
            && oldLines[oldLines.count - 1 - suffixCount] == newLines[newLines.count - 1 - suffixCount] {
            suffixCount += 1
        }

        var result: [MeetingNoteAnchor] = []
        result.reserveCapacity(existingAnchors.count + 4)

        for i in 0 ..< prefixCount {
            if let existing = oldByLine[i], !isBlankNoteLine(newLines[i]) {
                result.append(existing)
            }
        }

        let lineDelta = newLines.count - oldLines.count
        for oldIdx in (oldLines.count - suffixCount) ..< oldLines.count {
            let newIdx = oldIdx + lineDelta
            if let existing = oldByLine[oldIdx], !isBlankNoteLine(newLines[newIdx]) {
                result.append(MeetingNoteAnchor(lineIndex: newIdx, start: existing.start, end: existing.end))
            }
        }

        let oldMidStart = prefixCount
        let oldMidEnd = oldLines.count - suffixCount
        let newMidStart = prefixCount
        let newMidEnd = newLines.count - suffixCount

        let effectiveElapsed: TimeInterval? = recordingElapsed.map { $0.isFinite ? max(0, $0) : 0 }
        let effectiveFreezeWindow = freezeWindow.isFinite ? max(0, freezeWindow) : 0

        let oldMidNonBlank = (oldMidStart ..< oldMidEnd).filter { !isBlankNoteLine(oldLines[$0]) }
        let newMidNonBlank = (newMidStart ..< newMidEnd).filter { !isBlankNoteLine(newLines[$0]) }

        func appendUpdatedOrNewAnchor(oldIdx: Int?, newIdx: Int) {
            if let oldIdx, let oldAnchor = oldByLine[oldIdx] {
                if let elapsed = effectiveElapsed {
                    if elapsed >= oldAnchor.end && (elapsed - oldAnchor.end) <= effectiveFreezeWindow {
                        result.append(MeetingNoteAnchor(lineIndex: newIdx, start: oldAnchor.start, end: max(oldAnchor.end, elapsed)))
                    } else {
                        result.append(MeetingNoteAnchor(lineIndex: newIdx, start: oldAnchor.start, end: oldAnchor.end))
                    }
                } else {
                    result.append(MeetingNoteAnchor(lineIndex: newIdx, start: oldAnchor.start, end: oldAnchor.end))
                }
            } else if let elapsed = effectiveElapsed {
                result.append(MeetingNoteAnchor(lineIndex: newIdx, start: elapsed, end: elapsed))
            }
        }

        func reconcileGap(_ gapOld: ArraySlice<Int>, _ gapNew: ArraySlice<Int>) {
            guard !gapNew.isEmpty else { return }
            if gapOld.count == 1,
               gapNew.count == 2,
               let oldIdx = gapOld.first,
               let newIdx0 = gapNew.first,
               let newIdx1 = gapNew.last,
               let oldAnchor = oldByLine[oldIdx],
               (newLines[newIdx0] + newLines[newIdx1]).trimmingCharacters(in: .whitespaces)
                == oldLines[oldIdx].trimmingCharacters(in: .whitespaces) {
                result.append(MeetingNoteAnchor(lineIndex: newIdx0, start: oldAnchor.start, end: oldAnchor.end))
                result.append(MeetingNoteAnchor(lineIndex: newIdx1, start: oldAnchor.start, end: oldAnchor.end))
                return
            }
            for (offset, newIdx) in gapNew.enumerated() {
                let oldIdx = offset < gapOld.count ? gapOld[gapOld.index(gapOld.startIndex, offsetBy: offset)] : nil
                appendUpdatedOrNewAnchor(oldIdx: oldIdx, newIdx: newIdx)
            }
        }

        if !oldMidNonBlank.isEmpty || !newMidNonBlank.isEmpty {
            let matches = alignedNonBlankLineMatches(
                oldLines: oldLines,
                oldIndices: oldMidNonBlank,
                newLines: newLines,
                newIndices: newMidNonBlank
            )
            var oldCursor = 0
            var newCursor = 0
            for (matchOld, matchNew) in matches {
                reconcileGap(oldMidNonBlank[oldCursor ..< matchOld], newMidNonBlank[newCursor ..< matchNew])
                let oldIdx = oldMidNonBlank[matchOld]
                let newIdx = newMidNonBlank[matchNew]
                if let existing = oldByLine[oldIdx] {
                    result.append(MeetingNoteAnchor(lineIndex: newIdx, start: existing.start, end: existing.end))
                }
                oldCursor = matchOld + 1
                newCursor = matchNew + 1
            }
            reconcileGap(
                oldMidNonBlank[oldCursor ..< oldMidNonBlank.count],
                newMidNonBlank[newCursor ..< newMidNonBlank.count]
            )
        }

        var deduplicated: [Int: MeetingNoteAnchor] = [:]
        for anchor in result {
            guard (0 ..< newLines.count).contains(anchor.lineIndex),
                  !isBlankNoteLine(newLines[anchor.lineIndex]),
                  deduplicated[anchor.lineIndex] == nil else {
                continue
            }
            deduplicated[anchor.lineIndex] = anchor
        }
        return deduplicated.values.sorted { $0.lineIndex < $1.lineIndex }
    }

    private static func alignedNonBlankLineMatches(
        oldLines: [String],
        oldIndices: [Int],
        newLines: [String],
        newIndices: [Int]
    ) -> [(Int, Int)] {
        let m = oldIndices.count
        let n = newIndices.count
        guard m > 0, n > 0 else { return [] }
        if m == 1, n == 1 {
            return oldLines[oldIndices[0]] == newLines[newIndices[0]] ? [(0, 0)] : []
        }

        if m * n <= 250_000 {
            let cols = n + 1
            var dp = [Int32](repeating: 0, count: (m + 1) * cols)
            for i in stride(from: m - 1, through: 0, by: -1) {
                let oldLine = oldLines[oldIndices[i]]
                let rowOffset = i * cols
                let nextRowOffset = (i + 1) * cols
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if oldLine == newLines[newIndices[j]] {
                        dp[rowOffset + j] = dp[nextRowOffset + j + 1] + 1
                    } else {
                        dp[rowOffset + j] = max(dp[nextRowOffset + j], dp[rowOffset + j + 1])
                    }
                }
            }
            var matches: [(Int, Int)] = []
            var i = 0
            var j = 0
            while i < m, j < n {
                if oldLines[oldIndices[i]] == newLines[newIndices[j]] {
                    matches.append((i, j))
                    i += 1
                    j += 1
                } else if dp[(i + 1) * cols + j] >= dp[i * cols + j + 1] {
                    i += 1
                } else {
                    j += 1
                }
            }
            return matches
        }

        var positionsByLine: [String: [Int]] = [:]
        positionsByLine.reserveCapacity(n)
        for (j, newIdx) in newIndices.enumerated() {
            positionsByLine[newLines[newIdx], default: []].append(j)
        }
        var matches: [(Int, Int)] = []
        var minNewPos = 0
        for (i, oldIdx) in oldIndices.enumerated() {
            guard let candidates = positionsByLine[oldLines[oldIdx]],
                  let matchNew = candidates.first(where: { $0 >= minNewPos }) else { continue }
            matches.append((i, matchNew))
            minNewPos = matchNew + 1
        }
        return matches
    }

    public static func normalizedAnchors(_ anchors: [MeetingNoteAnchor], for text: String) -> [MeetingNoteAnchor] {
        let normalizedText = normalized(text)
        guard !normalizedText.isEmpty else { return [] }
        let lines = normalizedText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var byLine: [Int: MeetingNoteAnchor] = [:]
        for anchor in anchors {
            guard (0 ..< lines.count).contains(anchor.lineIndex),
                  !isBlankNoteLine(lines[anchor.lineIndex]),
                  byLine[anchor.lineIndex] == nil else {
                continue
            }
            byLine[anchor.lineIndex] = anchor
        }
        return byLine.values.sorted { $0.lineIndex < $1.lineIndex }
    }

    public static func formattedAnchorRange(start: TimeInterval, end: TimeInterval) -> String {
        let clampedStart = start.isFinite ? max(0, start) : 0
        let clampedEnd = end.isFinite ? max(clampedStart, end) : clampedStart
        let formattedStart = timecode(clampedStart)
        let startSeconds = Int(min(clampedStart, Double(Int.max / 2)))
        let endSeconds = Int(min(clampedEnd, Double(Int.max / 2)))
        if endSeconds - startSeconds < 5 {
            return formattedStart
        }
        return "\(formattedStart)–\(timecode(clampedEnd))"
    }

    public static func resolveAnchorTarget(
        for anchor: MeetingNoteAnchor,
        in segments: [TranscriptSegment],
        lookback: TimeInterval = anchorReactionLookback
    ) -> NoteAnchorTarget? {
        guard !segments.isEmpty else { return nil }
        let ordered = orderedSegments(segments)
        return resolveAnchorTarget(for: anchor, inOrderedSegments: ordered, lookback: lookback)
    }

    public static func anchoredSegmentLinks(
        anchors: [MeetingNoteAnchor],
        notes: String,
        segments: [TranscriptSegment],
        lookback: TimeInterval = anchorReactionLookback
    ) -> [UUID: Int] {
        guard !segments.isEmpty else { return [:] }
        let validAnchors = normalizedAnchors(anchors, for: notes)
        guard !validAnchors.isEmpty else { return [:] }
        let ordered = orderedSegments(segments)
        var links: [UUID: Int] = [:]
        for anchor in validAnchors {
            guard let target = resolveAnchorTarget(for: anchor, inOrderedSegments: ordered, lookback: lookback) else {
                continue
            }
            if links[target.segmentID] == nil {
                links[target.segmentID] = anchor.lineIndex
            }
        }
        return links
    }

    public static func renderMarkdown(notes: String, anchors: [MeetingNoteAnchor]) -> String {
        let normalizedNotes = normalized(notes)
        guard !normalizedNotes.isEmpty else { return "" }
        let validAnchors = normalizedAnchors(anchors, for: normalizedNotes)
        let anchorByLine = Dictionary(uniqueKeysWithValues: validAnchors.map { ($0.lineIndex, $0) })
        let lines = normalizedNotes.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return lines.enumerated().map { index, line in
            guard let anchor = anchorByLine[index] else { return line }
            let hasManualTimecode = tokenize(line).contains {
                if case .timecode = $0 { return true }
                return false
            }
            guard !hasManualTimecode else { return line }
            return "[\(formattedAnchorRange(start: anchor.start, end: anchor.end))] \(line)"
        }.joined(separator: "\n")
    }

    private static func isBlankNoteLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func orderedSegments(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        segments.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.end != $1.end { return $0.end < $1.end }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    private static func resolveAnchorTarget(
        for anchor: MeetingNoteAnchor,
        inOrderedSegments ordered: [TranscriptSegment],
        lookback: TimeInterval
    ) -> NoteAnchorTarget? {
        guard !ordered.isEmpty else { return nil }
        let effectiveStart = anchor.start.isFinite ? max(0, anchor.start) : 0
        let effectiveEnd = anchor.end.isFinite ? max(effectiveStart, anchor.end) : effectiveStart
        let effectiveLookback = lookback.isFinite ? max(0, lookback) : 0
        let windowStart = max(0, effectiveStart - effectiveLookback)
        let windowEnd = effectiveEnd

        var firstOverlapping: TranscriptSegment?
        var highlightedIDs: [UUID] = []
        for segment in ordered {
            if segment.start > windowEnd { break }
            if max(segment.start, segment.end) >= windowStart {
                if firstOverlapping == nil {
                    firstOverlapping = segment
                }
                highlightedIDs.append(segment.id)
            }
        }

        if let first = firstOverlapping {
            let segDuration = max(0, first.end - first.start)
            let offsetInSeg = max(0, effectiveStart - first.start)
            let seekTime = (offsetInSeg <= 15 || segDuration <= 18)
                ? max(0, first.start)
                : max(0, max(first.start, windowStart))
            return NoteAnchorTarget(
                segmentID: first.id,
                seekTime: seekTime,
                highlightedSegmentIDs: highlightedIDs
            )
        }

        guard let fallback = resolveTarget(for: effectiveStart, inOrderedSegments: ordered) else {
            return nil
        }
        return NoteAnchorTarget(
            segmentID: fallback.segmentID,
            seekTime: fallback.seekTime,
            highlightedSegmentIDs: [fallback.segmentID]
        )
    }

    private static func resolveTarget(
        for seconds: TimeInterval,
        inOrderedSegments ordered: [TranscriptSegment]
    ) -> NoteTimestampTarget? {
        guard !ordered.isEmpty else { return nil }
        let effectiveSeconds = (seconds.isFinite && seconds >= 0) ? seconds : 0
        if let covering = ordered.first(where: {
            $0.start <= effectiveSeconds && effectiveSeconds <= max($0.start, $0.end)
        }) {
            let segDuration = max(0, covering.end - covering.start)
            let offsetInSeg = effectiveSeconds - covering.start
            let seekTime = (offsetInSeg <= 15.0 || segDuration <= 18.0)
                ? max(0, covering.start)
                : max(0, max(covering.start, effectiveSeconds - 4.0))
            return NoteTimestampTarget(segmentID: covering.id, seekTime: seekTime)
        }

        let prev = ordered.last(where: { max($0.start, $0.end) < effectiveSeconds })
        if let prev, effectiveSeconds - max(prev.start, prev.end) <= 6.0 {
            let prevEnd = max(prev.start, prev.end)
            let prevDuration = max(0, prevEnd - prev.start)
            let seekTime = prevDuration <= 18.0
                ? max(0, prev.start)
                : max(0, max(prev.start, prevEnd - 6.0))
            return NoteTimestampTarget(segmentID: prev.id, seekTime: seekTime)
        }

        let next = ordered.first(where: { $0.start > effectiveSeconds })
        if let next {
            return NoteTimestampTarget(segmentID: next.id, seekTime: max(0, next.start))
        }
        let fallback = prev!
        return NoteTimestampTarget(segmentID: fallback.id, seekTime: max(0, effectiveSeconds - 4.0))
    }
}
