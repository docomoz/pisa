import XCTest
import CryptoKit
@testable import PisaCore

final class ModelInstallerTests: XCTestCase {
    private let payload = Data("verified model fixture".utf8)
    private func fixture() throws -> (URL, ModelAsset) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let asset = ModelAsset(path: "Qwen3-ASR/model.safetensors", url: URL(string: "https://example.com/model")!, sha256: SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined())
        return (root, asset)
    }
    func testInstallsVerifiedFileAndDoesNotRedownloadExistingValidModel() async throws {
        let (root, asset) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let data = payload
        let installer = ModelInstaller(root: root, assets: [asset]) { _, destination, progress in
            try data.write(to: destination); progress(Int64(data.count), Int64(data.count))
        }
        let ready = try await installer.isReady(); XCTAssertFalse(ready)
        try await installer.install()
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(asset.path)), payload)
        let existing = ModelInstaller(root: root, assets: [asset]) { _, _, _ in XCTFail("Valid models must be reused") }
        try await existing.install()
        let readyAfter = try await existing.isReady(); XCTAssertTrue(readyAfter)
    }
    func testUpgradeProgressCountsOnlyFilesThatNeedDownloading() async throws {
        let (root, existing) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let data = payload
        try await ModelInstaller(root: root, assets: [existing]) { _, destination, _ in
            try data.write(to: destination)
        }.install()
        let bytes = Int64(data.count)
        let oldModel = ModelAsset(path: existing.path, url: existing.url, sha256: existing.sha256, bytes: bytes)
        let newModel = ModelAsset(path: "Parakeet-TDT-v3/model.safetensors", url: existing.url,
                                  sha256: existing.sha256, bytes: bytes)
        let installer = ModelInstaller(root: root, assets: [oldModel, newModel]) { item, destination, report in
            XCTAssertEqual(item.path, newModel.path)
            try data.write(to: destination)
            report(bytes / 2, bytes)
        }
        try await installer.install { progress in
            XCTAssertEqual(progress.path, newModel.path)
            XCTAssertEqual(progress.totalFiles, 1)
            XCTAssertEqual(progress.expectedBytes, bytes)
            XCTAssertLessThanOrEqual(progress.downloadedBytes, bytes)
        }
        let ready = try await installer.isReady()
        XCTAssertTrue(ready)
    }
    func testCorruptDownloadNeverReplacesExistingFileAndRetryRepairsIt() async throws {
        let (root, asset) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent(asset.path)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("old incomplete model".utf8); try original.write(to: destination)
        let broken = ModelInstaller(root: root, assets: [asset]) { _, temporary, _ in try Data("corrupt".utf8).write(to: temporary) }
        do { try await broken.install(); XCTFail("Corrupt file accepted") } catch { XCTAssertTrue(error is ModelInstallError) }
        XCTAssertEqual(try Data(contentsOf: destination), original)
        let ready = try await broken.isReady(); XCTAssertFalse(ready)
        let data = payload
        try await ModelInstaller(root: root, assets: [asset]) { _, temporary, _ in try data.write(to: temporary) }.install()
        XCTAssertEqual(try Data(contentsOf: destination), payload)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path), [destination.lastPathComponent])
    }
    func testCancellationPreservesPartAndRetainsCompletedFilesForRetry() async throws {
        let (root, asset) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let second = ModelAsset(path: "Speakers/model.onnx", url: asset.url, sha256: asset.sha256)
        let data = payload
        let task = Task {
            try await ModelInstaller(root: root, assets: [asset, second], retryDelays: [.milliseconds(10)]) { item, partURL, _ in
                if item.path == second.path {
                    try Data("part".utf8).write(to: partURL)
                    throw CancellationError()
                }
                try data.write(to: partURL)
            }.install()
        }
        do { try await task.value; XCTFail("Cancellation ignored") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(asset.path)), payload)
        let secondDest = root.appendingPathComponent(second.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondDest.path))
        let speakerFiles = Set(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Speakers").path))
        XCTAssertEqual(speakerFiles, ["model.onnx.part", "model.onnx.part.meta"])
        XCTAssertFalse(speakerFiles.contains(where: { $0.hasSuffix(".tmp") }))
        try await ModelInstaller(root: root, assets: [asset, second]) { _, temporary, _ in try data.write(to: temporary) }.install()
        XCTAssertEqual(try Data(contentsOf: secondDest), payload)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Speakers").path), ["model.onnx"])
    }
    func testRejectsManifestTraversalBeforeWritingOutsideModels() async throws {
        let (root, asset) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let traversal = ModelAsset(path: "../escaped", url: asset.url, sha256: asset.sha256)
        let installer = ModelInstaller(root: root, assets: [traversal]) { _, _, _ in XCTFail("Unsafe manifest reached network") }
        do { try await installer.install(); XCTFail("Traversal accepted") } catch { XCTAssertTrue(error is ModelInstallError) }
    }
    func testReadinessRejectsMissingOrChangedFiles() async throws {
        let (root, asset) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let data = payload
        let installer = ModelInstaller(root: root, assets: [asset]) { _, temporary, _ in try data.write(to: temporary) }
        try await installer.install()
        try Data(repeating: 0, count: payload.count).write(to: root.appendingPathComponent(asset.path))
        let readyChanged = try await installer.isReady(); XCTAssertFalse(readyChanged)
        try await installer.install()
        try FileManager.default.removeItem(at: root.appendingPathComponent(asset.path))
        let readyMissing = try await installer.isReady(); XCTAssertFalse(readyMissing)
    }
    func testNetworkFailurePreservesPartAndCanRetry() async throws {
        let (root, asset) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let broken = ModelInstaller(root: root, assets: [asset], retryDelays: [.milliseconds(10)]) { _, partURL, _ in
            try Data("partial".utf8).write(to: partURL); throw URLError(.networkConnectionLost)
        }
        do { try await broken.install(); XCTFail("Network failure ignored") } catch { XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost) }
        let qwenFiles = Set(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Qwen3-ASR").path))
        XCTAssertEqual(qwenFiles, ["model.safetensors.part", "model.safetensors.part.meta"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(asset.path).path))
        let data = payload
        try await ModelInstaller(root: root, assets: [asset]) { _, temporary, _ in try data.write(to: temporary) }.install()
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(asset.path)), payload)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Qwen3-ASR").path), ["model.safetensors"])
    }
    func testChecksFreeSpaceBeforeStartingDownload() async throws {
        let (root, asset) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let huge = ModelAsset(path: asset.path, url: asset.url, sha256: asset.sha256, bytes: 1_000_000_000_000_000)
        do {
            try await ModelInstaller(root: root, assets: [huge]) { _, _, _ in XCTFail("Download started without enough free space") }.install()
            XCTFail("Capacity check ignored")
        } catch {
            guard case ModelInstallError.insufficientSpace = error else { return XCTFail("Unexpected error: \(error)") }
            XCTAssertEqual(error.localizedDescription, "Для моделей нужно около 5,5 ГБ свободного места. Освободите место на Mac и повторите загрузку.")
        }
    }

    func testRejectsSymlinkedDestinationDirectory() async throws {
        let (root, asset) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Qwen3-ASR"), withDestinationURL: outside)
        do {
            try await ModelInstaller(root: root, assets: [asset]) { _, _, _ in XCTFail("Symlink escaped model directory") }.install()
            XCTFail("Directory symlink accepted")
        } catch { XCTAssertTrue(error is ModelInstallError) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
    }

    func testInstallMarksRootExcludedFromBackup() async throws {
        let (root, asset) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let data = payload
        try await ModelInstaller(root: root, assets: [asset]) { _, temporary, _ in try data.write(to: temporary) }.install()
        let values = try root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    // MARK: - Range Resume Tests

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func mockSessionConfiguration() -> @Sendable () -> URLSessionConfiguration {
        {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [MockURLProtocol.self]
            config.urlCache = nil
            return config
        }
    }

    func testRangeResume206AfterCancellation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fullData = Data((0..<1024).map { UInt8($0 & 0xff) })
        let url = URL(string: "https://example.com/\(UUID().uuidString)/model.safetensors")!
        let asset = ModelAsset(path: "Parakeet-TDT-v3/model.safetensors", url: url, sha256: Self.sha256Hex(fullData), bytes: Int64(fullData.count))
        defer { MockURLProtocol.unregister(for: url) }

        let state = LockedBox(value: (requestCount: 0, rangeHeaders: [String?](), ifRangeHeaders: [String?](), sentBytes: [Int]()))
        MockURLProtocol.register(for: url) { request, client, proto in
            let attempt = state.withLock { box -> Int in
                box.requestCount += 1
                box.rangeHeaders.append(request.value(forHTTPHeaderField: "Range"))
                box.ifRangeHeaders.append(request.value(forHTTPHeaderField: "If-Range"))
                return box.requestCount
            }
            if attempt == 1 {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Length": "1024", "ETag": "\"etag-v1\""])!
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                let firstHalf = fullData.prefix(512)
                state.withLock { $0.sentBytes.append(firstHalf.count) }
                client.urlProtocol(proto, didLoad: firstHalf)
                // Leave request open until Task.cancel() aborts it.
            } else {
                let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Range": "bytes 512-1023/1024", "Content-Length": "512", "ETag": "\"etag-v1\""])!
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                let secondHalf = fullData.suffix(512)
                state.withLock { $0.sentBytes.append(secondHalf.count) }
                client.urlProtocol(proto, didLoad: secondHalf)
                client.urlProtocolDidFinishLoading(proto)
            }
        }

        let firstRecorder = ProgressRecorder()
        let firstInstaller = ModelInstaller(root: root, assets: [asset], retryDelays: [.milliseconds(10)], sessionConfiguration: mockSessionConfiguration())
        let task = Task {
            try await firstInstaller.install { progress in
                firstRecorder.record(progress)
            }
        }
        for _ in 0..<200 {
            if firstRecorder.maxDownloadedBytes >= 512 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(firstRecorder.maxDownloadedBytes, 512)
        task.cancel()
        do {
            try await task.value
            XCTFail("Expected CancellationError")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        let dest = root.appendingPathComponent(asset.path)
        let partURL = ModelInstaller.partURL(for: dest)
        let metaURL = ModelInstaller.metaURL(for: partURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertEqual(try Data(contentsOf: partURL), fullData.prefix(512))
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaURL.path))

        let secondRecorder = ProgressRecorder()
        let secondInstaller = ModelInstaller(root: root, assets: [asset], retryDelays: [.milliseconds(10)], sessionConfiguration: mockSessionConfiguration())
        try await secondInstaller.install { progress in
            secondRecorder.record(progress)
        }

        let snapshot = state.withLock { $0 }
        XCTAssertEqual(snapshot.requestCount, 2)
        XCTAssertEqual(snapshot.rangeHeaders, [nil, "bytes=512-"])
        XCTAssertEqual(snapshot.ifRangeHeaders, [nil, "\"etag-v1\""])
        XCTAssertEqual(snapshot.sentBytes, [512, 512])
        XCTAssertEqual(secondRecorder.firstDownloadedBytes, 512)
        XCTAssertEqual(secondRecorder.maxDownloadedBytes, 1024)
        XCTAssertEqual(try Data(contentsOf: dest), fullData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL.path))
    }

    func testAutomaticRetryResumesPartialAfterNetworkDropAnd503() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fullData = Data((0..<1536).map { UInt8(($0 * 3) & 0xff) })
        let partialBytes = 600
        let url = URL(string: "https://example.com/\(UUID().uuidString)/model.safetensors")!
        let asset = ModelAsset(path: "Qwen3-ASR/model.safetensors", url: url, sha256: Self.sha256Hex(fullData), bytes: Int64(fullData.count))
        defer { MockURLProtocol.unregister(for: url) }

        let state = LockedBox(value: (requestCount: 0, rangeHeaders: [String?]()))
        let deferredFailure = DeferredURLFailure()
        MockURLProtocol.register(for: url) { request, client, proto in
            let attempt = state.withLock { box -> Int in
                box.requestCount += 1
                box.rangeHeaders.append(request.value(forHTTPHeaderField: "Range"))
                return box.requestCount
            }
            switch attempt {
            case 1:
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "application/octet-stream", "Content-Length": "\(fullData.count)", "ETag": "\"r1\""])!
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocol(proto, didLoad: fullData.prefix(partialBytes))
                deferredFailure.arm(on: CFRunLoopGetCurrent()) {
                    client.urlProtocol(proto, didFailWithError: URLError(.networkConnectionLost))
                }
            case 2:
                let response = HTTPURLResponse(url: url, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: [:])!
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocolDidFinishLoading(proto)
            default:
                let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "application/octet-stream", "Content-Range": "bytes \(partialBytes)-\(fullData.count - 1)/\(fullData.count)", "Content-Length": "\(fullData.count - partialBytes)", "ETag": "\"r1\""])!
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocol(proto, didLoad: fullData.dropFirst(partialBytes))
                client.urlProtocolDidFinishLoading(proto)
            }
        }

        let installer = ModelInstaller(root: root, assets: [asset], retryDelays: [.milliseconds(10), .milliseconds(10)], sessionConfiguration: mockSessionConfiguration())
        try await installer.install { progress in
            if progress.downloadedBytes >= Int64(partialBytes) {
                deferredFailure.trigger()
            }
        }

        let snapshot = state.withLock { $0 }
        XCTAssertEqual(snapshot.requestCount, 3)
        XCTAssertEqual(snapshot.rangeHeaders, [nil, "bytes=\(partialBytes)-", "bytes=\(partialBytes)-"])
        let dest = root.appendingPathComponent(asset.path)
        XCTAssertEqual(try Data(contentsOf: dest), fullData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ModelInstaller.partURL(for: dest).path))
    }

    func testPersistent503ThrowsHttp503AndPreservesPartialFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fullData = Data((0..<1024).map { UInt8($0 & 0xff) })
        let partialBytes = 600
        let url = URL(string: "https://example.com/\(UUID().uuidString)/model.safetensors")!
        let asset = ModelAsset(path: "Speakers/model.onnx", url: url, sha256: Self.sha256Hex(fullData), bytes: Int64(fullData.count))
        defer { MockURLProtocol.unregister(for: url) }

        let attemptCounter = LockedBox(value: 0)
        let deferredFailure = DeferredURLFailure()
        MockURLProtocol.register(for: url) { _, client, proto in
            let attempt = attemptCounter.withLock { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "application/octet-stream", "Content-Length": "\(fullData.count)"])!
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocol(proto, didLoad: fullData.prefix(partialBytes))
                deferredFailure.arm(on: CFRunLoopGetCurrent()) {
                    client.urlProtocol(proto, didFailWithError: URLError(.networkConnectionLost))
                }
            } else {
                let response = HTTPURLResponse(url: url, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: [:])!
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocolDidFinishLoading(proto)
            }
        }

        let installer = ModelInstaller(root: root, assets: [asset], retryDelays: [.milliseconds(10)], sessionConfiguration: mockSessionConfiguration())
        do {
            try await installer.install { progress in
                if progress.downloadedBytes >= Int64(partialBytes) {
                    deferredFailure.trigger()
                }
            }
            XCTFail("Expected ModelInstallError.http(503)")
        } catch ModelInstallError.http(let code) {
            XCTAssertEqual(code, 503)
        }
        let dest = root.appendingPathComponent(asset.path)
        XCTAssertEqual(try Data(contentsOf: ModelInstaller.partURL(for: dest)), fullData.prefix(partialBytes))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ModelInstaller.metaURL(for: ModelInstaller.partURL(for: dest)).path))
    }

    func testServerIgnoresRange200And416ResetsPartCleanly() async throws {
        // Case A: server ignores Range and responds 200 OK with full body -> truncates .part to 0 without prefix duplication.
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }

            let fullData = Data((0..<1024).map { UInt8(($0 + 7) & 0xff) })
            let url = URL(string: "https://example.com/\(UUID().uuidString)/full200")!
            let asset = ModelAsset(path: "Parakeet-TDT-v3/model.safetensors", url: url, sha256: Self.sha256Hex(fullData), bytes: Int64(fullData.count))
            defer { MockURLProtocol.unregister(for: url) }

            let dest = root.appendingPathComponent(asset.path)
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let partURL = ModelInstaller.partURL(for: dest)
            let metaURL = ModelInstaller.metaURL(for: partURL)
            try fullData.prefix(512).write(to: partURL)
            try ModelInstaller.writeMeta(PartialDownloadMeta(sha256: asset.sha256, expectedBytes: Int64(fullData.count), etag: "\"old\""), to: metaURL)

            let seenRange = LockedBox(value: [String?]())
            MockURLProtocol.register(for: url) { request, client, proto in
                seenRange.withLock { $0.append(request.value(forHTTPHeaderField: "Range")) }
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Length": "1024", "ETag": "\"new\""])!
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocol(proto, didLoad: fullData)
                client.urlProtocolDidFinishLoading(proto)
            }

            let installer = ModelInstaller(root: root, assets: [asset], retryDelays: [.milliseconds(10)], sessionConfiguration: mockSessionConfiguration())
            try await installer.install()
            XCTAssertEqual(seenRange.withLock { $0 }, ["bytes=512-"])
            XCTAssertEqual(try Data(contentsOf: dest), fullData)
            XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
        }

        // Case B: server returns 416 Range Not Satisfiable -> deletes .part/.part.meta and immediately retries cleanly from 0.
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }

            let fullData = Data((0..<1024).map { UInt8(($0 + 19) & 0xff) })
            let url = URL(string: "https://example.com/\(UUID().uuidString)/range416")!
            let asset = ModelAsset(path: "GigaAM-v3/encoder.int8.onnx", url: url, sha256: Self.sha256Hex(fullData), bytes: Int64(fullData.count))
            defer { MockURLProtocol.unregister(for: url) }

            let dest = root.appendingPathComponent(asset.path)
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let partURL = ModelInstaller.partURL(for: dest)
            let metaURL = ModelInstaller.metaURL(for: partURL)
            try fullData.prefix(512).write(to: partURL)
            try ModelInstaller.writeMeta(PartialDownloadMeta(sha256: asset.sha256, expectedBytes: Int64(fullData.count), etag: "\"v1\""), to: metaURL)

            let state = LockedBox(value: (count: 0, ranges: [String?](), ifRanges: [String?]()))
            MockURLProtocol.register(for: url) { request, client, proto in
                let attempt = state.withLock { box -> Int in
                    box.count += 1
                    box.ranges.append(request.value(forHTTPHeaderField: "Range"))
                    box.ifRanges.append(request.value(forHTTPHeaderField: "If-Range"))
                    return box.count
                }
                if attempt == 1 {
                    let response = HTTPURLResponse(url: url, statusCode: 416, httpVersion: "HTTP/1.1", headerFields: [:])!
                    client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client.urlProtocolDidFinishLoading(proto)
                } else {
                    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "1024"])!
                    client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client.urlProtocol(proto, didLoad: fullData)
                    client.urlProtocolDidFinishLoading(proto)
                }
            }

            let installer = ModelInstaller(root: root, assets: [asset], retryDelays: [.milliseconds(10)], sessionConfiguration: mockSessionConfiguration())
            try await installer.install()
            let snapshot = state.withLock { $0 }
            XCTAssertEqual(snapshot.count, 2)
            XCTAssertEqual(snapshot.ranges, ["bytes=512-", nil])
            XCTAssertEqual(snapshot.ifRanges, ["\"v1\"", nil])
            XCTAssertEqual(try Data(contentsOf: dest), fullData)
            XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
        }
    }

    func test206WithoutContentRangeAtPositiveOffsetRestartsFromZeroWithoutCorruptingPart() async throws {
        // Case A: server answers 206 without Content-Range on a Range request -> discards .part and restarts cleanly from 0.
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }

            let fullData = Data((0..<1024).map { UInt8(($0 + 31) & 0xff) })
            let url = URL(string: "https://example.com/\(UUID().uuidString)/range206-no-content-range")!
            let asset = ModelAsset(path: "GigaAM-v3/encoder.int8.onnx", url: url, sha256: Self.sha256Hex(fullData), bytes: Int64(fullData.count))
            defer { MockURLProtocol.unregister(for: url) }

            let dest = root.appendingPathComponent(asset.path)
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let partURL = ModelInstaller.partURL(for: dest)
            let metaURL = ModelInstaller.metaURL(for: partURL)
            try fullData.prefix(512).write(to: partURL)
            try ModelInstaller.writeMeta(PartialDownloadMeta(sha256: asset.sha256, expectedBytes: Int64(fullData.count), etag: "\"v1\""), to: metaURL)

            let state = LockedBox(value: (count: 0, ranges: [String?]()))
            MockURLProtocol.register(for: url) { request, client, proto in
                let attempt = state.withLock { box -> Int in
                    box.count += 1
                    box.ranges.append(request.value(forHTTPHeaderField: "Range"))
                    return box.count
                }
                if attempt == 1 {
                    let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1",
                                                   headerFields: ["Content-Length": "512"])!
                    client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client.urlProtocol(proto, didLoad: fullData.prefix(512))
                    client.urlProtocolDidFinishLoading(proto)
                } else {
                    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                   headerFields: ["Content-Length": "1024"])!
                    client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client.urlProtocol(proto, didLoad: fullData)
                    client.urlProtocolDidFinishLoading(proto)
                }
            }

            let installer = ModelInstaller(root: root, assets: [asset], retryDelays: [.milliseconds(10)], sessionConfiguration: mockSessionConfiguration())
            try await installer.install()
            let snapshot = state.withLock { $0 }
            XCTAssertEqual(snapshot.count, 2)
            XCTAssertEqual(snapshot.ranges, ["bytes=512-", nil])
            XCTAssertEqual(try Data(contentsOf: dest), fullData)
            XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL.path))
        }

        // Case B: persistent 206 with blank Content-Range does not loop infinitely after restarting from 0.
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }

            let fullData = Data((0..<1024).map { UInt8(($0 + 41) & 0xff) })
            let url = URL(string: "https://example.com/\(UUID().uuidString)/persistent-206-blank-range")!
            let asset = ModelAsset(path: "GigaAM-v3/encoder.int8.onnx", url: url, sha256: Self.sha256Hex(fullData), bytes: Int64(fullData.count))
            defer { MockURLProtocol.unregister(for: url) }

            let dest = root.appendingPathComponent(asset.path)
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let partURL = ModelInstaller.partURL(for: dest)
            let metaURL = ModelInstaller.metaURL(for: partURL)
            try fullData.prefix(512).write(to: partURL)
            try ModelInstaller.writeMeta(PartialDownloadMeta(sha256: asset.sha256, expectedBytes: Int64(fullData.count), etag: "\"v1\""), to: metaURL)

            let state = LockedBox(value: (count: 0, ranges: [String?]()))
            MockURLProtocol.register(for: url) { request, client, proto in
                state.withLock { box in
                    box.count += 1
                    box.ranges.append(request.value(forHTTPHeaderField: "Range"))
                }
                let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Range": "   ", "Content-Length": "512"])!
                client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocolDidFinishLoading(proto)
            }

            let installer = ModelInstaller(root: root, assets: [asset], retryDelays: [], sessionConfiguration: mockSessionConfiguration())
            do {
                try await installer.install()
                XCTFail("Expected URLError.badServerResponse")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .badServerResponse)
            }
            let snapshot = state.withLock { $0 }
            XCTAssertEqual(snapshot.count, 2)
            XCTAssertEqual(snapshot.ranges, ["bytes=512-", nil])
            XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL.path))
        }
    }

    func testManifestSha256ChangeInvalidatesStalePartAndDownloadsFromZero() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let oldData = Data("old-model-weights-prefix".utf8)
        let newData = Data((0..<768).map { UInt8(($0 * 5) & 0xff) })
        let url = URL(string: "https://example.com/\(UUID().uuidString)/updated")!
        let asset = ModelAsset(path: "Qwen3-ASR/model.safetensors", url: url, sha256: Self.sha256Hex(newData), bytes: Int64(newData.count))
        defer { MockURLProtocol.unregister(for: url) }

        let dest = root.appendingPathComponent(asset.path)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partURL = ModelInstaller.partURL(for: dest)
        let metaURL = ModelInstaller.metaURL(for: partURL)
        try oldData.write(to: partURL)
        try ModelInstaller.writeMeta(PartialDownloadMeta(sha256: Self.sha256Hex(oldData), expectedBytes: 1000, etag: "\"old\""), to: metaURL)

        let ranges = LockedBox(value: [String?]())
        MockURLProtocol.register(for: url) { request, client, proto in
            ranges.withLock { $0.append(request.value(forHTTPHeaderField: "Range")) }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "768"])!
            client.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(proto, didLoad: newData)
            client.urlProtocolDidFinishLoading(proto)
        }

        let installer = ModelInstaller(root: root, assets: [asset], retryDelays: [.milliseconds(10)], sessionConfiguration: mockSessionConfiguration())
        try await installer.install()
        XCTAssertEqual(ranges.withLock { $0 }, [nil])
        XCTAssertEqual(try Data(contentsOf: dest), newData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL.path))
    }

    func testCompletePartFileVerifiesAndInstallsWithoutNetwork() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fullData = Data((0..<512).map { UInt8($0 & 0xff) })
        let url = URL(string: "https://example.com/\(UUID().uuidString)/offline-part")!
        let asset = ModelAsset(path: "Parakeet-TDT-v3/model.safetensors", url: url, sha256: Self.sha256Hex(fullData), bytes: Int64(fullData.count))
        let dest = root.appendingPathComponent(asset.path)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partURL = ModelInstaller.partURL(for: dest)
        let metaURL = ModelInstaller.metaURL(for: partURL)
        try fullData.write(to: partURL)
        try ModelInstaller.writeMeta(PartialDownloadMeta(sha256: asset.sha256, expectedBytes: Int64(fullData.count), etag: nil), to: metaURL)

        let installer = ModelInstaller(root: root, assets: [asset]) { _, _, _ in
            XCTFail("Complete valid .part must not hit the network")
        }
        try await installer.install()
        XCTAssertEqual(try Data(contentsOf: dest), fullData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL.path))
    }

    // MARK: - Memory Profile Selection Tests

    func testModelAssetSelectChoosesEightBitOnStandardAndFourBitOnConstrainedMacs() throws {
        let sharedHash = String(repeating: "a", count: 64)
        let eightBitHash = String(repeating: "b", count: 64)
        let fourBitHash = String(repeating: "c", count: 64)

        let manifestJSON = """
        [
          {
            "path": "Parakeet-TDT-v3/model.safetensors",
            "url": "https://example.com/parakeet/model.safetensors",
            "sha256": "\(sharedHash)",
            "bytes": 100
          },
          {
            "path": "Qwen3-ASR/model.safetensors",
            "url": "https://example.com/Qwen3-ASR-1.7B-8bit/model.safetensors",
            "sha256": "\(eightBitHash)",
            "bytes": 200,
            "memoryProfile": "standard"
          },
          {
            "path": "Qwen3-ASR/model.safetensors",
            "url": "https://example.com/Qwen3-ASR-1.7B-4bit/model.safetensors",
            "sha256": "\(fourBitHash)",
            "bytes": 120,
            "memoryProfile": "constrained"
          }
        ]
        """
        let decoded = try JSONDecoder().decode([ModelAsset].self, from: Data(manifestJSON.utf8))
        XCTAssertNil(decoded[0].memoryProfile)
        XCTAssertEqual(decoded[1].memoryProfile, .standard)
        XCTAssertEqual(decoded[2].memoryProfile, .constrained)

        let constrainedPolicy = SystemMemoryPolicy(physicalMemoryBytes: 8 * 1024 * 1024 * 1024)
        let standardPolicy = SystemMemoryPolicy(physicalMemoryBytes: 16 * 1024 * 1024 * 1024)
        XCTAssertTrue(constrainedPolicy.isConstrained)
        XCTAssertFalse(standardPolicy.isConstrained)

        let constrainedAssets = ModelAsset.select(decoded, for: constrainedPolicy)
        XCTAssertEqual(constrainedAssets.map(\.path), ["Parakeet-TDT-v3/model.safetensors", "Qwen3-ASR/model.safetensors"])
        XCTAssertEqual(constrainedAssets[1].sha256, fourBitHash)
        XCTAssertEqual(constrainedAssets[1].bytes, 120)

        let standardAssets = ModelAsset.select(decoded, for: standardPolicy)
        XCTAssertEqual(standardAssets.map(\.path), ["Parakeet-TDT-v3/model.safetensors", "Qwen3-ASR/model.safetensors"])
        XCTAssertEqual(standardAssets[1].sha256, eightBitHash)
        XCTAssertEqual(standardAssets[1].bytes, 200)

        let legacyAssets = [
            ModelAsset(path: "Speakers/model.onnx", url: URL(string: "https://example.com/speakers.onnx")!, sha256: sharedHash)
        ]
        XCTAssertEqual(ModelAsset.select(legacyAssets, for: constrainedPolicy).map(\.path), ["Speakers/model.onnx"])
        XCTAssertEqual(ModelAsset.select(legacyAssets, for: standardPolicy).map(\.path), ["Speakers/model.onnx"])
    }

    func testBundledModelsManifestValidatesForBothStandardAndConstrainedMemoryPolicies() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let manifestURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("scripts/models.json")
        let decoded = try JSONDecoder().decode([ModelAsset].self, from: Data(contentsOf: manifestURL))

        let constrainedPolicy = SystemMemoryPolicy(physicalMemoryBytes: 8 * 1024 * 1024 * 1024)
        let standardPolicy = SystemMemoryPolicy(physicalMemoryBytes: 16 * 1024 * 1024 * 1024)

        let constrainedAssets = ModelAsset.select(decoded, for: constrainedPolicy)
        let standardAssets = ModelAsset.select(decoded, for: standardPolicy)

        try ModelInstaller(root: root, assets: constrainedAssets).validateManifest()
        try ModelInstaller(root: root, assets: standardAssets).validateManifest()

        XCTAssertEqual(constrainedAssets.count, 22)
        XCTAssertEqual(Set(constrainedAssets.map(\.path)).count, 22)
        XCTAssertEqual(standardAssets.count, 22)
        XCTAssertEqual(Set(standardAssets.map(\.path)).count, 22)

        let constrainedQwenWeights = try XCTUnwrap(constrainedAssets.first { $0.path == "Qwen3-ASR/model.safetensors" })
        let standardQwenWeights = try XCTUnwrap(standardAssets.first { $0.path == "Qwen3-ASR/model.safetensors" })

        XCTAssertTrue(standardQwenWeights.url.absoluteString.contains("Qwen3-ASR-1.7B-8bit"))
        XCTAssertEqual(standardQwenWeights.bytes, 2_463_307_541)

        XCTAssertTrue(constrainedQwenWeights.url.absoluteString.contains("Qwen3-ASR-1.7B-4bit"))
        XCTAssertEqual(constrainedQwenWeights.bytes, 1_603_081_617)

        let standardTotalBytes = standardAssets.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let constrainedTotalBytes = constrainedAssets.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let savings = standardTotalBytes - constrainedTotalBytes
        XCTAssertEqual(savings, 2_463_307_541 - 1_603_081_617)
        XCTAssertGreaterThan(savings, 850_000_000)
        XCTAssertLessThan(savings, 870_000_000)
    }

}

private final class DeferredURLFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var runLoop: CFRunLoop?
    private var action: (() -> Void)?
    private var triggered = false

    func arm(on runLoop: CFRunLoop, _ action: @escaping () -> Void) {
        let immediate: (() -> Void)?
        lock.lock()
        self.runLoop = runLoop
        if triggered {
            immediate = action
        } else {
            self.action = action
            immediate = nil
        }
        lock.unlock()
        if let immediate {
            Self.dispatch(on: runLoop, immediate)
        }
    }

    func trigger() {
        let pending: (() -> Void)?
        let targetLoop: CFRunLoop?
        lock.lock()
        triggered = true
        pending = action
        targetLoop = runLoop
        action = nil
        lock.unlock()
        if let pending, let targetLoop {
            Self.dispatch(on: targetLoop, pending)
        }
    }

    private static func dispatch(on runLoop: CFRunLoop, _ work: @escaping () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
            work()
        }
        CFRunLoopWakeUp(runLoop)
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(value: Value) { self.value = value }
    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ModelInstallProgress] = []
    func record(_ progress: ModelInstallProgress) {
        lock.lock()
        items.append(progress)
        lock.unlock()
    }
    var firstDownloadedBytes: Int64? {
        lock.lock(); defer { lock.unlock() }
        return items.first?.downloadedBytes
    }
    var maxDownloadedBytes: Int64 {
        lock.lock(); defer { lock.unlock() }
        return items.map(\.downloadedBytes).max() ?? 0
    }
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, any URLProtocolClient, URLProtocol) -> Void
    private static let lock = NSLock()
    private static var handlers: [URL: Handler] = [:]

    static func register(for url: URL, handler: @escaping Handler) {
        lock.lock()
        handlers[url] = handler
        lock.unlock()
    }

    static func unregister(for url: URL) {
        lock.lock()
        handlers.removeValue(forKey: url)
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.lock.lock()
        let handler = Self.handlers[url]
        Self.lock.unlock()
        guard let handler, let client else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        handler(request, client, self)
    }

    override func stopLoading() {}
}
