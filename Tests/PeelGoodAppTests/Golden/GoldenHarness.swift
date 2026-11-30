import Foundation
import MCP
import PeelGoodCore
import XCTest
@testable import PeelGoodApp

final class GoldenSettingsBacking: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    func get(_ key: String) -> Any? { lock.withLock { values[key] } }
    func set(_ key: String, _ value: Any?) { lock.withLock { values[key] = value } }
}

@MainActor
final class GoldenHarness {
    static let defaultsKeys = ["apiHTTPEnabled", "apiMCPEnabled", "apiPort", "apiMCPLocalFiles", "apiMCPSettingsGrant",
                               "apiMCPSettingsUntil", "apiMCPSettingsEnded"]
    static let pdf = Data("%PDF-1.4\n".utf8)

    let api = APIController.shared
    let mock = MockLabelService()
    let configurator: AppConfigurator
    private(set) var port = 0
    var token: String { api.token }
    var context: GoldenContext { GoldenContext(port: port, token: token, version: OpenAPI.appVersion) }

    init() {
        let backing = GoldenSettingsBacking()
        let settings = AppSettings(source: "golden", read: { backing.get($0) }, write: { backing.set($0, $1) })
        configurator = AppConfigurator(store: Store(settings: settings), rules: RuleEngine(fileURL: nil), folders: .inMemory())
    }

    func start(http: Bool = true, mcp: Bool = true, localFiles: Bool = false, settings: Bool = false) async throws {
        Self.defaultsKeys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        port = RawHTTP.freePort()
        UserDefaults.standard.set(port, forKey: "apiPort")
        api.attach(mock, configurator: configurator)
        api.mcpCanUseLocalFiles = localFiles
        if settings { api.mcpSettingsGrant = .always } else { api.mcpCanChangeSettings = false }
        api.httpEnabled = http
        api.mcpEnabled = mcp
        try await waitUntil("server running") { self.api.status == .running(port: self.port) }
        try await Task.sleep(for: .milliseconds(100))
    }

    func stop() async throws {
        api.httpEnabled = false
        api.mcpEnabled = false
        api.mcpCanUseLocalFiles = false
        api.mcpCanChangeSettings = false
        try await waitUntil("server stopped") { self.api.status == .off }
        Self.defaultsKeys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
    }

    func waitUntil(_ what: String, timeout: TimeInterval = 8, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out waiting for \(what), status \(api.status)"); return }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    func auth(_ extra: [(String, String)] = []) -> [(String, String)] {
        [("Authorization", "Bearer \(token)")] + extra
    }

    func send(_ request: RawRequest, mode: ReadMode = .toEnd) async -> RawResponse? {
        await RawHTTP.send(port: port, request, mode: mode)
    }

    @discardableResult
    func golden(_ name: String, _ request: RawRequest, mode: ReadMode = .toEnd, file: StaticString = #filePath, line: UInt = #line) async -> RawResponse {
        guard let response = await send(request, mode: mode) else {
            XCTFail("no response for \(name)", file: file, line: line)
            return RawResponse(status: 0, headers: [], body: Data())
        }
        GoldenFile.check(name, GoldenRender.exchange(request, response, context), file: file, line: line)
        return response
    }

    func get(_ path: String, authorised: Bool = true, headers: [(String, String)] = []) -> RawRequest {
        RawRequest(method: "GET", path: path, headers: (authorised ? auth() : []) + headers)
    }

    func post(_ path: String, body: Data, type: String, headers: [(String, String)] = []) -> RawRequest {
        RawRequest(method: "POST", path: path, headers: auth([("Content-Type", type)] + headers), body: body)
    }

    func multipart(fields: [(String, String)] = [], files: [(name: String, type: String, data: Data)] = []) -> RawRequest {
        let boundary = "GoldenBoundary7f3a"
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        for file in files {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(file.name)\"\r\nContent-Type: \(file.type)\r\n\r\n".utf8))
            body.append(file.data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return post("/v1/print", body: body, type: "multipart/form-data; boundary=\(boundary)")
    }

    func eventually(_ what: String, timeout: TimeInterval = 8, _ request: RawRequest, until: (RawResponse) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let r = await send(request), until(r) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out waiting for \(what)")
    }
}

enum GoldenRender {
    static let recordedHeaders = ["Content-Type", "Cache-Control", "X-Content-Type-Options", "Retry-After", "Allow", "WWW-Authenticate", "Mcp-Session-Id"]
    static let unrecordedNames: Set<String> = ["date", "connection", "keep-alive", "content-length", "transfer-encoding"]

    static func exchange(_ request: RawRequest, _ response: RawResponse, _ ctx: GoldenContext) -> String {
        var lines: [String] = ["request: \(request.method) \(request.path)"]
        lines.append("request-host: \(request.host ?? "127.0.0.1:\(ctx.port)")")
        for (name, value) in request.headers { lines.append("request-header: \(name): \(value)") }
        if let body = request.body {
            if body.count <= 4000, let text = String(data: body, encoding: .utf8) {
                lines.append("request-body: \(text.replacingOccurrences(of: "\r\n", with: "\\r\\n"))")
            } else {
                lines.append("request-body: \(body.count) bytes")
            }
        }
        lines.append("status: \(response.status)")
        for name in recordedHeaders {
            guard let value = response.header(name) else { lines.append("\(name): (absent)"); continue }
            switch name {
            case "Mcp-Session-Id": lines.append("\(name): (present)")
            case "Retry-After" where Int(value) != nil: lines.append("\(name): <seconds>")
            default: lines.append("\(name): \(value)")
            }
        }
        let names = Set(response.headers.map { $0.0.lowercased() }).subtracting(unrecordedNames).sorted()
        lines.append("header-names: " + names.joined(separator: ", "))
        lines.append("body:")
        lines.append(body(request, response, ctx))
        return GoldenFile.normalise(lines.joined(separator: "\n"), ctx) + "\n"
    }

    static func body(_ request: RawRequest, _ response: RawResponse, _ ctx: GoldenContext) -> String {
        let type = response.header("Content-Type")?.lowercased() ?? ""
        let isMCP = request.path.hasPrefix("/mcp")
        if type.hasPrefix("image/png") {
            let signature = response.body.prefix(8).map { String(format: "%02x", $0) }.joined()
            return "(png, signature \(signature), \(response.body.isEmpty ? "empty" : "not empty"))"
        }
        if response.body.isEmpty { return "(empty)" }
        let raw = String(decoding: response.body, as: UTF8.self)
        let hash = isMCP ? "" : "\nbody-sha256: \(GoldenFile.sha256(GoldenFile.normalise(raw, ctx)))"
        if type.hasPrefix("text/event-stream") { return canonicalEvents(raw) }
        if type.hasPrefix("application/json"), let object = try? JSONSerialization.jsonObject(with: response.body, options: [.fragmentsAllowed]) {
            let options: JSONSerialization.WritingOptions = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes, .fragmentsAllowed]
            if let data = try? JSONSerialization.data(withJSONObject: object, options: options) {
                let ends = raw.hasSuffix("\n") ? "trailing newline" : "no trailing newline"
                return String(decoding: data, as: UTF8.self) + "\n(\(ends))" + hash
            }
        }
        return raw + (raw.hasSuffix("\n") ? "" : "\n(no trailing newline)") + hash
    }

    static func canonicalEvents(_ raw: String) -> String {
        raw.components(separatedBy: "\n").map { line in
            guard line.hasPrefix("data:") else { return line }
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            guard let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8), options: [.fragmentsAllowed]),
                  let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]) else { return line }
            return "data: " + String(decoding: data, as: UTF8.self)
        }.joined(separator: "\n")
    }
}

@MainActor
struct GoldenMCP {
    let harness: GoldenHarness
    var sessionID: String?
    private var nextID = 1
    static let protocolVersion = "2025-06-18"

    init(_ harness: GoldenHarness) { self.harness = harness }

    func request(_ method: String, _ body: String?, headers: [(String, String)] = [], session: String? = nil) -> RawRequest {
        var all: [(String, String)] = [("Accept", "application/json, text/event-stream")]
        if body != nil { all.append(("Content-Type", "application/json")) }
        if let id = session ?? sessionID { all.append(("Mcp-Session-Id", id)) }
        if sessionID != nil || session != nil { all.append(("MCP-Protocol-Version", Self.protocolVersion)) }
        return RawRequest(method: method, path: "/mcp", headers: harness.auth(all + headers), body: body.map { Data($0.utf8) })
    }

    static func json(_ object: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
    }

    mutating func initialize(golden name: String? = nil) async -> RawResponse? {
        let body = Self.json(["jsonrpc": "2.0", "id": nextID, "method": "initialize",
                              "params": ["protocolVersion": Self.protocolVersion, "capabilities": [String: Any](),
                                         "clientInfo": ["name": "golden", "version": "1"]] as [String: Any]])
        nextID += 1
        let req = request("POST", body)
        let response: RawResponse?
        if let name { response = await harness.golden(name, req, mode: .firstEvent) } else { response = await harness.send(req, mode: .firstEvent) }
        sessionID = response?.header("Mcp-Session-Id")
        return response
    }

    mutating func notify(_ method: String, golden name: String? = nil) async -> RawResponse? {
        let req = request("POST", Self.json(["jsonrpc": "2.0", "method": method]))
        if let name { return await harness.golden(name, req, mode: .firstEvent) }
        return await harness.send(req, mode: .firstEvent)
    }

    mutating func rpc(_ method: String, _ params: [String: Any]? = nil, golden name: String? = nil) async -> RawResponse? {
        var object: [String: Any] = ["jsonrpc": "2.0", "id": nextID, "method": method]
        if let params { object["params"] = params }
        nextID += 1
        let req = request("POST", Self.json(object))
        if let name { return await harness.golden(name, req, mode: .firstEvent) }
        return await harness.send(req, mode: .firstEvent)
    }

    mutating func call(_ tool: String, _ arguments: [String: Any] = [:], golden name: String? = nil) async -> ToolReply {
        let response = await rpc("tools/call", ["name": tool, "arguments": arguments], golden: name)
        return ToolReply(response: response)
    }
}

extension GoldenHarness {
    func checkMaskedSettings(_ name: String, _ reply: ToolReply, file: StaticString = #filePath, line: UInt = #line) {
        guard var settings = reply.object as? [String: Any] else {
            XCTFail("get_settings did not return an object", file: file, line: line)
            return
        }
        var general = settings["general"] as? [String: Any] ?? [:]
        general["defaultPrinter"] = "<machine printer>"
        general["hiddenPrinters"] = "<machine printers>"
        settings["general"] = general
        settings["printers"] = "<machine printers>"
        var files = settings["files"] as? [String: Any] ?? [:]
        files["moveFolder"] = "<machine path>"
        settings["files"] = files
        guard let data = try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]) else { return }
        let text = "tool: get_settings (printers, defaultPrinter, hiddenPrinters and moveFolder masked, they come from this Mac)\n" + String(decoding: data, as: UTF8.self) + "\n"
        GoldenFile.check(name, GoldenFile.normalise(text, context), file: file, line: line)
    }
}

struct ToolReply {
    let response: RawResponse?

    var result: [String: Any]? { ((response?.json as? [String: Any])?["result"]) as? [String: Any] }
    var isError: Bool { (result?["isError"] as? Bool) == true }
    var content: [[String: Any]] { result?["content"] as? [[String: Any]] ?? [] }
    var text: String { content.compactMap { $0["text"] as? String }.joined() }
    var object: Any? { try? JSONSerialization.jsonObject(with: Data(text.utf8)) }
}
