import Darwin
import Foundation

/// The little SNMP Peel Good needs: one v2c GET of a few OIDs over UDP 161, read-only. Brother printers give
/// their status block, serial number and label counter this way; they don't answer status on port 9100.
public enum SNMP {
    public enum Value: Sendable, Equatable {
        case integer(Int)
        case octets([UInt8])
        case oid(String)
        /// Counter32, Gauge32, TimeTicks, Counter64.
        case unsigned(UInt64)
        /// noSuchObject, noSuchInstance, endOfMibView, or NULL.
        case missing

        public var bytes: [UInt8]? { if case .octets(let b) = self { b } else { nil } }
        public var text: String? { bytes.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)) } }
        public var number: UInt64? {
            switch self {
            case .integer(let i): i >= 0 ? UInt64(i) : nil
            case .unsigned(let u): u
            default: nil
            }
        }
    }

    public struct Failed: Error, CustomStringConvertible {
        public let description: String
    }

    /// GETs `oids` from `host`. Values come back keyed by OID; one the agent doesn't have is `.missing`.
    public static func get(_ oids: [String], from host: String, community: String = "public", timeout: TimeInterval = 2) throws -> [String: Value] {
        let id = Int32.random(in: 1...Int32.max)
        let request = message(community: community, requestID: id, oids: oids)
        let reply = try exchange(request, host: host, timeout: timeout)
        guard let values = parseResponse(reply, requestID: id) else { throw Failed(description: "\(host) sent an unreadable SNMP reply") }
        return values
    }

    // MARK: Encoding (BER)

    static func message(community: String, requestID: Int32, oids: [String]) -> [UInt8] {
        let varbinds = oids.map { tlv(0x30, encodeOID($0) + [0x05, 0x00]) }
        let pdu = tlv(0xA0, integer(Int(requestID)) + integer(0) + integer(0) + tlv(0x30, varbinds.flatMap { $0 }))
        return tlv(0x30, integer(1) + tlv(0x04, Array(community.utf8)) + pdu)
    }

    static func tlv(_ tag: UInt8, _ value: [UInt8]) -> [UInt8] { [tag] + length(value.count) + value }

    static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = [], v = n
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func integer(_ v: Int) -> [UInt8] {
        var bytes: [UInt8] = [], x = v
        repeat {
            bytes.insert(UInt8(truncatingIfNeeded: x), at: 0)
            x >>= 8
        } while !(x == 0 && bytes[0] & 0x80 == 0) && !(x == -1 && bytes[0] & 0x80 != 0)
        return tlv(0x02, bytes)
    }

    static func encodeOID(_ oid: String) -> [UInt8] {
        let parts = oid.split(separator: ".").compactMap { UInt64($0) }
        guard parts.count >= 2 else { return tlv(0x06, []) }
        var out: [UInt8] = [UInt8(parts[0] * 40 + parts[1])]
        for p in parts.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(p & 0x7F)], v = p >> 7
            while v > 0 { chunk.insert(UInt8(v & 0x7F) | 0x80, at: 0); v >>= 7 }
            out += chunk
        }
        return tlv(0x06, out)
    }

    // MARK: Decoding

    /// One TLV at `i`: its tag, value range and where the next one starts.
    static func read(_ b: [UInt8], at i: Int) -> (tag: UInt8, value: Range<Int>, next: Int)? {
        guard i + 1 < b.count else { return nil }
        var n = Int(b[i + 1]), start = i + 2
        if n & 0x80 != 0 {
            let count = n & 0x7F
            guard count <= 4, start + count <= b.count else { return nil }
            n = b[start..<start + count].reduce(0) { $0 << 8 | Int($1) }
            start += count
        }
        guard start + n <= b.count else { return nil }
        return (b[i], start..<start + n, start + n)
    }

    static func children(_ b: [UInt8], _ r: Range<Int>) -> [(tag: UInt8, value: Range<Int>)] {
        var out: [(UInt8, Range<Int>)] = [], i = r.lowerBound
        while i < r.upperBound, let t = read(b, at: i) { out.append((t.tag, t.value)); i = t.next }
        return out
    }

    static func decodeOID(_ b: ArraySlice<UInt8>) -> String {
        guard let first = b.first else { return "" }
        var parts = [UInt64(first / 40), UInt64(first % 40)], v: UInt64 = 0
        for byte in b.dropFirst() {
            v = v << 7 | UInt64(byte & 0x7F)
            if byte & 0x80 == 0 { parts.append(v); v = 0 }
        }
        return parts.map(String.init).joined(separator: ".")
    }

    static func value(_ tag: UInt8, _ b: ArraySlice<UInt8>) -> Value {
        switch tag {
        case 0x02:
            guard let first = b.first else { return .integer(0) }
            var v = Int(Int8(bitPattern: first))
            for byte in b.dropFirst() { v = v << 8 | Int(byte) }
            return .integer(v)
        case 0x04: return .octets(Array(b))
        case 0x06: return .oid(decodeOID(b))
        case 0x41, 0x42, 0x43, 0x46: return .unsigned(b.reduce(0) { $0 << 8 | UInt64($1) })
        default: return .missing
        }
    }

    /// The varbinds of a GetResponse with `requestID`, or nil for anything else.
    static func parseResponse(_ b: [UInt8], requestID: Int32) -> [String: Value]? {
        guard let top = read(b, at: 0), top.tag == 0x30 else { return nil }
        let parts = children(b, top.value)
        guard parts.count == 3, parts[2].tag == 0xA2 else { return nil }
        let pdu = children(b, parts[2].value)
        guard pdu.count == 4, case .integer(let id) = value(pdu[0].tag, b[pdu[0].value]), id == Int(requestID) else { return nil }
        var out: [String: Value] = [:]
        for vb in children(b, pdu[3].value) where vb.tag == 0x30 {
            let pair = children(b, vb.value)
            guard pair.count == 2, pair[0].tag == 0x06 else { continue }
            out[decodeOID(b[pair[0].value])] = value(pair[1].tag, b[pair[1].value])
        }
        return out
    }

    // MARK: UDP

    static func exchange(_ request: [UInt8], host: String, port: UInt16 = 161, timeout: TimeInterval) throws -> [UInt8] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &info) == 0, let ai = info else {
            throw Failed(description: "can't find \(host) on the network")
        }
        defer { freeaddrinfo(info) }
        let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
        guard fd >= 0 else { throw Failed(description: "can't open a socket") }
        defer { close(fd) }
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 2048)
        // UDP drops packets: ask again halfway.
        for attempt in 0..<2 {
            guard sendto(fd, request, request.count, 0, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == request.count else {
                throw Failed(description: "can't reach \(host): \(String(cString: strerror(errno)))")
            }
            let wait = attempt == 0 ? timeout / 2 : deadline.timeIntervalSinceNow
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if wait > 0, poll(&p, 1, Int32(wait * 1000)) > 0 {
                let n = recv(fd, &buffer, buffer.count, 0)
                if n > 0 { return Array(buffer[0..<n]) }
            }
        }
        throw Failed(description: "\(host) didn't answer")
    }
}
