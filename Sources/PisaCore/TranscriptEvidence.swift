import Foundation

/// Evidence from the saved meeting and its current audio inventory, for MCP readers.
public enum TranscriptEvidence {
    public enum ProcessingStatus: String, Codable, Equatable, Sendable {
        case recorded, processing, ready, stopped, interrupted, failed

        public init(_ meeting: Meeting) {
            self.init(status: meeting.status, error: meeting.error)
        }

        public init(status: MeetingStatus, error: String?) {
            switch status {
            case .recorded: self = .recorded
            case .processing: self = .processing
            case .ready: self = .ready
            case .failed:
                switch error {
                case TranscriptionStatus.stoppedMessage, TranscriptionStatus.legacyStoppedMessage:
                    self = .stopped
                case TranscriptionStatus.interruptedMessage:
                    self = .interrupted
                default:
                    self = .failed
                }
            }
        }
    }

    public enum AudioAvailability: String, Codable, Equatable, Sendable {
        case available, missing, partial, none

        var warning: String? {
            switch self {
            case .available: return nil
            case .missing: return "audio_missing"
            case .partial: return "audio_partially_available"
            case .none: return "no_audio_references"
            }
        }
    }

    public static func computeAudioAvailability(
        for meeting: Meeting,
        library: MeetingLibrary
    ) -> (meeting: AudioAvailability, segments: [UUID: AudioAvailability]) {
        let uniqueNames = Set(meeting.audioFiles)
        var availabilityByName: [String: Bool] = [:]
        availabilityByName.reserveCapacity(uniqueNames.count)
        for name in uniqueNames {
            availabilityByName[name] = audioFileAvailable(name, library: library)
        }
        let meetingAvailability: AudioAvailability
        if uniqueNames.isEmpty {
            meetingAvailability = .none
        } else {
            let availableCount = uniqueNames.count { availabilityByName[$0] == true }
            if availableCount == 0 {
                meetingAvailability = .missing
            } else {
                meetingAvailability = availableCount == uniqueNames.count ? .available : .partial
            }
        }
        let first = meeting.audioFiles.first
        let micTrack = meeting.audioFiles.first { $0.contains("-mic.") }
        let remoteTrack = meeting.audioFiles.first { $0.contains("-remote.") }
        var segmentsAvailability: [UUID: AudioAvailability] = [:]
        segmentsAvailability.reserveCapacity(meeting.segments.count)
        for segment in meeting.segments {
            let availability: AudioAvailability
            if let first {
                let inferred = segment.speaker == "Я" ? micTrack : remoteTrack
                let name = segment.audioFile ?? inferred ?? first
                availability = (availabilityByName[name] == true) ? .available : .missing
            } else {
                availability = .none
            }
            segmentsAvailability[segment.id] = availability
        }
        return (meeting: meetingAvailability, segments: segmentsAvailability)
    }

    public static func meeting(_ meeting: Meeting, library: MeetingLibrary) -> [String: Any] {
        let unidentifiedCount = meeting.segments.count { speakerIdentification($0.speaker) == "unidentified" }
        let audio = meetingAudio(meeting, library: library)
        var evidence = base(
            processingStatus: ProcessingStatus(meeting),
            liveCommittedUntil: meeting.liveCommittedUntil,
            audio: audio,
            hasText: meeting.segments.contains { hasText($0.text) },
            hasUnidentifiedSpeaker: unidentifiedCount > 0
        )
        evidence["segment_count"] = meeting.segments.count
        evidence["unidentified_speaker_segment_count"] = unidentifiedCount
        return evidence
    }

    public static func meeting(_ meeting: MCPSnapshotMeeting) -> [String: Any] {
        Self.meeting(
            status: meeting.status,
            processingStatus: meeting.processingStatus,
            duration: meeting.duration,
            liveCommittedUntil: meeting.liveCommittedUntil,
            segments: meeting.segments,
            audioAvailability: meeting.audioAvailability
        )
    }

    public static func meeting(
        status: MeetingStatus,
        processingStatus: ProcessingStatus,
        duration: Double,
        liveCommittedUntil: Double?,
        segments: [MCPSnapshotSegment],
        audioAvailability: AudioAvailability
    ) -> [String: Any] {
        _ = status
        _ = duration
        let unidentifiedCount = segments.count { speakerIdentification($0.speaker) == "unidentified" }
        var evidence = base(
            processingStatus: processingStatus,
            liveCommittedUntil: liveCommittedUntil,
            audio: audioAvailability,
            hasText: segments.contains { hasText($0.text) },
            hasUnidentifiedSpeaker: unidentifiedCount > 0
        )
        evidence["segment_count"] = segments.count
        evidence["unidentified_speaker_segment_count"] = unidentifiedCount
        return evidence
    }

    public static func segment(_ segment: TranscriptSegment, meeting: Meeting, library: MeetingLibrary) -> [String: Any] {
        let identification = speakerIdentification(segment.speaker)
        let audio = segmentAudio(segment, meeting: meeting, library: library)
        var evidence = base(
            processingStatus: ProcessingStatus(meeting),
            liveCommittedUntil: meeting.liveCommittedUntil,
            audio: audio,
            hasText: hasText(segment.text),
            hasUnidentifiedSpeaker: identification == "unidentified"
        )
        evidence["speaker_identification"] = identification
        return evidence
    }

    public static func segment(_ segment: MCPSnapshotSegment, in meeting: MCPSnapshotMeeting) -> [String: Any] {
        Self.segment(
            segment,
            processingStatus: meeting.processingStatus,
            duration: meeting.duration,
            liveCommittedUntil: meeting.liveCommittedUntil,
            audioAvailability: segment.audioAvailability
        )
    }

    public static func segment(
        _ segment: MCPSnapshotSegment,
        processingStatus: ProcessingStatus,
        duration: Double,
        liveCommittedUntil: Double?,
        audioAvailability: AudioAvailability
    ) -> [String: Any] {
        _ = duration
        let identification = speakerIdentification(segment.speaker)
        var evidence = base(
            processingStatus: processingStatus,
            liveCommittedUntil: liveCommittedUntil,
            audio: audioAvailability,
            hasText: hasText(segment.text),
            hasUnidentifiedSpeaker: identification == "unidentified"
        )
        evidence["speaker_identification"] = identification
        return evidence
    }

    private static func base(
        processingStatus: ProcessingStatus,
        liveCommittedUntil: Double?,
        audio: AudioAvailability,
        hasText: Bool,
        hasUnidentifiedSpeaker: Bool
    ) -> [String: Any] {
        let checkpoint = liveCommittedUntil.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let state: String
        var warnings = ["recording_coverage_not_measured"]
        switch processingStatus {
        case .recorded: state = "pending"
        case .processing: state = liveCommittedUntil == nil ? "processing" : "draft"
        case .ready: state = liveCommittedUntil == nil ? "final" : "draft"
        case .stopped, .interrupted, .failed:
            state = (checkpoint ?? 0) > 0 ? "partial" : processingStatus.rawValue
            warnings.append("processing_\(processingStatus.rawValue)")
        }

        if liveCommittedUntil != nil && checkpoint == nil { warnings.append("invalid_live_checkpoint") }
        if !hasText { warnings.append("no_transcript_text") }
        if hasUnidentifiedSpeaker { warnings.append("unidentified_speaker") }
        if let warning = audio.warning { warnings.append(warning) }

        var evidence: [String: Any] = [
            "processing_status": processingStatus.rawValue,
            "transcript_state": state,
            // A finished pipeline can still have missed speech or produced no text.
            "transcript_complete": state == "final",
            "recording_coverage": "unknown",
            "recognition_confidence": "not_measured",
            "human_verification": "unknown",
            "audio_availability": audio.rawValue,
            "audio_playability": "not_checked",
            "warnings": warnings
        ]
        if let checkpoint { evidence["live_committed_until_seconds"] = checkpoint }
        return evidence
    }

    private static func hasText(_ text: String) -> Bool {
        text.contains { !$0.isWhitespace }
    }

    private static func speakerIdentification(_ speaker: String) -> String {
        let words = speaker.split(whereSeparator: \.isWhitespace)
        if words.isEmpty || words == ["Собеседники"] { return "unidentified" }
        if words == ["Я"] { return "self" }
        if words.count == 2, words[0] == "Спикер", let number = Int(words[1]), number > 0 { return "unidentified" }
        return "named"
    }

    private static func meetingAudio(_ meeting: Meeting, library: MeetingLibrary) -> AudioAvailability {
        let names = Set(meeting.audioFiles)
        guard !names.isEmpty else { return .none }
        let available = names.count { audioFileAvailable($0, library: library) }
        if available == 0 { return .missing }
        return available == names.count ? .available : .partial
    }

    private static func segmentAudio(_ segment: TranscriptSegment, meeting: Meeting, library: MeetingLibrary) -> AudioAvailability {
        // Removing audio clears the inventory and can leave old segment references behind.
        guard let first = meeting.audioFiles.first else { return .none }
        let trackSuffix = segment.speaker == "Я" ? "-mic." : "-remote."
        let name = segment.audioFile ?? meeting.audioFiles.first { $0.contains(trackSuffix) } ?? first
        guard meeting.audioFiles.contains(name) else { return .missing }
        return audioFileAvailable(name, library: library) ? .available : .missing
    }

    // Inventory checks do not open recordings or assess playback and time range coverage.
    private static func audioFileAvailable(_ name: String, library: MeetingLibrary) -> Bool {
        guard let url = try? library.audioURL(name),
              let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isReadableKey, .fileSizeKey]) else { return false }
        return attributes.isRegularFile == true && attributes.isSymbolicLink == false
            && attributes.isReadable == true && (attributes.fileSize ?? 0) > 0
    }
}
