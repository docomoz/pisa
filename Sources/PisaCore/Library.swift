import Foundation

public enum MeetingLibraryMutation: Sendable {
    case meetingSaved(Meeting)
    case meetingDeleted(UUID)
    case meetingsUpdated([Meeting])
    case foldersSaved([MeetingFolder])
    case preferencesSaved(Preferences)
    case audioRemoved(Meeting)
}

public final class MeetingLibrary: @unchecked Sendable {
    private final class WeakLockBox {
        weak var lock: NSRecursiveLock?
        init(_ lock: NSRecursiveLock) { self.lock = lock }
    }

    private final class LockRegistry: @unchecked Sendable {
        private let guardLock = NSLock()
        private var locksByRoot: [String: WeakLockBox] = [:]

        func lock(for root: URL) -> NSRecursiveLock {
            let key = root.standardizedFileURL.resolvingSymlinksInPath().path
            guardLock.lock()
            defer { guardLock.unlock() }
            if let existing = locksByRoot[key]?.lock {
                return existing
            }
            let created = NSRecursiveLock()
            locksByRoot = locksByRoot.filter { $0.value.lock != nil }
            locksByRoot[key] = WeakLockBox(created)
            return created
        }
    }

    private static let lockRegistry = LockRegistry()

    private static func sharedIOLock(for root: URL) -> NSRecursiveLock {
        lockRegistry.lock(for: root)
    }

    public let root: URL
    private let ioLock: NSRecursiveLock
    private let observerLock = NSLock()
    private var mutationObserver: (@Sendable (MeetingLibraryMutation) -> Void)?
    public var audioDirectory: URL { root.appendingPathComponent("Audio", isDirectory: true) }
    public var meetingsDirectory: URL { root.appendingPathComponent("Meetings", isDirectory: true) }
    public init(root: URL) throws {
        self.root = root
        self.ioLock = Self.sharedIOLock(for: root)
        for dir in [root, audioDirectory, meetingsDirectory] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    public func setMutationObserver(_ observer: (@Sendable (MeetingLibraryMutation) -> Void)?) {
        observerLock.lock()
        mutationObserver = observer
        observerLock.unlock()
    }

    private func notifyMutation(_ mutation: MeetingLibraryMutation) {
        observerLock.lock()
        let observer = mutationObserver
        observerLock.unlock()
        observer?(mutation)
    }

    private func withIOLock<T>(_ body: () throws -> T) rethrows -> T {
        ioLock.lock()
        defer { ioLock.unlock() }
        return try body()
    }
    public struct LoadReport: Sendable {
        public let meetings: [Meeting]
        public let skippedFiles: [String]
    }

    public func loadAll(includeDeleted: Bool = false) throws -> LoadReport {
        let urls = try FileManager.default.contentsOfDirectory(at: meetingsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let decoder = JSONDecoder()
        var meetings: [Meeting] = []
        var skippedFiles: [String] = []
        for url in urls {
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch where Self.fileIsMissing(error) {
                continue
            }
            do {
                let meeting = try decoder.decode(Meeting.self, from: data)
                if includeDeleted || meeting.deletedAt == nil {
                    meetings.append(meeting)
                }
            } catch {
                if Self.isPermissionDenied(error) { throw error }
                skippedFiles.append(url.lastPathComponent)
            }
        }
        meetings.sort { $0.date > $1.date }
        return LoadReport(meetings: meetings, skippedFiles: skippedFiles)
    }

    public func all(includeDeleted: Bool = false) throws -> [Meeting] {
        try loadAll(includeDeleted: includeDeleted).meetings
    }
    public func read(_ id: UUID) throws -> Meeting {
        try withIOLock {
            try JSONDecoder().decode(Meeting.self, from: Data(contentsOf: meetingsDirectory.appendingPathComponent(id.uuidString + ".json")))
        }
    }
    private func writeMeeting(_ meeting: Meeting) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try ProtectedFileWrite.write(
            encoder.encode(meeting),
            to: meetingsDirectory.appendingPathComponent(meeting.id.uuidString + ".json")
        )
    }

    public func save(_ meeting: Meeting) throws {
        try withIOLock {
            try writeMeeting(meeting)
            notifyMutation(.meetingSaved(meeting))
        }
    }
    @discardableResult
    public func applyGeneratedTitle(
        _ title: String,
        to id: UUID,
        expectedSegmentTexts: [String]
    ) throws -> Meeting? {
        try withIOLock {
            var latest = try read(id)
            guard latest.deletedAt == nil,
                  latest.segments.map(\.text) == expectedSegmentTexts,
                  latest.applyGeneratedTitle(title) else {
                return nil
            }
            try writeMeeting(latest)
            notifyMutation(.meetingSaved(latest))
            return latest
        }
    }
    private func updateMeetingWithoutNotification(
        _ id: UUID,
        mutate: (inout Meeting) -> Bool
    ) throws -> Meeting? {
        var latest: Meeting
        do {
            latest = try read(id)
        } catch where Self.fileIsMissing(error) {
            return nil
        }
        guard mutate(&latest) else { return nil }
        try writeMeeting(latest)
        return latest
    }
    @discardableResult
    public func updateMeetingIfPresent(
        _ id: UUID,
        mutate: (inout Meeting) -> Bool
    ) throws -> Meeting? {
        try withIOLock {
            guard let latest = try updateMeetingWithoutNotification(id, mutate: mutate) else { return nil }
            notifyMutation(.meetingSaved(latest))
            return latest
        }
    }
    @discardableResult
    public func clearFolder(_ folderID: UUID, for meetingIDs: [UUID]) throws -> [Meeting] {
        try withIOLock {
            var updated: [Meeting] = []
            defer {
                if !updated.isEmpty {
                    notifyMutation(.meetingsUpdated(updated))
                }
            }
            for id in meetingIDs {
                if let meeting = try updateMeetingWithoutNotification(id, mutate: { latest in
                    guard latest.folderID == folderID else { return false }
                    latest.folderID = nil
                    return true
                }) {
                    updated.append(meeting)
                }
            }
            return updated
        }
    }
    @discardableResult
    public func updateSegmentSpeakers(
        in id: UUID,
        speakerBySegmentID: [UUID: String],
        preserveMissingAudioTrackOnSpeakerRoleChange: Bool = false
    ) throws -> (updated: Meeting, previousSpeakers: [UUID: String])? {
        guard !speakerBySegmentID.isEmpty else { return nil }
        var previousSpeakers: [UUID: String] = [:]
        guard let updated = try updateMeetingIfPresent(id, mutate: { latest in
            previousSpeakers.removeAll(keepingCapacity: true)
            for index in latest.segments.indices {
                let segment = latest.segments[index]
                guard let newSpeaker = speakerBySegmentID[segment.id] else { continue }
                let oldSpeaker = segment.speaker
                guard oldSpeaker != newSpeaker else { continue }
                previousSpeakers[segment.id] = oldSpeaker
                if preserveMissingAudioTrackOnSpeakerRoleChange,
                   segment.audioFile == nil,
                   (oldSpeaker == "Я") != (newSpeaker == "Я") {
                    latest.segments[index].audioFile = latest.audioFiles.first {
                        oldSpeaker == "Я" ? $0.contains("-mic.") : $0.contains("-remote.")
                    } ?? latest.audioFiles.first
                }
                latest.segments[index].speaker = newSpeaker
            }
            return !previousSpeakers.isEmpty
        }) else {
            return nil
        }
        return (updated, previousSpeakers)
    }
    func batchTranscriptionURL(_ id: UUID) -> URL {
        meetingsDirectory.appendingPathComponent(id.uuidString + ".transcription")
    }

    func discardBatchTranscription(_ id: UUID) throws {
        let checkpoint = batchTranscriptionURL(id)
        for file in [checkpoint.appendingPathExtension("audio"), checkpoint] {
            do { try FileManager.default.removeItem(at: file) }
            catch where Self.fileIsMissing(error) {}
        }
    }

    /// Remove only a failed startup journal; never discard existing audio or a transcript.
    public func discardEmptyDraft(_ meeting: Meeting) throws {
        guard meeting.segments.isEmpty else { return }
        for name in meeting.audioFiles {
            if FileManager.default.fileExists(atPath: try audioURL(name).path) { return }
        }
        try withIOLock {
            let path = meetingsDirectory.appendingPathComponent(meeting.id.uuidString + ".json")
            if FileManager.default.fileExists(atPath: path.path) {
                try FileManager.default.removeItem(at: path)
                notifyMutation(.meetingDeleted(meeting.id))
            }
        }
        discardCachedWaveform(meeting.id)
    }
    /// Only trashed meetings may be purged; shared audio remains available to other meetings.
    public func purgeTrashed(_ id: UUID) throws {
        try purgeTrashed(id, referenceSnapshot: nil)
    }

    func purgeTrashed(_ id: UUID, referenceSnapshot: AudioFileReferenceSnapshot?) throws {
        let meeting = try read(id)
        guard meeting.deletedAt != nil else { throw PisaError.message("Запись не находится в корзине") }
        let candidates = Set(meeting.audioFiles)
        if !candidates.isEmpty, Self.isSafeDirectory(audioDirectory) {
            let snapshot = try referenceSnapshot ?? audioFileReferenceSnapshot()
            let shared = snapshot.protectedFiles(excluding: id, candidates: candidates)
            for name in candidates where !shared.contains(name) {
                guard Self.isValidStoredFileName(name),
                      let url = try? audioURL(name),
                      Self.isSafeRegularFile(url, in: audioDirectory) else { continue }
                do { try FileManager.default.removeItem(at: url) }
                catch where Self.fileIsMissing(error) {}
            }
        }
        try discardBatchTranscription(id)
        discardCachedWaveform(id)
        try withIOLock {
            try FileManager.default.removeItem(at: meetingsDirectory.appendingPathComponent(id.uuidString + ".json"))
            notifyMutation(.meetingDeleted(id))
        }
    }
    public func folders() throws -> [MeetingFolder] {
        let url = root.appendingPathComponent("folders.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode(LossyDecodableArray<MeetingFolder>.self, from: Data(contentsOf: url)).elements
    }
    public func saveFolders(_ folders: [MeetingFolder]) throws {
        try withIOLock {
            try JSONEncoder().encode(folders).write(to: root.appendingPathComponent("folders.json"), options: .atomic)
            notifyMutation(.foldersSaved(folders))
        }
    }
    public func preferences() throws -> Preferences {
        let path = root.appendingPathComponent("preferences.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return Preferences() }
        return try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: path))
    }
    public func savePreferences(_ preferences: Preferences) throws {
        try withIOLock {
            try JSONEncoder().encode(preferences).write(to: root.appendingPathComponent("preferences.json"), options: .atomic)
            notifyMutation(.preferencesSaved(preferences))
        }
    }
    public func voices() throws -> [VoiceProfile] {
        let url = root.appendingPathComponent("voices.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode(LossyDecodableArray<VoiceProfile>.self, from: Data(contentsOf: url)).elements
    }
    public func saveVoices(_ voices: [VoiceProfile]) throws {
        try JSONEncoder().encode(voices).write(to: root.appendingPathComponent("voices.json"), options: .atomic)
    }
    public static func isValidStoredFileName(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.contains("/")
            && !name.contains("\\")
            && !name.contains("\0")
            && !name.contains("..")
            && name == URL(fileURLWithPath: name).lastPathComponent
    }
    public static func isSafeDirectory(_ directory: URL) -> Bool {
        guard let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
    public static func isSafeRegularFile(_ url: URL, in directory: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isRegularFile == true
            && values.isSymbolicLink != true
            && url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
                == directory.resolvingSymlinksInPath().standardizedFileURL
    }
    public func audioURL(_ name: String) throws -> URL {
        guard Self.isValidStoredFileName(name) else { throw PisaError.message("Некорректное имя аудиофайла") }
        return audioDirectory.appendingPathComponent(name)
    }
}

struct LibraryStorageUsage: Sendable {
    let audioFiles: [String: Int64]
    let audioBytes: Int64
    let meetingBytes: Int64
    let otherBytes: Int64

    var totalBytes: Int64 { audioBytes + meetingBytes + otherBytes }

    func cleanupPlan(olderThan cutoff: Date, meetings: [Meeting], excluding: Set<UUID>) -> AudioCleanupPlan {
        var owners: [String: Int] = [:]
        for meeting in meetings {
            for name in Set(meeting.audioFiles) { owners[name, default: 0] += 1 }
        }

        var filesByMeeting: [UUID: [String]] = [:]
        var bytes: Int64 = 0
        for meeting in meetings where meeting.date < cutoff && meeting.status == .ready
            && meeting.liveCommittedUntil == nil && !excluding.contains(meeting.id) {
            let names = meeting.audioFiles.filter { owners[$0] == 1 && audioFiles[$0] != nil }
            guard !names.isEmpty, meeting.segments.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { continue }
            filesByMeeting[meeting.id] = names
            bytes += Set(names).reduce(0) { $0 + (audioFiles[$1] ?? 0) }
        }
        return AudioCleanupPlan(cutoff: cutoff, filesByMeeting: filesByMeeting, bytes: bytes)
    }
}

struct AudioCleanupPlan: Identifiable {
    let cutoff: Date
    let filesByMeeting: [UUID: [String]]
    let bytes: Int64

    var id: Date { cutoff }
}

struct AudioFileReferenceSnapshot: Sendable {
    private(set) var ownersByFile: [String: Set<UUID>]
    let protectsAllCandidates: Bool
    let protectedFilesWithoutOwner: Set<String>

    mutating func removeOwner(_ meetingID: UUID) {
        for key in Array(ownersByFile.keys) {
            guard var owners = ownersByFile[key], owners.remove(meetingID) != nil else { continue }
            if owners.isEmpty {
                ownersByFile.removeValue(forKey: key)
            } else {
                ownersByFile[key] = owners
            }
        }
    }

    func protectedFiles(excluding meetingID: UUID, candidates: Set<String>) -> Set<String> {
        knownSharedFiles(excluding: meetingID, candidates: candidates)
            .union(unverifiedFiles(excluding: meetingID, candidates: candidates))
    }

    func knownSharedFiles(excluding meetingID: UUID, candidates: Set<String>) -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        var shared: Set<String> = []
        for name in candidates {
            if let owners = ownersByFile[name], owners.contains(where: { $0 != meetingID }) {
                shared.insert(name)
            }
        }
        return shared
    }

    func unverifiedFiles(excluding meetingID: UUID, candidates: Set<String>) -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        let known = knownSharedFiles(excluding: meetingID, candidates: candidates)
        let remaining = candidates.subtracting(known)
        if protectsAllCandidates { return remaining }
        return remaining.intersection(protectedFilesWithoutOwner)
    }
}

private struct MeetingAudioReference: Decodable {
    let id: UUID
    let audioFiles: [String]?
}

extension MeetingLibrary {
    func audioSize(for meeting: Meeting) -> Int64? {
        var total: Int64 = 0
        for name in Set(meeting.audioFiles) {
            guard let url = try? audioURL(name),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else { return nil }
            total += Int64(size)
        }
        return total
    }

    func storageUsage() throws -> LibraryStorageUsage {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
                                         .fileAllocatedSizeKey, .fileSizeKey]
        var scanError: Error?
        guard let files = manager.enumerator(at: root, includingPropertiesForKeys: Array(keys), errorHandler: { _, error in
            scanError = error
            return Self.fileIsMissing(error)
        }) else { throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: root]) }

        let rootDepth = root.standardizedFileURL.pathComponents.count
        var audioFiles: [String: Int64] = [:]
        var audioBytes: Int64 = 0
        var meetingBytes: Int64 = 0
        var otherBytes: Int64 = 0
        for case let url as URL in files {
            try Task.checkCancellation()
            let values: URLResourceValues
            do { values = try url.resourceValues(forKeys: keys) }
            catch where Self.fileIsMissing(error) { continue }
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let path = url.standardizedFileURL.pathComponents.dropFirst(rootDepth)
            let bytes = Self.allocatedBytes(values)
            switch path.first {
            case "Audio":
                audioBytes += bytes
                if path.count == 2, (try? audioURL(url.lastPathComponent)) != nil {
                    audioFiles[url.lastPathComponent] = bytes
                }
            case "Meetings":
                meetingBytes += bytes
            default:
                otherBytes += bytes
            }
        }
        if let scanError, !Self.fileIsMissing(scanError) { throw scanError }
        return LibraryStorageUsage(audioFiles: audioFiles, audioBytes: audioBytes, meetingBytes: meetingBytes, otherBytes: otherBytes)
    }

    func audioFileReferenceSnapshot() throws -> AudioFileReferenceSnapshot {
        let urls = try FileManager.default.contentsOfDirectory(at: meetingsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let decoder = JSONDecoder()
        var ownersByFile: [String: Set<UUID>] = [:]
        var protectsAllCandidates = false
        var protectedFilesWithoutOwner: Set<String> = []
        for url in urls {
            try Task.checkCancellation()
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch where Self.fileIsMissing(error) {
                continue
            }
            if data.isEmpty { continue }
            do {
                let reference = try decoder.decode(MeetingAudioReference.self, from: data)
                for name in reference.audioFiles ?? [] {
                    ownersByFile[name, default: []].insert(reference.id)
                }
            } catch {
                if Self.isPermissionDenied(error) { throw error }
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let audioFiles = object["audioFiles"] as? [String] else {
                    protectsAllCandidates = true
                    continue
                }
                if let rawID = object["id"] as? String, let uuid = UUID(uuidString: rawID) {
                    for name in audioFiles {
                        ownersByFile[name, default: []].insert(uuid)
                    }
                } else {
                    protectedFilesWithoutOwner.formUnion(audioFiles)
                }
            }
        }
        return AudioFileReferenceSnapshot(
            ownersByFile: ownersByFile,
            protectsAllCandidates: protectsAllCandidates,
            protectedFilesWithoutOwner: protectedFilesWithoutOwner
        )
    }

    func removeAudio(
        from meeting: Meeting,
        names: Set<String>,
        keepingFiles shared: Set<String> = [],
        referenceSnapshot: AudioFileReferenceSnapshot? = nil,
        beforeCommit: (@Sendable () -> Void)? = nil
    ) throws -> (meeting: Meeting, bytes: Int64, failedFiles: Int) {
        let initial = try withIOLock {
            let latest = try read(meeting.id)
            guard latest.audioFiles == meeting.audioFiles else {
                throw PisaError.message("Список аудиофайлов встречи изменился")
            }
            return latest
        }
        guard Self.isSafeDirectory(audioDirectory) else {
            throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSURLErrorKey: audioDirectory])
        }
        let requested = names.intersection(initial.audioFiles)
        let candidates = requested.subtracting(shared)
        var knownShared = shared.intersection(requested)
        var unverified: Set<String> = []
        if !candidates.isEmpty {
            let snapshot = try referenceSnapshot ?? audioFileReferenceSnapshot()
            knownShared.formUnion(snapshot.knownSharedFiles(excluding: initial.id, candidates: candidates))
            unverified = snapshot.unverifiedFiles(excluding: initial.id, candidates: candidates)
        }
        var removed = knownShared
        var bytes: Int64 = 0
        var failedFiles = unverified.count
        for name in requested.subtracting(knownShared).subtracting(unverified) {
            do {
                let url = try audioURL(name)
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
                                                              .fileAllocatedSizeKey, .fileSizeKey])
                guard Self.isSafeRegularFile(url, in: audioDirectory) else {
                    failedFiles += 1
                    continue
                }
                try FileManager.default.removeItem(at: url)
                removed.insert(name)
                bytes += Self.allocatedBytes(values)
            } catch where Self.fileIsMissing(error) {
                removed.insert(name)
            } catch {
                failedFiles += 1
            }
        }
        beforeCommit?()
        var removedOriginal = false
        let updated: Meeting = try withIOLock {
            let latestOnDisk = try read(meeting.id)
            var next = latestOnDisk
            var didWrite = false
            if !removed.isEmpty {
                next.audioFiles.removeAll { removed.contains($0) }
                for name in removed { next.audioOffsets[name] = nil }
                removedOriginal = removed.contains { !$0.contains(".clean.") }
                if removedOriginal { next.interruptedBatchProgress = nil }
                if next != latestOnDisk {
                    try writeMeeting(next)
                    didWrite = true
                }
            }
            if didWrite {
                notifyMutation(.audioRemoved(next))
            }
            return next
        }
        if removedOriginal {
            try? discardBatchTranscription(updated.id)
            discardCachedWaveform(updated.id)
        }
        return (updated, bytes, failedFiles)
    }

    private static func allocatedBytes(_ values: URLResourceValues) -> Int64 {
        Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
    }

    private static func fileIsMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)
    }

    public static func isPermissionDenied(_ error: Error) -> Bool {
        var current = error as NSError
        for _ in 0..<16 {
            if current.domain == NSCocoaErrorDomain &&
                [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(current.code) {
                return true
            }
            if current.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(current.code) {
                return true
            }
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
            current = underlying
        }
        return false
    }
}

public enum MarkdownExporter {
    private static let exportLock = NSLock()

    public static func render(_ meeting: Meeting, language: ResolvedInterfaceLanguage? = nil) -> String {
        let targetLanguage = language ?? PisaL10n.currentLanguage
        let formatter = ISO8601DateFormatter()
        let title = singleLine(meeting.title)
        let source = PisaL10n.displaySource(meeting.source, language: targetLanguage)
        var text = """
        ---
        id: \(meeting.id.uuidString)
        date: \(formatter.string(from: meeting.date))
        title: \(yamlString(title))
        source: \(yamlString(source))
        duration_seconds: \(meeting.duration)

        """
        let speakers = meeting.speakers.map { PisaL10n.displaySpeakerName($0, language: targetLanguage) }
        if speakers.isEmpty {
            text += "speakers: []\n"
        } else {
            text += "speakers:\n"
            for speaker in speakers { text += "  - \(yamlString(speaker))\n" }
        }
        text += "---\n\n# \(title)\n\n"
        text += PisaL10n.fmt("Источник: %@ · Длительность: %@", language: targetLanguage, source, timecode(meeting.duration)) + "\n\n"
        if !meeting.notes.isEmpty { text += "\(PisaL10n.tr("## Заметки", language: targetLanguage))\n\n\(meeting.notes)\n\n" }
        text += "\(PisaL10n.tr("## Расшифровка", language: targetLanguage))\n\n"
        for s in meeting.segments {
            let speaker = PisaL10n.displaySpeakerName(s.speaker, language: targetLanguage)
            text += "**\(timecode(s.start)) · \(speaker)**\n\n\(typographicText(s.text))\n\n"
        }
        return text
    }
    /// Refresh the existing note by meeting ID so renaming a meeting preserves its links.
    public static func export(_ meeting: Meeting, to folder: URL, timeZone: TimeZone = .current) throws -> URL {
        exportLock.lock()
        defer { exportLock.unlock() }

        let markdown = render(meeting)
        if let existing = try changeExistingExport(for: meeting, in: folder, options: .forReplacing, change: {
            try markdown.write(to: $0, atomically: true, encoding: .utf8)
        }) {
            return existing
        }

        let files = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH-mm"
        let stamp = formatter.string(from: meeting.date)
        let directory = monthDirectory(for: stamp, in: folder)

        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let stem = "\(stamp) — \(fileTitle(meeting.title))"
        var suffix = 1
        var url = directory.appendingPathComponent("\(stem).md")
        while files.fileExists(atPath: url.path) {
            suffix += 1
            url = directory.appendingPathComponent("\(stem) (\(suffix)).md")
        }
        // Publish a complete file without replacing a note created after the collision check.
        let staged = directory.appendingPathComponent(".pisa-\(UUID().uuidString).tmp")
        defer { try? files.removeItem(at: staged) }
        try markdown.write(to: staged, atomically: true, encoding: .utf8)
        try files.moveItem(at: staged, to: url)
        return url
    }

    /// Move the same note an automatic export would update, preserving any edits in the Trash.
    public static func trashExport(for meeting: Meeting, in folder: URL) throws -> URL? {
        exportLock.lock()
        defer { exportLock.unlock() }

        let files = FileManager.default
        guard files.isReadableFile(atPath: folder.path) else {
            throw CocoaError(.fileReadNoPermission, userInfo: [NSURLErrorKey: folder])
        }
        var trashedURL: NSURL?
        _ = try changeExistingExport(for: meeting, in: folder, options: .forDeleting) {
            try files.trashItem(at: $0, resultingItemURL: &trashedURL)
        }
        return trashedURL as URL?
    }

    private static func changeExistingExport(
        for meeting: Meeting, in folder: URL, options: NSFileCoordinator.WritingOptions, change: (URL) throws -> Void
    ) throws -> URL? {
        let files = FileManager.default
        #if !PISA_APP_STORE
        let legacy = folder.appendingPathComponent("pisya-\(meeting.id.uuidString.lowercased()).md")
        if files.fileExists(atPath: legacy.path), try changeOwnedExport(legacy, id: meeting.id, options: options, change: change) {
            return legacy
        }
        #endif

        // Every possible local date falls within a day of the UTC date.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd"
        let dayLength: TimeInterval = 24 * 60 * 60
        let days = [0, -1, 1].map {
            String(formatter.string(from: meeting.date.addingTimeInterval(Double($0) * dayLength)).prefix(10))
        }
        let daysByDirectory = Dictionary(grouping: days) { monthDirectory(for: $0, in: folder) }
        for (month, possibleDays) in daysByDirectory {
            var isDirectory: ObjCBool = false
            guard files.fileExists(atPath: month.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            if options.contains(.forDeleting) {
                let expected = monthDirectory(for: possibleDays[0], in: folder.resolvingSymlinksInPath())
                guard month.resolvingSymlinksInPath().path == expected.path else { continue }
            }
            let candidates = try files.contentsOfDirectory(at: month, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
            for candidate in candidates where candidate.pathExtension == "md" {
                let name = candidate.lastPathComponent
                let day = String(name.prefix(10))
                let automaticName = name.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}-[0-9]{2} — .+\.md$"#, options: .regularExpression) != nil
                if possibleDays.contains(day), automaticName,
                   try changeOwnedExport(candidate, id: meeting.id, options: options, change: change) {
                    return month.appendingPathComponent(candidate.lastPathComponent)
                }
            }
        }

        return nil
    }

    private static func monthDirectory(for stamp: String, in folder: URL) -> URL {
        folder.appendingPathComponent(String(stamp.prefix(4)), isDirectory: true)
            .appendingPathComponent(String(stamp.dropFirst(5).prefix(2)), isDirectory: true)
    }

    private static func belongsToMeeting(_ url: URL, id: UUID) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { return false }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 32 * 1024
        let data = try file.read(upToCount: limit) ?? Data()
        let prefix = String(decoding: data, as: UTF8.self)
        let lines = prefix.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.first == "---" else { return false }
        let end = lines.dropFirst().firstIndex(of: "---")
        guard let line = lines[1..<(end ?? lines.endIndex)].first(where: { $0.hasPrefix("id:") }) else { return false }
        let value = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        guard UUID(uuidString: value) == id else { return false }
        if end != nil { return true }
        // Large properties can put the closing delimiter beyond the normal read window.
        guard data.count == limit else { return false }
        let fullText = try String(contentsOf: url, encoding: .utf8)
        return fullText.split(whereSeparator: \.isNewline).dropFirst().contains("---")
    }

    private static func changeOwnedExport(
        _ url: URL, id: UUID, options: NSFileCoordinator.WritingOptions, change: (URL) throws -> Void
    ) throws -> Bool {
        guard try belongsToMeeting(url, id: id) else { return false }
        var coordinationError: NSError?
        var result: Result<Bool, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &coordinationError) { coordinated in
            result = Result {
                guard try belongsToMeeting(coordinated, id: id) else { return false }
                try change(coordinated)
                return true
            }
        }
        if let coordinationError { throw coordinationError }
        return try result?.get() ?? false
    }

    private static func singleLine(_ value: String) -> String {
        value.components(separatedBy: CharacterSet.newlines.union(.controlCharacters)).joined(separator: " ")
    }

    private static func yamlString(_ value: String) -> String {
        "'" + singleLine(value).replacingOccurrences(of: "'", with: "''") + "'"
    }

    private static func fileTitle(_ title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|[]#^")
        let clean = singleLine(title).components(separatedBy: forbidden).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let trim = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".-"))
        var result = ""
        for character in clean.trimmingCharacters(in: trim) {
            guard result.utf8.count + String(character).utf8.count <= 160 else { break }
            result.append(character)
        }
        result = result.trimmingCharacters(in: trim)
        return result.isEmpty ? PisaL10n.tr("Встреча") : result
    }
}

func meetingAudioSizeLabel(_ bytes: Int64, language: ResolvedInterfaceLanguage? = nil) -> String {
    let target = language ?? PisaL10n.currentLanguage
    let gigabytes = bytes >= 1_000_000_000
    let amount = Double(bytes) / (gigabytes ? 1_000_000_000 : 1_000_000)
    let digits = gigabytes || amount < 1 ? 1 : 0
    let value = max(bytes > 0 ? 0.1 : 0, amount)
        .formatted(.number.precision(.fractionLength(0...digits)).locale(target.locale))
    let unit = gigabytes ? (target == .english ? "GB" : "ГБ") : (target == .english ? "MB" : "МБ")
    return "\(value)\u{00a0}\(unit)"
}
