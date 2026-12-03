import dnssd
import Foundation
@testable import PeelGoodApp

/// A CUPS scheduler on localhost with one saved queue, for `CUPS_SERVER`. It answers the questions asked when
/// printers are listed and refuses everything else, so nothing can print or change.
final class FakeScheduler: @unchecked Sendable {
    let port: UInt16
    private let queue: String
    private let address: String
    private let socketFD: Int32
    private let lock = NSLock()
    private var seen: [UInt16] = []

    /// The IPP operations asked for so far.
    var operations: [UInt16] { lock.withLock { seen } }
    static let allowed: Set<UInt16> = [0x000B, 0x4001, 0x4002]

    init(queue: String, address: String) throws {
        self.queue = queue
        self.address = address
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        socketFD = fd
        var name = sockaddr_in()
        name.sin_family = sa_family_t(AF_INET)
        name.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &name) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { a in
                Darwin.bind(fd, a, length) == 0 && listen(fd, 8) == 0 && getsockname(fd, a, &length) == 0
            }
        }
        port = UInt16(bigEndian: name.sin_port)
        guard bound else { throw POSIXError(.EADDRINUSE) }
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(socketFD, nil, nil)
                guard client >= 0 else { return }
                Thread.detachNewThread { [self] in serve(client) }
            }
        }
    }

    func stop() { close(socketFD) }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var buffer = Data()
        func more() -> Bool {
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = read(fd, &chunk, chunk.count)
            if n > 0 { buffer.append(contentsOf: chunk[..<n]) }
            return n > 0
        }
        func send(_ data: Data) { _ = data.withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) } }
        while true {
            while buffer.range(of: Data("\r\n\r\n".utf8)) == nil { guard more() else { return } }
            let end = buffer.range(of: Data("\r\n\r\n".utf8))!
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).lowercased()
            buffer = Data(buffer[end.upperBound...])
            if head.contains("100-continue") { send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)) }
            let length = head.components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }
                .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            while buffer.count < length { guard more() else { return } }
            let body = Data(buffer.prefix(length))
            buffer = Data(buffer.dropFirst(length))
            guard let request = try? IPPCodec.decode(body) else { return }
            lock.withLock { seen.append(request.code) }
            let reply = IPPCodec.encode(answer(request))
            send(Data("HTTP/1.1 200 OK\r\nContent-Type: application/ipp\r\nContent-Length: \(reply.count)\r\n\r\n".utf8) + reply)
        }
    }

    private func answer(_ request: IPPMessage) -> IPPMessage {
        var reply = IPPMessage(code: 0, requestID: request.requestID, groups: [IPPGroup(tag: IPPTag.operation, attributes: [
            IPPAttribute("attributes-charset", .charset("utf-8")), IPPAttribute("attributes-natural-language", .language("en")),
        ])])
        guard Self.allowed.contains(request.code) else { reply.code = 0x0501; return reply }
        func size(_ x: Int32, _ y: Int32) -> IPPValue {
            .collection([IPPAttribute("media-size", .collection([IPPAttribute("x-dimension", .integer(x)), IPPAttribute("y-dimension", .integer(y))]))]
                + ["bottom", "left", "right", "top"].map { IPPAttribute("media-\($0)-margin", .integer(2)) })
        }
        reply.groups.append(IPPGroup(tag: IPPTag.printer, attributes: [
            IPPAttribute("printer-name", .name(queue)),
            IPPAttribute("printer-uri-supported", .uri("ipp://localhost/printers/\(queue)")),
            IPPAttribute("device-uri", .uri(address)),
            IPPAttribute("printer-info", .text(queue)),
            IPPAttribute("printer-make-and-model", .text("Acme 4in")),
            IPPAttribute("printer-state", .enumeration(3)),
            IPPAttribute("printer-state-reasons", .keyword("none")),
            IPPAttribute("printer-is-accepting-jobs", .boolean(true)),
            IPPAttribute("printer-is-shared", .boolean(false)),
            IPPAttribute("printer-is-temporary", .boolean(false)),
            IPPAttribute("printer-type", .enumeration(4)),
            IPPAttribute("ipp-versions-supported", [.keyword("1.1"), .keyword("2.0")]),
            IPPAttribute("operations-supported", Self.allowed.sorted().map { .enumeration(Int32($0)) }),
            IPPAttribute("document-format-supported", .mimeType("application/pdf")),
            IPPAttribute("media-default", .keyword("na_index-4x6_4x6in")),
            IPPAttribute("media-supported", [.keyword("na_index-4x6_4x6in"), .keyword("custom_4x4in_4x4in"),
                                             .keyword("custom_min_2x1in"), .keyword("custom_max_4x8in")]),
            IPPAttribute("media-col-database", [size(10160, 15240), size(10160, 10160)]),
        ]))
        return reply
    }
}

/// A printer Bonjour sees on this Mac only: nothing goes out on the network.
final class BonjourPrinter {
    private var service: DNSServiceRef?

    init?(name: String) {
        var txt = Data()
        for pair in ["txtvers=1", "rp=ipp/print", "ty=Acme 4in", "pdl=application/pdf,image/urf", "URF=W8,RS203", "note="] {
            txt.append(UInt8(pair.utf8.count))
            txt.append(contentsOf: pair.utf8)
        }
        let status = txt.withUnsafeBytes {
            DNSServiceRegister(&service, 0, kDNSServiceInterfaceIndexLocalOnly, name, "_ipp._tcp,_universal", nil, nil,
                               UInt16(9).bigEndian, UInt16(txt.count), $0.baseAddress, { _, _, _, _, _, _, _ in }, nil)
        }
        guard status == kDNSServiceErr_NoError, let service, DNSServiceProcessResult(service) == kDNSServiceErr_NoError else { return nil }
    }

    deinit { if let service { DNSServiceRefDeallocate(service) } }
}
