import Darwin
import Foundation

struct RawRequest {
    var method: String
    var path: String
    var headers: [(String, String)] = []
    var body: Data?
    var host: String?

    func header(_ name: String) -> String? {
        headers.first { $0.0.lowercased() == name.lowercased() }?.1
    }
}

struct RawResponse {
    var status: Int
    var headers: [(String, String)]
    var body: Data

    func header(_ name: String) -> String? {
        headers.first { $0.0.lowercased() == name.lowercased() }?.1
    }

    var text: String { String(decoding: body, as: UTF8.self) }

    var json: Any? {
        if let object = try? JSONSerialization.jsonObject(with: body) { return object }
        for line in text.split(separator: "\n") where line.hasPrefix("data:") {
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) { return object }
        }
        return nil
    }
}

enum ReadMode {
    case toEnd
    case headersOnly
    case firstEvent
}

enum RawHTTP {
    static func send(port: Int, _ request: RawRequest, mode: ReadMode = .toEnd, idle: Int = 4) async -> RawResponse? {
        await Task.detached { blocking(port: port, request, mode: mode, idle: idle) }.value
    }

    private static func blocking(port: Int, _ request: RawRequest, mode: ReadMode, idle: Int) -> RawResponse? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: idle, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { return nil }

        var head = "\(request.method) \(request.path) HTTP/1.1\r\nHost: \(request.host ?? "127.0.0.1:\(port)")\r\nConnection: close\r\n"
        for (name, value) in request.headers { head += "\(name): \(value)\r\n" }
        if let length = request.body?.count, request.method != "GET" || length > 0 {
            head += "Content-Length: \(length)\r\n"
        }
        head += "\r\n"
        var out = Data(head.utf8)
        if let body = request.body { out.append(body) }
        var sent = 0
        while sent < out.count {
            let n = out.withUnsafeBytes { Darwin.send(fd, $0.baseAddress! + sent, out.count - sent, 0) }
            if n <= 0 { break }
            sent += n
        }

        var buffer = Data()
        var headEnd: Int?
        var status = 0
        var headers: [(String, String)] = []
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n > 0 { buffer.append(chunk, count: n) }
            if headEnd == nil, let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                headEnd = range.upperBound
                let lines = String(decoding: buffer[..<range.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                status = lines.first.flatMap { $0.split(separator: " ").dropFirst().first }.flatMap { Int($0) } ?? 0
                headers = lines.dropFirst().compactMap { line in
                    guard let colon = line.firstIndex(of: ":") else { return nil }
                    return (String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
                }
            }
            if let end = headEnd {
                if mode == .headersOnly { break }
                let raw = Data(buffer[end...])
                let chunked = headers.contains { $0.0.lowercased() == "transfer-encoding" && $0.1.lowercased().contains("chunked") }
                let body = chunked ? decodeChunked(raw).data : raw
                if mode == .firstEvent, hasDataEvent(String(decoding: body, as: UTF8.self)) { break }
                if chunked, decodeChunked(raw).finished { break }
                if !chunked, let length = headers.first(where: { $0.0.lowercased() == "content-length" }).flatMap({ Int($0.1) }), raw.count >= length { break }
                if status == 204 || status == 304 { break }
            }
            if n <= 0 { break }
        }
        guard let end = headEnd else { return nil }
        let raw = Data(buffer[end...])
        let chunked = headers.contains { $0.0.lowercased() == "transfer-encoding" && $0.1.lowercased().contains("chunked") }
        let body = mode == .headersOnly ? Data() : (chunked ? decodeChunked(raw).data : raw)
        return RawResponse(status: status, headers: headers, body: body)
    }

    private static func hasDataEvent(_ text: String) -> Bool {
        text.components(separatedBy: "\n\n").dropLast().contains { event in
            event.components(separatedBy: "\n").contains { $0.hasPrefix("data:") && !$0.dropFirst(5).trimmingCharacters(in: .whitespaces).isEmpty }
        }
    }

    private static func decodeChunked(_ raw: Data) -> (data: Data, finished: Bool) {
        var out = Data()
        var i = raw.startIndex
        let crlf = Data("\r\n".utf8)
        while i < raw.endIndex {
            guard let lineEnd = raw.range(of: crlf, in: i..<raw.endIndex) else { return (out, false) }
            let sizeText = String(decoding: raw[i..<lineEnd.lowerBound], as: UTF8.self).split(separator: ";").first.map(String.init) ?? ""
            guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16) else { return (out, false) }
            if size == 0 { return (out, true) }
            let start = lineEnd.upperBound
            guard raw.distance(from: start, to: raw.endIndex) >= size else {
                out.append(raw[start..<raw.endIndex])
                return (out, false)
            }
            out.append(raw[start..<raw.index(start, offsetBy: size)])
            i = raw.index(start, offsetBy: size + 2, limitedBy: raw.endIndex) ?? raw.endIndex
        }
        return (out, false)
    }

    static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        return Int(UInt16(bigEndian: bound.sin_port))
    }
}
