import Foundation
import PeelGoodCLI
import PeelGoodShared

/// add-brother and remove-brother: the running app does the work, over its HTTP API, so the printer is added
/// once, where the app keeps it, with its USB and network connections matched by serial number.
struct BrotherCommand {
    let ctx: Context

    func add(_ target: String) throws -> ExitCode {
        let reply = try call("POST", "/v1/printers/brother", body: ["target": target])
        guard let p = reply as? [String: Any], let name = p["name"] as? String else { throw CLIError("the app sent an unexpected reply") }
        if ctx.json { ctx.emit(JSONSerializationBox(p)) ; return .ok }
        let s = ctx.out
        let via = [p["usb"] is String ? "USB" : nil, p["host"] as? String].compactMap { $0 }.joined(separator: " and ")
        ctx.say("\(s.ok) \(s.green("Added \(p["displayName"] as? String ?? name)")) \(s.dim(name))")
        ctx.say("  \(via.isEmpty ? "" : "on \(via)")\((p["tape"] as? String).map { ", \($0) tape" } ?? "")")
        if p["tested"] as? Bool == false { ctx.say(s.dim("  Not yet tested on this model")) }
        return .ok
    }

    func remove(_ name: String) throws -> ExitCode {
        let path = "/v1/printers/brother/" + (name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? name)
        let reply = try call("DELETE", path, body: nil)
        let message = (reply as? [String: Any])?["message"] as? String ?? "Removed \(name)."
        if ctx.json { ctx.emit(JSONSerializationBox(["message": message])); return .ok }
        ctx.say("\(ctx.out.ok) \(message)")
        return .ok
    }

    /// One request to the app's API with its token. Errors carry the app's message.
    private func call(_ method: String, _ path: String, body: [String: Any]?) throws -> Any {
        guard let info = ServerInfo.load(), info.isAlive else {
            throw CLIError("Peel Good Inc. isn't running", hint: "Open the app, then try again.", code: .printer)
        }
        guard info.http, let url = URL(string: info.url + path) else {
            throw CLIError("the app's HTTP API is off", hint: "Turn it on in Settings > API.", code: .printer)
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        if let token = ServerInfo.token() { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        final class Result: @unchecked Sendable { var data: Data?; var status = 0; var error: Error? }
        let result = Result(), done = DispatchSemaphore(value: 0)
        URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, error in
            result.data = data
            result.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            result.error = error
            done.signal()
        }.resume()
        done.wait()
        if let error = result.error { throw CLIError("can't reach the app: \(error.localizedDescription)", code: .printer) }
        let json = result.data.flatMap { try? JSONSerialization.jsonObject(with: $0) }
        guard (200..<300).contains(result.status) else {
            let message = ((json as? [String: Any])?["error"] as? [String: Any])?["message"] as? String ?? "the app answered \(result.status)"
            throw CLIError(message, code: .printer)
        }
        return json ?? [:]
    }
}

/// A JSON object from the app, passed through to --json as it came.
struct JSONSerializationBox: Encodable {
    let object: [String: Any]
    init(_ object: [String: Any]) { self.object = object }

    func encode(to encoder: Encoder) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let value = try JSONDecoder().decode(AnyJSON.self, from: data)
        try value.encode(to: encoder)
    }
}

private enum AnyJSON: Codable {
    case string(String), number(Double), bool(Bool), null, array([AnyJSON]), object([String: AnyJSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([AnyJSON].self) { self = .array(a) }
        else { self = .object(try c.decode([String: AnyJSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}
