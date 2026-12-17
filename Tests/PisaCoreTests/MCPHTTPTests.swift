import Foundation
import XCTest
@testable import PisaCore

final class MCPHTTPTests: XCTestCase {
    private let validToken = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    private let expectedHost = "127.0.0.1:49173"

    // MARK: - Parser Tests

    func testParserHandlesFragmentedFixedLengthRequest() {
        let body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}"
        let raw = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:49173\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let bytes = Array(raw.utf8)
        let parser = MCPHTTPRequestParser()

        var completed: MCPHTTPRequest?
        for offset in stride(from: 0, to: bytes.count, by: 7) {
            let chunk = Data(bytes[offset..<min(offset + 7, bytes.count)])
            switch parser.feed(chunk) {
            case .incomplete:
                break
            case .complete(let req):
                completed = req
            case .error(let response):
                XCTFail("Unexpected parse error: \(response.statusCode)")
            }
        }
        XCTAssertEqual(completed?.method, "POST")
        XCTAssertEqual(completed?.target, "/mcp")
        XCTAssertEqual(completed?.singleHeader("host"), "127.0.0.1:49173")
        XCTAssertEqual(String(data: completed?.body ?? Data(), encoding: .utf8), body)
    }

    func testParserHandlesChunkedTransferEncoding() {
        let raw = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:49173\r\nTransfer-Encoding: chunked\r\n\r\n"
            + "a;ext=1\r\n{\"jsonrpc\"\r\n"
            + "1b\r\n:\"2.0\",\"id\":2,\"method\":\"pi\"\r\n"
            + "1\r\n}\r\n"
            + "0\r\n\r\n"
        let parser = MCPHTTPRequestParser()
        guard case .complete(let req) = parser.feed(Data(raw.utf8)) else {
            return XCTFail("Expected complete chunked request")
        }
        XCTAssertEqual(String(data: req.body, encoding: .utf8), "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"pi\"}")
    }

    func testParserRejectsConflictingLengthAndChunked() {
        let raw = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:49173\r\nContent-Length: 2\r\nTransfer-Encoding: chunked\r\n\r\n{}"
        let parser = MCPHTTPRequestParser()
        guard case .error(let response) = parser.feed(Data(raw.utf8)) else {
            return XCTFail("Expected 400 error")
        }
        XCTAssertEqual(response.statusCode, 400)
    }

    func testParserRejectsOversizedBodyWith413() {
        let tooBig = MCPServiceConstants.maxRequestBytes + 1
        let raw = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:49173\r\nContent-Length: \(tooBig)\r\n\r\n"
        let parser = MCPHTTPRequestParser()
        guard case .error(let response) = parser.feed(Data(raw.utf8)) else {
            return XCTFail("Expected 413 error")
        }
        XCTAssertEqual(response.statusCode, 413)
    }

    func testParserDetectsExpect100Continue() {
        let head = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:49173\r\nExpect: 100-continue\r\nContent-Length: 2\r\n\r\n"
        let parser = MCPHTTPRequestParser()
        XCTAssertEqual(parser.feed(Data(head.utf8)), .incomplete)
        XCTAssertTrue(parser.consumePending100Continue())
        XCTAssertFalse(parser.consumePending100Continue())
        guard case .complete(let req) = parser.feed(Data("{}".utf8)) else {
            return XCTFail("Expected complete request after body arrives")
        }
        XCTAssertEqual(String(data: req.body, encoding: .utf8), "{}")
    }

    // MARK: - Dispatcher Security & Protocol Tests

    private func makeFixture() throws -> (root: URL, library: MeetingLibrary, store: MCPSnapshotStore, dispatcher: MCPHTTPDispatcher, meeting: Meeting, trashed: Meeting, folder: MeetingFolder) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pisa-mcp-http-\(UUID().uuidString)")
        let library = try MeetingLibrary(root: root.appendingPathComponent("Library"))
        let store = MCPSnapshotStore(root: root.appendingPathComponent("Snapshot"))

        let folder = MeetingFolder(name: "Продукт")
        try library.saveFolders([folder])

        var active = Meeting(title: "Синк по App Store", source: "Толк")
        active.status = .ready
        active.folderID = folder.id
        active.notes = "Секретное слово заметки: альбатрос"
        active.segments = [
            TranscriptSegment(start: 0, end: 5, speaker: "Максим", text: "Проверяем локальный HTTP MCP"),
            TranscriptSegment(start: 6, end: 11, speaker: "Анна", text: "Подключаем Codex и Claude Code")
        ]
        try library.save(active)

        var trashed = Meeting(title: "Удалённая встреча", source: "Толк")
        trashed.status = .ready
        trashed.deletedAt = Date()
        trashed.segments = [TranscriptSegment(start: 0, end: 3, speaker: "Максим", text: "Не должно утечь")]
        try library.save(trashed)

        try store.publishFull(meetings: [active, trashed], folders: [folder], library: library, analyticsEnabled: false)
        let handler = MCPHandler(snapshotStore: store)
        let dispatcher = MCPHTTPDispatcher(
            handler: handler,
            expectedHost: expectedHost,
            tokenProvider: { [validToken] in validToken },
            isAccessAuthorized: { true }
        )
        return (root, library, store, dispatcher, active, trashed, folder)
    }

    private func send(_ dispatcher: MCPHTTPDispatcher, _ request: MCPHTTPRequest) -> MCPHTTPResponse? {
        let exp = expectation(description: "dispatch")
        var result: MCPHTTPResponse?
        dispatcher.handle(request) { response in
            result = response
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)
        return result
    }

    private func jsonRequest(
        method: String = "POST",
        target: String = "/mcp",
        host: String? = "127.0.0.1:49173",
        origin: String? = nil,
        auth: String? = nil,
        contentType: String? = "application/json; charset=utf-8",
        accept: String? = "text/event-stream, application/json",
        protocolVersion: String? = "2025-11-25",
        body: Data = Data()
    ) -> MCPHTTPRequest {
        var headers: [MCPHTTPRequest.Header] = []
        if let host { headers.append(.init(name: "Host", value: host)) }
        if let origin { headers.append(.init(name: "Origin", value: origin)) }
        if let auth { headers.append(.init(name: "Authorization", value: auth)) }
        if let contentType { headers.append(.init(name: "Content-Type", value: contentType)) }
        if let accept { headers.append(.init(name: "Accept", value: accept)) }
        if let protocolVersion { headers.append(.init(name: "MCP-Protocol-Version", value: protocolVersion)) }
        return MCPHTTPRequest(method: method, target: target, headers: headers, body: body)
    }

    private func authHeader() -> String { "Bearer \(validToken)" }

    func testDispatcherEnforcesSecurityHeadersAndMethods() throws {
        let fx = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }
        let pingBody = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}".utf8)

        // Wrong Host (DNS rebinding attempt)
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(host: "evil.example:49173", auth: authHeader(), body: pingBody))?.statusCode, 400)
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(host: "localhost:49173", auth: authHeader(), body: pingBody))?.statusCode, 400)

        // Any Origin header (including "null") is rejected with 403
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(origin: "http://localhost:3000", auth: authHeader(), body: pingBody))?.statusCode, 403)
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(origin: "null", auth: authHeader(), body: pingBody))?.statusCode, 403)

        // Missing or invalid Bearer token -> 401
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(auth: nil, body: pingBody))?.statusCode, 401)
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(auth: "Bearer wrong-token", body: pingBody))?.statusCode, 401)

        // Unknown path -> 404
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(target: "/other", auth: authHeader(), body: pingBody))?.statusCode, 404)

        // GET and DELETE -> 405 with Allow: POST
        let getResp = send(fx.dispatcher, jsonRequest(method: "GET", auth: authHeader(), contentType: nil))
        XCTAssertEqual(getResp?.statusCode, 405)
        XCTAssertTrue(getResp?.headers.contains(where: { $0.0 == "Allow" && $0.1 == "POST" }) == true)
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(method: "DELETE", auth: authHeader(), contentType: nil))?.statusCode, 405)

        // Wrong Content-Type -> 415
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(auth: authHeader(), contentType: "text/plain", body: pingBody))?.statusCode, 415)

        // Unacceptable Accept -> 406; Codex order text/event-stream, application/json -> 200
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(auth: authHeader(), accept: "text/event-stream", body: pingBody))?.statusCode, 406)
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(auth: authHeader(), accept: "text/event-stream, application/json", body: pingBody))?.statusCode, 200)
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(auth: authHeader(), accept: nil, body: pingBody))?.statusCode, 200)
    }

    func testDispatcherHandlesLifecycleNotificationsAndFallbacks() throws {
        let fx = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        // initialize negotiates 2025-11-25 / 2025-06-18
        let initReq = Data("{\"jsonrpc\":\"2.0\",\"id\":\"init-1\",\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\"}}".utf8)
        let initResp = try XCTUnwrap(send(fx.dispatcher, jsonRequest(auth: authHeader(), protocolVersion: nil, body: initReq)))
        XCTAssertEqual(initResp.statusCode, 200)
        let initObj = try XCTUnwrap(JSONSerialization.jsonObject(with: initResp.body) as? [String: Any])
        XCTAssertEqual(initObj["id"] as? String, "init-1")
        let initResult = try XCTUnwrap(initObj["result"] as? [String: Any])
        XCTAssertEqual(initResult["protocolVersion"] as? String, "2025-06-18")

        // notifications/initialized -> 202 with empty body
        let notifReq = Data("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}".utf8)
        let notifResp = try XCTUnwrap(send(fx.dispatcher, jsonRequest(auth: authHeader(), body: notifReq)))
        XCTAssertEqual(notifResp.statusCode, 202)
        XCTAssertTrue(notifResp.body.isEmpty)

        // server/discover (2026-07-28 probe) -> -32601 with correlated id so Codex falls back cleanly
        let discoverReq = Data("{\"jsonrpc\":\"2.0\",\"id\":99,\"method\":\"server/discover\"}".utf8)
        let discoverResp = try XCTUnwrap(send(fx.dispatcher, jsonRequest(auth: authHeader(), body: discoverReq)))
        XCTAssertEqual(discoverResp.statusCode, 200)
        let discoverObj = try XCTUnwrap(JSONSerialization.jsonObject(with: discoverResp.body) as? [String: Any])
        XCTAssertEqual(discoverObj["id"] as? Int, 99)
        XCTAssertEqual((discoverObj["error"] as? [String: Any])?["code"] as? Int, -32601)

        // Batch array -> 400
        let batchReq = Data("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]".utf8)
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(auth: authHeader(), body: batchReq))?.statusCode, 400)

        // Unsupported MCP-Protocol-Version header -> 400
        let pingReq = Data("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}".utf8)
        XCTAssertEqual(send(fx.dispatcher, jsonRequest(auth: authHeader(), protocolVersion: "2099-01-01", body: pingReq))?.statusCode, 400)
    }

    func testDispatcherExecutesToolsAndBlocksTrashedOrRevokedAccess() throws {
        let fx = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        // tools/list
        let listToolsBody = Data("{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/list\"}".utf8)
        let listToolsResp = try XCTUnwrap(send(fx.dispatcher, jsonRequest(auth: authHeader(), body: listToolsBody)))
        XCTAssertEqual(listToolsResp.statusCode, 200)
        let listToolsObj = try XCTUnwrap(JSONSerialization.jsonObject(with: listToolsResp.body) as? [String: Any])
        let tools = try XCTUnwrap((listToolsObj["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), Set(["list_meetings", "search_meetings", "read_transcript", "list_folders", "search_transcripts"]))

        // search_transcripts finds active meeting and never returns trashed meeting
        let searchBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": 11,
            "method": "tools/call",
            "params": ["name": "search_transcripts", "arguments": ["query": "HTTP MCP"]]
        ])
        let searchResp = try XCTUnwrap(send(fx.dispatcher, jsonRequest(auth: authHeader(), body: searchBody)))
        XCTAssertEqual(searchResp.statusCode, 200)
        let searchText = String(data: searchResp.body, encoding: .utf8) ?? ""
        XCTAssertTrue(searchText.contains("Проверяем локальный HTTP MCP"))
        XCTAssertFalse(searchText.contains("Не должно утечь"))

        // read_transcript on trashed meeting returns JSON-RPC error -32602 ("Meeting is in Trash")
        let trashedBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": 12,
            "method": "tools/call",
            "params": ["name": "read_transcript", "arguments": ["meeting_id": fx.trashed.id.uuidString]]
        ])
        let trashedResp = try XCTUnwrap(send(fx.dispatcher, jsonRequest(auth: authHeader(), body: trashedBody)))
        XCTAssertEqual(trashedResp.statusCode, 200)
        let trashedObj = try XCTUnwrap(JSONSerialization.jsonObject(with: trashedResp.body) as? [String: Any])
        XCTAssertEqual((trashedObj["error"] as? [String: Any])?["code"] as? Int, -32602)
        XCTAssertFalse((String(data: trashedResp.body, encoding: .utf8) ?? "").contains("Не должно утечь"))

        // Mid-flight revocation via commit gate drops response (nil) without leaking transcript
        final class AtomicBool: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Bool
            init(_ initial: Bool) { self.value = initial }
            func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
            func set(_ newValue: Bool) { lock.lock(); value = newValue; lock.unlock() }
        }
        let authorized = AtomicBool(true)
        let revokingDispatcher = MCPHTTPDispatcher(
            handler: MCPHandler(snapshotStore: fx.store),
            expectedHost: expectedHost,
            tokenProvider: { [validToken] in validToken },
            isAccessAuthorized: { authorized.get() }
        )
        fx.store.setBeforeCommitGateHook {
            authorized.set(false)
        }
        defer { fx.store.setBeforeCommitGateHook(nil) }

        let readBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": 13,
            "method": "tools/call",
            "params": ["name": "read_transcript", "arguments": ["meeting_id": fx.meeting.id.uuidString]]
        ])
        let revokedResp = send(revokingDispatcher, jsonRequest(auth: authHeader(), body: readBody))
        XCTAssertNil(revokedResp, "Revocation before commit must drop response without sending transcript bytes")
    }

    func testClientConfigurationHTTPHelpers() throws {
        XCTAssertEqual(MCPClientConfiguration.httpURL(port: 49173), "http://127.0.0.1:49173/mcp")

        let codex = MCPClientConfiguration.httpConfiguration(for: .codex, port: 49173, token: "abc123")
        XCTAssertEqual(
            codex,
            "[mcp_servers.pisa]\nurl = \"http://127.0.0.1:49173/mcp\"\nhttp_headers = { Authorization = \"Bearer abc123\" }"
        )
        let codexPreview = MCPClientConfiguration.httpConfigurationPreview(for: .codex, port: 49173)
        XCTAssertTrue(codexPreview.contains("Bearer \(MCPClientConfiguration.maskedTokenPlaceholder)"))
        XCTAssertFalse(codexPreview.contains("abc123"))

        let claude = MCPClientConfiguration.httpConfiguration(for: .claudeCode, port: 49173, token: "abc123")
        XCTAssertEqual(
            claude,
            "claude mcp add --transport http pisa http://127.0.0.1:49173/mcp --header \"Authorization: Bearer abc123\""
        )

        let jsonText = MCPClientConfiguration.httpConfiguration(for: .json, port: 49173, token: "abc123")
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(jsonText.utf8)) as? [String: Any])
        let servers = try XCTUnwrap(jsonObj["mcpServers"] as? [String: Any])
        let pisa = try XCTUnwrap(servers["pisa"] as? [String: Any])
        XCTAssertEqual(pisa["url"] as? String, "http://127.0.0.1:49173/mcp")
        XCTAssertEqual((pisa["headers"] as? [String: Any])?["Authorization"] as? String, "Bearer abc123")
    }
}
