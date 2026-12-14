import Foundation
import LabelKit

// Brother P-touch tape printers aren't CUPS queues either: like Zebras, the app remembers them itself (by serial
// number, so one printer reached by USB and Wi-Fi is one printer) and lists them with the Mac's printers.

extension AppSettings {
    /// Brothers added in the app, newest last.
    public var brotherPrinters: [Brother.Profile] {
        get {
            guard let json = string(SettingsKey.brotherPrinters.rawValue) else { return [] }
            return (try? JSONDecoder().decode([Brother.Profile].self, from: Data(json.utf8))) ?? []
        }
        nonmutating set {
            let json = (try? JSONEncoder().encode(newValue)).map { String(decoding: $0, as: UTF8.self) }
            set(newValue.isEmpty ? nil : json, SettingsKey.brotherPrinters.rawValue)
        }
    }

    /// Adds a Brother, or updates the one with the same serial (a new address, a second connection, new tape).
    @discardableResult
    public func remember(_ brother: Brother.Profile) -> Brother.Profile {
        var list = brotherPrinters
        if let i = list.firstIndex(where: { known in known.isSame(serial: brother.serial) || brother.usbSerial.map { known.isSame(serial: $0) } == true }) {
            var merged = list[i]
            merged.host = brother.host ?? merged.host
            merged.usbSerial = brother.usbSerial ?? merged.usbSerial
            merged.prefers = brother.prefers ?? merged.prefers
            merged.tape = brother.tape ?? merged.tape
            merged.tapeText = brother.tapeText ?? merged.tapeText
            // The network reports the serial itself; USB only "000" and its last nine digits.
            if brother.host != nil, brother.serial.count >= merged.serial.count { merged.serial = brother.serial }
            list[i] = merged
            brotherPrinters = list
            return merged
        }
        list.append(brother)
        brotherPrinters = list
        return brother
    }

    /// The remembered Brother with this printer name.
    public func brother(named name: String) -> Brother.Profile? {
        brotherPrinters.first { $0.printerName == name }
    }

    public func forgetBrother(named name: String) {
        brotherPrinters = brotherPrinters.filter { $0.printerName != name }
    }

    /// Each remembered Brother's status, asked in parallel with a short timeout, keyed by printer name. Missing
    /// when it doesn't answer (off, Wi-Fi off, or busy printing). A tape it reports is remembered.
    public func brotherStatus(timeout: TimeInterval = 1.5) -> [String: Brother.Status] {
        let brothers = brotherPrinters
        final class Box: @unchecked Sendable { var values: [String: Brother.Status] = [:]; let lock = NSLock() }
        let box = Box()
        DispatchQueue.concurrentPerform(iterations: brothers.count) { i in
            guard let link = try? Brother.route(brothers[i].reachableLinks), let s = try? Brother.status(link, timeout: timeout) else { return }
            box.lock.withLock { box.values[brothers[i].printerName] = s }
        }
        for b in brothers {
            guard let s = box.values[b.printerName], s.hasTape, let tape = (b.modelInfo ?? .ptP750W).tape(statusWidth: s.mediaWidth) else { continue }
            if tape != b.tape || s.tapeDescription != b.tapeText {
                var changed = b
                changed.tape = tape
                changed.tapeText = s.tapeDescription
                remember(changed)
            }
        }
        return box.values
    }

    /// Looks at the Brothers attached over USB. One already remembered, by either connection, gets its USB
    /// connection added. Returns the new ones Peel Good can print on, to offer. Ones the user said not to
    /// offer aren't asked, unless `includingIgnored`.
    public func scanBrotherUSB(includingIgnored: Bool = false) -> [Brother.Profile] {
        var new: [Brother.Profile] = []
        for found in Brother.usbPrinters() where !found.editorLite && found.model != nil {
            if brotherPrinters.contains(where: { $0.usbSerial == found.id }) { continue }
            if !includingIgnored, ignoredZebras.contains(found.id) { continue }
            guard let profile = try? Brother.describe(.usb(id: found.id)) else { continue }
            if brotherPrinters.contains(where: { $0.isSame(serial: found.id) }) {
                remember(profile)
            } else {
                new.append(profile)
            }
        }
        return new
    }

    /// Brothers advertised over Bonjour, each with whether it's already remembered. One remembered under another
    /// address is moved to its Bonjour name, which follows DHCP.
    public func scanBrotherNetwork(timeout: TimeInterval = 2.5) -> [(found: Brother.Found, profile: Brother.Profile?, isKnown: Bool)] {
        Brother.browse(timeout: timeout).map { found in
            let profile = try? Brother.describe(.network(found.host))
            let known = profile.flatMap { p in brotherPrinters.first { $0.isSame(serial: p.serial) } }
                ?? brotherPrinters.first { $0.host == found.host }
            if let known, let profile, known.host != found.host { remember(profile) }
            return (found, profile, known != nil)
        }
    }

    // MARK: Cutting

    /// How a tape printer cuts Peel Good's labels; nil is `Brother.Cut.default`.
    public func savedCut(_ printer: String) -> Brother.Cut? {
        string(PrinterSettingsKey.cut.key(printer)).flatMap(Brother.Cut.init(rawValue:))
    }

    public func setCut(_ cut: Brother.Cut?, for printer: String) { set(cut?.rawValue, PrinterSettingsKey.cut.key(printer)) }
}
