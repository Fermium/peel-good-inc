import FermiumAPI
import Foundation
import PeelGoodShared

enum APISettings {
    static let defaultPort = 47311

    static var folder: URL {
        let url = AppPaths.support
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var tokenURL: URL { _ = folder; return AppPaths.token }
    static var serverInfoURL: URL { _ = folder; return AppPaths.serverInfo }

    static func loadOrCreateToken() -> String { TokenStore(url: tokenURL).load() }

    @discardableResult
    static func regenerateToken() -> String { TokenStore(url: tokenURL).rotate() }

    typealias ServerInfo = PeelGoodShared.ServerInfo

    static func writeServerInfo(port: Int, http: Bool, mcp: Bool) {
        let info = ServerInfo(port: port, pid: ProcessInfo.processInfo.processIdentifier, http: http, mcp: mcp,
                              tokenPath: tokenURL.path, version: PeelGoodAPI.appVersion)
        guard let data = try? APIJSON.encoder.encode(info) else { return }
        writePrivate(data, to: serverInfoURL)
    }

    static func removeServerInfo() {
        try? FileManager.default.removeItem(at: serverInfoURL)
    }

    private static func writePrivate(_ data: Data, to url: URL) {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            Log.error(.api, "can't write \(url.path)")
            return
        }
        restrictPermissions(temp)
        if rename(temp.path, url.path) != 0 {
            Log.error(.api, "can't save \(url.path): \(String(cString: strerror(errno)))")
            try? FileManager.default.removeItem(at: temp)
        }
    }

    private static func restrictPermissions(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
