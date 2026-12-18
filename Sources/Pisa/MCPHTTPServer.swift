import Darwin
import Dispatch
import Foundation
import Network
import OSLog
import Security

enum MCPHTTPServerStatus: Equatable, Sendable {
    case stopped
    case starting
    case running(port: UInt16)
    case portInUse(port: UInt16)
    case error(String)
}

protocol MCPHTTPTokenStorage: Sendable {
    func readToken() -> String?
    func saveToken(_ token: String) throws
    func deleteToken()
}

final class KeychainMCPHTTPTokenStorage: MCPHTTPTokenStorage, @unchecked Sendable {
    private let service: String
    private let account: String

    init(
        service: String = (Bundle.main.bundleIdentifier ?? "com.docomoz.pisa.mas") + ".mcp",
        account: String = "http-bearer-token"
    ) {
        self.service = service
        self.account = account
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false
        ]
    }

    func readToken() -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    func saveToken(_ token: String) throws {
        let data = Data(token.utf8)
        let query = baseQuery()
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            SecItemDelete(query as CFDictionary)
        }
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(addStatus),
                userInfo: [NSLocalizedDescriptionKey: Lfmt("Не удалось сохранить токен MCP в связке ключей (код %lld)", Int64(addStatus))]
            )
        }
    }

    func deleteToken() {
        SecItemDelete(baseQuery() as CFDictionary)
    }
}

final class InMemoryMCPHTTPTokenStorage: MCPHTTPTokenStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    func readToken() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return token
    }

    func saveToken(_ token: String) throws {
        lock.lock()
        self.token = token
        lock.unlock()
    }

    func deleteToken() {
        lock.lock()
        token = nil
        lock.unlock()
    }
}

enum MCPHTTPTokenGenerator {
    static func generateHexToken(byteCount: Int = 32) throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        guard status == errSecSuccess else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: L("Не удалось сгенерировать токен MCP")]
            )
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Embedded local-only Streamable HTTP MCP server bound strictly to IPv4 127.0.0.1.
final class MCPHTTPServer: @unchecked Sendable {
    static let savedPortDefaultsKey = "mcpHTTPPort"
    static let maxConcurrentConnections = 32
    static let connectionTimeoutSeconds: TimeInterval = 15

    private static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.docomoz.pisa.mas",
        category: "MCPHTTPServer"
    )

    private final class ConnectionContext {
        let id = UUID()
        let connection: NWConnection
        let generation: UInt64
        let parser = MCPHTTPRequestParser()
        var timeoutWorkItem: DispatchWorkItem?
        var completed = false

        init(connection: NWConnection, generation: UInt64) {
            self.connection = connection
            self.generation = generation
        }
    }

    private let handler: MCPHandler
    private let tokenStorage: any MCPHTTPTokenStorage
    private let defaults: UserDefaults
    private let networkQueue = DispatchQueue(label: "com.docomoz.pisa.mas.mcp-http", qos: .userInitiated)
    private let workerQueue = DispatchQueue(label: "com.docomoz.pisa.mas.mcp-http-worker", qos: .userInitiated, attributes: .concurrent)

    private let stateLock = NSLock()
    private var listener: NWListener?
    private var activeConnections: [UUID: ConnectionContext] = [:]
    private var activeToken: String?
    private var boundPort: UInt16 = 0
    private var listenerGeneration: UInt64 = 0
    private var accessGeneration: UInt64 = 0
    private var isEnabled = false
    private var status: MCPHTTPServerStatus = .stopped

    var onStatusChange: (@Sendable (MCPHTTPServerStatus) -> Void)?

    init(
        snapshotStore: MCPSnapshotStore,
        tokenStorage: any MCPHTTPTokenStorage = KeychainMCPHTTPTokenStorage(),
        defaults: UserDefaults = .standard
    ) {
        self.handler = MCPHandler(snapshotStore: snapshotStore)
        self.tokenStorage = tokenStorage
        self.defaults = defaults
    }

    var currentStatus: MCPHTTPServerStatus {
        stateLock.lock()
        defer { stateLock.unlock() }
        return status
    }

    var currentToken: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeToken
    }

    var currentPort: UInt16? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return boundPort > 0 ? boundPort : nil
    }

    func savedPort() -> UInt16? {
        let raw = defaults.integer(forKey: Self.savedPortDefaultsKey)
        guard raw >= 1024 && raw <= Int(UInt16.max) else { return nil }
        return UInt16(raw)
    }

    func start(chooseNewPort: Bool = false) {
        let token: String
        do {
            if let existing = tokenStorage.readToken(), !existing.isEmpty {
                token = existing
            } else {
                let fresh = try MCPHTTPTokenGenerator.generateHexToken()
                try tokenStorage.saveToken(fresh)
                token = fresh
            }
        } catch {
            Self.log.error("mcp_http_token_error: \(error.localizedDescription, privacy: .public)")
            transitionStatus(.error(error.localizedDescription))
            return
        }

        let desiredPort: UInt16 = chooseNewPort ? 0 : (savedPort() ?? 0)
        if chooseNewPort {
            defaults.removeObject(forKey: Self.savedPortDefaultsKey)
        }

        let oldListener: NWListener?
        let oldConnections: [ConnectionContext]
        let newListenerGeneration: UInt64
        stateLock.lock()
        oldListener = listener
        listener = nil
        oldConnections = Array(activeConnections.values)
        activeConnections.removeAll()
        listenerGeneration &+= 1
        newListenerGeneration = listenerGeneration
        accessGeneration &+= 1
        activeToken = token
        boundPort = 0
        isEnabled = true
        status = .starting
        stateLock.unlock()

        oldListener?.cancel()
        cancelConnections(oldConnections)
        notifyStatus(.starting)

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let endpointPort: NWEndpoint.Port = desiredPort == 0 ? .any : (NWEndpoint.Port(rawValue: desiredPort) ?? .any)
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: endpointPort)

        let newListener: NWListener
        do {
            newListener = try NWListener(using: parameters)
        } catch {
            Self.log.error("mcp_http_listener_init_failed: \(error.localizedDescription, privacy: .public)")
            handleListenerFailure(error: error, desiredPort: desiredPort, listenerGeneration: newListenerGeneration)
            return
        }

        stateLock.lock()
        guard isEnabled, listenerGeneration == newListenerGeneration else {
            stateLock.unlock()
            newListener.cancel()
            return
        }
        listener = newListener
        stateLock.unlock()

        newListener.stateUpdateHandler = { [weak self] state in
            self?.handleListenerState(state, listener: newListener, desiredPort: desiredPort, listenerGeneration: newListenerGeneration)
        }
        newListener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection: connection, listenerGeneration: newListenerGeneration)
        }
        newListener.start(queue: networkQueue)
    }

    func stop() {
        let oldListener: NWListener?
        let oldConnections: [ConnectionContext]
        stateLock.lock()
        isEnabled = false
        listenerGeneration &+= 1
        accessGeneration &+= 1
        oldListener = listener
        listener = nil
        boundPort = 0
        oldConnections = Array(activeConnections.values)
        activeConnections.removeAll()
        status = .stopped
        stateLock.unlock()

        oldListener?.cancel()
        cancelConnections(oldConnections)
        notifyStatus(.stopped)
        Self.log.notice("mcp_http_stopped")
    }

    @discardableResult
    func rotateToken() throws -> String {
        let fresh = try MCPHTTPTokenGenerator.generateHexToken()
        try tokenStorage.saveToken(fresh)

        let oldConnections: [ConnectionContext]
        let runningPort: UInt16
        stateLock.lock()
        accessGeneration &+= 1
        activeToken = fresh
        oldConnections = Array(activeConnections.values)
        activeConnections.removeAll()
        runningPort = boundPort
        stateLock.unlock()

        cancelConnections(oldConnections)
        if runningPort > 0 {
            Self.log.notice("mcp_http_token_rotated port=\(runningPort)")
        }
        return fresh
    }

    private func handleListenerState(
        _ state: NWListener.State,
        listener: NWListener,
        desiredPort: UInt16,
        listenerGeneration: UInt64
    ) {
        switch state {
        case .ready:
            guard let actualPort = listener.port?.rawValue, actualPort > 0 else {
                handleListenerFailure(
                    error: NSError(domain: "PisaMCPHTTP", code: 1, userInfo: [NSLocalizedDescriptionKey: L("Не удалось определить порт локального MCP-сервера")]),
                    desiredPort: desiredPort,
                    listenerGeneration: listenerGeneration
                )
                return
            }
            stateLock.lock()
            guard isEnabled, self.listenerGeneration == listenerGeneration, self.listener === listener else {
                stateLock.unlock()
                listener.cancel()
                return
            }
            boundPort = actualPort
            status = .running(port: actualPort)
            stateLock.unlock()

            defaults.set(Int(actualPort), forKey: Self.savedPortDefaultsKey)
            Self.log.notice("mcp_http_ready host=127.0.0.1 port=\(actualPort)")
            notifyStatus(.running(port: actualPort))

        case .failed(let error):
            handleListenerFailure(error: error, desiredPort: desiredPort, listenerGeneration: listenerGeneration)

        case .cancelled:
            break

        default:
            break
        }
    }

    private func handleListenerFailure(error: Error, desiredPort: UInt16, listenerGeneration: UInt64) {
        let oldListener: NWListener?
        let oldConnections: [ConnectionContext]
        let nextStatus: MCPHTTPServerStatus
        if desiredPort > 0, isAddressInUse(error) {
            nextStatus = .portInUse(port: desiredPort)
        } else {
            nextStatus = .error(Lfmt("Не удалось запустить локальный MCP-сервер: %@", error.localizedDescription))
        }

        stateLock.lock()
        guard self.listenerGeneration == listenerGeneration else {
            stateLock.unlock()
            return
        }
        oldListener = listener
        listener = nil
        boundPort = 0
        oldConnections = Array(activeConnections.values)
        activeConnections.removeAll()
        status = nextStatus
        stateLock.unlock()

        oldListener?.cancel()
        cancelConnections(oldConnections)
        Self.log.error("mcp_http_failed status=\(String(describing: nextStatus), privacy: .public)")
        notifyStatus(nextStatus)
    }

    private func isAddressInUse(_ error: Error) -> Bool {
        if let nwError = error as? NWError, case .posix(let code) = nwError, code == .EADDRINUSE {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EADDRINUSE)
    }

    private func accept(connection: NWConnection, listenerGeneration: UInt64) {
        stateLock.lock()
        guard isEnabled,
              self.listenerGeneration == listenerGeneration,
              boundPort > 0,
              activeConnections.count < Self.maxConcurrentConnections else {
            stateLock.unlock()
            connection.cancel()
            return
        }
        let context = ConnectionContext(connection: connection, generation: accessGeneration)
        activeConnections[context.id] = context
        stateLock.unlock()

        let timeoutItem = DispatchWorkItem { [weak self, weak context] in
            guard let self, let context else { return }
            self.finishConnection(context, sendResponse: nil)
        }
        context.timeoutWorkItem = timeoutItem
        networkQueue.asyncAfter(deadline: .now() + Self.connectionTimeoutSeconds, execute: timeoutItem)

        connection.stateUpdateHandler = { [weak self, weak context] state in
            guard let self, let context else { return }
            switch state {
            case .failed, .cancelled:
                self.removeConnection(context)
            default:
                break
            }
        }
        connection.start(queue: networkQueue)
        receiveNextChunk(for: context)
    }

    private func receiveNextChunk(for context: ConnectionContext) {
        context.connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            guard self.isGenerationActive(context.generation) else {
                self.finishConnection(context, sendResponse: nil)
                return
            }
            if error != nil {
                self.finishConnection(context, sendResponse: nil)
                return
            }
            if let data, !data.isEmpty {
                switch context.parser.feed(data) {
                case .incomplete:
                    if isComplete {
                        self.finishConnection(
                            context,
                            sendResponse: MCPHTTPResponse.json(400, reason: "Bad Request", object: ["error": "Incomplete HTTP request"])
                        )
                    } else {
                        if context.parser.consumePending100Continue() {
                            context.connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
                        }
                        self.receiveNextChunk(for: context)
                    }
                case .error(let response):
                    self.finishConnection(context, sendResponse: response)
                case .complete(let request):
                    self.dispatch(request: request, for: context)
                }
            } else if isComplete {
                self.finishConnection(context, sendResponse: nil)
            } else {
                self.receiveNextChunk(for: context)
            }
        }
    }

    private func dispatch(request: MCPHTTPRequest, for context: ConnectionContext) {
        let port: UInt16
        stateLock.lock()
        guard isEnabled, accessGeneration == context.generation, boundPort > 0 else {
            stateLock.unlock()
            finishConnection(context, sendResponse: nil)
            return
        }
        port = boundPort
        stateLock.unlock()

        let dispatcher = MCPHTTPDispatcher(
            handler: handler,
            expectedHost: "127.0.0.1:\(port)",
            tokenProvider: { [weak self] in self?.currentToken },
            isAccessAuthorized: { [weak self] in
                self?.isGenerationActive(context.generation) ?? false
            }
        )

        workerQueue.async { [weak self] in
            guard let self else { return }
            dispatcher.handle(request) { response in
                self.networkQueue.async {
                    guard self.isGenerationActive(context.generation) else {
                        self.finishConnection(context, sendResponse: nil)
                        return
                    }
                    self.finishConnection(context, sendResponse: response)
                }
            }
        }
    }

    private func finishConnection(_ context: ConnectionContext, sendResponse: MCPHTTPResponse?) {
        let shouldProceed: Bool
        stateLock.lock()
        if context.completed {
            shouldProceed = false
        } else {
            context.completed = true
            activeConnections.removeValue(forKey: context.id)
            shouldProceed = true
        }
        stateLock.unlock()

        guard shouldProceed else { return }
        context.timeoutWorkItem?.cancel()
        context.timeoutWorkItem = nil

        guard let response = sendResponse else {
            context.connection.cancel()
            return
        }

        // Re-check generation right before writing bytes to socket (revocation race guard).
        if response.statusCode == 200 || response.statusCode == 202 {
            guard isGenerationActive(context.generation) else {
                context.connection.cancel()
                return
            }
        }

        let payload = response.serialize()
        context.connection.send(content: payload, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            context.connection.cancel()
        })
    }

    private func removeConnection(_ context: ConnectionContext) {
        stateLock.lock()
        activeConnections.removeValue(forKey: context.id)
        stateLock.unlock()
        context.timeoutWorkItem?.cancel()
        context.timeoutWorkItem = nil
    }

    private func cancelConnections(_ contexts: [ConnectionContext]) {
        for context in contexts {
            context.timeoutWorkItem?.cancel()
            context.timeoutWorkItem = nil
            context.connection.cancel()
        }
    }

    private func isGenerationActive(_ generation: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isEnabled && accessGeneration == generation
    }

    private func transitionStatus(_ next: MCPHTTPServerStatus) {
        stateLock.lock()
        status = next
        stateLock.unlock()
        notifyStatus(next)
    }

    private func notifyStatus(_ next: MCPHTTPServerStatus) {
        onStatusChange?(next)
    }
}
