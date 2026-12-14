import FermiumAPI
import Foundation
import LabelKit
import PeelGoodCore

/// Adding and removing Brother P-touch printers from MCP, the HTTP API and the command line: what Settings ›
/// Printers › Add Brother Printer does, with the same profile and the same serial matching, so a printer added
/// over USB and again by its address is one printer with both connections.
extension AppConfigurator {
    /// Asks a printer what it is: on USB or the network. Swapped in tests.
    typealias BrotherDescriber = @Sendable (Brother.Link) throws -> Brother.Profile

    /// `target` is "usb" (the one Brother attached), "usb/ID" (one of several) or an address or host name.
    func addBrother(_ target: String, describe: @escaping BrotherDescriber = { try Brother.describe($0) },
                    attached: @Sendable () -> [Brother.Attached] = { Brother.usbPrinters() }) async throws -> [String: Any] {
        let link = try Self.brotherLink(target, attached: attached())
        let profile: Brother.Profile
        do {
            profile = try await Task.detached { try describe(link) }.value
        } catch let e as Brother.Failed {
            throw APIError.unprocessable(Self.sentence(e.description), code: "printer_not_reachable")
        } catch {
            throw APIError.unprocessable(Self.sentence("\(link.host ?? "The USB printer") didn't answer: \(error)"), code: "printer_not_reachable")
        }
        store.addBrother(profile)
        guard let merged = store.settings.brotherPrinters.first(where: { $0.isSame(serial: profile.serial) }) else {
            throw APIError.failed("The printer wasn't saved.", code: "not_saved")
        }
        Log.notice(.api, "added \(merged.displayName) \(merged.serial) over \(link.host ?? "USB") through the API")
        return Self.describe(merged)
    }

    /// Forgets a Brother by its printer name, display name or serial number. The printer isn't changed.
    func removeBrother(_ name: String) throws -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard let brother = store.settings.brotherPrinters.first(where: {
            $0.printerName == n || $0.isSame(serial: n) || $0.displayName.caseInsensitiveCompare(n) == .orderedSame
        }) else {
            throw APIError.notFound("No Brother printer named \(n). list_printers shows the printers.", code: "printer_not_found")
        }
        store.forgetBrother(named: brother.printerName)
        Log.notice(.api, "removed \(brother.displayName) \(brother.serial) through the API")
        return "Removed \(brother.displayName) (\(brother.printerName)). The printer isn't changed."
    }

    static func brotherLink(_ target: String, attached: [Brother.Attached]) throws -> Brother.Link {
        let t = target.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { throw APIError.badRequest("target is required: usb, or the printer's address.", code: "invalid_target") }
        let lower = t.lowercased()
        guard lower == "usb" || lower.hasPrefix("usb/") else { return .network(t) }
        let printers = attached.filter { !$0.editorLite && $0.model != nil }
        if lower.hasPrefix("usb/") {
            let id = String(t.dropFirst(4))
            guard printers.contains(where: { $0.id == id }) else {
                throw APIError.notFound("No Brother printer \(id) on USB.", code: "printer_not_found")
            }
            return .usb(id: id)
        }
        if printers.isEmpty {
            if attached.contains(where: \.editorLite) {
                throw APIError.unprocessable(Self.sentence(Brother.editorLiteHelp), code: "editor_lite")
            }
            throw APIError.notFound("No Brother printer is connected over USB.", code: "printer_not_found")
        }
        guard printers.count == 1 else {
            throw APIError.badRequest("Several Brother printers are on USB: \(printers.map(\.id).joined(separator: ", ")). Use usb/ID.",
                                      code: "several_printers")
        }
        return .usb(id: printers[0].id)
    }

    /// The remembered printer as the API reports it.
    static func describe(_ p: Brother.Profile) -> [String: Any] {
        let model = p.modelInfo
        return [
            "name": p.printerName, "displayName": p.displayName, "model": p.model, "serial": p.serial,
            "usb": p.usbSerial ?? NSNull(), "host": p.host ?? NSNull(), "prefers": (p.prefers ?? .usb).rawValue,
            "tape": p.tapeText ?? p.tape?.name ?? NSNull(), "tested": model?.tested ?? false,
        ]
    }

    /// Messages read as sentences in API replies: one line, ending in a full stop.
    static func sentence(_ text: String) -> String {
        let line = text.replacingOccurrences(of: "\n", with: ". ")
        return line.hasSuffix(".") ? line : line + "."
    }
}
