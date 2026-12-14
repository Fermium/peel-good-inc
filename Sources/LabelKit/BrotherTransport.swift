import dnssd
import Foundation
import IOKit
import IOUSBHost

// Reaching a Brother P-touch: USB through the same IOUSBHost port as Zebras (vendor 0x04f9), or the network on
// TCP 9100 for jobs and SNMP for status. Checked on a PT-P750W over USB:
// - It answers `ESC i S` with the 32-byte block at once, also without the invalidate and initialise prefix.
// - On Wi-Fi it can't be woken: with its radio off it answers neither Wake-on-LAN, ping, 9100 nor SNMP. Its
//   "Auto power off" and "Network settings on power on" settings (P-touch Utility) keep it reachable.

extension Brother {
    public enum Connection: String, Codable, Sendable {
        case usb, network
    }

    /// One way to reach a Brother. Each call opens the connection and closes it again.
    public enum Link: Hashable, Sendable {
        case network(String)
        case usb(id: String)

        public var host: String? { if case .network(let h) = self { h } else { nil } }
        public var usbID: String? { if case .usb(let id) = self { id } else { nil } }

        /// "USB" or the address, for messages.
        public var label: String { host ?? "USB" }

        /// USB printers are present when attached. An address can only be tried.
        public var isPresent: Bool {
            guard let id = usbID else { return true }
            return Brother.usbPrinters().contains { $0.id == id }
        }
    }

    /// The SNMP OIDs read from a Brother on the network.
    enum OID {
        /// The same 32 bytes as `ESC i S` (Brother's command reference FAQ).
        static let status = "1.3.6.1.4.1.2435.3.3.9.1.6.1.0"
        /// "MFG:Brother;CMD:PJL;MDL:PT-P750W;CLS:PRINTER;DES:Brother PT-P750W;".
        static let deviceID = "1.3.6.1.4.1.2435.2.3.9.1.1.7.0"
        static let sysDescr = "1.3.6.1.2.1.1.1.0"
        /// prtGeneralSerialNumber.
        static let serial = "1.3.6.1.2.1.43.5.1.1.17.1"
        /// prtMarkerLifeCount: one per label printed.
        static let labelCounter = "1.3.6.1.2.1.43.10.2.1.4.1.1"
    }

    // MARK: What Peel Good remembers

    /// A Brother added to Peel Good, keyed by serial number, so its USB and network connections are one printer
    /// and a new address (DHCP) finds the same printer and its settings.
    public struct Profile: Codable, Sendable, Equatable {
        /// The printer's serial number as it prints on the label inside, "D5G936714".
        public var serial: String
        /// "PT-P750W".
        public var model: String
        public var host: String?
        /// Its USB serial number ("000" and the serial), once seen on USB.
        public var usbSerial: String?
        /// The connection to try first when it has both. USB when not set.
        public var prefers: Connection?
        /// The tape it last reported, so sizes stay known while it's off.
        public var tape: Tape?
        /// "24 mm black on white".
        public var tapeText: String?

        public init(serial: String, model: String, host: String? = nil, usbSerial: String? = nil, prefers: Connection? = nil,
                    tape: Tape? = nil, tapeText: String? = nil) {
            self.serial = serial
            self.model = model
            self.host = host
            self.usbSerial = usbSerial
            self.prefers = prefers
            self.tape = tape
            self.tapeText = tapeText
        }

        /// "Brother_D5G936714": the name its settings and rules use.
        public var printerName: String { "Brother_\(serial)" }
        public var displayName: String { "Brother \(model)" }
        public var modelInfo: Model? { Model.named(model) }

        /// The ways to reach it, the preferred one first.
        public var links: [Link] {
            let usb = usbSerial.map { Link.usb(id: $0) }, network = host.map { Link.network($0) }
            return (prefers == .network ? [network, usb] : [usb, network]).compactMap { $0 }
        }

        /// The connections to try: those attached, or all when none are.
        public var reachableLinks: [Link] {
            let present = links.filter(\.isPresent)
            return present.isEmpty ? links : present
        }

        /// The printer for menus, rules and printing: labels on the loaded tape (the last one it reported when it
        /// doesn't answer now), any length from 25 mm to 1 m.
        public func printer(name: String? = nil, status: Status? = nil) -> PrinterInfo {
            let model = modelInfo ?? .ptP750W
            let loaded = status.flatMap { $0.hasTape ? model.tape(statusWidth: $0.mediaWidth) : nil }
            let tape = status == nil ? self.tape : loaded
            let state: PrinterInfo.State = status.map { $0.problems.isEmpty ? ($0.phase == 1 ? .printing : .idle) : .stopped } ?? .unknown
            var info = PrinterInfo(name: name ?? printerName, makeAndModel: displayName, state: state, presets: [], dpi: model.dpi,
                                   problem: status?.problems.first)
            info.brotherLinks = reachableLinks
            info.brotherUSBAttached = usbSerial.map { Link.usb(id: $0).isPresent } ?? false
            info.tape = tape
            info.tapeText = status == nil ? tapeText : status?.tapeDescription
            return info
        }

        /// The same physical printer: serials match, or one is the other with USB's "000" in front.
        public func isSame(serial other: String) -> Bool {
            Brother.sameSerial(serial, other) || usbSerial.map { Brother.sameSerial($0, other) } == true
        }
    }

    /// USB reports "000" and the last nine digits of the serial; the network reports the serial itself.
    static func sameSerial(_ a: String, _ b: String) -> Bool {
        let x = a.uppercased().trimmingCharacters(in: .whitespaces), y = b.uppercased().trimmingCharacters(in: .whitespaces)
        guard !x.isEmpty, !y.isEmpty else { return false }
        return x == y || String(x.suffix(9)) == String(y.suffix(9)) && min(x.count, y.count) >= 9
    }

    // MARK: USB

    /// A Brother attached over USB.
    public struct Attached: Sendable, Equatable {
        public var id: String
        /// Nil for a model Peel Good doesn't know.
        public var model: Model?
        /// Editor Lite is on: it shows up as a USB drive and can't print until it's off.
        public var editorLite: Bool

        public init(id: String, model: Model?, editorLite: Bool) {
            self.id = id
            self.model = model
            self.editorLite = editorLite
        }
    }

    /// The Brothers on USB in printer mode, and those stuck in Editor Lite mode.
    public static func usbPrinters() -> [Attached] {
        let printers = Zebra.attached(vendor: vendorID).map { found -> Attached in
            IOObjectRelease(found.service)
            return Attached(id: found.id, model: Model.usb(product: found.product), editorLite: false)
        }
        return printers + editorLiteDevices().map { Attached(id: "editor-lite", model: $0, editorLite: true) }
    }

    /// Models attached with Editor Lite on: a mass-storage device with the model's Editor Lite product ID.
    static func editorLiteDevices() -> [Model] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var out: [Model] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let vendor = IORegistryEntryCreateCFProperty(service, "idVendor" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
            let product = IORegistryEntryCreateCFProperty(service, "idProduct" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
            if vendor == vendorID, let product, let model = Model.editorLite(product: product) { out.append(model) }
        }
        return out
    }

    public static let editorLiteHelp = "Editor Lite is on, so the Mac sees a USB drive instead of a printer\nHold the Editor Lite button until its green light goes off"

    // MARK: Status

    static let statusRequest = Data([0x1B, 0x69, 0x53])

    /// What the printer says now. On USB this waits for a print in progress to finish: the printer takes no
    /// commands while it prints.
    public static func status(_ link: Link, timeout: TimeInterval = 3) throws -> Status {
        switch link {
        case .usb(let id):
            let port = Zebra.USBPort.named(id, vendor: vendorID)
            guard port.job.try() else { throw Failed("the printer is busy printing") }
            defer { port.job.unlock() }
            return try port.whileOpen(within: timeout) { try usbStatus(port, timeout: timeout) }
        case .network(let host):
            let values = try SNMP.get([OID.status], from: host, timeout: timeout)
            guard let bytes = values[OID.status]?.bytes, let s = Status(bytes) else {
                throw Failed("\(host) doesn't report its status\nTurn on SNMP on the printer's web page, with the community public")
            }
            return s
        }
    }

    static func usbStatus(_ port: Zebra.USBPort, timeout: TimeInterval) throws -> Status {
        let reply = try port.exchange(statusRequest, timeout: timeout, quiet: 0.3) { Status.all(in: $0).contains { $0.kind == .reply } }
        guard let s = Status.all(in: reply).last(where: { $0.kind == .reply }) ?? Status.all(in: reply).last else {
            throw Failed("the printer didn't answer over USB")
        }
        return s
    }

    /// Asks a Brother what it is and what tape it has.
    public static func describe(_ link: Link) throws -> Profile {
        switch link {
        case .usb(let id):
            guard let found = usbPrinters().first(where: { $0.id == id }) else {
                throw Failed(editorLiteDevices().isEmpty ? "the printer isn't connected over USB" : editorLiteHelp)
            }
            guard let model = found.model else { throw Failed("Peel Good Inc. doesn't know this Brother printer yet") }
            let s = try? status(link)
            let serial = id.count > 9 && id.hasPrefix("000") ? String(id.dropFirst(3)) : id
            return Profile(serial: serial, model: model.name, usbSerial: id,
                           tape: s.flatMap { model.tape(statusWidth: $0.mediaWidth) }, tapeText: s?.tapeDescription)
        case .network(let host):
            let values = try SNMP.get([OID.status, OID.deviceID, OID.sysDescr, OID.serial], from: host)
            let names = [values[OID.deviceID]?.text, values[OID.sysDescr]?.text].compactMap { $0 }
            guard let model = Model.all.first(where: { m in names.contains { $0.contains(m.name) } })
                    ?? values[OID.status]?.bytes.flatMap(Status.init).flatMap({ Model.status(code: $0.model) }) else {
                throw Failed("\(host) isn't a Brother printer Peel Good Inc. knows")
            }
            let s = values[OID.status]?.bytes.flatMap(Status.init)
            let serial = values[OID.serial]?.text.flatMap { $0.isEmpty ? nil : $0 } ?? host
            return Profile(serial: serial, model: model.name, host: host,
                           tape: s.flatMap { model.tape(statusWidth: $0.mediaWidth) }, tapeText: s?.tapeDescription)
        }
    }

    // MARK: Printing

    /// The connection to print on: an attached USB printer first (as preferred), else an address that answers,
    /// else the last address. Nothing has been sent yet, so moving on is always safe.
    public static func route(_ links: [Link]) throws -> Link {
        let present = links.filter(\.isPresent)
        guard let last = present.last else {
            throw Failed(editorLiteDevices().isEmpty ? "the printer isn't connected" : editorLiteHelp)
        }
        for link in present.dropLast() {
            if case .usb = link { return link }
            if (try? status(link, timeout: 2)) != nil { return link }
        }
        return last
    }

    /// Sends a job for `tape` and waits until the printer reports the labels printed. Refuses, with nothing
    /// sent, when the printer reports a problem or other tape than the job's.
    @discardableResult
    public static func print(_ job: Data, labels: Int, lengthMM: Double, tape: Tape, model: Model, on link: Link) throws -> String {
        let limit = 15 + Double(labels) * (lengthMM / 20 + 3)
        switch link {
        case .usb(let id):
            let port = Zebra.USBPort.named(id, vendor: vendorID)
            port.job.lock()
            defer { port.job.unlock() }
            return try port.whileOpen(within: 60) {
                try check(try usbStatus(port, timeout: 3), tape: tape, model: model, on: "USB")
                try port.write(job, timeout: limit)
                try waitUntilPrinted(port, labels: labels, timeout: limit)
                return "\(labels) label\(labels == 1 ? "" : "s") printed on \(model.displayName) over USB"
            }
        case .network(let host):
            // Jobs for this printer wait their turn, as on USB (the same queue Zebras use).
            let lock = Zebra.networkJob(host)
            lock.lock()
            defer { lock.unlock() }
            let before = try? SNMP.get([OID.status, OID.labelCounter], from: host, timeout: 3)
            if let bytes = before?[OID.status]?.bytes, let s = Status(bytes) { try check(s, tape: tape, model: model, on: host) }
            try Zebra.write(job, to: host, timeout: 10)
            guard let start = before?[OID.labelCounter]?.number else {
                return "\(job.count) bytes sent to \(model.displayName) at \(host)"
            }
            return try waitForCounter(host, from: start, labels: labels, timeout: limit, model: model)
        }
    }

    static func check(_ s: Status, tape: Tape, model: Model, on label: String) throws {
        if let problem = s.problems.first { throw Failed("\(model.displayName) can't print: \(problem)") }
        guard s.mediaWidth == tape.statusWidth else {
            let loaded = s.mediaWidth == 4 ? "3.5" : String(s.mediaWidth)
            throw Failed("\(model.displayName) has \(loaded) mm tape, these labels are for \(tape.name) tape\nLoad \(tape.name) tape, or choose a \(loaded) mm size")
        }
    }

    /// Reads the printer's own notices until every label has printed or one reports an error.
    static func waitUntilPrinted(_ port: Zebra.USBPort, labels: Int, timeout: TimeInterval) throws {
        let deadline = Date().addingTimeInterval(timeout)
        var printed = 0, pending: [UInt8] = []
        while printed < labels {
            guard Date() < deadline else { throw Failed("the printer is still printing after \(Int(timeout)) s\nCheck what printed before you print again") }
            pending += try port.listen(within: 1)
            let blocks = Status.all(in: pending)
            if !blocks.isEmpty { pending.removeAll() }
            for s in blocks {
                if ProcessInfo.processInfo.environment["PEELGOOD_DEBUG_BROTHER"] == "1" {
                    FileHandle.standardError.write(Data("brother notice: kind \(s.kind.map { "\($0)" } ?? "?"), phase \(s.phase), errors \(s.error1) \(s.error2)\n".utf8))
                }
                if s.kind == .error || s.kind == .turnedOff {
                    throw Failed("the printer stopped after \(printed) of \(labels) labels: \(s.problems.first ?? "it turned off")")
                }
                if s.kind == .printed { printed += 1 }
            }
        }
    }

    static func waitForCounter(_ host: String, from start: UInt64, labels: Int, timeout: TimeInterval, model: Model) throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var last = start, silent = 0
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 1)
            guard let values = try? SNMP.get([OID.status, OID.labelCounter], from: host, timeout: 2) else {
                silent += 1
                if silent >= 5 { break }
                continue
            }
            silent = 0
            if let bytes = values[OID.status]?.bytes, let s = Status(bytes), let problem = s.problems.first, s.mediaWidth != 0 || s.error1 != 0 {
                throw Failed("\(model.displayName) stopped after \(Int(last - start)) of \(labels) labels: \(problem)")
            }
            if let count = values[OID.labelCounter]?.number { last = count }
            if last >= start + UInt64(labels) {
                return "\(labels) label\(labels == 1 ? "" : "s") printed on \(model.displayName) at \(host)"
            }
        }
        return "sent to \(model.displayName) at \(host); it confirmed \(Int(min(last - start, UInt64(labels)))) of \(labels) labels"
    }

    // MARK: Bonjour

    /// A Brother P-touch advertising its raw port over Bonjour.
    public struct Found: Sendable, Equatable {
        /// "Brother PT-P750W".
        public var name: String
        /// Its Bonjour host name, "BRN849E569D5786.local", which stays the same when DHCP moves it.
        public var host: String

        public init(name: String, host: String) {
            self.name = name
            self.host = host
        }
    }

    /// Brother P-touch printers on the local network (`_pdl-datastream._tcp` with a known model in the name).
    public static func browse(timeout: TimeInterval = 2.5) -> [Found] {
        final class Names { var list: [String] = [] }
        let names = Names()
        var ref: DNSServiceRef?
        let callback: DNSServiceBrowseReply = { _, flags, _, error, name, _, _, context in
            guard error == kDNSServiceErr_NoError, flags & kDNSServiceFlagsAdd != 0, let name, let context else { return }
            Unmanaged<Names>.fromOpaque(context).takeUnretainedValue().list.append(String(cString: name))
        }
        guard DNSServiceBrowse(&ref, 0, 0, "_pdl-datastream._tcp", "local.", callback, Unmanaged.passUnretained(names).toOpaque()) == kDNSServiceErr_NoError,
              let ref else { return [] }
        pump(ref, for: timeout)
        DNSServiceRefDeallocate(ref)
        let wanted = Set(names.list).filter { n in Model.all.contains { n.localizedCaseInsensitiveContains($0.name) } }
        return wanted.sorted().compactMap { name in resolve(name).map { Found(name: name, host: $0) } }
    }

    static func resolve(_ name: String, timeout: TimeInterval = 2) -> String? {
        final class Host { var name: String? }
        let host = Host()
        var ref: DNSServiceRef?
        let callback: DNSServiceResolveReply = { _, _, _, error, _, target, _, _, _, context in
            guard error == kDNSServiceErr_NoError, let target, let context else { return }
            Unmanaged<Host>.fromOpaque(context).takeUnretainedValue().name = String(cString: target)
        }
        guard DNSServiceResolve(&ref, 0, 0, name, "_pdl-datastream._tcp", "local.", callback, Unmanaged.passUnretained(host).toOpaque()) == kDNSServiceErr_NoError,
              let ref else { return nil }
        pump(ref, for: timeout) { host.name != nil }
        DNSServiceRefDeallocate(ref)
        return host.name.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
    }

    /// Delivers a DNS-SD operation's callbacks on this thread until `timeout` or `done`.
    private static func pump(_ ref: DNSServiceRef, for timeout: TimeInterval, done: () -> Bool = { false }) {
        let fd = DNSServiceRefSockFD(ref)
        let deadline = Date().addingTimeInterval(timeout)
        while !done() {
            let wait = deadline.timeIntervalSinceNow
            guard wait > 0 else { break }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, Int32(wait * 1000)) > 0 else { break }
            guard DNSServiceProcessResult(ref) == kDNSServiceErr_NoError else { break }
        }
    }
}
