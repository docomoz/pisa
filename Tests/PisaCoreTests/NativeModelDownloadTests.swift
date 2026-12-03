import Darwin
import Foundation
import XCTest
@testable import PisaCore

private final class LoopbackHTTPServer: @unchecked Sendable {
    let baseURL: URL
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var stopped = false
    private let acceptGroup = DispatchGroup()
    private let acceptQueue = DispatchQueue(label: "NativeModelDownloadTests.LoopbackHTTPServer")

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var reuse: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in(
            sin_len: UInt8(MemoryLayout<sockaddr_in>.size),
            sin_family: sa_family_t(AF_INET),
            sin_port: 0,
            sin_addr: in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian),
            sin_zero: (0, 0, 0, 0, 0, 0, 0, 0)
        )
        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }

        var boundAddr = sockaddr_in()
        var boundLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &boundLength)
            }
        }
        guard nameResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }

        self.listenFD = fd
        let port = Int(UInt16(bigEndian: boundAddr.sin_port))
        self.baseURL = URL(string: "http://127.0.0.1:\(port)")!
        self.acceptGroup.enter()
        self.acceptQueue.async {
            self.runAcceptLoop()
        }
    }

    deinit {
        stop()
    }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        lock.unlock()
        _ = acceptGroup.wait(timeout: .now() + .seconds(2))
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func currentListenFD() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        return stopped ? -1 : listenFD
    }

    private func runAcceptLoop() {
        defer {
            lock.lock()
            let fd = listenFD
            listenFD = -1
            stopped = true
            lock.unlock()
            if fd >= 0 {
                Darwin.close(fd)
            }
            acceptGroup.leave()
        }
        while true {
            let fd = currentListenFD()
            guard fd >= 0 else { return }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&descriptor, 1, 20)
            if ready < 0 {
                if errno == EINTR { continue }
                return
            }
            if ready == 0 { continue }
            if isStopped { return }
            if (descriptor.revents & Int16(POLLNVAL | POLLERR | POLLHUP)) != 0,
               (descriptor.revents & Int16(POLLIN)) == 0 {
                return
            }

            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(fd, $0, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return
            }

            var noSigPipe: Int32 = 1
            _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

            DispatchQueue.global(qos: .userInitiated).async {
                self.handleClient(clientFD)
            }
        }
    }

    private func handleClient(_ clientFD: Int32) {
        defer { Darwin.close(clientFD) }
        var requestData = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let headerSeparator = Data("\r\n\r\n".utf8)
        while requestData.count < 8192 {
            let count = buffer.withUnsafeMutableBytes { ptr in
                Darwin.recv(clientFD, ptr.baseAddress, ptr.count, 0)
            }
            if count < 0 {
                if errno == EINTR { continue }
                return
            }
            if count == 0 { break }
            requestData.append(buffer, count: count)
            if requestData.range(of: headerSeparator) != nil { break }
        }

        guard let requestText = String(data: requestData, encoding: .utf8),
              let firstLine = requestText.split(separator: "\r\n", maxSplits: 1).first else {
            return
        }
        let parts = firstLine.split(separator: " ")
        let path = parts.count >= 2 ? String(parts[1]) : "/"

        switch path {
        case "/error":
            let response = "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = sendAll(clientFD, Data(response.utf8))
        case "/ok":
            let payload = "verified model fixture"
            let response = "HTTP/1.1 200 OK\r\nContent-Length: \(payload.utf8.count)\r\nConnection: close\r\n\r\n\(payload)"
            _ = sendAll(clientFD, Data(response.utf8))
        default:
            let totalBytes = 1_048_576
            let header = "HTTP/1.1 200 OK\r\nContent-Length: \(totalBytes)\r\nConnection: close\r\n\r\n"
            guard sendAll(clientFD, Data(header.utf8)) else { return }
            let chunk = Data(repeating: UInt8(ascii: "x"), count: 1024)
            for _ in stride(from: 0, to: totalBytes, by: chunk.count) {
                if isStopped { return }
                guard sendAll(clientFD, chunk) else { return }
                usleep(20_000)
            }
        }
    }

    private func sendAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return true }
            var sent = 0
            while sent < rawBuffer.count {
                if isStopped { return false }
                let written = Darwin.send(fd, base.advanced(by: sent), rawBuffer.count - sent, 0)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if written == 0 { return false }
                sent += written
            }
            return true
        }
    }
}

private final class FirstByteSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var resolved: Bool?
    private var continuation: CheckedContinuation<Bool, Never>?

    func signal() {
        lock.lock()
        guard resolved == nil else {
            lock.unlock()
            return
        }
        resolved = true
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: true)
    }

    func wait(timeoutSeconds: Double) async -> Bool {
        lock.lock()
        let current = resolved
        lock.unlock()
        if let current { return current }

        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    self.lock.lock()
                    if let current = self.resolved {
                        self.lock.unlock()
                        continuation.resume(returning: current)
                        return
                    }
                    self.continuation = continuation
                    self.lock.unlock()
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            self.resolvePendingFalse()
            return first
        }
    }

    private func resolvePendingFalse() {
        lock.lock()
        guard resolved == nil else {
            lock.unlock()
            return
        }
        resolved = false
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: false)
    }
}

final class NativeModelDownloadTests: XCTestCase {
    func testNativeTransportDownloadsToDisk() async throws {
        let server = try LoopbackHTTPServer()
        defer { server.stop() }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        try await NativeModelDownload.fetch(server.baseURL.appendingPathComponent("ok"), to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("verified model fixture".utf8))
    }

    func testNativeTransportRejectsHTTPErrorAndCanRetry() async throws {
        let server = try LoopbackHTTPServer()
        defer { server.stop() }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        do {
            try await NativeModelDownload.fetch(server.baseURL.appendingPathComponent("error"), to: destination)
            XCTFail("HTTP 503 accepted")
        } catch {
            guard case ModelInstallError.http(503) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        try await NativeModelDownload.fetch(server.baseURL.appendingPathComponent("ok"), to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("verified model fixture".utf8))
    }

    func testTaskCancellationStopsActualNativeTransfer() async throws {
        let server = try LoopbackHTTPServer()
        defer { server.stop() }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        let firstBytes = FirstByteSignal()
        let task = Task {
            try await NativeModelDownload.fetch(server.baseURL.appendingPathComponent("slow"), to: destination) { written, _ in
                if written > 0 {
                    firstBytes.signal()
                }
            }
        }
        let receivedFirstBytes = await firstBytes.wait(timeoutSeconds: 5)
        XCTAssertTrue(receivedFirstBytes, "Expected first bytes from loopback /slow endpoint within 5s")
        task.cancel()
        do {
            try await task.value
            XCTFail("Cancellation ignored")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testImmediateAndConcurrentCancellationNeverHangs() async throws {
        let server = try LoopbackHTTPServer()
        defer { server.stop() }
        let slowURL = server.baseURL.appendingPathComponent("slow")

        for iteration in 0..<20 {
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: destination) }

            let task: Task<Void, Error>
            switch iteration % 4 {
            case 0:
                let gate = AsyncStream<Void>.makeStream()
                task = Task {
                    for await _ in gate.stream { break }
                    try await NativeModelDownload.fetch(slowURL, to: destination)
                }
                task.cancel()
                gate.continuation.finish()
            case 1:
                task = Task {
                    try await NativeModelDownload.fetch(slowURL, to: destination)
                }
                task.cancel()
            case 2:
                task = Task {
                    try await NativeModelDownload.fetch(slowURL, to: destination)
                }
                try await Task.sleep(for: .milliseconds(1))
                task.cancel()
            default:
                task = Task {
                    try await NativeModelDownload.fetch(slowURL, to: destination)
                }
                try await Task.sleep(for: .milliseconds(5))
                task.cancel()
            }

            do {
                try await task.value
                XCTFail("Cancellation ignored on iteration \(iteration)")
            } catch {
                XCTAssertTrue(error is CancellationError, "Expected CancellationError on iteration \(iteration), got \(error)")
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }
}
