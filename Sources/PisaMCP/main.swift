import Foundation
#if !XCODE_BUILD
import PisaCore
#endif

let client = MCPXPCClient(
    machServiceName: MCPServiceConstants.machServiceName,
    codeSigningRequirement: MCPServiceConstants.agentCodeSigningRequirement
)
exit(MCPStdioRunner(client: client).run())
