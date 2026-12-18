import Darwin
import Dispatch
import Foundation

@objc public protocol PisaMCPServiceProtocol {
    func hello(protocolVersion: Int, withReply reply: @escaping (Int, String, String?) -> Void)
    func handleRequest(_ requestData: Data, withReply reply: @escaping (Data?, String?) -> Void)
}

public final class MCPXPCServer: NSObject, NSXPCListenerDelegate, PisaMCPServiceProtocol, @unchecked Sendable {
    private let listener: NSXPCListener
    private let handler: MCPHandler
    private let buildVersion: String
    private let codeSigningRequirement: String?
    private let idleTimeout: TimeInterval?
    private let onIdleTimeout: (@Sendable () -> Void)?

    private let lock = NSLock()
    private let idleQueue = DispatchQueue(label: "com.docomoz.pisa.mcp-xpc-idle")
    private var started = false
    private var invalidated = false
    private var activeConnections: [ObjectIdentifier: NSXPCConnection] = [:]
    private var inFlightRequests = 0
    private var idleWorkItem: DispatchWorkItem?

    public var endpoint: NSXPCListenerEndpoint { listener.endpoint }

    public convenience init(
        machServiceName: String = MCPServiceConstants.machServiceName,
        handler: MCPHandler,
        buildVersion: String,
        codeSigningRequirement: String? = MCPServiceConstants.clientCodeSigningRequirement,
        idleTimeout: TimeInterval? = MCPServiceConstants.agentIdleTimeoutSeconds,
        onIdleTimeout: (@Sendable () -> Void)? = nil
    ) {
        self.init(
            listener: NSXPCListener(machServiceName: machServiceName),
            handler: handler,
            buildVersion: buildVersion,
            codeSigningRequirement: codeSigningRequirement,
            idleTimeout: idleTimeout,
            onIdleTimeout: onIdleTimeout
        )
    }

    public init(
        listener: NSXPCListener,
        handler: MCPHandler,
        buildVersion: String,
        codeSigningRequirement: String? = nil,
        idleTimeout: TimeInterval? = nil,
        onIdleTimeout: (@Sendable () -> Void)? = nil
    ) {
        self.listener = listener
        self.handler = handler
        self.buildVersion = buildVersion
        self.codeSigningRequirement = codeSigningRequirement
        self.idleTimeout = idleTimeout
        self.onIdleTimeout = onIdleTimeout
        super.init()
    }

    public func start() {
        lock.lock()
        guard !started, !invalidated else {
            lock.unlock()
            return
        }
        started = true
        listener.delegate = self
        if let codeSigningRequirement {
            listener.setConnectionCodeSigningRequirement(codeSigningRequirement)
        }
        scheduleIdleTimerLocked()
        lock.unlock()
        listener.resume()
    }

    public func invalidate() {
        lock.lock()
        guard !invalidated else {
            lock.unlock()
            return
        }
        invalidated = true
        idleWorkItem?.cancel()
        idleWorkItem = nil
        let connections = Array(activeConnections.values)
        activeConnections.removeAll()
        lock.unlock()

        for connection in connections {
            connection.invalidate()
        }
        listener.invalidate()
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        guard newConnection.effectiveUserIdentifier == getuid() else {
            return false
        }

        let connectionID = ObjectIdentifier(newConnection)
        lock.lock()
        guard !invalidated else {
            lock.unlock()
            return false
        }
        activeConnections[connectionID] = newConnection
        idleWorkItem?.cancel()
        idleWorkItem = nil
        lock.unlock()

        newConnection.exportedInterface = NSXPCInterface(with: PisaMCPServiceProtocol.self)
        newConnection.exportedObject = self
        newConnection.invalidationHandler = { [weak self] in
            self?.connectionDidInvalidate(id: connectionID)
        }
        newConnection.interruptionHandler = { [weak self] in
            self?.connectionDidInvalidate(id: connectionID)
        }
        newConnection.resume()
        return true
    }

    public func hello(protocolVersion: Int, withReply reply: @escaping (Int, String, String?) -> Void) {
        beginRequest()
        defer { endRequest() }
        let error: String? = protocolVersion == MCPServiceConstants.xpcProtocolVersion
            ? nil
            : "Unsupported XPC protocol version \(protocolVersion)"
        reply(MCPServiceConstants.xpcProtocolVersion, buildVersion, error)
    }

    public func handleRequest(_ requestData: Data, withReply reply: @escaping (Data?, String?) -> Void) {
        beginRequest()
        defer { endRequest() }

        var replied = false
        func replyOnce(_ data: Data?, _ error: String?) {
            guard !replied else { return }
            replied = true
            reply(data, error)
        }

        guard requestData.count <= MCPServiceConstants.maxRequestBytes else {
            replyOnce(nil, "Request exceeds maximum size")
            return
        }

        guard let request = (try? JSONSerialization.jsonObject(with: requestData)) as? [String: Any] else {
            let parseError: [String: Any] = [
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32700, "message": "Parse error"]
            ]
            let data = try? JSONSerialization.data(withJSONObject: parseError, options: [.sortedKeys])
            replyOnce(data, data == nil ? "Parse error" : nil)
            return
        }

        handler.handleCommitted(request) { response in
            guard let response else {
                replyOnce(Data(), nil)
                return
            }
            guard let data = try? JSONSerialization.data(withJSONObject: response, options: [.sortedKeys]) else {
                replyOnce(nil, "Failed to encode response")
                return
            }
            guard data.count <= MCPServiceConstants.maxResponseBytes else {
                let id = request["id"] ?? NSNull()
                let sizeError: [String: Any] = [
                    "jsonrpc": "2.0",
                    "id": id,
                    "error": ["code": -32603, "message": "Response exceeds maximum size"]
                ]
                let errorData = try? JSONSerialization.data(withJSONObject: sizeError, options: [.sortedKeys])
                replyOnce(errorData, errorData == nil ? "Response exceeds maximum size" : nil)
                return
            }
            replyOnce(data, nil)
        }

        if !replied {
            replyOnce(nil, "Handler did not produce a reply")
        }
    }

    private func connectionDidInvalidate(id: ObjectIdentifier) {
        lock.lock()
        activeConnections.removeValue(forKey: id)
        if !invalidated, activeConnections.isEmpty, inFlightRequests == 0 {
            scheduleIdleTimerLocked()
        }
        lock.unlock()
    }

    private func beginRequest() {
        lock.lock()
        inFlightRequests += 1
        idleWorkItem?.cancel()
        idleWorkItem = nil
        lock.unlock()
    }

    private func endRequest() {
        lock.lock()
        inFlightRequests = max(0, inFlightRequests - 1)
        if !invalidated, activeConnections.isEmpty, inFlightRequests == 0 {
            scheduleIdleTimerLocked()
        }
        lock.unlock()
    }

    private func scheduleIdleTimerLocked() {
        idleWorkItem?.cancel()
        idleWorkItem = nil
        guard !invalidated, let idleTimeout, idleTimeout > 0, let onIdleTimeout else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldFire = !self.invalidated && self.activeConnections.isEmpty && self.inFlightRequests == 0
            self.lock.unlock()
            if shouldFire {
                onIdleTimeout()
            }
        }
        idleWorkItem = item
        idleQueue.asyncAfter(deadline: .now() + idleTimeout, execute: item)
    }
}

public enum MCPXPCClientError: Error, Equatable, Sendable {
    case invalidRequestSize
    case invalidResponseSize
    case protocolVersionMismatch(expected: Int, actual: Int)
    case serviceUnavailable(String)
    case timeout
    case remoteError(String)
}

public final class MCPXPCClient: @unchecked Sendable {
    private enum Target: @unchecked Sendable {
        case machService(String)
        case endpoint(NSXPCListenerEndpoint)
    }

    private struct ActiveConnection {
        let connection: NSXPCConnection
        let generation: UInt64
        let disconnectNotifier: DisconnectNotifier
    }

    private struct HelloReply: Sendable {
        let protocolVersion: Int
        let buildVersion: String
    }

    private final class DisconnectNotifier: @unchecked Sendable {
        private let lock = NSLock()
        private var disconnectedReason: String?
        private var handlers: [UUID: @Sendable (String) -> Void] = [:]

        func fire(_ reason: String) {
            lock.lock()
            if disconnectedReason == nil {
                disconnectedReason = reason
            }
            let currentReason = disconnectedReason ?? reason
            let active = Array(handlers.values)
            handlers.removeAll()
            lock.unlock()
            for handler in active {
                handler(currentReason)
            }
        }

        func register(_ handler: @escaping @Sendable (String) -> Void) -> UUID? {
            lock.lock()
            if let reason = disconnectedReason {
                lock.unlock()
                handler(reason)
                return nil
            }
            let id = UUID()
            handlers[id] = handler
            lock.unlock()
            return id
        }

        func unregister(_ id: UUID?) {
            guard let id else { return }
            lock.lock()
            handlers.removeValue(forKey: id)
            lock.unlock()
        }
    }

    private final class OnceResultBox<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var outcome: T?
        private var finished = false
        private let semaphore = DispatchSemaphore(value: 0)

        func resolve(_ value: T) -> Bool {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return false
            }
            finished = true
            outcome = value
            lock.unlock()
            semaphore.signal()
            return true
        }

        func wait(timeout: TimeInterval) -> T? {
            let nanos = Int(min(max(0, timeout), 3_600) * 1_000_000_000)
            _ = semaphore.wait(timeout: .now() + .nanoseconds(nanos))
            lock.lock()
            defer { lock.unlock() }
            if !finished {
                finished = true
                return nil
            }
            return outcome
        }
    }

    private let target: Target
    private let codeSigningRequirement: String?
    private let requestTimeout: TimeInterval
    private let lock = NSLock()
    private let connectLock = NSLock()
    private var activeConnection: ActiveConnection?
    private var nextGeneration: UInt64 = 0
    private var invalidated = false

    public init(
        machServiceName: String = MCPServiceConstants.machServiceName,
        codeSigningRequirement: String? = MCPServiceConstants.agentCodeSigningRequirement,
        requestTimeout: TimeInterval = MCPServiceConstants.requestTimeoutSeconds
    ) {
        self.target = .machService(machServiceName)
        self.codeSigningRequirement = codeSigningRequirement
        self.requestTimeout = requestTimeout
    }

    public init(
        endpoint: NSXPCListenerEndpoint,
        codeSigningRequirement: String? = nil,
        requestTimeout: TimeInterval = MCPServiceConstants.requestTimeoutSeconds
    ) {
        self.target = .endpoint(endpoint)
        self.codeSigningRequirement = codeSigningRequirement
        self.requestTimeout = requestTimeout
    }

    deinit {
        invalidate()
    }

    public func invalidate() {
        lock.lock()
        invalidated = true
        let current = activeConnection
        activeConnection = nil
        lock.unlock()
        current?.connection.invalidate()
    }

    public func probeHello(timeout: TimeInterval = 2) -> Result<(protocolVersion: Int, buildVersion: String), MCPXPCClientError> {
        lock.lock()
        let isInvalidated = invalidated
        lock.unlock()
        guard !isInvalidated else {
            return .failure(.serviceUnavailable("Client invalidated"))
        }

        let connection = makePreparedConnection()
        let notifier = DisconnectNotifier()
        connection.interruptionHandler = { [weak connection] in
            notifier.fire("XPC connection interrupted")
            connection?.invalidate()
        }
        connection.invalidationHandler = {
            notifier.fire("XPC connection invalidated")
        }
        connection.resume()
        defer { connection.invalidate() }

        return performHello(on: connection, notifier: notifier, timeout: timeout).map {
            (protocolVersion: $0.protocolVersion, buildVersion: $0.buildVersion)
        }
    }

    public func sendRequest(_ requestData: Data) -> Result<Data, MCPXPCClientError> {
        guard requestData.count <= MCPServiceConstants.maxRequestBytes else {
            return .failure(.invalidRequestSize)
        }

        let firstConnection: ActiveConnection
        switch ensureConnection() {
        case .success(let active):
            firstConnection = active
        case .failure(let error):
            return .failure(error)
        }

        let firstResult = performSingleRequest(
            on: firstConnection.connection,
            notifier: firstConnection.disconnectNotifier,
            requestData: requestData
        )
        switch firstResult {
        case .success:
            return firstResult
        case .failure(.serviceUnavailable):
            invalidateConnection(firstConnection.connection, generation: firstConnection.generation)
        case .failure(.timeout):
            invalidateConnection(firstConnection.connection, generation: firstConnection.generation)
            return firstResult
        case .failure:
            return firstResult
        }

        // At most one reconnect attempt if an existing connection was interrupted/invalidated.
        let retryConnection: ActiveConnection
        switch ensureConnection() {
        case .success(let active):
            retryConnection = active
        case .failure(let error):
            return .failure(error)
        }

        let retryResult = performSingleRequest(
            on: retryConnection.connection,
            notifier: retryConnection.disconnectNotifier,
            requestData: requestData
        )
        switch retryResult {
        case .failure(.serviceUnavailable), .failure(.timeout):
            invalidateConnection(retryConnection.connection, generation: retryConnection.generation)
        default:
            break
        }
        return retryResult
    }

    private func ensureConnection() -> Result<ActiveConnection, MCPXPCClientError> {
        connectLock.lock()
        defer { connectLock.unlock() }

        lock.lock()
        if invalidated {
            lock.unlock()
            return .failure(.serviceUnavailable("Client invalidated"))
        }
        if let existing = activeConnection {
            lock.unlock()
            return .success(existing)
        }
        nextGeneration &+= 1
        let generation = nextGeneration
        lock.unlock()

        let connection = makePreparedConnection()
        let notifier = DisconnectNotifier()
        connection.interruptionHandler = { [weak self] in
            notifier.fire("XPC connection interrupted")
            self?.clearConnectionIfMatching(generation: generation)
        }
        connection.invalidationHandler = { [weak self] in
            notifier.fire("XPC connection invalidated")
            self?.clearConnectionIfMatching(generation: generation)
        }
        connection.resume()

        switch performHello(on: connection, notifier: notifier, timeout: requestTimeout) {
        case .success:
            let established = ActiveConnection(
                connection: connection,
                generation: generation,
                disconnectNotifier: notifier
            )
            lock.lock()
            if invalidated {
                lock.unlock()
                connection.invalidate()
                return .failure(.serviceUnavailable("Client invalidated"))
            }
            activeConnection = established
            lock.unlock()
            return .success(established)

        case .failure(let error):
            connection.invalidate()
            return .failure(error)
        }
    }

    private func makePreparedConnection() -> NSXPCConnection {
        let connection: NSXPCConnection
        switch target {
        case .machService(let name):
            connection = NSXPCConnection(machServiceName: name, options: [])
        case .endpoint(let endpoint):
            connection = NSXPCConnection(listenerEndpoint: endpoint)
        }
        connection.remoteObjectInterface = NSXPCInterface(with: PisaMCPServiceProtocol.self)
        if let codeSigningRequirement {
            connection.setCodeSigningRequirement(codeSigningRequirement)
        }
        return connection
    }

    private func performHello(
        on connection: NSXPCConnection,
        notifier: DisconnectNotifier,
        timeout: TimeInterval
    ) -> Result<HelloReply, MCPXPCClientError> {
        let box = OnceResultBox<Result<HelloReply, MCPXPCClientError>>()
        let token = notifier.register { reason in
            _ = box.resolve(.failure(.serviceUnavailable(reason)))
        }
        defer { notifier.unregister(token) }

        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
            _ = box.resolve(.failure(.serviceUnavailable(error.localizedDescription)))
        }) as? PisaMCPServiceProtocol else {
            return .failure(.serviceUnavailable("Invalid XPC proxy"))
        }

        proxy.hello(protocolVersion: MCPServiceConstants.xpcProtocolVersion) { version, buildVersion, errorMessage in
            guard version == MCPServiceConstants.xpcProtocolVersion else {
                _ = box.resolve(.failure(.protocolVersionMismatch(expected: MCPServiceConstants.xpcProtocolVersion, actual: version)))
                return
            }
            if let errorMessage {
                _ = box.resolve(.failure(.remoteError(errorMessage)))
                return
            }
            _ = box.resolve(.success(HelloReply(protocolVersion: version, buildVersion: buildVersion)))
        }

        guard let result = box.wait(timeout: timeout) else {
            return .failure(.timeout)
        }
        return result
    }

    private func performSingleRequest(
        on connection: NSXPCConnection,
        notifier: DisconnectNotifier,
        requestData: Data
    ) -> Result<Data, MCPXPCClientError> {
        let box = OnceResultBox<Result<Data, MCPXPCClientError>>()
        let token = notifier.register { reason in
            _ = box.resolve(.failure(.serviceUnavailable(reason)))
        }
        defer { notifier.unregister(token) }

        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
            _ = box.resolve(.failure(.serviceUnavailable(error.localizedDescription)))
        }) as? PisaMCPServiceProtocol else {
            return .failure(.serviceUnavailable("Invalid XPC proxy"))
        }

        proxy.handleRequest(requestData) { data, errorMessage in
            if let errorMessage {
                _ = box.resolve(.failure(.remoteError(errorMessage)))
                return
            }
            guard let data else {
                _ = box.resolve(.failure(.remoteError("Empty XPC reply")))
                return
            }
            guard data.count <= MCPServiceConstants.maxResponseBytes else {
                _ = box.resolve(.failure(.invalidResponseSize))
                return
            }
            _ = box.resolve(.success(data))
        }

        guard let result = box.wait(timeout: requestTimeout) else {
            return .failure(.timeout)
        }
        return result
    }

    private func clearConnectionIfMatching(generation: UInt64) {
        lock.lock()
        if activeConnection?.generation == generation {
            activeConnection = nil
        }
        lock.unlock()
    }

    private func invalidateConnection(_ connection: NSXPCConnection, generation: UInt64) {
        clearConnectionIfMatching(generation: generation)
        connection.invalidate()
    }
}

public final class MCPStdioRunner: @unchecked Sendable {
    public static var serviceUnavailableMessage: String {
        PisaL10n.tr("Фоновая служба MCP в Pisa недоступна или отключена. Откройте Pisa, включите доступ через MCP в «Настройки → Экспорт и MCP» и проверьте разрешение для Pisa в настройках macOS: Основные → Объекты входа.")
    }

    private let client: MCPXPCClient
    private let inputFD: Int32
    private let outputHandle: FileHandle
    private var initialized = false

    public init(
        client: MCPXPCClient,
        inputFD: Int32 = STDIN_FILENO,
        outputHandle: FileHandle = .standardOutput
    ) {
        self.client = client
        self.inputFD = inputFD
        self.outputHandle = outputHandle
    }

    @discardableResult
    public func run() -> Int32 {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)

        while true {
            let count = Darwin.read(inputFD, &chunk, chunk.count)
            if count == 0 {
                return 0
            }
            if count < 0 {
                if errno == EINTR { continue }
                return 1
            }
            buffer.append(contentsOf: chunk.prefix(count))
            while let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<end])
                buffer.removeSubrange(...end)
                if line.count > MCPServiceConstants.maxRequestBytes {
                    return 1
                }
                processLine(line)
            }
            if buffer.count > MCPServiceConstants.maxRequestBytes {
                return 1
            }
        }
    }

    private func processLine(_ line: Data) {
        guard let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            writeJSON([
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32700, "message": "Parse error"]
            ])
            return
        }

        let method = request["method"] as? String
        if method == "notifications/initialized" {
            return
        }

        guard let id = request["id"] else {
            return
        }

        func result(_ value: Any) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id, "result": value]
        }
        func error(_ code: Int, _ message: String) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
        }

        guard request["jsonrpc"] as? String == "2.0", let method else {
            writeJSON(error(-32600, "Invalid request"))
            return
        }

        if method == "initialize" {
            initialized = true
            let params = request["params"] as? [String: Any] ?? [:]
            writeJSON(result(MCPHandler.initializeResult(params: params)))
            return
        }

        if method == "ping" {
            writeJSON(result([:]))
            return
        }

        guard initialized else {
            writeJSON(error(-32002, "Initialize first"))
            return
        }

        switch client.sendRequest(line) {
        case .success(let responseData):
            guard !responseData.isEmpty else { return }
            var out = responseData
            if out.last != 10 { out.append(10) }
            try? outputHandle.write(contentsOf: out)

        case .failure(let clientError):
            if case .invalidRequestSize = clientError {
                writeJSON(error(-32600, "Request exceeds maximum size"))
                return
            }
            if MCPHandler.isValidToolCallShape(request) {
                writeJSON(result([
                    "content": [["type": "text", "text": Self.serviceUnavailableMessage]],
                    "isError": true
                ]))
            } else {
                writeJSON(error(-32001, Self.serviceUnavailableMessage))
            }
        }
    }

    private func writeJSON(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return
        }
        data.append(10)
        try? outputHandle.write(contentsOf: data)
    }
}
