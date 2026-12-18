import Foundation
import ServiceManagement

enum MCPAgentStatus: Equatable {
    case disabled
    case enabled
    case requiresApproval
    case notRegistered
    case error(String)
}

@MainActor
final class MCPBackgroundService {
    var onStatusChange: ((MCPAgentStatus) -> Void)?

#if PISA_TESTS
    var statusOverrideForTest: MCPAgentStatus?
    private(set) var openLoginItemsCountForTest = 0
    private(set) var status: MCPAgentStatus = .disabled

    func sync(enabled: Bool) {
        let next: MCPAgentStatus = enabled ? (statusOverrideForTest ?? .enabled) : .disabled
        status = next
        onStatusChange?(next)
    }

    func refreshStatus(enabled: Bool) {
        sync(enabled: enabled)
    }

    func openLoginItemsSettings() {
        openLoginItemsCountForTest += 1
    }
#elseif PISA_APP_STORE
    func sync(enabled: Bool) {
        onStatusChange?(.disabled)
    }

    func refreshStatus(enabled: Bool) {
        onStatusChange?(.disabled)
    }

    func openLoginItemsSettings() {}
#else
    private var generation: UInt64 = 0
    private var pendingTask: Task<Void, Never>?

    func sync(enabled: Bool) {
        enqueueReconcile(enabled: enabled)
    }

    func refreshStatus(enabled: Bool) {
        enqueueReconcile(enabled: enabled)
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func enqueueReconcile(enabled: Bool) {
        generation &+= 1
        let targetGeneration = generation
        let previousTask = pendingTask
        let expectedBuildVersion = MCPServiceConstants.bundleBuildVersion(from: .main)

        pendingTask = Task { @MainActor [weak self] in
            await previousTask?.value
            guard let self, self.generation == targetGeneration else { return }

            let nextStatus = await Task.detached(priority: .utility) {
                await Self.reconcile(enabled: enabled, expectedBuildVersion: expectedBuildVersion)
            }.value

            guard self.generation == targetGeneration else { return }
            self.onStatusChange?(nextStatus)
        }
    }

    nonisolated private static func reconcile(enabled: Bool, expectedBuildVersion: String) async -> MCPAgentStatus {
        let service = SMAppService.agent(plistName: MCPServiceConstants.agentPlistName)

        if !enabled {
            if service.status != .notRegistered {
                try? await service.unregister()
            }
            return .disabled
        }

        switch service.status {
        case .requiresApproval:
            return .requiresApproval

        case .notRegistered, .notFound:
            return registerAndProbe(service: service, expectedBuildVersion: expectedBuildVersion)

        case .enabled:
            let initialProbe = probeAgent(service: service, expectedBuildVersion: expectedBuildVersion)
            if initialProbe == .enabled || initialProbe == .requiresApproval {
                return initialProbe
            }
            do {
                try await service.unregister()
            } catch {
                let current = service.status
                if current == .requiresApproval {
                    return .requiresApproval
                }
                if current != .notRegistered && current != .notFound {
                    return .error(error.localizedDescription)
                }
            }
            return registerAndProbe(service: service, expectedBuildVersion: expectedBuildVersion)

        @unknown default:
            return .error(L("Неизвестный статус фоновой службы MCP"))
        }
    }

    nonisolated private static func registerAndProbe(service: SMAppService, expectedBuildVersion: String) -> MCPAgentStatus {
        do {
            try service.register()
        } catch {
            if service.status == .requiresApproval {
                return .requiresApproval
            }
            return .error(error.localizedDescription)
        }
        let statusAfterRegister = service.status
        if statusAfterRegister == .requiresApproval {
            return .requiresApproval
        }
        if statusAfterRegister == .notRegistered || statusAfterRegister == .notFound {
            return .notRegistered
        }
        return probeAgent(service: service, expectedBuildVersion: expectedBuildVersion)
    }

    nonisolated private static func probeAgent(service: SMAppService, expectedBuildVersion: String) -> MCPAgentStatus {
        let client = MCPXPCClient()
        defer { client.invalidate() }
        switch client.probeHello(timeout: 2) {
        case .success(let reply):
            if reply.buildVersion == expectedBuildVersion {
                return .enabled
            }
            return .error(Lfmt("Версия фоновой службы MCP не совпадает (%@)", reply.buildVersion))
        case .failure(let error):
            if service.status == .requiresApproval {
                return .requiresApproval
            }
            return .error(describeXPCError(error))
        }
    }

    nonisolated private static func describeXPCError(_ error: MCPXPCClientError) -> String {
        switch error {
        case .invalidRequestSize:
            return L("Превышен размер запроса XPC")
        case .invalidResponseSize:
            return L("Превышен размер ответа XPC")
        case .protocolVersionMismatch(let expected, let actual):
            return Lfmt("Несовместимая версия протокола MCP (%lld, ожидается %lld)", Int64(actual), Int64(expected))
        case .serviceUnavailable(let message):
            return message
        case .timeout:
            return L("Фоновая служба MCP не ответила вовремя")
        case .remoteError(let message):
            return message
        }
    }
#endif
}
