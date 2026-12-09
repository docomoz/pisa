import Dispatch
import Foundation
#if !XCODE_BUILD
import PisaCore
#endif

guard let root = MCPServiceConstants.defaultAppGroupMCPRoot() else {
    exit(1)
}

let store = MCPSnapshotStore(root: root)
let analyticsSpool = MCPAnalyticsSpool(root: root, useSnapshotState: true)
let handler = MCPHandler(snapshotStore: store) { call in
    try? analyticsSpool.record(call.tool, succeeded: call.succeeded)
}
let buildVersion = MCPServiceConstants.bundleBuildVersion(from: .main)
let server = MCPXPCServer(
    machServiceName: MCPServiceConstants.machServiceName,
    handler: handler,
    buildVersion: buildVersion,
    codeSigningRequirement: MCPServiceConstants.clientCodeSigningRequirement,
    idleTimeout: MCPServiceConstants.agentIdleTimeoutSeconds
) {
    exit(0)
}
server.start()
withExtendedLifetime(server) {
    dispatchMain()
}
