import FermiumAPI
import FermiumCore
import Foundation
import PeelGoodShared

enum PeelGoodServer {
    static var identity: FermiumCore.AppIdentity {
        FermiumCore.AppIdentity(bundleID: PeelGoodShared.AppIdentity.bundleID, name: PeelGoodShared.AppIdentity.appName,
                                folderName: PeelGoodShared.AppIdentity.folderName, version: PeelGoodAPI.appVersion, build: "")
    }

    private static let configured: Void = {
        let scratch = PeelGoodShared.AppPaths.isScratchRun
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Peel Good test", isDirectory: true)
        let paths = FermiumCore.AppPaths(identity: identity, envPrefix: "PEELGOOD", libraryRoot: scratch ? root : nil)
        AppLog.configure(identity: identity, categories: ["api"], paths: paths)
    }()

    static func configureLogging() { _ = configured }

    static func configuration(port: Int, tokenStore: TokenStore) -> APIConfiguration {
        APIConfiguration(
            port: port,
            identity: identity,
            tokenStore: tokenStore,
            limits: PeelGoodAPI.limits,
            description: PeelGoodAPI.description,
            docs: APIDocs(theme: .paper, intro: PeelGoodAPI.intro),
            mcp: MCPConfiguration(name: "peel-good", instructions: MCPTools.instructions, tools: MCPTools.tools,
                                  originPolicy: .allowLoopback, idleTimeout: 3600,
                                  checksOriginBeforeSession: false, rateLimited: false)
        )
    }
}
