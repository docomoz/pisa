import CryptoKit
import Darwin
import Dispatch
import Foundation

public enum MCPServiceConstants {
    public static let appGroupIdentifier = "7588L9L5P4.com.docomoz.pisa"
    public static let machServiceName = "7588L9L5P4.com.docomoz.pisa.mcp"
    public static let agentPlistName = "com.docomoz.pisa.mcp-agent.plist"
    public static let agentBundleIdentifier = "com.docomoz.pisa.mcp-agent"
    public static let cliBundleIdentifier = "com.docomoz.pisa.mcp"
    public static let appBundleIdentifier = "com.docomoz.pisa"
    public static let teamIdentifier = "7588L9L5P4"
    public static let xpcProtocolVersion = 1
    public static let snapshotSchemaVersion = 1
    public static let maxRequestBytes = 1_048_576
    public static let maxResponseBytes = 16_777_216
    public static let requestTimeoutSeconds: TimeInterval = 15
    public static let agentIdleTimeoutSeconds: TimeInterval = 60

    public static func developerIDRequirement(bundleIdentifiers: [String]) -> String {
        let identifiers = bundleIdentifiers
            .map { "identifier \"\($0)\"" }
            .joined(separator: " or ")
        let identifierClause = bundleIdentifiers.count > 1 ? "(\(identifiers))" : identifiers
        return "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = \"\(teamIdentifier)\" and \(identifierClause)"
    }

    public static var agentCodeSigningRequirement: String {
        developerIDRequirement(bundleIdentifiers: [agentBundleIdentifier])
    }

    public static var clientCodeSigningRequirement: String {
        developerIDRequirement(bundleIdentifiers: [cliBundleIdentifier, appBundleIdentifier])
    }

    public static func defaultAppGroupMCPRoot() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
            .appendingPathComponent("MCP", isDirectory: true)
    }

    public static func bundleBuildVersion(from bundle: Bundle = .main) -> String {
        let info = bundle.infoDictionary
        let shortVersion = (info?["CFBundleShortVersionString"] as? String) ?? ""
        let bundleVersion = (info?["CFBundleVersion"] as? String) ?? ""
        return "\(shortVersion)-\(bundleVersion)"
    }
}

public struct MCPSnapshotSegment: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let start: Double
    public let end: Double
    public let speaker: String
    public let text: String
    public let audioAvailability: TranscriptEvidence.AudioAvailability

    public init(
        id: UUID,
        start: Double,
        end: Double,
        speaker: String,
        text: String,
        audioAvailability: TranscriptEvidence.AudioAvailability
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.speaker = speaker
        self.text = text
        self.audioAvailability = audioAvailability
    }
}

extension MCPSnapshotSegment: SearchableSegmentData {}

public struct MCPSnapshotFolder: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }

    public init(from folder: MeetingFolder) {
        self.id = folder.id
        self.name = folder.name
    }
}

public struct MCPSnapshotMeeting: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let date: Date
    public let duration: TimeInterval
    public let status: MeetingStatus
    public let source: String
    public let processingStatus: TranscriptEvidence.ProcessingStatus
    public let folderID: UUID?
    public let notes: String
    public let liveCommittedUntil: TimeInterval?
    public let audioAvailability: TranscriptEvidence.AudioAvailability
    public let segments: [MCPSnapshotSegment]

    public init(
        id: UUID,
        title: String,
        date: Date,
        duration: TimeInterval,
        status: MeetingStatus,
        source: String,
        processingStatus: TranscriptEvidence.ProcessingStatus,
        folderID: UUID?,
        notes: String,
        liveCommittedUntil: TimeInterval?,
        audioAvailability: TranscriptEvidence.AudioAvailability,
        segments: [MCPSnapshotSegment]
    ) {
        self.id = id
        self.title = title
        self.date = date
        self.duration = duration
        self.status = status
        self.source = source
        self.processingStatus = processingStatus
        self.folderID = folderID
        self.notes = notes
        self.liveCommittedUntil = liveCommittedUntil
        self.audioAvailability = audioAvailability
        self.segments = segments
    }

    public init(from meeting: Meeting, library: MeetingLibrary) {
        let availability = TranscriptEvidence.computeAudioAvailability(for: meeting, library: library)
        self.id = meeting.id
        self.title = meeting.title
        self.date = meeting.date
        self.duration = meeting.duration.isFinite ? meeting.duration : 0
        self.status = meeting.status
        self.source = meeting.source
        self.processingStatus = TranscriptEvidence.ProcessingStatus(meeting)
        self.folderID = meeting.folderID
        self.notes = meeting.notes
        self.liveCommittedUntil = meeting.liveCommittedUntil.map { $0.isFinite ? $0 : -1 }
        self.audioAvailability = availability.meeting
        self.segments = meeting.segments.map { segment in
            MCPSnapshotSegment(
                id: segment.id,
                start: segment.start,
                end: segment.end,
                speaker: segment.speaker,
                text: segment.text,
                audioAvailability: availability.segments[segment.id] ?? .none
            )
        }
    }

    public var speakers: [String] { Array(Set(segments.map(\.speaker))).sorted() }

    public var searchableText: String {
        ([title, source, notes] + segments.map { "\($0.speaker) \($0.text)" }).joined(separator: " ")
    }
}

extension MCPSnapshotMeeting: SearchableMeetingData {
    var isTrashed: Bool { false }
    var searchableSegments: [MCPSnapshotSegment] { segments }
}

public struct MCPSnapshotState: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var mcpEnabled: Bool
    public var syncHealthy: Bool
    public var analyticsEnabled: Bool
    public var revocationEpoch: UInt64
    public var revision: UInt64
    public var foldersObject: String?
    public var meetings: [String: String]
    public var trashedMeetingIDs: [String]
    public var updatedAt: Date

    public init(
        schemaVersion: Int = MCPServiceConstants.snapshotSchemaVersion,
        mcpEnabled: Bool,
        syncHealthy: Bool,
        analyticsEnabled: Bool,
        revocationEpoch: UInt64,
        revision: UInt64,
        foldersObject: String?,
        meetings: [String: String],
        trashedMeetingIDs: [String],
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.mcpEnabled = mcpEnabled
        self.syncHealthy = syncHealthy
        self.analyticsEnabled = analyticsEnabled
        self.revocationEpoch = revocationEpoch
        self.revision = revision
        self.foldersObject = foldersObject
        self.meetings = meetings
        self.trashedMeetingIDs = trashedMeetingIDs
        self.updatedAt = updatedAt
    }
}

public enum MCPSnapshotAvailabilityError: Error, Equatable, Sendable {
    case stateMissing
    case mcpDisabled
    case syncUnhealthy
    case incompatibleSchemaVersion(Int)
    case stateCorrupt
}

enum MCPSnapshotTransactionFailure: Error, Equatable {
    case availability(MCPSnapshotAvailabilityError)
    case invalidArgument(String)
    case meetingInTrash
    case meetingNotFound
    case storageFailure
}

struct MCPSnapshotReadAccess {
    let state: MCPSnapshotState
    private let store: MCPSnapshotStore

    fileprivate init(state: MCPSnapshotState, store: MCPSnapshotStore) {
        self.state = state
        self.store = store
    }

    func folders() throws -> [MCPSnapshotFolder] {
        try store.loadFoldersLocked(for: state)
    }

    func allMeetings() throws -> [MCPSnapshotMeeting] {
        try store.loadAllMeetingsLocked(for: state)
    }

    func meeting(id: UUID) throws -> MCPSnapshotMeeting? {
        try store.loadMeetingLocked(id: id, for: state)
    }

    func isTrashed(_ id: UUID) -> Bool {
        state.trashedMeetingIDs.contains(id.uuidString)
    }
}

public final class MCPSnapshotStore: @unchecked Sendable {
    public let root: URL
    public var objectsDirectory: URL { root.appendingPathComponent("Objects", isDirectory: true) }
    public var stagingDirectory: URL { root.appendingPathComponent("Staging", isDirectory: true) }
    public var lockURL: URL { root.appendingPathComponent("snapshot.lock") }
    public var stateURL: URL { root.appendingPathComponent("state.json") }

    private let cacheLock = NSLock()
    private let rwGate = NSCondition()
    private var activeInProcessReaders = 0
    private var activeInProcessWriter = false
    private var waitingInProcessWriters = 0
    private var objectsByName: [String: MCPSnapshotMeeting] = [:]
    private var foldersByName: [String: [MCPSnapshotFolder]] = [:]
    private var _cacheStats = MCPHandler.CacheStats()
    private var beforeCommitGateHook: (@Sendable () -> Void)?

    var cacheStats: MCPHandler.CacheStats {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return _cacheStats
    }

    var cacheCounts: (meetings: Int, folders: Int) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return (objectsByName.count, foldersByName.count)
    }

    func setBeforeCommitGateHook(_ hook: (@Sendable () -> Void)?) {
        cacheLock.lock()
        beforeCommitGateHook = hook
        cacheLock.unlock()
    }

    public init(root: URL) {
        self.root = root
    }

    // MARK: - Writer API

    public func publishFull(
        meetings: [Meeting],
        folders: [MeetingFolder],
        library: MeetingLibrary,
        analyticsEnabled: Bool
    ) throws {
        try ensureDirectories()
        let encoder = Self.makeEncoder()

        let snapshotFolders = folders.map(MCPSnapshotFolder.init(from:))
        let foldersData = try encoder.encode(snapshotFolders)
        let foldersObjectName = "f-\(Self.sha256Hex(foldersData)).json"
        try stageObjectIfNeeded(name: foldersObjectName, data: foldersData)

        var stagedObjects: [(name: String, data: Data)] = [(foldersObjectName, foldersData)]
        var meetingsMap: [String: String] = [:]
        var trashedIDs: Set<String> = []
        for meeting in meetings {
            let idString = meeting.id.uuidString
            if meeting.deletedAt != nil {
                trashedIDs.insert(idString)
                meetingsMap.removeValue(forKey: idString)
            } else {
                trashedIDs.remove(idString)
                let snapshot = MCPSnapshotMeeting(from: meeting, library: library)
                let data = try encoder.encode(snapshot)
                let objectName = "m-\(idString)-\(Self.sha256Hex(data)).json"
                try stageObjectIfNeeded(name: objectName, data: data)
                meetingsMap[idString] = objectName
                stagedObjects.append((objectName, data))
            }
        }

        try withExclusiveLock {
            try ensureDirectories()
            for (name, data) in stagedObjects {
                try stageObjectIfNeeded(name: name, data: data)
            }
            let existing = try? readStateUnlocked()
            let nextState = MCPSnapshotState(
                schemaVersion: MCPServiceConstants.snapshotSchemaVersion,
                mcpEnabled: true,
                syncHealthy: true,
                analyticsEnabled: analyticsEnabled,
                revocationEpoch: existing?.revocationEpoch ?? 0,
                revision: (existing?.revision ?? 0) + 1,
                foldersObject: foldersObjectName,
                meetings: meetingsMap,
                trashedMeetingIDs: trashedIDs.sorted(),
                updatedAt: Date()
            )
            try writeStateUnlocked(nextState)

            let keep = Set(meetingsMap.values).union([foldersObjectName])
            removeObjectsNotIn(keep)
            clearStagingDirectory()
            pruneCache(keeping: nextState)
            try MCPAnalyticsSpool(root: root, useSnapshotState: true).setEnabled(analyticsEnabled)
        }
    }

    public func publishMeeting(_ meeting: Meeting, library: MeetingLibrary) throws {
        try publishMeetings([meeting], library: library)
    }

    public func publishMeetings(_ meetings: [Meeting], library: MeetingLibrary) throws {
        guard !meetings.isEmpty else { return }
        try ensureDirectories()
        let encoder = Self.makeEncoder()

        enum StagedMeetingChange {
            case active(id: String, objectName: String, data: Data)
            case trashed(id: String)
        }

        var changes: [StagedMeetingChange] = []
        changes.reserveCapacity(meetings.count)
        for meeting in meetings {
            let idString = meeting.id.uuidString
            if meeting.deletedAt != nil {
                changes.append(.trashed(id: idString))
            } else {
                let snapshot = MCPSnapshotMeeting(from: meeting, library: library)
                let data = try encoder.encode(snapshot)
                let objectName = "m-\(idString)-\(Self.sha256Hex(data)).json"
                try stageObjectIfNeeded(name: objectName, data: data)
                changes.append(.active(id: idString, objectName: objectName, data: data))
            }
        }

        try withExclusiveLock {
            guard var state = try? readStateUnlocked(),
                  state.schemaVersion == MCPServiceConstants.snapshotSchemaVersion,
                  state.mcpEnabled,
                  state.syncHealthy else {
                for change in changes {
                    if case .active(_, let objectName, _) = change {
                        try? FileManager.default.removeItem(at: objectsDirectory.appendingPathComponent(objectName))
                    }
                }
                return
            }

            var trashedSet = Set(state.trashedMeetingIDs)
            var obsoleteObjects: Set<String> = []
            for change in changes {
                switch change {
                case .active(let id, let objectName, let data):
                    try stageObjectIfNeeded(name: objectName, data: data)
                    if let previous = state.meetings[id], previous != objectName {
                        obsoleteObjects.insert(previous)
                    }
                    state.meetings[id] = objectName
                    trashedSet.remove(id)
                case .trashed(let id):
                    if let previous = state.meetings.removeValue(forKey: id) {
                        obsoleteObjects.insert(previous)
                    }
                    trashedSet.insert(id)
                }
            }
            state.trashedMeetingIDs = trashedSet.sorted()
            state.revision &+= 1
            state.updatedAt = Date()
            try writeStateUnlocked(state)

            let referenced = Set(state.meetings.values).union(state.foldersObject.map { [$0] } ?? [])
            for name in obsoleteObjects where !referenced.contains(name) {
                removeObjectFileIfPresent(name)
            }
            pruneCache(keeping: state)
        }
    }

    public func removeMeeting(id: UUID) throws {
        try ensureDirectories()
        let idString = id.uuidString
        try withExclusiveLock {
            guard var state = try? readStateUnlocked(),
                  state.schemaVersion == MCPServiceConstants.snapshotSchemaVersion,
                  state.mcpEnabled,
                  state.syncHealthy else {
                return
            }
            let previous = state.meetings.removeValue(forKey: idString)
            state.trashedMeetingIDs.removeAll { $0 == idString }
            state.revision &+= 1
            state.updatedAt = Date()
            try writeStateUnlocked(state)

            let referenced = Set(state.meetings.values).union(state.foldersObject.map { [$0] } ?? [])
            if let previous, !referenced.contains(previous) {
                removeObjectFileIfPresent(previous)
            }
            pruneCache(keeping: state)
        }
    }

    public func publishFolders(_ folders: [MeetingFolder]) throws {
        try ensureDirectories()
        let encoder = Self.makeEncoder()
        let snapshotFolders = folders.map(MCPSnapshotFolder.init(from:))
        let data = try encoder.encode(snapshotFolders)
        let foldersObjectName = "f-\(Self.sha256Hex(data)).json"
        try stageObjectIfNeeded(name: foldersObjectName, data: data)

        try withExclusiveLock {
            guard var state = try? readStateUnlocked(),
                  state.schemaVersion == MCPServiceConstants.snapshotSchemaVersion,
                  state.mcpEnabled,
                  state.syncHealthy else {
                removeObjectFileIfPresent(foldersObjectName)
                return
            }
            try stageObjectIfNeeded(name: foldersObjectName, data: data)
            let previous = state.foldersObject
            state.foldersObject = foldersObjectName
            state.revision &+= 1
            state.updatedAt = Date()
            try writeStateUnlocked(state)

            let referenced = Set(state.meetings.values).union([foldersObjectName])
            if let previous, previous != foldersObjectName, !referenced.contains(previous) {
                removeObjectFileIfPresent(previous)
            }
            pruneCache(keeping: state)
        }
    }

    public func setAnalyticsEnabled(_ enabled: Bool) throws {
        try ensureDirectories()
        try withExclusiveLock {
            guard var state = try? readStateUnlocked(),
                  state.schemaVersion == MCPServiceConstants.snapshotSchemaVersion,
                  state.mcpEnabled else {
                try MCPAnalyticsSpool(root: root, useSnapshotState: true).setEnabled(false)
                return
            }
            if state.analyticsEnabled != enabled {
                state.analyticsEnabled = enabled
                state.revision &+= 1
                state.updatedAt = Date()
                try writeStateUnlocked(state)
            }
            try MCPAnalyticsSpool(root: root, useSnapshotState: true).setEnabled(enabled)
        }
    }

    public func markUnhealthy() throws {
        try ensureDirectories()
        try withExclusiveLock {
            let existing = try? readStateUnlocked()
            let nextState = MCPSnapshotState(
                schemaVersion: MCPServiceConstants.snapshotSchemaVersion,
                mcpEnabled: existing?.mcpEnabled ?? false,
                syncHealthy: false,
                analyticsEnabled: existing?.analyticsEnabled ?? false,
                revocationEpoch: existing?.revocationEpoch ?? 0,
                revision: (existing?.revision ?? 0) + 1,
                foldersObject: existing?.foldersObject,
                meetings: existing?.meetings ?? [:],
                trashedMeetingIDs: existing?.trashedMeetingIDs ?? [],
                updatedAt: Date()
            )
            try writeStateUnlocked(nextState)
            clearCache()
        }
    }

    public func revokeAndWipe() throws {
        try ensureDirectories()
        try withExclusiveLock {
            let existing = try? readStateUnlocked()
            let nextState = MCPSnapshotState(
                schemaVersion: MCPServiceConstants.snapshotSchemaVersion,
                mcpEnabled: false,
                syncHealthy: true,
                analyticsEnabled: false,
                revocationEpoch: (existing?.revocationEpoch ?? 0) + 1,
                revision: (existing?.revision ?? 0) + 1,
                foldersObject: nil,
                meetings: [:],
                trashedMeetingIDs: [],
                updatedAt: Date()
            )
            try writeStateUnlocked(nextState)
            removeObjectsNotIn([])
            clearStagingDirectory()
            clearCache()
            try MCPAnalyticsSpool(root: root, useSnapshotState: true).setEnabled(false)
        }
    }

    // MARK: - Reader API & 3-Phase Commit Gate

    private enum Phase1Outcome<Prepared> {
        case ready(MCPSnapshotState, Prepared)
        case failed(MCPSnapshotTransactionFailure)
    }

    func executeCommittedRead<Prepared>(
        prepare: (MCPSnapshotReadAccess) throws -> Prepared,
        compute: (Prepared) throws -> (response: [String: Any]?, referencedMeetingIDs: Set<UUID>),
        commit: (Result<[String: Any]?, MCPSnapshotTransactionFailure>) -> Void
    ) {
        let phase1: Phase1Outcome<Prepared> = withSharedLock { lockResult in
            switch lockResult {
            case .missingRoot:
                clearCache()
                return .failed(.availability(.stateMissing))
            case .failure:
                clearCache()
                return .failed(.storageFailure)
            case .locked:
                let state: MCPSnapshotState
                do {
                    state = try readAndValidateActiveStateUnlocked()
                } catch let error as MCPSnapshotAvailabilityError {
                    clearCache()
                    return .failed(.availability(error))
                } catch {
                    clearCache()
                    return .failed(.storageFailure)
                }

                pruneCache(keeping: state)
                let access = MCPSnapshotReadAccess(state: state, store: self)
                do {
                    return .ready(state, try prepare(access))
                } catch let failure as MCPSnapshotTransactionFailure {
                    return .failed(failure)
                } catch {
                    clearCache()
                    return .failed(.storageFailure)
                }
            }
        }

        let startState: MCPSnapshotState
        let prepared: Prepared
        switch phase1 {
        case .failed(let failure):
            commit(.failure(failure))
            return
        case .ready(let state, let value):
            startState = state
            prepared = value
        }

        let computed: (response: [String: Any]?, referencedMeetingIDs: Set<UUID>)
        do {
            computed = try compute(prepared)
        } catch let failure as MCPSnapshotTransactionFailure {
            commitAfterGateVerification(startState: startState, referencedMeetingIDs: [], result: .failure(failure), commit: commit)
            return
        } catch {
            commitAfterGateVerification(startState: startState, referencedMeetingIDs: [], result: .failure(.storageFailure), commit: commit)
            return
        }

        cacheLock.lock()
        let hook = beforeCommitGateHook
        cacheLock.unlock()
        hook?()

        commitAfterGateVerification(
            startState: startState,
            referencedMeetingIDs: computed.referencedMeetingIDs,
            result: .success(computed.response),
            commit: commit
        )
    }

    private func commitAfterGateVerification(
        startState: MCPSnapshotState,
        referencedMeetingIDs: Set<UUID>,
        result: Result<[String: Any]?, MCPSnapshotTransactionFailure>,
        commit: (Result<[String: Any]?, MCPSnapshotTransactionFailure>) -> Void
    ) {
        withSharedLock { lockResult -> Void in
            switch lockResult {
            case .missingRoot:
                clearCache()
                commit(.failure(.availability(.stateMissing)))
            case .failure:
                clearCache()
                commit(.failure(.storageFailure))
            case .locked:
                let currentState: MCPSnapshotState
                do {
                    currentState = try readAndValidateActiveStateUnlocked()
                } catch let error as MCPSnapshotAvailabilityError {
                    clearCache()
                    commit(.failure(.availability(error)))
                    return
                } catch {
                    clearCache()
                    commit(.failure(.storageFailure))
                    return
                }

                guard currentState.revocationEpoch == startState.revocationEpoch else {
                    clearCache()
                    commit(.failure(.availability(.mcpDisabled)))
                    return
                }

                if !referencedMeetingIDs.isEmpty {
                    let trashedSet = Set(currentState.trashedMeetingIDs)
                    for id in referencedMeetingIDs {
                        let key = id.uuidString
                        if trashedSet.contains(key) {
                            pruneCache(keeping: currentState)
                            commit(.failure(.meetingInTrash))
                            return
                        }
                        if currentState.meetings[key] == nil {
                            pruneCache(keeping: currentState)
                            commit(.failure(.meetingNotFound))
                            return
                        }
                    }
                }

                commit(result)
            }
        }
    }

    fileprivate func loadFoldersLocked(for state: MCPSnapshotState) throws -> [MCPSnapshotFolder] {
        guard let name = state.foldersObject else { return [] }
        cacheLock.lock()
        if let cached = foldersByName[name] {
            _cacheStats.hits += 1
            cacheLock.unlock()
            return cached
        }
        _cacheStats.misses += 1
        cacheLock.unlock()

        let data = try readObjectDataLocked(named: name)
        let folders = try JSONDecoder().decode([MCPSnapshotFolder].self, from: data)
        cacheLock.lock()
        foldersByName[name] = folders
        cacheLock.unlock()
        return folders
    }

    fileprivate func loadAllMeetingsLocked(for state: MCPSnapshotState) throws -> [MCPSnapshotMeeting] {
        var result: [MCPSnapshotMeeting] = []
        result.reserveCapacity(state.meetings.count)
        let orderedEntries = state.meetings.sorted { $0.key < $1.key }
        for (idKey, objectName) in orderedEntries {
            guard let expectedID = UUID(uuidString: idKey) else {
                throw MCPSnapshotAvailabilityError.stateCorrupt
            }
            let meeting = try loadMeetingObjectLocked(named: objectName, expectedID: expectedID)
            result.append(meeting)
        }
        return result
    }

    fileprivate func loadMeetingLocked(id: UUID, for state: MCPSnapshotState) throws -> MCPSnapshotMeeting? {
        guard let objectName = state.meetings[id.uuidString] else { return nil }
        return try loadMeetingObjectLocked(named: objectName, expectedID: id)
    }

    private func loadMeetingObjectLocked(named objectName: String, expectedID: UUID) throws -> MCPSnapshotMeeting {
        cacheLock.lock()
        if let cached = objectsByName[objectName] {
            _cacheStats.hits += 1
            cacheLock.unlock()
            guard cached.id == expectedID else {
                throw MCPSnapshotAvailabilityError.stateCorrupt
            }
            return cached
        }
        _cacheStats.misses += 1
        cacheLock.unlock()

        let data = try readObjectDataLocked(named: objectName)
        let meeting = try JSONDecoder().decode(MCPSnapshotMeeting.self, from: data)
        guard meeting.id == expectedID else {
            throw MCPSnapshotAvailabilityError.stateCorrupt
        }
        cacheLock.lock()
        objectsByName[objectName] = meeting
        cacheLock.unlock()
        return meeting
    }

    // MARK: - Private File & Lock Helpers

    private enum SharedLockStatus {
        case locked
        case missingRoot
        case failure(Error)
    }

    private func ensureDirectories() throws {
        let fm = FileManager.default
        for dir in [root, objectsDirectory, stagingDirectory] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
    }

    private func withInProcessExclusiveAccess<T>(_ body: () throws -> T) rethrows -> T {
        rwGate.lock()
        waitingInProcessWriters += 1
        while activeInProcessWriter || activeInProcessReaders > 0 {
            rwGate.wait()
        }
        waitingInProcessWriters -= 1
        activeInProcessWriter = true
        rwGate.unlock()

        defer {
            rwGate.lock()
            activeInProcessWriter = false
            rwGate.broadcast()
            rwGate.unlock()
        }
        return try body()
    }

    private func withInProcessSharedAccess<T>(_ body: () -> T) -> T {
        rwGate.lock()
        while activeInProcessWriter || waitingInProcessWriters > 0 {
            rwGate.wait()
        }
        activeInProcessReaders += 1
        rwGate.unlock()

        defer {
            rwGate.lock()
            activeInProcessReaders = max(0, activeInProcessReaders - 1)
            if activeInProcessReaders == 0 {
                rwGate.broadcast()
            }
            rwGate.unlock()
        }
        return body()
    }

    private func withExclusiveLock<T>(_ body: () throws -> T) throws -> T {
        try withInProcessExclusiveAccess {
            let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
            guard fd >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { Darwin.close(fd) }
            while flock(fd, LOCK_EX) != 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { flock(fd, LOCK_UN) }
            return try body()
        }
    }

    private func withSharedLock<T>(_ body: (SharedLockStatus) -> T) -> T {
        withInProcessSharedAccess {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
                return body(.missingRoot)
            }
            var fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
            if fd < 0 && (errno == EACCES || errno == EPERM || errno == EROFS) {
                fd = Darwin.open(lockURL.path, O_RDONLY | O_CLOEXEC)
            }
            guard fd >= 0 else {
                if errno == ENOENT {
                    return body(.missingRoot)
                }
                return body(.failure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)))
            }
            defer { Darwin.close(fd) }
            while flock(fd, LOCK_SH) != 0 {
                if errno == EINTR { continue }
                return body(.failure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)))
            }
            defer { flock(fd, LOCK_UN) }
            return body(.locked)
        }
    }

    private func readStateUnlocked() throws -> MCPSnapshotState {
        guard FileManager.default.fileExists(atPath: stateURL.path) else {
            throw MCPSnapshotAvailabilityError.stateMissing
        }
        guard MeetingLibrary.isSafeRegularFile(stateURL, in: root) else {
            throw MCPSnapshotAvailabilityError.stateCorrupt
        }
        let data = try Data(contentsOf: stateURL)
        do {
            return try JSONDecoder().decode(MCPSnapshotState.self, from: data)
        } catch {
            throw MCPSnapshotAvailabilityError.stateCorrupt
        }
    }

    private func readAndValidateActiveStateUnlocked() throws -> MCPSnapshotState {
        let state = try readStateUnlocked()
        guard state.schemaVersion == MCPServiceConstants.snapshotSchemaVersion else {
            throw MCPSnapshotAvailabilityError.incompatibleSchemaVersion(state.schemaVersion)
        }
        guard state.mcpEnabled else {
            throw MCPSnapshotAvailabilityError.mcpDisabled
        }
        guard state.syncHealthy else {
            throw MCPSnapshotAvailabilityError.syncUnhealthy
        }
        return state
    }

    private func readObjectDataLocked(named name: String) throws -> Data {
        guard MeetingLibrary.isValidStoredFileName(name) else {
            throw MCPSnapshotAvailabilityError.stateCorrupt
        }
        let url = objectsDirectory.appendingPathComponent(name)
        guard MeetingLibrary.isSafeRegularFile(url, in: objectsDirectory) else {
            throw MCPSnapshotAvailabilityError.stateCorrupt
        }
        return try Data(contentsOf: url)
    }

    private func stageObjectIfNeeded(name: String, data: Data) throws {
        guard MeetingLibrary.isValidStoredFileName(name) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let destination = objectsDirectory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) {
            return
        }
        try stageAndRename(data, to: destination)
    }

    private func writeStateUnlocked(_ state: MCPSnapshotState) throws {
        let data = try Self.makeEncoder().encode(state)
        try stageAndRename(data, to: stateURL)
    }

    private func stageAndRename(_ data: Data, to destination: URL) throws {
        let stagedURL = stagingDirectory.appendingPathComponent("tmp-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: stagedURL) }
        try Self.writeFile0600(data, to: stagedURL)
        if Darwin.rename(stagedURL.path, destination.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func removeObjectFileIfPresent(_ name: String) {
        guard MeetingLibrary.isValidStoredFileName(name) else { return }
        let url = objectsDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
    }

    private func removeObjectsNotIn(_ keep: Set<String>) {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: objectsDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in urls where !keep.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func clearStagingDirectory() {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: stagingDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func clearCache() {
        cacheLock.lock()
        objectsByName.removeAll()
        foldersByName.removeAll()
        cacheLock.unlock()
    }

    private func pruneCache(keeping state: MCPSnapshotState) {
        guard state.schemaVersion == MCPServiceConstants.snapshotSchemaVersion,
              state.mcpEnabled,
              state.syncHealthy else {
            clearCache()
            return
        }
        let activeObjects = Set(state.meetings.values)
        cacheLock.lock()
        for key in Array(objectsByName.keys) where !activeObjects.contains(key) {
            objectsByName.removeValue(forKey: key)
        }
        if let activeFolders = state.foldersObject {
            for key in Array(foldersByName.keys) where key != activeFolders {
                foldersByName.removeValue(forKey: key)
            }
        } else {
            foldersByName.removeAll()
        }
        cacheLock.unlock()
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func writeFile0600(_ data: Data, to url: URL) throws {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var closed = false
        defer {
            if !closed { Darwin.close(fd) }
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                offset += written
            }
        }
        closed = true
        if Darwin.close(fd) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

public final class MCPSnapshotSyncController: @unchecked Sendable {
    public let library: MeetingLibrary
    public let store: MCPSnapshotStore

    private let queue = DispatchQueue(label: "com.docomoz.pisa.mcp-snapshot-sync", qos: .utility)
    private let stateLock = NSLock()
    private let coalescingDelay: TimeInterval

    private var enabled = false
    private var analyticsEnabled = false
    private var _writerGeneration: UInt64 = 0
    private var resetGeneration: UInt64 = 0
    private var foldersGeneration: UInt64 = 0
    private var meetingGenerations: [UUID: UInt64] = [:]
    private var coalescingEpochs: [UUID: UInt64] = [:]
    private var coalescedWorkItems: [UUID: DispatchWorkItem] = [:]
    private var pendingCoalescedMeetings: [UUID: Meeting] = [:]

    public var currentWriterGeneration: UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _writerGeneration
    }

    public init(
        library: MeetingLibrary,
        store: MCPSnapshotStore,
        coalescingDelay: TimeInterval = 0.2,
        attachObserver: Bool = true
    ) {
        self.library = library
        self.store = store
        self.coalescingDelay = max(0, coalescingDelay)
        if attachObserver {
            library.setMutationObserver { [weak self] mutation in
                self?.handleMutation(mutation)
            }
        }
    }

    @discardableResult
    public func reconcile(
        library: MeetingLibrary,
        mcpEnabled: Bool? = nil,
        analyticsEnabled: Bool
    ) -> Bool {
        let (targetResetGen, preferencesError, resolvedEnabled): (UInt64, Bool, Bool) = {
            stateLock.lock()
            cancelAllCoalescedLocked()
            _writerGeneration &+= 1
            resetGeneration &+= 1
            let resetGen = resetGeneration
            self.analyticsEnabled = analyticsEnabled
            stateLock.unlock()

            if let mcpEnabled {
                stateLock.lock()
                self.enabled = mcpEnabled
                stateLock.unlock()
                return (resetGen, false, mcpEnabled)
            }
            do {
                let prefs = try library.preferences()
                let isEnabled = prefs.mcpEnabled && prefs.mcpAccessVersion >= Preferences.currentMCPAccessVersion
                stateLock.lock()
                self.enabled = isEnabled
                stateLock.unlock()
                return (resetGen, false, isEnabled)
            } catch {
                stateLock.lock()
                self.enabled = false
                stateLock.unlock()
                return (resetGen, true, false)
            }
        }()

        return queue.sync {
            if preferencesError {
                do {
                    try store.revokeAndWipe()
                } catch {
                    try? store.markUnhealthy()
                }
                return false
            }

            stateLock.lock()
            let currentReset = resetGeneration
            let isStillEnabled = enabled
            let currentAnalytics = self.analyticsEnabled
            stateLock.unlock()
            guard currentReset == targetResetGen else { return true }

            if !resolvedEnabled || !isStillEnabled {
                do {
                    try store.revokeAndWipe()
                    return true
                } catch {
                    try? store.markUnhealthy()
                    return false
                }
            }

            do {
                let meetings = try library.all(includeDeleted: true)
                let folders = try library.folders()
                try store.publishFull(
                    meetings: meetings,
                    folders: folders,
                    library: library,
                    analyticsEnabled: currentAnalytics
                )
                return true
            } catch {
                try? store.markUnhealthy()
                return false
            }
        }
    }

    public func setEnabled(_ isEnabled: Bool, analyticsEnabled: Bool? = nil) {
        if !isEnabled {
            stateLock.lock()
            enabled = false
            if let analyticsEnabled {
                self.analyticsEnabled = analyticsEnabled
            }
            cancelAllCoalescedLocked()
            _writerGeneration &+= 1
            resetGeneration &+= 1
            stateLock.unlock()

            queue.sync {
                do {
                    try self.store.revokeAndWipe()
                } catch {
                    try? self.store.markUnhealthy()
                }
            }
            return
        }

        stateLock.lock()
        enabled = true
        if let analyticsEnabled {
            self.analyticsEnabled = analyticsEnabled
        }
        cancelAllCoalescedLocked()
        _writerGeneration &+= 1
        resetGeneration &+= 1
        let expectedResetGen = resetGeneration
        let currentAnalytics = self.analyticsEnabled
        stateLock.unlock()

        let library = self.library
        let store = self.store
        queue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let shouldPublish = self.enabled && self.resetGeneration == expectedResetGen
            self.stateLock.unlock()
            guard shouldPublish else { return }
            do {
                let meetings = try library.all(includeDeleted: true)
                let folders = try library.folders()
                try store.publishFull(
                    meetings: meetings,
                    folders: folders,
                    library: library,
                    analyticsEnabled: currentAnalytics
                )
            } catch {
                try? store.markUnhealthy()
            }
        }
    }

    public func setAnalyticsEnabled(_ isEnabled: Bool) {
        stateLock.lock()
        analyticsEnabled = isEnabled
        let isMCPEnabled = enabled
        let expectedResetGen = resetGeneration
        stateLock.unlock()
        guard isMCPEnabled else { return }

        let store = self.store
        queue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stillValid = self.enabled && self.resetGeneration == expectedResetGen
            self.stateLock.unlock()
            guard stillValid else { return }
            do {
                try store.setAnalyticsEnabled(isEnabled)
            } catch {
                try? store.markUnhealthy()
            }
        }
    }

    public func handleMutation(_ mutation: MeetingLibraryMutation) {
        switch mutation {
        case .preferencesSaved(let prefs):
            let shouldEnable = prefs.mcpEnabled && prefs.mcpAccessVersion >= Preferences.currentMCPAccessVersion
            if !shouldEnable {
                setEnabled(false)
            } else {
                stateLock.lock()
                let wasEnabled = enabled
                stateLock.unlock()
                if !wasEnabled {
                    setEnabled(true)
                }
            }

        case .meetingSaved(let meeting):
            if meeting.deletedAt != nil {
                enqueueImmediateMeeting(meeting)
            } else {
                scheduleCoalescedMeeting(meeting)
            }

        case .audioRemoved(let meeting):
            enqueueImmediateMeeting(meeting)

        case .meetingDeleted(let id):
            enqueueImmediateDeletion(id)

        case .meetingsUpdated(let meetings):
            enqueueImmediateMeetings(meetings)

        case .foldersSaved(let folders):
            enqueueImmediateFolders(folders)
        }
    }

    public func flush() {
        stateLock.lock()
        let isEnabled = enabled
        let resetGen = resetGeneration
        let pending = Array(pendingCoalescedMeetings.values)
        var capturedGenerations: [UUID: UInt64] = [:]
        for meeting in pending {
            capturedGenerations[meeting.id] = meetingGenerations[meeting.id, default: 0]
        }
        cancelAllCoalescedLocked()
        stateLock.unlock()

        queue.sync {
            guard isEnabled, !pending.isEmpty else { return }
            stateLock.lock()
            let valid = self.enabled && self.resetGeneration == resetGen
            let toPublish = valid ? pending.filter {
                self.meetingGenerations[$0.id, default: 0] == capturedGenerations[$0.id]
            } : []
            stateLock.unlock()
            guard !toPublish.isEmpty else { return }
            do {
                try store.publishMeetings(toPublish, library: library)
            } catch {
                try? store.markUnhealthy()
            }
        }
    }

    private func scheduleCoalescedMeeting(_ meeting: Meeting) {
        stateLock.lock()
        guard enabled else {
            stateLock.unlock()
            return
        }
        let id = meeting.id
        coalescedWorkItems[id]?.cancel()
        pendingCoalescedMeetings[id] = meeting
        let epoch = coalescingEpochs[id, default: 0] &+ 1
        coalescingEpochs[id] = epoch
        let meetingGen = meetingGenerations[id, default: 0] &+ 1
        meetingGenerations[id] = meetingGen
        _writerGeneration &+= 1
        let resetGen = resetGeneration

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let shouldRun = self.enabled
                && self.resetGeneration == resetGen
                && self.coalescingEpochs[id] == epoch
                && self.meetingGenerations[id, default: 0] == meetingGen
            let latest = shouldRun ? self.pendingCoalescedMeetings.removeValue(forKey: id) : nil
            if shouldRun {
                self.coalescedWorkItems.removeValue(forKey: id)
            }
            self.stateLock.unlock()

            guard let latest else { return }
            do {
                try self.store.publishMeeting(latest, library: self.library)
            } catch {
                try? self.store.markUnhealthy()
            }
        }
        coalescedWorkItems[id] = workItem
        stateLock.unlock()

        if coalescingDelay == 0 {
            queue.async(execute: workItem)
        } else {
            queue.asyncAfter(deadline: .now() + coalescingDelay, execute: workItem)
        }
    }

    private func enqueueImmediateMeeting(_ meeting: Meeting) {
        stateLock.lock()
        guard enabled else {
            stateLock.unlock()
            return
        }
        let id = meeting.id
        cancelCoalescedLocked(for: id)
        let meetingGen = meetingGenerations[id, default: 0] &+ 1
        meetingGenerations[id] = meetingGen
        _writerGeneration &+= 1
        let resetGen = resetGeneration
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let valid = self.enabled
                && self.resetGeneration == resetGen
                && self.meetingGenerations[id, default: 0] == meetingGen
            self.stateLock.unlock()
            guard valid else { return }
            do {
                try self.store.publishMeeting(meeting, library: self.library)
            } catch {
                try? self.store.markUnhealthy()
            }
        }
    }

    private func enqueueImmediateMeetings(_ meetings: [Meeting]) {
        guard !meetings.isEmpty else { return }
        stateLock.lock()
        guard enabled else {
            stateLock.unlock()
            return
        }
        var capturedGenerations: [UUID: UInt64] = [:]
        for meeting in meetings {
            cancelCoalescedLocked(for: meeting.id)
            let gen = meetingGenerations[meeting.id, default: 0] &+ 1
            meetingGenerations[meeting.id] = gen
            capturedGenerations[meeting.id] = gen
        }
        _writerGeneration &+= 1
        let resetGen = resetGeneration
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let valid = self.enabled && self.resetGeneration == resetGen
            let currentBatch = valid ? meetings.filter {
                self.meetingGenerations[$0.id, default: 0] == capturedGenerations[$0.id]
            } : []
            self.stateLock.unlock()
            guard !currentBatch.isEmpty else { return }
            do {
                try self.store.publishMeetings(currentBatch, library: self.library)
            } catch {
                try? self.store.markUnhealthy()
            }
        }
    }

    private func enqueueImmediateDeletion(_ id: UUID) {
        stateLock.lock()
        guard enabled else {
            stateLock.unlock()
            return
        }
        cancelCoalescedLocked(for: id)
        let meetingGen = meetingGenerations[id, default: 0] &+ 1
        meetingGenerations[id] = meetingGen
        _writerGeneration &+= 1
        let resetGen = resetGeneration
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let valid = self.enabled
                && self.resetGeneration == resetGen
                && self.meetingGenerations[id, default: 0] == meetingGen
            self.stateLock.unlock()
            guard valid else { return }
            do {
                try self.store.removeMeeting(id: id)
            } catch {
                try? self.store.markUnhealthy()
            }
        }
    }

    private func enqueueImmediateFolders(_ folders: [MeetingFolder]) {
        stateLock.lock()
        guard enabled else {
            stateLock.unlock()
            return
        }
        foldersGeneration &+= 1
        let expectedFoldersGen = foldersGeneration
        _writerGeneration &+= 1
        let resetGen = resetGeneration
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let valid = self.enabled
                && self.resetGeneration == resetGen
                && self.foldersGeneration == expectedFoldersGen
            self.stateLock.unlock()
            guard valid else { return }
            do {
                try self.store.publishFolders(folders)
            } catch {
                try? self.store.markUnhealthy()
            }
        }
    }

    private func cancelCoalescedLocked(for id: UUID) {
        coalescingEpochs[id, default: 0] &+= 1
        coalescedWorkItems[id]?.cancel()
        coalescedWorkItems.removeValue(forKey: id)
        pendingCoalescedMeetings.removeValue(forKey: id)
    }

    private func cancelAllCoalescedLocked() {
        for (id, item) in coalescedWorkItems {
            coalescingEpochs[id, default: 0] &+= 1
            item.cancel()
        }
        coalescedWorkItems.removeAll()
        pendingCoalescedMeetings.removeAll()
    }
}
