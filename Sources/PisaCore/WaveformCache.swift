import Darwin
import Foundation

public struct WaveformSourceFingerprint: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let offset: Double
    public let fileSize: Int64
    public let modifiedSeconds: Int64
    public let modifiedNanoseconds: Int32
    public let inode: UInt64

    public init(
        name: String,
        offset: Double,
        fileSize: Int64,
        modifiedSeconds: Int64,
        modifiedNanoseconds: Int32,
        inode: UInt64
    ) {
        self.name = name
        self.offset = offset
        self.fileSize = fileSize
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
        self.inode = inode
    }

    public static func make(url: URL, offset: Double) -> WaveformSourceFingerprint? {
        guard offset.isFinite else { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let name = url.lastPathComponent
        guard !name.isEmpty else { return nil }
        return WaveformSourceFingerprint(
            name: name,
            offset: offset,
            fileSize: Int64(info.st_size),
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int32(info.st_mtimespec.tv_nsec),
            inode: UInt64(info.st_ino)
        )
    }
}

public struct CachedWaveform: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let binCount = 256
    public static let durationTolerance: TimeInterval = 0.05

    public let schemaVersion: Int
    public let duration: Double
    public let sources: [WaveformSourceFingerprint]
    public let peaks: [Float]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        duration: Double,
        sources: [WaveformSourceFingerprint],
        peaks: [Float]
    ) {
        self.schemaVersion = schemaVersion
        self.duration = duration
        self.sources = sources
        self.peaks = peaks
    }

    public var isValid: Bool {
        schemaVersion == Self.currentSchemaVersion
            && duration.isFinite
            && duration > 0
            && !sources.isEmpty
            && sources.allSatisfy { !$0.name.isEmpty && $0.offset.isFinite && $0.fileSize >= 0 }
            && peaks.count == Self.binCount
            && peaks.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }
    }

    public func matches(
        sources expectedSources: [WaveformSourceFingerprint],
        duration expectedDuration: TimeInterval? = nil
    ) -> Bool {
        guard isValid, !expectedSources.isEmpty, sources == expectedSources else { return false }
        if let expectedDuration {
            guard expectedDuration.isFinite,
                  expectedDuration > 0,
                  abs(duration - expectedDuration) <= Self.durationTolerance else { return false }
        }
        return true
    }
}

public extension MeetingLibrary {
    private static let maxWaveformCacheBytes: off_t = 64 * 1024

    var waveformsDirectory: URL {
        root.appendingPathComponent("Waveforms", isDirectory: true)
    }

    func waveformCacheURL(_ id: UUID) -> URL {
        waveformsDirectory.appendingPathComponent(id.uuidString + ".json")
    }

    func cachedWaveform(
        for id: UUID,
        sources: [WaveformSourceFingerprint],
        duration: TimeInterval? = nil
    ) -> CachedWaveform? {
        guard !sources.isEmpty else { return nil }
        let url = waveformCacheURL(id)
        var info = stat()
        guard lstat(url.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0,
              info.st_size <= Self.maxWaveformCacheBytes,
              let data = try? Data(contentsOf: url),
              let cached = try? JSONDecoder().decode(CachedWaveform.self, from: data),
              cached.matches(sources: sources, duration: duration) else { return nil }
        return cached
    }

    func saveCachedWaveform(_ waveform: CachedWaveform, for id: UUID) throws {
        guard waveform.isValid else { return }
        var directory = waveformsDirectory
        var dirInfo = stat()
        if lstat(directory.path, &dirInfo) == 0 {
            guard dirInfo.st_mode & S_IFMT == S_IFDIR else {
                throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSURLErrorKey: directory])
            }
        } else {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? directory.setResourceValues(values)
        }
        let data = try JSONEncoder().encode(waveform)
        try data.write(to: waveformCacheURL(id), options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    func discardCachedWaveform(_ id: UUID) {
        try? FileManager.default.removeItem(at: waveformCacheURL(id))
    }
}
