import Foundation
import PeelGoodCLI
import PeelGoodShared

extension Context {
    /// A name as one part of a path.
    static func escaped(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? name
    }

    /// One request to the app's API with its token. Errors carry the app's message.
    func askApp(_ method: String, _ path: String, body: [String: Any]?) throws -> Any {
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
