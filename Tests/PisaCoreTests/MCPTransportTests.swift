import Darwin
import Foundation
import XCTest
@testable import PisaCore

private final class LockedResultBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initialValue: Value) {
        self.storage = initialValue
    }

    func set(_ value: Value) {
        lock.lock()
        storage = value
        lock.unlock()
    }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

final class MCPTransportTests: XCTestCase {
    func testEndToEndStdioOverAnonymousXPCWithSnapshotStoreAndRevocation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pisa-transport-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let library = try MeetingLibrary(root: root.appendingPathComponent("Library", isDirectory: true))
        var prefs = Preferences()
        prefs.mcpEnabled = true
        try library.savePreferences(prefs)

        var meeting = Meeting(title: "Синтетическая встреча", source: "Толк")
        meeting.date = ISO8601DateFormatter().date(from: "2026-11-05T12:00:00Z")!
        meeting.duration = 42
        meeting.status = .ready
        meeting.segments = [
            TranscriptSegment(start: 1, end: 6, speaker: "Анна", text: "Проверяем XPC и снимок.")
        ]
        try library.save(meeting)

        let snapshotRoot = root.appendingPathComponent("AppGroupMCP", isDirectory: true)
        let store = MCPSnapshotStore(root: snapshotRoot)
        let controller = MCPSnapshotSyncController(library: library, store: store, coalescingDelay: 0)
        XCTAssertTrue(controller.reconcile(library: library, analyticsEnabled: false))

        let handler = MCPHandler(snapshotStore: store)
        let listener = NSXPCListener.anonymous()
        let server = MCPXPCServer(listener: listener, handler: handler, buildVersion: "1.0.0-42")
        server.start()
        defer { server.invalidate() }

        let client = MCPXPCClient(endpoint: server.endpoint, requestTimeout: MCPServiceConstants.requestTimeoutSeconds)
        defer { client.invalidate() }

        let hello = try runDriver(client: client, server: server, store: store, meetingID: meeting.id, snapshotRootPath: snapshotRoot.path)
        XCTAssertEqual(hello.protocolVersion, MCPServiceConstants.xpcProtocolVersion)
        XCTAssertEqual(hello.buildVersion, "1.0.0-42")
    }

    private func runDriver(
        client: MCPXPCClient,
        server: MCPXPCServer,
        store: MCPSnapshotStore,
        meetingID: UUID,
        snapshotRootPath: String
    ) throws -> (protocolVersion: Int, buildVersion: String) {
        let driverFinished = expectation(description: "MCP transport driver finished")
        let outcome = LockedResultBox<Result<(protocolVersion: Int, buildVersion: String), Error>?>(nil)

        DispatchQueue.global(qos: .userInitiated).async {
            defer { driverFinished.fulfill() }
            do {
                let hello = try self.executeStdioOverXPCFlow(
                    client: client,
                    server: server,
                    store: store,
                    meetingID: meetingID,
                    snapshotRootPath: snapshotRootPath
                )
                outcome.set(.success(hello))
            } catch {
                outcome.set(.failure(error))
            }
        }

        wait(for: [driverFinished], timeout: 60)
        let result = try XCTUnwrap(outcome.value, "Driver did not produce an outcome")
        return try result.get()
    }

    private func executeStdioOverXPCFlow(
        client: MCPXPCClient,
        server: MCPXPCServer,
        store: MCPSnapshotStore,
        meetingID: UUID,
        snapshotRootPath: String
    ) throws -> (protocolVersion: Int, buildVersion: String) {
        let hello = try client.probeHello(timeout: 10).get()

        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let runner = MCPStdioRunner(
            client: client,
            inputFD: inputPipe.fileHandleForReading.fileDescriptor,
            outputHandle: outputPipe.fileHandleForWriting
        )

        let runnerGroup = DispatchGroup()
        let runnerExitCode = LockedResultBox<Int32>(-1)
        var runnerFinishedCleanly = false
        runnerGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { runnerGroup.leave() }
            withExtendedLifetime((inputPipe, outputPipe)) {
                runnerExitCode.set(runner.run())
            }
        }

        defer {
            if !runnerFinishedCleanly {
                try? inputPipe.fileHandleForWriting.close()
                _ = runnerGroup.wait(timeout: .now() + 20)
            }
        }

        var readBuffer = Data()
        func sendLine(_ object: [String: Any]) throws {
            var line = try JSONSerialization.data(withJSONObject: object)
            line.append(10)
            try inputPipe.fileHandleForWriting.write(contentsOf: line)
        }

        func readResponseLine(timeoutMs: Int32 = 35_000) throws -> [String: Any] {
            let fd = outputPipe.fileHandleForReading.fileDescriptor
            let deadline = DispatchTime.now() + .milliseconds(Int(timeoutMs))
            while true {
                if let end = readBuffer.firstIndex(of: 10) {
                    let line = Data(readBuffer[..<end])
                    readBuffer.removeSubrange(...end)
                    return try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
                }
                let remainingNs = Int64(deadline.uptimeNanoseconds) - Int64(DispatchTime.now().uptimeNanoseconds)
                if remainingNs <= 0 {
                    XCTFail("Timed out waiting for response on stdout while stdin is open")
                    throw POSIXError(.ETIMEDOUT)
                }
                let remainingMs = Int32(min(Int64(Int32.max), max(1, (remainingNs + 999_999) / 1_000_000)))
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let polled = poll(&descriptor, 1, remainingMs)
                if polled < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if polled == 0 {
                    XCTFail("Timed out waiting for response on stdout while stdin is open")
                    throw POSIXError(.ETIMEDOUT)
                }
                if descriptor.revents & Int16(POLLIN) != 0 {
                    let chunk = outputPipe.fileHandleForReading.availableData
                    if chunk.isEmpty {
                        XCTFail("Unexpected EOF on stdout")
                        throw POSIXError(.EPIPE)
                    }
                    readBuffer.append(chunk)
                    continue
                }
                if descriptor.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 {
                    XCTFail("Unexpected EOF/hangup on stdout (revents=\(descriptor.revents))")
                    throw POSIXError(.EPIPE)
                }
            }
        }

        func assertNoResponseAvailable(timeoutMs: Int32 = 150) {
            XCTAssertTrue(readBuffer.isEmpty)
            let deadline = DispatchTime.now() + .milliseconds(Int(timeoutMs))
            while true {
                let remainingNs = Int64(deadline.uptimeNanoseconds) - Int64(DispatchTime.now().uptimeNanoseconds)
                if remainingNs <= 0 { return }
                let remainingMs = Int32(min(Int64(Int32.max), max(1, (remainingNs + 999_999) / 1_000_000)))
                var descriptor = pollfd(fd: outputPipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let polled = poll(&descriptor, 1, remainingMs)
                if polled < 0 && errno == EINTR { continue }
                XCTAssertEqual(polled, 0)
                return
            }
        }

        // 1. Local initialize, notifications/initialized (no reply), and ping while stdin stays open.
        try sendLine(["jsonrpc": "2.0", "id": 1, "method": "initialize"])
        let initReply = try readResponseLine()
        XCTAssertNotNil((initReply["result"] as? [String: Any])?["protocolVersion"])

        try sendLine(["jsonrpc": "2.0", "method": "notifications/initialized"])
        assertNoResponseAvailable()

        try sendLine(["jsonrpc": "2.0", "id": 2, "method": "ping"])
        let pingReply = try readResponseLine()
        XCTAssertEqual((pingReply["result"] as? [String: Any])?.isEmpty, true)

        // 2. XPC tools/list, list_meetings, and read_transcript read from the sanitized snapshot.
        try sendLine(["jsonrpc": "2.0", "id": 3, "method": "tools/list"])
        let listReply = try readResponseLine()
        let listResult = try XCTUnwrap(listReply["result"] as? [String: Any], "Unexpected tools/list reply: \(listReply)")
        let tools = (listResult["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        XCTAssertEqual(tools, ["list_meetings", "search_meetings", "read_transcript", "list_folders", "search_transcripts"])

        try sendLine([
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "list_meetings", "arguments": [:]]
        ])
        let listMeetingsReply = try readResponseLine()
        let listStructured = try XCTUnwrap((listMeetingsReply["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        let listedMeetings = try XCTUnwrap(listStructured["meetings"] as? [[String: Any]])
        XCTAssertEqual(listedMeetings.first?["id"] as? String, meetingID.uuidString)
        XCTAssertEqual(listedMeetings.first?["title"] as? String, "Синтетическая встреча")

        try sendLine([
            "jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": ["name": "read_transcript", "arguments": ["meeting_id": meetingID.uuidString]]
        ])
        let readReply = try readResponseLine()
        let readStructured = try XCTUnwrap((readReply["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        let readSegments = try XCTUnwrap(readStructured["segments"] as? [[String: Any]])
        XCTAssertEqual(readSegments.first?["text"] as? String, "Проверяем XPC и снимок.")

        // 3. Revoke snapshot -> immediate -32001 on next request.
        try store.revokeAndWipe()
        try sendLine([
            "jsonrpc": "2.0", "id": 6, "method": "tools/call",
            "params": ["name": "list_meetings", "arguments": [:]]
        ])
        let revokedReply = try readResponseLine()
        XCTAssertEqual((revokedReply["error"] as? [String: Any])?["code"] as? Int, -32001)

        // 4. Stop XPC listener -> clean isError: true for tools/call and -32001 for tools/list without path leaks.
        server.invalidate()

        try sendLine([
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": ["name": "list_meetings", "arguments": [:]]
        ])
        let unavailableCall = try readResponseLine()
        let unavailableCallResult = try XCTUnwrap(unavailableCall["result"] as? [String: Any])
        XCTAssertEqual(unavailableCallResult["isError"] as? Bool, true)
        let callMsg = try XCTUnwrap((unavailableCallResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertEqual(callMsg, MCPStdioRunner.serviceUnavailableMessage)
        XCTAssertFalse(callMsg.contains("Файлы и папки"))
        XCTAssertFalse(callMsg.contains(snapshotRootPath))

        try sendLine(["jsonrpc": "2.0", "id": 8, "method": "tools/list"])
        let unavailableList = try readResponseLine()
        let unavailableListError = try XCTUnwrap(unavailableList["error"] as? [String: Any])
        XCTAssertEqual(unavailableListError["code"] as? Int, -32001)
        XCTAssertEqual(unavailableListError["message"] as? String, MCPStdioRunner.serviceUnavailableMessage)

        // Close stdin and verify clean exit.
        try inputPipe.fileHandleForWriting.close()
        let waitResult = runnerGroup.wait(timeout: .now() + 20)
        runnerFinishedCleanly = true
        XCTAssertEqual(waitResult, .success)
        XCTAssertEqual(runnerExitCode.value, 0)
        return hello
    }

    func testClientRejectsOversizedRequestsAndHandlesInvalidationCleanly() throws {
        let endpoint = NSXPCListener.anonymous().endpoint
        let client = MCPXPCClient(endpoint: endpoint, requestTimeout: 1)
        let oversized = Data(repeating: 0x41, count: MCPServiceConstants.maxRequestBytes + 1)
        XCTAssertEqual(client.sendRequest(oversized), .failure(.invalidRequestSize))

        client.invalidate()
        let small = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}".utf8)
        guard case .failure(.serviceUnavailable) = client.sendRequest(small) else {
            return XCTFail("Expected serviceUnavailable after invalidate")
        }
        guard case .failure(.serviceUnavailable) = client.probeHello(timeout: 0.5) else {
            return XCTFail("Expected serviceUnavailable from probeHello after invalidate")
        }
    }

    func testCodeSigningRequirementFormattingMatchesAppleTN3127() {
        XCTAssertEqual(
            MCPServiceConstants.agentCodeSigningRequirement,
            #"anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = "7588L9L5P4" and identifier "com.docomoz.pisa.mcp-agent""#
        )
        XCTAssertEqual(
            MCPServiceConstants.clientCodeSigningRequirement,
            #"anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = "7588L9L5P4" and (identifier "com.docomoz.pisa.mcp" or identifier "com.docomoz.pisa")"#
        )
    }

    func testBundleBuildVersionFormatsMainBundle() {
        let formatted = MCPServiceConstants.bundleBuildVersion(from: .main)
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let bundleVersion = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        XCTAssertEqual(formatted, "\(shortVersion)-\(bundleVersion)")
    }
}
