import AppKit
import LabelKit
import PeelGoodCore

/// Brother P-touch tape printers: the offer to add one plugged in over USB, the note when Editor Lite keeps it
/// from printing, following a remembered one to a new address, and adding one from the network.
@MainActor
enum BrotherSetup {
    /// Looks for Brothers on USB and on the network in the background (Settings > General can turn it off).
    /// New ones on USB are offered; remembered ones on the network are followed to a new address quietly.
    static func scanAtLaunch(store: Store) {
        Zebra.watchUSB { Task { @MainActor in usbChanged(store: store) } }
        guard store.scanForZebras else { return }
        let settings = store.settings
        Task {
            async let usb = Task.detached(priority: .utility) { settings.scanBrotherUSB() }.value
            async let network = Task.detached(priority: .utility) { settings.scanBrotherNetwork().count }.value
            let (found, seen) = await (usb, network)
            Log.info(.app, "Brother scan: \(found.count) new on USB, \(seen) on the network")
            store.refresh()
            await offer(found, store: store)
            warnAboutEditorLite()
        }
    }

    private static func usbChanged(store: Store) {
        store.refresh()
        Task {
            try? await Task.sleep(for: .seconds(1))
            warnAboutEditorLite()
            guard store.scanForZebras else { return }
            let settings = store.settings
            let found = await Task.detached(priority: .utility) { settings.scanBrotherUSB() }.value
            store.refresh()
            await offer(found, store: store)
        }
    }

    private static var offering: Set<String> = []
    private static var warnedEditorLite = false

    private static func offer(_ found: [Brother.Profile], store: Store) async {
        for profile in found {
            guard let id = profile.usbSerial, offering.insert(id).inserted else { continue }
            defer { offering.remove(id) }
            let alert = NSAlert()
            alert.messageText = "Found \(profile.displayName) on USB"
            alert.informativeText = "Add it to Peel Good Inc. to print labels on its tape\n"
                + (profile.modelInfo?.tested == false ? "Not yet tested on this model\n" : "")
                + "You can turn off this search in Settings › General"
            alert.addButton(withTitle: "Add")
            alert.addButton(withTitle: "Not Now")
            alert.addButton(withTitle: "Ignore This Printer")
            switch await ModalAlert.run({ NSApp.activate(); return alert.runModal() }) {
            case .alertFirstButtonReturn:
                store.addBrother(profile)
                Log.notice(.app, "added \(profile.displayName) \(profile.serial) on USB")
            case .alertThirdButtonReturn:
                store.ignoreZebra(id)
            default:
                break
            }
        }
    }

    /// A P-touch with Editor Lite on is a USB drive, not a printer: say how to turn it off, once per launch.
    private static func warnAboutEditorLite() {
        guard !warnedEditorLite, let model = Brother.usbPrinters().first(where: \.editorLite)?.model else { return }
        warnedEditorLite = true
        Log.warning(.app, "\(model.displayName) is attached with Editor Lite on")
        Task {
            let alert = NSAlert()
            alert.messageText = "\(model.displayName) can't print with Editor Lite on"
            alert.informativeText = Brother.editorLiteHelp
            alert.addButton(withTitle: "OK")
            _ = await ModalAlert.run { NSApp.activate(); return alert.runModal() }
        }
    }

    /// Asks the printer at `host` what it is and remembers it.
    @discardableResult
    static func add(host: String, store: Store) async throws -> PrinterInfo {
        let host = host.trimmingCharacters(in: .whitespaces)
        let profile = try await Task.detached { try Brother.describe(.network(host)) }.value
        Log.notice(.app, "added \(profile.displayName) \(profile.serial) at \(host)")
        return store.addBrother(profile)
    }

    /// Adds the printer attached over USB.
    @discardableResult
    static func add(usb id: String, store: Store) async throws -> PrinterInfo {
        let profile = try await Task.detached { try Brother.describe(.usb(id: id)) }.value
        Log.notice(.app, "added \(profile.displayName) \(profile.serial) on USB")
        return store.addBrother(profile)
    }
}
