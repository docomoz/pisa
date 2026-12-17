import Foundation

public struct MCPHTTPRequest: Equatable, Sendable {
    public struct Header: Equatable, Sendable {
        public let name: String
        public let value: String

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    public let method: String
    public let target: String
    public let httpVersion: String
    public let headers: [Header]
    public let body: Data

    public init(method: String, target: String, httpVersion: String = "HTTP/1.1", headers: [Header], body: Data = Data()) {
        self.method = method
        self.target = target
        self.httpVersion = httpVersion
        self.headers = headers
        self.body = body
    }

    public func headerValues(_ name: String) -> [String] {
        let lowered = name.lowercased()
        return headers.compactMap { $0.name.lowercased() == lowered ? $0.value : nil }
    }

    public func singleHeader(_ name: String) -> String? {
        let values = headerValues(name)
        return values.count == 1 ? values[0] : nil
    }
}

public struct MCPHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let reasonPhrase: String
    public let headers: [(String, String)]
    public let body: Data

    public init(statusCode: Int, reasonPhrase: String, headers: [(String, String)] = [], body: Data = Data()) {
        self.statusCode = statusCode
        self.reasonPhrase = reasonPhrase
        self.headers = headers
        self.body = body
    }

    public static func == (lhs: MCPHTTPResponse, rhs: MCPHTTPResponse) -> Bool {
        lhs.statusCode == rhs.statusCode
            && lhs.reasonPhrase == rhs.reasonPhrase
            && lhs.body == rhs.body
            && lhs.headers.count == rhs.headers.count
            && zip(lhs.headers, rhs.headers).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
    }

    public func serialize() -> Data {
        var lines = ["HTTP/1.1 \(statusCode) \(reasonPhrase)"]
        var hasContentLength = false
        var hasConnection = false
        var hasCacheControl = false
        var hasNoSniff = false
        for (name, value) in headers {
            let lowered = name.lowercased()
            if lowered == "content-length" { hasContentLength = true }
            if lowered == "connection" { hasConnection = true }
            if lowered == "cache-control" { hasCacheControl = true }
            if lowered == "x-content-type-options" { hasNoSniff = true }
            lines.append("\(name): \(value)")
        }
        if !hasContentLength { lines.append("Content-Length: \(body.count)") }
        if !hasConnection { lines.append("Connection: close") }
        if !hasCacheControl { lines.append("Cache-Control: no-store") }
        if !hasNoSniff { lines.append("X-Content-Type-Options: nosniff") }
        let head = lines.joined(separator: "\r\n") + "\r\n\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }

    public static func json(_ statusCode: Int, reason: String, object: [String: Any], extraHeaders: [(String, String)] = []) -> MCPHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        var allHeaders: [(String, String)] = [("Content-Type", "application/json; charset=utf-8")]
        allHeaders.append(contentsOf: extraHeaders)
        return MCPHTTPResponse(statusCode: statusCode, reasonPhrase: reason, headers: allHeaders, body: data)
    }

    public static func jsonData(_ statusCode: Int, reason: String, data: Data, extraHeaders: [(String, String)] = []) -> MCPHTTPResponse {
        var allHeaders: [(String, String)] = [("Content-Type", "application/json; charset=utf-8")]
        allHeaders.append(contentsOf: extraHeaders)
        return MCPHTTPResponse(statusCode: statusCode, reasonPhrase: reason, headers: allHeaders, body: data)
    }

    public static func empty(_ statusCode: Int, reason: String, headers: [(String, String)] = []) -> MCPHTTPResponse {
        MCPHTTPResponse(statusCode: statusCode, reasonPhrase: reason, headers: headers, body: Data())
    }
}

/// Strict incremental HTTP/1.1 request parser for a single request per connection (`Connection: close`).
public final class MCPHTTPRequestParser {
    public enum ParseResult: Equatable {
        case incomplete
        case complete(MCPHTTPRequest)
        case error(MCPHTTPResponse)
    }

    private enum BodyMode {
        case fixed(Int)
        case chunked
    }

    private struct ParsedHead {
        let method: String
        let target: String
        let httpVersion: String
        let headers: [MCPHTTPRequest.Header]
        let bodyMode: BodyMode
    }

    private enum HeadParseOutcome {
        case ok(ParsedHead)
        case error(MCPHTTPResponse)
    }

    public static let maxHeaderBytes = 16_384
    public static let maxHeaderCount = 128
    public static let maxBodyBytes = MCPServiceConstants.maxRequestBytes

    private var buffer = Data()
    private var parsedHead: ParsedHead?
    private var pending100Continue = false
    private var chunkedBody = Data()
    private var chunkedOffset = 0
    private var chunkedFinished = false

    public init() {}

    public func consumePending100Continue() -> Bool {
        guard pending100Continue else { return false }
        pending100Continue = false
        return true
    }

    public func feed(_ chunk: Data) -> ParseResult {
        if !chunk.isEmpty {
            buffer.append(chunk)
        }

        if parsedHead == nil {
            guard let headerEnd = findCRLFCRLF(in: buffer) else {
                if buffer.count > Self.maxHeaderBytes {
                    return .error(MCPHTTPResponse.json(431, reason: "Request Header Fields Too Large", object: ["error": "Request headers exceed limit"]))
                }
                return .incomplete
            }
            if headerEnd > Self.maxHeaderBytes {
                return .error(MCPHTTPResponse.json(431, reason: "Request Header Fields Too Large", object: ["error": "Request headers exceed limit"]))
            }
            let headData = Data(buffer[..<headerEnd])
            buffer.removeSubrange(..<(headerEnd + 4))
            switch parseHead(headData) {
            case .ok(let head):
                parsedHead = head
                let expectsContinue = head.headers.contains {
                    $0.name.lowercased() == "expect" && $0.value.lowercased() == "100-continue"
                }
                if expectsContinue {
                    switch head.bodyMode {
                    case .fixed(let expectedLength) where buffer.count < expectedLength:
                        pending100Continue = true
                    case .chunked:
                        pending100Continue = true
                    default:
                        break
                    }
                }
            case .error(let response):
                return .error(response)
            }
        }

        guard let head = parsedHead else { return .incomplete }

        switch head.bodyMode {
        case .fixed(let expectedLength):
            if buffer.count < expectedLength {
                return .incomplete
            }
            let body = Data(buffer.prefix(expectedLength))
            return .complete(MCPHTTPRequest(
                method: head.method,
                target: head.target,
                httpVersion: head.httpVersion,
                headers: head.headers,
                body: body
            ))

        case .chunked:
            return parseChunkedBody(head: head)
        }
    }

    private func parseHead(_ headData: Data) -> HeadParseOutcome {
        guard let headText = String(data: headData, encoding: .utf8) ?? String(data: headData, encoding: .isoLatin1) else {
            return .error(badRequest("Malformed request headers"))
        }
        let lines = headText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .error(badRequest("Missing request line"))
        }
        let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard requestParts.count == 3 else {
            return .error(badRequest("Malformed request line"))
        }
        let method = String(requestParts[0])
        let target = String(requestParts[1])
        let version = String(requestParts[2])
        guard !method.isEmpty, method.allSatisfy({ $0.isASCII && $0.isUppercase }),
              !target.isEmpty, target.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }),
              version == "HTTP/1.1" || version == "HTTP/1.0" else {
            return .error(badRequest("Unsupported HTTP request line"))
        }

        let headerLines = Array(lines.dropFirst())
        guard headerLines.count <= Self.maxHeaderCount else {
            return .error(MCPHTTPResponse.json(431, reason: "Request Header Fields Too Large", object: ["error": "Too many headers"]))
        }

        var headers: [MCPHTTPRequest.Header] = []
        headers.reserveCapacity(headerLines.count)
        for line in headerLines {
            if line.isEmpty { continue }
            guard !line.hasPrefix(" "), !line.hasPrefix("\t"),
                  let colon = line.firstIndex(of: ":") else {
                return .error(badRequest("Malformed header field"))
            }
            let name = String(line[..<colon])
            guard !name.isEmpty, name.unicodeScalars.allSatisfy(isTokenChar) else {
                return .error(badRequest("Invalid header name"))
            }
            let rawValue = String(line[line.index(after: colon)...])
            let value = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            headers.append(.init(name: name, value: value))
        }

        let transferEncodings = headers.compactMap { $0.name.lowercased() == "transfer-encoding" ? $0.value : nil }
        let contentLengths = headers.compactMap { $0.name.lowercased() == "content-length" ? $0.value : nil }

        if !transferEncodings.isEmpty && !contentLengths.isEmpty {
            return .error(badRequest("Conflicting Transfer-Encoding and Content-Length"))
        }

        let bodyMode: BodyMode
        if !transferEncodings.isEmpty {
            let tokens = transferEncodings
                .flatMap { $0.split(separator: ",") }
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .filter { !$0.isEmpty }
            guard tokens == ["chunked"] else {
                return .error(MCPHTTPResponse.json(501, reason: "Not Implemented", object: ["error": "Unsupported Transfer-Encoding"]))
            }
            bodyMode = .chunked
        } else if !contentLengths.isEmpty {
            let parsedLengths = contentLengths.flatMap { $0.split(separator: ",") }.map { $0.trimmingCharacters(in: .whitespaces) }
            guard !parsedLengths.isEmpty else {
                return .error(badRequest("Invalid Content-Length"))
            }
            var resolved: Int?
            for token in parsedLengths {
                guard !token.isEmpty, token.allSatisfy({ $0.isASCII && $0.isNumber }), let length = Int(token), length >= 0 else {
                    return .error(badRequest("Invalid Content-Length"))
                }
                if let existing = resolved, existing != length {
                    return .error(badRequest("Conflicting Content-Length values"))
                }
                resolved = length
            }
            guard let finalLength = resolved else {
                return .error(badRequest("Invalid Content-Length"))
            }
            if finalLength > Self.maxBodyBytes {
                return .error(MCPHTTPResponse.json(413, reason: "Payload Too Large", object: ["error": "Request body exceeds maximum size"]))
            }
            bodyMode = .fixed(finalLength)
        } else {
            bodyMode = .fixed(0)
        }

        return .ok(ParsedHead(
            method: method,
            target: target,
            httpVersion: version,
            headers: headers,
            bodyMode: bodyMode
        ))
    }

    private func parseChunkedBody(head: ParsedHead) -> ParseResult {
        while true {
            if chunkedFinished {
                // Consume trailer section ending in CRLF (either immediate CRLF or trailer headers + CRLFCRLF)
                let remaining = buffer[chunkedOffset...]
                if remaining.count >= 2,
                   remaining[remaining.startIndex] == 13,
                   remaining[remaining.index(after: remaining.startIndex)] == 10 {
                    return .complete(MCPHTTPRequest(
                        method: head.method,
                        target: head.target,
                        httpVersion: head.httpVersion,
                        headers: head.headers,
                        body: chunkedBody
                    ))
                }
                if let trailerEnd = findCRLFCRLF(in: Data(remaining)) {
                    if trailerEnd > Self.maxHeaderBytes {
                        return .error(MCPHTTPResponse.json(431, reason: "Request Header Fields Too Large", object: ["error": "Trailer headers exceed limit"]))
                    }
                    return .complete(MCPHTTPRequest(
                        method: head.method,
                        target: head.target,
                        httpVersion: head.httpVersion,
                        headers: head.headers,
                        body: chunkedBody
                    ))
                }
                if remaining.count > Self.maxHeaderBytes {
                    return .error(MCPHTTPResponse.json(431, reason: "Request Header Fields Too Large", object: ["error": "Trailer headers exceed limit"]))
                }
                return .incomplete
            }

            guard let lineEnd = findCRLF(in: buffer, from: chunkedOffset) else {
                if buffer.count - chunkedOffset > 1024 {
                    return .error(badRequest("Malformed chunk size line"))
                }
                return .incomplete
            }
            let sizeLineData = buffer[chunkedOffset..<lineEnd]
            guard let sizeLine = String(data: sizeLineData, encoding: .ascii) else {
                return .error(badRequest("Malformed chunk size"))
            }
            let sizeToken = sizeLine.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first
                .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: " \t")) } ?? ""
            guard !sizeToken.isEmpty, sizeToken.count <= 16, let chunkSize = Int(sizeToken, radix: 16), chunkSize >= 0 else {
                return .error(badRequest("Invalid chunk size"))
            }
            let dataStart = lineEnd + 2
            if chunkSize == 0 {
                chunkedOffset = dataStart
                chunkedFinished = true
                continue
            }
            if chunkedBody.count + chunkSize > Self.maxBodyBytes {
                return .error(MCPHTTPResponse.json(413, reason: "Payload Too Large", object: ["error": "Request body exceeds maximum size"]))
            }
            let chunkEnd = dataStart + chunkSize
            guard buffer.count >= chunkEnd + 2 else {
                return .incomplete
            }
            guard buffer[chunkEnd] == 13 && buffer[chunkEnd + 1] == 10 else {
                return .error(badRequest("Missing chunk CRLF terminator"))
            }
            chunkedBody.append(buffer[dataStart..<chunkEnd])
            chunkedOffset = chunkEnd + 2
            if chunkedOffset > 65_536 {
                buffer.removeSubrange(..<chunkedOffset)
                chunkedOffset = 0
            }
        }
    }

    private func findCRLFCRLF(in data: Data) -> Int? {
        guard data.count >= 4 else { return nil }
        let bytes = Array(data)
        for index in 0...(bytes.count - 4) {
            if bytes[index] == 13 && bytes[index + 1] == 10 && bytes[index + 2] == 13 && bytes[index + 3] == 10 {
                return index
            }
        }
        return nil
    }

    private func findCRLF(in data: Data, from offset: Int) -> Int? {
        guard data.count - offset >= 2 else { return nil }
        for index in offset...(data.count - 2) {
            if data[index] == 13 && data[index + 1] == 10 {
                return index
            }
        }
        return nil
    }

    private func isTokenChar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        if (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) {
            return true
        }
        switch scalar {
        case "!", "#", "$", "%", "&", "'", "*", "+", "-", ".", "^", "_", "`", "|", "~":
            return true
        default:
            return false
        }
    }

    private func badRequest(_ message: String) -> MCPHTTPResponse {
        MCPHTTPResponse.json(400, reason: "Bad Request", object: ["error": message])
    }
}

/// Stateless Streamable HTTP MCP dispatcher (2025-06-18 / 2025-11-25, no SSE, no sessions).
public final class MCPHTTPDispatcher: @unchecked Sendable {
    public static let advertisedProtocolVersions = ["2025-11-25", "2025-06-18"]
    public static let acceptedHeaderProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    private let handler: MCPHandler
    private let expectedHost: String
    private let tokenProvider: @Sendable () -> String?
    private let isAccessAuthorized: @Sendable () -> Bool

    public init(
        handler: MCPHandler,
        expectedHost: String,
        tokenProvider: @escaping @Sendable () -> String?,
        isAccessAuthorized: @escaping @Sendable () -> Bool
    ) {
        self.handler = handler
        self.expectedHost = expectedHost.lowercased()
        self.tokenProvider = tokenProvider
        self.isAccessAuthorized = isAccessAuthorized
    }

    /// Invokes `completion` with the HTTP response, or `nil` if access was revoked mid-request (caller should drop the connection).
    public func handle(_ request: MCPHTTPRequest, completion: @escaping (MCPHTTPResponse?) -> Void) {
        // 1. Strict Host validation (prevents DNS rebinding; exact 127.0.0.1:<port> match only).
        guard let hostHeader = request.singleHeader("Host"),
              hostHeader.lowercased() == expectedHost else {
            completion(MCPHTTPResponse.json(400, reason: "Bad Request", object: ["error": "Invalid Host header"]))
            return
        }

        // 2. Strict Origin rejection (no browser access, no CORS).
        if !request.headerValues("Origin").isEmpty {
            completion(MCPHTTPResponse.json(403, reason: "Forbidden", object: ["error": "Browser origins are not allowed"]))
            return
        }

        // 3. Bearer token authentication + enabled check.
        guard isAccessAuthorized(),
              let expectedToken = tokenProvider(),
              !expectedToken.isEmpty,
              let authHeader = request.singleHeader("Authorization"),
              Self.matchesBearer(header: authHeader, expectedToken: expectedToken) else {
            completion(MCPHTTPResponse.json(
                401,
                reason: "Unauthorized",
                object: ["error": "Unauthorized"],
                extraHeaders: [("WWW-Authenticate", "Bearer realm=\"pisa-mcp\"")]
            ))
            return
        }

        // 4. Exact endpoint path check.
        guard request.target == "/mcp" else {
            completion(MCPHTTPResponse.json(404, reason: "Not Found", object: ["error": "Not found"]))
            return
        }

        // 5. Method check (GET / DELETE return 405 with Allow: POST per stateless Streamable HTTP).
        guard request.method == "POST" else {
            completion(MCPHTTPResponse.json(
                405,
                reason: "Method Not Allowed",
                object: ["error": "Method not allowed; use POST /mcp"],
                extraHeaders: [("Allow", "POST")]
            ))
            return
        }

        // 6. Content-Type check.
        guard let contentType = request.singleHeader("Content-Type"),
              Self.isJSONMediaType(contentType) else {
            completion(MCPHTTPResponse.json(415, reason: "Unsupported Media Type", object: ["error": "Content-Type must be application/json"]))
            return
        }

        // 7. Accept header check (order-independent MIME token matching).
        let acceptHeaders = request.headerValues("Accept")
        if !acceptHeaders.isEmpty && !Self.acceptsJSON(acceptHeaders) {
            completion(MCPHTTPResponse.json(406, reason: "Not Acceptable", object: ["error": "Accept header must allow application/json"]))
            return
        }

        // 8. Optional MCP-Protocol-Version header check.
        let versionHeaders = request.headerValues("MCP-Protocol-Version")
        if !versionHeaders.isEmpty {
            guard versionHeaders.count == 1,
                  Self.acceptedHeaderProtocolVersions.contains(versionHeaders[0]) else {
                completion(MCPHTTPResponse.json(
                    400,
                    reason: "Bad Request",
                    object: [
                        "error": "Unsupported MCP-Protocol-Version",
                        "supportedProtocolVersions": Self.advertisedProtocolVersions
                    ]
                ))
                return
            }
        }

        // 9. Body size and JSON-RPC parsing.
        guard request.body.count <= MCPServiceConstants.maxRequestBytes else {
            completion(MCPHTTPResponse.json(413, reason: "Payload Too Large", object: ["error": "Request exceeds maximum size"]))
            return
        }
        guard let parsedJSON = try? JSONSerialization.jsonObject(with: request.body) else {
            completion(MCPHTTPResponse.json(
                400,
                reason: "Bad Request",
                object: ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]]
            ))
            return
        }
        if parsedJSON is [Any] {
            completion(MCPHTTPResponse.json(
                400,
                reason: "Bad Request",
                object: ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "JSON-RPC batch requests are not supported"]]
            ))
            return
        }
        guard let payload = parsedJSON as? [String: Any],
              payload["jsonrpc"] as? String == "2.0",
              let method = payload["method"] as? String,
              !method.isEmpty else {
            let id = (parsedJSON as? [String: Any])?["id"] ?? NSNull()
            completion(MCPHTTPResponse.json(
                400,
                reason: "Bad Request",
                object: ["jsonrpc": "2.0", "id": id, "error": ["code": -32600, "message": "Invalid request"]]
            ))
            return
        }

        // Notifications have no "id" member -> return 202 Accepted with empty body.
        guard let id = payload["id"] else {
            if method.hasPrefix("notifications/") {
                completion(isAccessAuthorized() ? MCPHTTPResponse.empty(202, reason: "Accepted") : nil)
            } else {
                completion(MCPHTTPResponse.json(
                    400,
                    reason: "Bad Request",
                    object: ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Missing request id"]]
                ))
            }
            return
        }

        // Handle initialize and ping directly so protocolVersion reflects Streamable HTTP capabilities.
        if method == "initialize" {
            guard isAccessAuthorized() else { completion(nil); return }
            let params = payload["params"] as? [String: Any] ?? [:]
            let initResult = MCPHandler.initializeResult(
                params: params,
                supportedProtocolVersions: Self.advertisedProtocolVersions
            )
            completion(MCPHTTPResponse.json(200, reason: "OK", object: [
                "jsonrpc": "2.0",
                "id": id,
                "result": initResult
            ]))
            return
        }

        if method == "ping" {
            guard isAccessAuthorized() else { completion(nil); return }
            completion(MCPHTTPResponse.json(200, reason: "OK", object: [
                "jsonrpc": "2.0",
                "id": id,
                "result": [:] as [String: Any]
            ]))
            return
        }

        if method == "server/discover" {
            guard isAccessAuthorized() else { completion(nil); return }
            completion(MCPHTTPResponse.json(200, reason: "OK", object: [
                "jsonrpc": "2.0",
                "id": id,
                "error": [
                    "code": -32601,
                    "message": "Method not found; use initialize with protocolVersion 2025-11-25 or 2025-06-18",
                    "data": ["supportedProtocolVersions": Self.advertisedProtocolVersions]
                ] as [String: Any]
            ]))
            return
        }

        // Delegate tools/list, tools/call, and other methods through MCPSnapshotStore's 3-phase commit gate.
        handler.handleCommitted(payload) { [isAccessAuthorized] response in
            guard isAccessAuthorized() else {
                completion(nil)
                return
            }
            guard let response else {
                completion(MCPHTTPResponse.empty(202, reason: "Accepted"))
                return
            }
            guard let data = try? JSONSerialization.data(withJSONObject: response, options: [.sortedKeys]) else {
                completion(MCPHTTPResponse.json(
                    500,
                    reason: "Internal Server Error",
                    object: ["jsonrpc": "2.0", "id": id, "error": ["code": -32603, "message": "Failed to encode response"]]
                ))
                return
            }
            guard data.count <= MCPServiceConstants.maxResponseBytes else {
                completion(MCPHTTPResponse.json(
                    200,
                    reason: "OK",
                    object: ["jsonrpc": "2.0", "id": id, "error": ["code": -32603, "message": "Response exceeds maximum size"]]
                ))
                return
            }
            completion(MCPHTTPResponse.jsonData(200, reason: "OK", data: data))
        }
    }

    public static func matchesBearer(header: String, expectedToken: String) -> Bool {
        let trimmed = header.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        let provided = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        return constantTimeEquals(Data(provided.utf8), Data(expectedToken.utf8))
    }

    public static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= (a ^ b)
        }
        return diff == 0
    }

    public static func isJSONMediaType(_ contentType: String) -> Bool {
        let media = contentType.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        return media == "application/json"
    }

    public static func acceptsJSON(_ acceptHeaders: [String]) -> Bool {
        let items = acceptHeaders.flatMap { $0.split(separator: ",") }
        for rawItem in items {
            let parts = rawItem.split(separator: ";")
            guard let first = parts.first else { continue }
            let media = first.trimmingCharacters(in: .whitespaces).lowercased()
            let rejectedByQ = parts.dropFirst().contains { param in
                let trimmed = param.trimmingCharacters(in: .whitespaces).lowercased()
                return trimmed == "q=0" || trimmed == "q=0.0" || trimmed == "q=0.00" || trimmed == "q=0.000"
            }
            if rejectedByQ { continue }
            if media == "application/json" || media == "application/*" || media == "*/*" {
                return true
            }
        }
        return false
    }
}
