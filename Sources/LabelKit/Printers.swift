import CCups
import Foundation
import os

public struct PrinterInfo: Sendable {
    public enum State: String, Sendable { case idle, printing, stopped, unknown }

    public var name: String
    public var makeAndModel: String
    public var isDefault: Bool
    public var state: State
    /// Sizes the printer reports as presets.
    public var presets: [LabelSize]
    /// Custom size range, when the printer accepts custom sizes.
    public var customMin: LabelSize?
    public var customMax: LabelSize?
    /// Dots per inch, when the printer says. Labels are composed at this resolution.
    public var dpi: Double?
    /// The ways to reach a Zebra directly, preferred first. Empty for the Mac's own print queues.
    public var zebraLinks: [Zebra.Link]
    /// A Zebra with a USB connection that's plugged in now.
    public var zebraUSBAttached: Bool
    /// Why the printer can't print right now ("the print head is open"), when it says.
    public var problem: String?
    /// The ways to reach a Brother P-touch directly, preferred first. Empty for every other printer.
    public var brotherLinks: [Brother.Link] = []
    /// A Brother with a USB connection that's plugged in now.
    public var brotherUSBAttached = false
    /// A tape printer's loaded tape (the last it reported while it doesn't answer).
    public var tape: Brother.Tape?
    /// "24 mm black on white".
    public var tapeText: String?

    /// Prints on tape: one width, any length (Brother P-touch).
    public var isTapePrinter: Bool { !brotherLinks.isEmpty }

    /// The same tape printer with the tape `size` names loaded in place of its own, so a preview or dry run can show
    /// a label for tape that isn't in it. Nil when the loaded tape takes the size, or no tape of the model does.
    public func withTape(for size: LabelSize) -> (printer: PrinterInfo, tape: Brother.Tape)? {
        guard isTapePrinter, resolve(size) == nil else { return nil }
        let model = Brother.Model.named(makeAndModel) ?? .ptP750W
        for t in model.tapes {
            var p = self
            p.tape = t
            p.tapeText = t.name
            if p.resolve(size) != nil { return (p, t) }
        }
        return nil
    }

    /// A Brother P-touch that Peel Good drives directly, reached here through a Mac print queue (AirPrint) instead.
    public var queuedBrother: Brother.Model? {
        isTapePrinter || speaksZPL ? nil : Brother.Model.named(makeAndModel)
    }

    /// Why a Brother P-touch's Mac print queue prints worse than Peel Good's own connection to it, naming that
    /// connection's printer when there is one in `printers` (#39). Nil for every other printer.
    public func queuedBrotherNote(among printers: [PrinterInfo], tool: String = "peelgood") -> String? {
        guard let model = queuedBrother else { return nil }
        let why = "\(name) is the Mac's AirPrint queue for the \(model.name): it dithers the label again, adds its own margins and can't half cut."
        if let direct = printers.first(where: { $0.isTapePrinter && Brother.Model.named($0.makeAndModel) == model }) {
            return "\(why) Print on \(direct.name) instead."
        }
        return "\(why) Add it as a Brother printer (`\(tool) add-brother`) and print on that instead."
    }

    /// Takes ZPL: the label is sent as the printer's own dots, not as a PDF for a driver.
    public var speaksZPL: Bool { !zebraLinks.isEmpty }

    /// The connection to use.
    public var zebraLink: Zebra.Link? { zebraLinks.first }

    /// Its address on the network, when it has one.
    public var zebraHost: String? {
        zebraLinks.lazy.compactMap(\.host).first
    }

    public init(name: String, makeAndModel: String = "", isDefault: Bool = false, state: State = .unknown,
                presets: [LabelSize], customMin: LabelSize? = nil, customMax: LabelSize? = nil,
                dpi: Double? = nil, zebraLinks: [Zebra.Link] = [], zebraUSBAttached: Bool = false, problem: String? = nil) {
        self.name = name
        self.makeAndModel = makeAndModel
        self.isDefault = isDefault
        self.state = state
        self.presets = presets
        self.customMin = customMin
        self.customMax = customMax
        self.dpi = dpi
        self.zebraLinks = zebraLinks
        self.zebraUSBAttached = zebraUSBAttached
        self.problem = problem
    }

    /// A ZPL printer, a tape printer, or one whose widest media is about 4 inches and that can print 4x6.
    public var isLabelPrinter: Bool {
        if isTapePrinter { return true }
        if speaksZPL { return resolve(.fourBySix) != nil }
        let widest = presets.map(\.width).max() ?? 0
        return widest > 0 && widest <= 4.3 && resolve(.fourBySix) != nil
    }

    /// The size used when none is saved: 4x6, or 50 mm on a tape printer's loaded tape.
    public var defaultSize: LabelSize {
        guard isTapePrinter, let tape else { return .fourBySix }
        return .tape(tape, lengthMM: Brother.defaultLengthMM, dpi: dpi ?? 180)
    }

    /// The sizes to offer: the printer's presets, or the usual lengths on a tape printer's loaded tape.
    public var menuSizes: [LabelSize] {
        guard isTapePrinter else { return presets }
        guard let tape else { return [] }
        return Brother.menuLengthsMM.map { LabelSize.tape(tape, lengthMM: $0, dpi: dpi ?? 180) }
    }

    public func preset(matching size: LabelSize) -> LabelSize? {
        presets.first { $0.matches(size) }
    }

    public func fitsCustomRange(_ size: LabelSize) -> Bool {
        guard let lo = customMin, let hi = customMax else { return false }
        let e = 0.005
        return size.width >= lo.width - e && size.width <= hi.width + e
            && size.height >= lo.height - e && size.height <= hi.height + e
    }

    /// The size as the printer should receive it: its preset if there is one, else a custom size. A tape printer
    /// takes any length on its loaded tape, named by the tape's width ("24x50mm") or its printable width.
    public func resolve(_ size: LabelSize) -> LabelSize? {
        if isTapePrinter { return tape.flatMap { LabelSize.tape(matching: size, on: $0, dpi: dpi ?? 180) } }
        if let preset = preset(matching: size) { return preset }
        if fitsCustomRange(size) { return LabelSize(width: size.width, height: size.height) }
        return nil
    }
}

public enum Printers {
    /// "zebra://192.168.1.216" names a Zebra on the network that isn't remembered, for the command line.
    /// "zebra://usb" is the one attached over USB, and "zebra://usb/ID" one of several.
    public static let zebraScheme = "zebra://"

    public static func zebraHost(_ name: String) -> String? {
        guard name.lowercased().hasPrefix(zebraScheme) else { return nil }
        let host = name.dropFirst(zebraScheme.count).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return host.isEmpty ? nil : host
    }

    /// The connection a "zebra://" name means, or nil for any other name or no such USB printer.
    public static func zebraLink(_ name: String) -> Zebra.Link? {
        zebraHost(name).flatMap { try? link(forZebraHost: $0) }
    }

    private static func link(forZebraHost host: String) throws -> Zebra.Link {
        let parts = host.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.first?.lowercased() == "usb" else { return .network(host) }
        if parts.count == 2 { return .usb(id: parts[1]) }
        let attached = Zebra.usbPrinters()
        guard attached.count == 1 else {
            throw Zebra.Failed(description: attached.isEmpty ? "no Zebra is connected over USB"
                : "several Zebras are connected over USB: \(attached.joined(separator: ", ")). Use zebra://usb/ID")
        }
        return .usb(id: attached[0])
    }

    /// Asks a Zebra what it is, for a printer named by its address ("zebra://host").
    public static func zebra(host: String) throws -> PrinterInfo {
        let d = try Zebra.describe(try link(forZebraHost: host))
        return d.profile.printer(name: zebraScheme + host, status: d.status)
    }

    /// "brother://192.168.1.60" names a Brother P-touch on the network that isn't remembered, "brother://usb" the one on USB.
    public static let brotherScheme = "brother://"

    /// The connection a "brother://" name means, or nil for any other name or no such USB printer.
    public static func brotherLink(_ name: String) -> Brother.Link? {
        guard name.lowercased().hasPrefix(brotherScheme) else { return nil }
        let host = name.dropFirst(brotherScheme.count).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !host.isEmpty else { return nil }
        let parts = host.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.first?.lowercased() == "usb" else { return .network(host) }
        if parts.count == 2 { return .usb(id: parts[1]) }
        let attached = Brother.usbPrinters().filter { !$0.editorLite }
        return attached.count == 1 ? .usb(id: attached[0].id) : nil
    }

    /// Asks a Brother what it is, for a printer named by its address ("brother://host" or "brother://usb").
    public static func brother(named name: String) throws -> PrinterInfo {
        guard let link = brotherLink(name) else {
            throw Brother.Failed(Brother.editorLiteDevices().isEmpty ? "no Brother printer is connected over USB" : Brother.editorLiteHelp)
        }
        var profile = try Brother.describe(link)
        profile.prefers = link.host == nil ? .usb : .network
        return profile.printer(name: name, status: try? Brother.status(link))
    }

    /// The queue Peel Good Inc. adds so any app can print to it. Never a printer it prints to.
    public static let virtualQueue = "Peel_Good_Inc"

    public static func all() -> [PrinterInfo] {
        var dests: UnsafeMutablePointer<cups_dest_t>?
        let count = cupsGetDests2(nil, &dests)
        guard let dests, count > 0 else { return [] }
        defer { cupsFreeDests(count, dests) }

        let seen = (0..<Int(count)).map { dests + $0 }
        guard seen.contains(where: { !isAdded($0.pointee) }) else { return infos(seen) }
        var saved: UnsafeMutablePointer<cups_dest_t>?
        let savedCount = savedQueues(&saved)
        defer { cupsFreeDests(savedCount, saved) }
        return infos(preferringSaved(seen, saved: (0..<Int(savedCount)).compactMap { i in saved.map { $0 + i } }))
    }

    private static func infos(_ dests: [UnsafeMutablePointer<cups_dest_t>]) -> [PrinterInfo] {
        dests.compactMap(info(for:)).filter { $0.name != virtualQueue }
    }

    /// `cupsGetDests2` keeps one printer per name. When a saved queue's address isn't the one Bonjour gives
    /// (ipp:// to a fixed address), it returns the Bonjour printer instead of the queue, without the queue's
    /// state and sizes (issue #31). This puts the saved queue back.
    static func preferringSaved(_ seen: [UnsafeMutablePointer<cups_dest_t>],
                                saved: [UnsafeMutablePointer<cups_dest_t>]) -> [UnsafeMutablePointer<cups_dest_t>] {
        seen.map { dest in
            guard !isAdded(dest.pointee), let name = dest.pointee.name,
                  let queue = saved.first(where: { $0.pointee.name.map { strcasecmp($0, name) == 0 } ?? false && isAdded($0.pointee) })
            else { return dest }
            if dest.pointee.is_default != 0 { queue.pointee.is_default = 1 }
            return queue
        }
    }

    /// The scheduler's own queues, without looking on the network. Free them with `cupsFreeDests`.
    private static func savedQueues(_ dests: inout UnsafeMutablePointer<cups_dest_t>?) -> Int32 {
        struct Found { var count: Int32 = 0; var dests: UnsafeMutablePointer<cups_dest_t>? }
        var found = Found()
        let discovered = cups_ptype_t(CUPS_PRINTER_DISCOVERED.rawValue)
        _ = withUnsafeMutablePointer(to: &found) { found in
            cupsEnumDests(0, 1000, nil, 0, discovered, { user, _, dest in
                guard let found = user?.assumingMemoryBound(to: Found.self), let dest else { return 1 }
                found.pointee.count = cupsCopyDest(dest, found.pointee.count, &found.pointee.dests)
                return 1
            }, found)
        }
        dests = found.dests
        return found.count
    }

    /// The scheduler gives its own queues this option. A printer without it was only seen on the network.
    private static func isAdded(_ dest: cups_dest_t) -> Bool { options(of: dest).values["printer-uri-supported"] != nil }

    /// The default printer if it's a label printer, else the first label printer.
    public static func defaultLabelPrinter(in printers: [PrinterInfo] = all()) -> PrinterInfo? {
        let labels = printers.filter(\.isLabelPrinter)
        return labels.first(where: \.isDefault) ?? labels.first
    }

    private static let log = Logger(subsystem: "com.fermium.peelgood", category: "printers")

    /// A destination's options, copied out of libcups' memory. `cupsGetOption` crashes on a null name,
    /// so this reads the array itself. Invalid UTF-8 is repaired. `damaged` means libcups mustn't search
    /// the array either: it has a null name, or a count and no array.
    static func options(of dest: cups_dest_t) -> (values: [String: String], damaged: Bool) {
        guard dest.num_options > 0 else { return ([:], dest.num_options < 0) }
        guard let options = dest.options else { return ([:], true) }
        var values: [String: String] = [:]
        var damaged = false
        for option in UnsafeBufferPointer(start: options, count: Int(dest.num_options)) {
            guard let name = option.name else { damaged = true; continue }
            guard let value = option.value else { continue }
            values[String(cString: name).lowercased()] = String(cString: value)
        }
        return (values, damaged)
    }

    /// Nil for a destination without a name: nothing can print to it.
    ///
    /// Everything is read from `dest` before `cupsCopyDestInfo`, which can add an option to it and so
    /// move the options array: a copy of the struct made earlier then points at freed memory (issue #29).
    static func info(for dest: UnsafeMutablePointer<cups_dest_t>) -> PrinterInfo? {
        guard let rawName = dest.pointee.name else {
            log.error("skipped a printer without a name")
            return nil
        }
        let name = String(cString: rawName)
        let isDefault = dest.pointee.is_default != 0
        let (options, damaged) = options(of: dest.pointee)
        if damaged { log.error("\(name, privacy: .public) has damaged options, so its sizes weren't read") }
        // For a printer that was only seen on the network, not added to this Mac, asking for its sizes would make
        // CUPS add a temporary queue and wait for the printer, at launch, on the main thread.
        let isAdded = options["printer-uri-supported"] != nil

        let state: PrinterInfo.State = switch options["printer-state"] {
        case "3": .idle
        case "4": .printing
        case "5": .stopped
        default: .unknown
        }

        var presets: [LabelSize] = []
        var customMin: LabelSize?
        var customMax: LabelSize?

        if isAdded, !damaged, let dinfo = cupsCopyDestInfo(nil, dest) {
            defer { cupsFreeDestInfo(dinfo) }
            let mediaCount = cupsGetDestMediaCount(nil, dest, dinfo, 0)
            for i in 0..<max(0, mediaCount) {
                var size = cups_size_t()
                guard cupsGetDestMediaByIndex(nil, dest, dinfo, i, 0, &size) != 0 else { continue }
                let name = withUnsafeBytes(of: size.media) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
                let label = LabelSize(width: Double(size.width) / 2540, height: Double(size.length) / 2540, mediaName: name)
                if !presets.contains(where: { $0.matches(label) }) { presets.append(label) }
            }
            if let attr = cupsFindDestSupported(nil, dest, dinfo, "media") {
                for i in 0..<max(0, ippGetCount(attr)) {
                    guard let raw = ippGetString(attr, i, nil) else { continue }
                    let keyword = String(cString: raw)
                    if keyword.hasPrefix("custom_min_") {
                        customMin = LabelSize(pwgMedia: keyword)
                    } else if keyword.hasPrefix("custom_max_") {
                        customMax = LabelSize(pwgMedia: keyword)
                    }
                }
            }
        }

        return PrinterInfo(
            name: name,
            makeAndModel: options["printer-make-and-model"] ?? "",
            isDefault: isDefault,
            state: state,
            presets: presets,
            customMin: customMin,
            customMax: customMax
        )
    }
}
