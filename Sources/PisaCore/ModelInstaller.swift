import Foundation
import CryptoKit

public struct ModelAsset: Codable, Sendable {
    public let path: String
    public let url: URL
    public let sha256: String
    public let bytes: Int64?
    public init(path: String, url: URL, sha256: String, bytes: Int64? = nil) {
        self.path = path; self.url = url; self.sha256 = sha256; self.bytes = bytes
    }
}

public enum ModelInstallError: LocalizedError {
    case invalidManifest, checksum(String), http(Int), insufficientSpace
    public var errorDescription: String? {
        switch self {
        case .invalidManifest: return "Не удалось прочитать список моделей. Установите свежую версию Pisa."
        case .checksum(let name): return "Файл \(name) загрузился с ошибкой. Повторите загрузку."
        case .http(let code): return "Сервер моделей ответил с ошибкой \(code). Попробуйте позже."
        case .insufficientSpace: return "Для моделей нужно около 5,5 ГБ свободного места. Освободите место на Mac и повторите загрузку."
        }
    }
}

public struct ModelInstallProgress: Sendable {
    public let path: String
    public let completedFiles: Int
    public let totalFiles: Int
    public let downloadedBytes: Int64
    public let expectedBytes: Int64
    public let verifying: Bool
    public var fraction: Double {
        expectedBytes > 0 ? min(1, Double(downloadedBytes) / Double(expectedBytes)) : Double(completedFiles) / Double(max(1, totalFiles))
    }
}

/// Installs only authenticated files, replacing each destination atomically after validation.
/// Supports streaming HTTP Range resume via `<destination>.part` and `<destination>.part.meta`.
/// The caller owns the task, so canceling it also cancels the current network request while preserving valid `.part` progress.
public struct ModelInstaller: Sendable {
    public typealias Download = @Sendable (ModelAsset, URL, @escaping @Sendable (Int64, Int64) -> Void) async throws -> Void
    public let root: URL
    public let assets: [ModelAsset]
    private let retryDelays: [Duration]
    private let customDownload: Download?
    private let sessionConfiguration: @Sendable () -> URLSessionConfiguration

    public init(
        root: URL,
        assets: [ModelAsset],
        retryDelays: [Duration] = [.milliseconds(400), .seconds(1)],
        download: @escaping Download
    ) {
        self.root = root
        self.assets = assets
        self.retryDelays = retryDelays
        self.customDownload = download
        self.sessionConfiguration = { NativeModelDownload.defaultConfiguration() }
    }

    public init(
        root: URL,
        assets: [ModelAsset],
        retryDelays: [Duration] = [.milliseconds(400), .seconds(1)],
        sessionConfiguration: @escaping @Sendable () -> URLSessionConfiguration = { NativeModelDownload.defaultConfiguration() }
    ) {
        self.root = root
        self.assets = assets
        self.retryDelays = retryDelays
        self.customDownload = nil
        self.sessionConfiguration = sessionConfiguration
    }

    public func isReady() async throws -> Bool {
        try validateManifest()
        for asset in assets {
            try Task.checkCancellation()
            guard try verified(root.appendingPathComponent(asset.path), asset: asset) else { return false }
        }
        return true
    }

    public func missingAssets() throws -> [ModelAsset] {
        try validateManifest()
        return try assets.filter {
            try Task.checkCancellation()
            return try !verified(root.appendingPathComponent($0.path), asset: $0)
        }
    }

    public func install(progress: @escaping @Sendable (ModelInstallProgress) -> Void = { _ in }) async throws {
        let missing = try missingAssets()
        for asset in assets {
            let destination = root.appendingPathComponent(asset.path)
            if (try? verified(destination, asset: asset)) == true {
                let partURL = Self.partURL(for: destination)
                Self.removePartialFiles(partURL: partURL, metaURL: Self.metaURL(for: partURL))
            }
        }
        guard !missing.isEmpty else { return }

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var computedExpectedBytes: Int64 = 0
        var remainingNeeded: Int64 = 0
        for asset in missing {
            let expected = asset.bytes ?? 0
            computedExpectedBytes += expected
            let destination = root.appendingPathComponent(asset.path)
            let partURL = Self.partURL(for: destination)
            let metaURL = Self.metaURL(for: partURL)
            let state = try Self.preparePartialState(partURL: partURL, metaURL: metaURL, asset: asset)
            let existingBytes: Int64
            switch state {
            case .none:
                existingBytes = 0
            case .resumable(let bytes, _), .completePendingVerification(let bytes):
                existingBytes = bytes
            }
            if expected > 0 {
                remainingNeeded += max(0, expected - existingBytes)
            }
        }
        let totalExpectedBytes = computedExpectedBytes

        let capacity = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let capacity, remainingNeeded > 0, capacity < remainingNeeded || capacity - remainingNeeded < 200_000_000 {
            throw ModelInstallError.insufficientSpace
        }

        var completedBytes: Int64 = 0
        for (index, asset) in missing.enumerated() {
            try Task.checkCancellation()
            let destination = root.appendingPathComponent(asset.path)
            let partURL = Self.partURL(for: destination)
            let metaURL = Self.metaURL(for: partURL)
            let baseBytes = completedBytes
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

            if try verified(destination, asset: asset) {
                Self.removePartialFiles(partURL: partURL, metaURL: metaURL)
                completedBytes += asset.bytes ?? 0
                progress(ModelInstallProgress(
                    path: asset.path,
                    completedFiles: index + 1,
                    totalFiles: missing.count,
                    downloadedBytes: completedBytes,
                    expectedBytes: totalExpectedBytes > 0 ? totalExpectedBytes : completedBytes,
                    verifying: false
                ))
                continue
            }

            var partialState = try Self.preparePartialState(partURL: partURL, metaURL: metaURL, asset: asset)
            if case .completePendingVerification(let partSize) = partialState {
                let verifyingExpected = totalExpectedBytes > 0 ? totalExpectedBytes : partSize
                progress(ModelInstallProgress(
                    path: asset.path,
                    completedFiles: index,
                    totalFiles: missing.count,
                    downloadedBytes: baseBytes + partSize,
                    expectedBytes: verifyingExpected,
                    verifying: true
                ))
                if try verified(partURL, asset: asset) {
                    try Task.checkCancellation()
                    // POSIX rename preserves the old destination until the replacement is verified.
                    guard rename(partURL.path, destination.path) == 0 else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    try? FileManager.default.removeItem(at: metaURL)
                    completedBytes += asset.bytes ?? partSize
                    progress(ModelInstallProgress(
                        path: asset.path,
                        completedFiles: index + 1,
                        totalFiles: missing.count,
                        downloadedBytes: completedBytes,
                        expectedBytes: totalExpectedBytes > 0 ? totalExpectedBytes : completedBytes,
                        verifying: false
                    ))
                    continue
                } else {
                    Self.removePartialFiles(partURL: partURL, metaURL: metaURL)
                    partialState = .none
                }
            }

            let existingPartBytes: Int64
            switch partialState {
            case .resumable(let bytes, _): existingPartBytes = bytes
            case .none, .completePendingVerification: existingPartBytes = 0
            }
            if existingPartBytes > 0 {
                progress(ModelInstallProgress(
                    path: asset.path,
                    completedFiles: index,
                    totalFiles: missing.count,
                    downloadedBytes: baseBytes + existingPartBytes,
                    expectedBytes: totalExpectedBytes,
                    verifying: false
                ))
            }

            try await downloadAssetWithRetries(asset, to: partURL, metaURL: metaURL) { received, total in
                progress(ModelInstallProgress(
                    path: asset.path,
                    completedFiles: index,
                    totalFiles: missing.count,
                    downloadedBytes: baseBytes + received,
                    expectedBytes: totalExpectedBytes > 0 ? totalExpectedBytes : total,
                    verifying: false
                ))
            }

            try Task.checkCancellation()
            let verifyingBytes = asset.bytes ?? Self.regularFileSize(at: partURL) ?? 0
            progress(ModelInstallProgress(
                path: asset.path,
                completedFiles: index,
                totalFiles: missing.count,
                downloadedBytes: baseBytes + verifyingBytes,
                expectedBytes: totalExpectedBytes > 0 ? totalExpectedBytes : verifyingBytes,
                verifying: true
            ))
            guard try verified(partURL, asset: asset) else {
                Self.removePartialFiles(partURL: partURL, metaURL: metaURL)
                throw ModelInstallError.checksum(asset.path)
            }
            try Task.checkCancellation()
            // POSIX rename preserves the old destination until the replacement is verified.
            guard rename(partURL.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try? FileManager.default.removeItem(at: metaURL)
            completedBytes += verifyingBytes
            progress(ModelInstallProgress(
                path: asset.path,
                completedFiles: index + 1,
                totalFiles: missing.count,
                downloadedBytes: completedBytes,
                expectedBytes: totalExpectedBytes > 0 ? totalExpectedBytes : completedBytes,
                verifying: false
            ))
        }
    }

    /// Removes obsolete model folders, stray files, and stale `.part`/`.part.meta` pairs inside `modelsRoot`.
    /// Never follows symlinks and never touches files belonging to `keeping` or their valid active `.part` pairs.
    public static func pruneObsoleteFiles(in modelsRoot: URL, keeping assets: [ModelAsset]) throws -> [String] {
        guard !assets.isEmpty else { throw ModelInstallError.invalidManifest }

        var keptAssetByPath: [String: ModelAsset] = [:]
        var keptDirectories: Set<String> = []
        for asset in assets {
            let components = asset.path.split(separator: "/", omittingEmptySubsequences: false)
            guard !components.isEmpty,
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                throw ModelInstallError.invalidManifest
            }
            keptAssetByPath[asset.path] = asset
            for end in 1..<components.count {
                keptDirectories.insert(components[0..<end].joined(separator: "/"))
            }
        }

        let files = FileManager.default
        var isDir: ObjCBool = false
        guard files.fileExists(atPath: modelsRoot.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }
        let rootValues = try Self.freshResourceValues(at: modelsRoot, forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            return []
        }

        let canonicalRoot = modelsRoot.resolvingSymlinksInPath().standardizedFileURL
        let canonicalRootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

        var validPartialPairs: Set<String> = []
        for (assetPath, asset) in keptAssetByPath {
            let destination = modelsRoot.appendingPathComponent(assetPath)
            let partURL = Self.partURL(for: destination)
            let metaURL = Self.metaURL(for: partURL)
            if hasValidPartialPair(partURL: partURL, metaURL: metaURL, asset: asset, canonicalRootPrefix: canonicalRootPrefix) {
                validPartialPairs.insert(assetPath + ".part")
                validPartialPairs.insert(assetPath + ".part.meta")
            }
        }

        var removed: [String] = []
        try pruneDirectory(
            modelsRoot,
            relativePrefix: "",
            canonicalRootPrefix: canonicalRootPrefix,
            keptFiles: Set(keptAssetByPath.keys).union(validPartialPairs),
            keptDirectories: keptDirectories,
            removed: &removed
        )
        return removed.sorted()
    }

    private func downloadAssetWithRetries(
        _ asset: ModelAsset,
        to partURL: URL,
        metaURL: URL,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                if let customDownload {
                    try Self.writeMeta(
                        PartialDownloadMeta(sha256: asset.sha256.lowercased(), expectedBytes: asset.bytes, etag: nil),
                        to: metaURL
                    )
                    do {
                        try await customDownload(asset, partURL, progress)
                    } catch {
                        if !FileManager.default.fileExists(atPath: partURL.path) {
                            try? FileManager.default.removeItem(at: metaURL)
                        }
                        throw error
                    }
                } else {
                    try await NativeModelDownload.fetch(
                        asset,
                        to: partURL,
                        metaURL: metaURL,
                        configuration: sessionConfiguration(),
                        progress: progress
                    )
                }
                return
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                if let urlError = error as? URLError, urlError.code == .cancelled { throw CancellationError() }
                guard Self.isRetryable(error), attempt < retryDelays.count else { throw error }
                let delay = retryDelays[attempt]
                attempt += 1
                try await Task.sleep(for: delay)
            }
        }
    }

    private static func isRetryable(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            return urlError.code != .cancelled
        }
        if case ModelInstallError.http(let code) = error {
            return [408, 429, 500, 502, 503, 504].contains(code)
        }
        return false
    }

    static func partURL(for destination: URL) -> URL {
        destination.appendingPathExtension("part")
    }

    static func metaURL(for partURL: URL) -> URL {
        partURL.appendingPathExtension("meta")
    }

    enum PartialState {
        case none
        case resumable(bytes: Int64, etag: String?)
        case completePendingVerification(size: Int64)
    }

    static func preparePartialState(partURL: URL, metaURL: URL, asset: ModelAsset) throws -> PartialState {
        let files = FileManager.default
        let partExists = files.fileExists(atPath: partURL.path)
        let metaExists = files.fileExists(atPath: metaURL.path)

        guard partExists else {
            if metaExists { try? files.removeItem(at: metaURL) }
            return .none
        }

        guard let partValues = try? Self.freshResourceValues(at: partURL, forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              partValues.isRegularFile == true,
              partValues.isSymbolicLink != true,
              let metaValues = try? Self.freshResourceValues(at: metaURL, forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              metaValues.isRegularFile == true,
              metaValues.isSymbolicLink != true,
              let meta = readMeta(at: metaURL),
              meta.sha256.lowercased() == asset.sha256.lowercased(),
              meta.expectedBytes == nil || asset.bytes == nil || meta.expectedBytes == asset.bytes else {
            removePartialFiles(partURL: partURL, metaURL: metaURL)
            return .none
        }

        let partSize = Int64(partValues.fileSize ?? -1)
        guard partSize >= 0 else {
            removePartialFiles(partURL: partURL, metaURL: metaURL)
            return .none
        }
        if let expected = asset.bytes {
            if partSize > expected {
                removePartialFiles(partURL: partURL, metaURL: metaURL)
                return .none
            }
            if partSize == expected {
                return .completePendingVerification(size: partSize)
            }
        }
        if partSize == 0 {
            return .none
        }
        return .resumable(bytes: partSize, etag: meta.etag)
    }

    static func removePartialFiles(partURL: URL, metaURL: URL) {
        try? FileManager.default.removeItem(at: partURL)
        try? FileManager.default.removeItem(at: metaURL)
    }

    static func readMeta(at url: URL) -> PartialDownloadMeta? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PartialDownloadMeta.self, from: data)
    }

    static func writeMeta(_ meta: PartialDownloadMeta, to url: URL) throws {
        let data = try JSONEncoder().encode(meta)
        try data.write(to: url, options: [.atomic])
    }

    private static func regularFileSize(at url: URL) -> Int64? {
        guard let info = try? freshResourceValues(at: url, forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true,
              info.isSymbolicLink != true,
              let size = info.fileSize else { return nil }
        return Int64(size)
    }

    private static func freshResourceValues(at url: URL, forKeys keys: Set<URLResourceKey>) throws -> URLResourceValues {
        var freshURL = URL(fileURLWithPath: url.path)
        freshURL.removeAllCachedResourceValues()
        return try freshURL.resourceValues(forKeys: keys)
    }

    private static func hasValidPartialPair(
        partURL: URL,
        metaURL: URL,
        asset: ModelAsset,
        canonicalRootPrefix: String
    ) -> Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: partURL.path), files.fileExists(atPath: metaURL.path) else {
            return false
        }
        guard let partValues = try? freshResourceValues(at: partURL, forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              partValues.isRegularFile == true,
              partValues.isSymbolicLink != true,
              let metaValues = try? freshResourceValues(at: metaURL, forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              metaValues.isRegularFile == true,
              metaValues.isSymbolicLink != true else {
            return false
        }
        guard partURL.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(canonicalRootPrefix),
              metaURL.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(canonicalRootPrefix) else {
            return false
        }
        guard let meta = readMeta(at: metaURL),
              meta.sha256.lowercased() == asset.sha256.lowercased(),
              meta.expectedBytes == nil || asset.bytes == nil || meta.expectedBytes == asset.bytes else {
            return false
        }
        let partSize = Int64(partValues.fileSize ?? -1)
        guard partSize >= 0 else { return false }
        if let expected = asset.bytes, partSize > expected {
            return false
        }
        return true
    }

    private static func pruneDirectory(
        _ directory: URL,
        relativePrefix: String,
        canonicalRootPrefix: String,
        keptFiles: Set<String>,
        keptDirectories: Set<String>,
        removed: inout [String]
    ) throws {
        try Task.checkCancellation()
        let files = FileManager.default
        let entries = try files.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey],
            options: []
        ).sorted { $0.lastPathComponent < $1.lastPathComponent }

        for entry in entries {
            try Task.checkCancellation()
            let relativePath = relativePrefix.isEmpty ? entry.lastPathComponent : relativePrefix + "/" + entry.lastPathComponent
            let values = try freshResourceValues(at: entry, forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey])

            // Never follow symlinks when scanning or pruning.
            if values.isSymbolicLink == true {
                continue
            }

            let resolvedPath = entry.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolvedPath.hasPrefix(canonicalRootPrefix) else {
                continue
            }

            if values.isDirectory == true {
                if keptDirectories.contains(relativePath) {
                    try pruneDirectory(
                        entry,
                        relativePrefix: relativePath,
                        canonicalRootPrefix: canonicalRootPrefix,
                        keptFiles: keptFiles,
                        keptDirectories: keptDirectories,
                        removed: &removed
                    )
                    let remaining = try files.contentsOfDirectory(atPath: entry.path)
                    if remaining.isEmpty {
                        try files.removeItem(at: entry)
                        removed.append(relativePath)
                    }
                } else {
                    try files.removeItem(at: entry)
                    removed.append(relativePath)
                }
            } else {
                if !keptFiles.contains(relativePath) {
                    try files.removeItem(at: entry)
                    removed.append(relativePath)
                }
            }
        }
    }

    private func validateManifest() throws {
        guard !assets.isEmpty, Set(assets.map(\.path)).count == assets.count else { throw ModelInstallError.invalidManifest }
        for asset in assets {
            let components = asset.path.split(separator: "/", omittingEmptySubsequences: false)
            guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  asset.url.scheme == "https", asset.url.host != nil,
                  asset.sha256.count == 64, asset.sha256.allSatisfy({ $0.isHexDigit }), (asset.bytes ?? 1) > 0 else { throw ModelInstallError.invalidManifest }
            let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            let parent = root.appendingPathComponent(asset.path).deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path + "/"
            guard parent.hasPrefix(canonicalRoot) else { throw ModelInstallError.invalidManifest }
        }
    }
    private func verified(_ url: URL, asset: ModelAsset) throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let info = try Self.freshResourceValues(at: url, forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { return false }
        if let expected = asset.bytes, Int64(info.fileSize ?? -1) != expected { return false }
        return try FileChecksum.sha256(at: url) == asset.sha256.lowercased()
    }
}

struct PartialDownloadMeta: Codable, Sendable, Equatable {
    let sha256: String
    let expectedBytes: Int64?
    var etag: String?
}

enum FileChecksum {
    static func sha256(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Streams downloads directly to a `.part` file in bounded chunks so large weights stay off the heap
/// and interrupted transfers can resume via HTTP `Range`.
public final class NativeModelDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private enum RequestOutcome: Sendable {
        case finished
        case restartFromZero
    }

    private let requestedOffset: Int64
    private let asset: ModelAsset?
    private let partURL: URL
    private let metaURL: URL?
    private let progress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false
    private var continuation: CheckedContinuation<RequestOutcome, Error>?

    // Accessed only on URLSession's serial delegate queue.
    private var fileHandle: FileHandle?
    private var writtenBytes: Int64 = 0
    private var expectedTotalBytes: Int64 = 0
    private var expectedResponseBytes: Int64 = -1
    private var receivedResponseBytes: Int64 = 0
    private var lastReportedBytes: Int64 = -1
    private var failureError: Error?
    private var shouldRestartFromZero = false
    private var acceptedResponse = false

    private init(
        requestedOffset: Int64,
        asset: ModelAsset?,
        partURL: URL,
        metaURL: URL?,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) {
        self.requestedOffset = requestedOffset
        self.asset = asset
        self.partURL = partURL
        self.metaURL = metaURL
        self.progress = progress
    }

    public static func defaultConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 24 * 60 * 60
        config.urlCache = nil
        return config
    }

    public static func fetch(
        _ url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }
    ) async throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tempURL = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).part")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let outcome = try await performSingleRequest(
            request: request,
            requestedOffset: 0,
            asset: nil,
            partURL: tempURL,
            metaURL: nil,
            configuration: defaultConfiguration(),
            progress: progress
        )
        if case .restartFromZero = outcome {
            throw URLError(.badServerResponse)
        }
        guard rename(tempURL.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func fetch(
        _ asset: ModelAsset,
        to partURL: URL,
        metaURL: URL,
        configuration: URLSessionConfiguration = defaultConfiguration(),
        progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }
    ) async throws {
        var allowRestartFromZero = true
        while true {
            try Task.checkCancellation()
            let partial = try ModelInstaller.preparePartialState(partURL: partURL, metaURL: metaURL, asset: asset)
            if case .completePendingVerification = partial {
                return
            }
            let existingBytes: Int64
            let etag: String?
            switch partial {
            case .resumable(let bytes, let savedETag):
                existingBytes = bytes
                etag = savedETag
            case .none, .completePendingVerification:
                existingBytes = 0
                etag = nil
            }

            var request = URLRequest(url: asset.url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if existingBytes > 0 {
                request.setValue("bytes=\(existingBytes)-", forHTTPHeaderField: "Range")
                if let etag, isValidIfRangeETag(etag) {
                    request.setValue(etag, forHTTPHeaderField: "If-Range")
                }
            }

            let outcome = try await performSingleRequest(
                request: request,
                requestedOffset: existingBytes,
                asset: asset,
                partURL: partURL,
                metaURL: metaURL,
                configuration: configuration,
                progress: progress
            )
            switch outcome {
            case .finished:
                return
            case .restartFromZero:
                guard allowRestartFromZero else { throw URLError(.badServerResponse) }
                allowRestartFromZero = false
                ModelInstaller.removePartialFiles(partURL: partURL, metaURL: metaURL)
                progress(0, asset.bytes ?? 0)
            }
        }
    }

    private static func performSingleRequest(
        request: URLRequest,
        requestedOffset: Int64,
        asset: ModelAsset?,
        partURL: URL,
        metaURL: URL?,
        configuration: URLSessionConfiguration,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> RequestOutcome {
        let transfer = NativeModelDownload(
            requestedOffset: requestedOffset,
            asset: asset,
            partURL: partURL,
            metaURL: metaURL,
            progress: progress
        )
        let session = URLSession(configuration: configuration, delegate: transfer, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                transfer.lock.lock()
                transfer.continuation = continuation
                let task = session.dataTask(with: request)
                transfer.task = task
                let cancelled = transfer.cancelled
                transfer.lock.unlock()
                task.resume()
                if cancelled { task.cancel() }
            }
        } onCancel: {
            transfer.cancel()
        }
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        let active = task
        lock.unlock()
        active?.cancel()
    }

    public func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            failureError = URLError(.badServerResponse)
            completionHandler(.cancel)
            return
        }

        let status = http.statusCode
        if status == 416 && requestedOffset > 0 {
            if let metaURL {
                ModelInstaller.removePartialFiles(partURL: partURL, metaURL: metaURL)
            }
            shouldRestartFromZero = true
            completionHandler(.cancel)
            return
        }

        guard status == 200 || status == 206 else {
            failureError = ModelInstallError.http(status)
            completionHandler(.cancel)
            return
        }

        if status == 206 {
            if let contentRange = http.value(forHTTPHeaderField: "Content-Range")?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !contentRange.isEmpty {
                let expectedPrefix = "bytes \(requestedOffset)-"
                if !contentRange.lowercased().hasPrefix(expectedPrefix) {
                    if let metaURL {
                        ModelInstaller.removePartialFiles(partURL: partURL, metaURL: metaURL)
                    }
                    shouldRestartFromZero = true
                    completionHandler(.cancel)
                    return
                }
            } else if requestedOffset == 0 {
                if let metaURL {
                    ModelInstaller.removePartialFiles(partURL: partURL, metaURL: metaURL)
                }
                shouldRestartFromZero = true
                completionHandler(.cancel)
                return
            }
        }

        do {
            let startOffset: Int64 = (status == 206) ? requestedOffset : 0
            if startOffset == 0 || !FileManager.default.fileExists(atPath: partURL.path) {
                if !FileManager.default.fileExists(atPath: partURL.path) {
                    FileManager.default.createFile(atPath: partURL.path, contents: nil)
                }
            }
            let handle = try FileHandle(forUpdating: partURL)
            try handle.truncate(atOffset: UInt64(startOffset))
            try handle.seek(toOffset: UInt64(startOffset))
            fileHandle = handle
            writtenBytes = startOffset
            receivedResponseBytes = 0
            expectedResponseBytes = http.expectedContentLength

            var totalBytes = asset?.bytes ?? 0
            if status == 206,
               let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
               let parsedTotal = Self.parseContentRangeTotal(contentRange) {
                totalBytes = max(totalBytes, parsedTotal)
            } else if http.expectedContentLength > 0 {
                totalBytes = max(totalBytes, startOffset + http.expectedContentLength)
            }
            expectedTotalBytes = totalBytes

            if let asset, let metaURL {
                let responseETag = Self.normalizedETag(from: http)
                let existingETag = (status == 206) ? ModelInstaller.readMeta(at: metaURL)?.etag : nil
                let meta = PartialDownloadMeta(
                    sha256: asset.sha256.lowercased(),
                    expectedBytes: asset.bytes,
                    etag: responseETag ?? existingETag
                )
                try ModelInstaller.writeMeta(meta, to: metaURL)
            }

            acceptedResponse = true
            if status == 200 && requestedOffset > 0 {
                lastReportedBytes = 0
                progress(0, expectedTotalBytes)
            }
            completionHandler(.allow)
        } catch {
            try? fileHandle?.close()
            fileHandle = nil
            failureError = error
            completionHandler(.cancel)
        }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard acceptedResponse, let handle = fileHandle, failureError == nil else { return }
        guard !data.isEmpty else { return }
        let chunkSize = 256 * 1024
        do {
            var offset = data.startIndex
            while offset < data.endIndex {
                let end = min(offset + chunkSize, data.endIndex)
                try handle.write(contentsOf: data[offset..<end])
                let count = Int64(end - offset)
                writtenBytes += count
                receivedResponseBytes += count
                offset = end
            }
            let reportInterval: Int64 = expectedTotalBytes > 1_048_576 ? 256 * 1024 : 1
            if lastReportedBytes < 0 ||
               writtenBytes - lastReportedBytes >= reportInterval ||
               (expectedTotalBytes > 0 && writtenBytes >= expectedTotalBytes) {
                lastReportedBytes = writtenBytes
                progress(writtenBytes, expectedTotalBytes)
            }
        } catch {
            try? handle.close()
            fileHandle = nil
            failureError = error
            dataTask.cancel()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? fileHandle?.close()
        fileHandle = nil

        lock.lock()
        let continuation = continuation
        self.continuation = nil
        let isCancelled = cancelled
        lock.unlock()

        if isCancelled {
            continuation?.resume(throwing: CancellationError())
            return
        }
        if shouldRestartFromZero {
            continuation?.resume(returning: .restartFromZero)
            return
        }
        if let failureError {
            continuation?.resume(throwing: failureError)
            return
        }
        if let error {
            continuation?.resume(throwing: error)
            return
        }
        if !acceptedResponse {
            continuation?.resume(throwing: URLError(.badServerResponse))
            return
        }
        if expectedResponseBytes > 0 && receivedResponseBytes < expectedResponseBytes {
            continuation?.resume(throwing: URLError(.networkConnectionLost))
            return
        }
        if expectedResponseBytes <= 0, let expected = asset?.bytes, writtenBytes < expected {
            continuation?.resume(throwing: URLError(.networkConnectionLost))
            return
        }
        if writtenBytes != lastReportedBytes {
            progress(writtenBytes, expectedTotalBytes)
        }
        continuation?.resume(returning: .finished)
    }

    private static func parseContentRangeTotal(_ header: String) -> Int64? {
        guard let slashIndex = header.lastIndex(of: "/") else { return nil }
        let suffix = header[header.index(after: slashIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard suffix != "*", let total = Int64(suffix), total > 0 else { return nil }
        return total
    }

    private static func normalizedETag(from response: HTTPURLResponse) -> String? {
        guard let raw = response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              !raw.contains("\r"),
              !raw.contains("\n") else { return nil }
        return raw
    }

    private static func isValidIfRangeETag(_ etag: String) -> Bool {
        !etag.isEmpty && !etag.hasPrefix("W/") && !etag.hasPrefix("w/") && !etag.contains("\r") && !etag.contains("\n")
    }
}
