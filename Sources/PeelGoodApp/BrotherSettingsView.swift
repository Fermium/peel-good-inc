import AppKit
import LabelKit
import PeelGoodCore
import SwiftUI

/// Settings › Printers › Add Brother Printer: the P-touch printers on USB and on the network, or one by address.
struct AddBrotherSheet: View {
    @ObservedObject var store: Store
    let done: (PrinterInfo?) -> Void
    /// Shown instead of scanning, for screenshots.
    var preview: (usb: [Brother.Profile], network: [Brother.Found])?
    @State private var onUSB: [Brother.Profile] = []
    @State private var found: [(found: Brother.Found, profile: Brother.Profile?, isKnown: Bool)] = []
    @State private var editorLite: Brother.Model?
    @State private var scanning = true
    @State private var host = ""
    @State private var adding = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Brother Printer").font(.headline)
            Text("Prints to Brother P-touch tape printers on USB and on your network directly, no driver needed")
                .font(.callout).foregroundStyle(.secondary)
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    if scanning {
                        HStack { ProgressView().controlSize(.small); Text("Looking on USB and your network…").foregroundStyle(.secondary) }
                    } else if onUSB.isEmpty && found.isEmpty && editorLite == nil {
                        Text("No Brother printers answered\nConnect it over USB, or type its address below").foregroundStyle(.secondary)
                    }
                    if let editorLite {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(editorLite.displayName) has Editor Lite on")
                                Text("Hold the Editor Lite button until its green light goes off").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "exclamationmark.triangle") }
                    }
                    ForEach(onUSB, id: \.serial) { p in
                        row(title: p.displayName, detail: ["USB", p.tapeText.map { "\($0) tape" }, untested(p.modelInfo)].compactMap { $0 }.joined(separator: ", "),
                            known: store.settings.brotherPrinters.contains { $0.usbSerial == p.usbSerial }) {
                            done(store.addBrother(p))
                        }
                    }
                    ForEach(found, id: \.found.host) { f in
                        row(title: f.profile?.displayName ?? f.found.name,
                            detail: [f.found.host, f.profile?.tapeText.map { "\($0) tape" }, untested(f.profile?.modelInfo)].compactMap { $0 }.joined(separator: ", "),
                            known: f.isKnown) { add(f.found.host) }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)
                .padding(4)
            }
            HStack {
                TextField("Address, such as 192.168.1.60", text: $host).onSubmit { add(host) }
                Button("Add") { add(host) }.disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || adding)
            }
            Text("On the network the tape is read over SNMP\nTo keep the printer reachable, set Auto power off to Off in Brother's P-touch Utility")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                if adding { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { done(nil) }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task { await scan() }
    }

    private func untested(_ model: Brother.Model?) -> String? {
        model.map { $0.tested ? nil : "not tested yet" } ?? nil
    }

    private func row(title: String, detail: String, known: Bool, add: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: "printer.dotmatrix")
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(known ? "Added" : "Add", action: add).disabled(known || adding)
        }
    }

    private func scan() async {
        if let preview {
            onUSB = preview.usb
            found = preview.network.map { f in (f, Brother.Profile(serial: f.host, model: "PT-P750W", host: f.host, tapeText: "12 mm black on white"), false) }
            scanning = false
            return
        }
        let settings = store.settings
        async let usb = Task.detached(priority: .userInitiated) { settings.scanBrotherUSB(includingIgnored: true) }.value
        async let network = Task.detached(priority: .userInitiated) { settings.scanBrotherNetwork() }.value
        async let lite = Task.detached(priority: .userInitiated) { Brother.usbPrinters().first(where: \.editorLite)?.model }.value
        let known = settings.brotherPrinters.compactMap(\.usbSerial)
        let attached = await Task.detached { Brother.usbPrinters().filter { !$0.editorLite && known.contains($0.id) } }.value
        var usbFound = await usb
        // Already added ones show as added, so the list says what's on USB.
        usbFound += settings.brotherPrinters.filter { p in attached.contains { $0.id == p.usbSerial } }
        (onUSB, found, editorLite) = (usbFound, await network, await lite)
        scanning = false
    }

    private func add(_ host: String) {
        adding = true
        error = nil
        Task {
            do {
                done(try await BrotherSetup.add(host: host, store: store))
            } catch {
                self.error = "\(error)"
            }
            adding = false
        }
    }
}

/// Settings › Printers, for a Brother: how to reach it, the tape it has, and how it cuts.
struct BrotherSection: View {
    @ObservedObject var store: Store
    let printer: PrinterInfo

    var body: some View {
        Section("Brother") {
            let profile = store.settings.brother(named: printer.name)
            if let host = printer.brotherLinks.lazy.compactMap(\.host).first ?? profile?.host {
                LabeledContent("Address") {
                    if let url = URL(string: "http://\(host)") { Link(host, destination: url) } else { Text(host) }
                }
            }
            if let profile, profile.usbSerial != nil {
                LabeledContent("USB", value: printer.brotherUSBAttached ? "Connected" : "Not connected")
                if profile.host != nil {
                    Picker("Use first", selection: Binding(get: { profile.prefers ?? .usb },
                                                           set: { store.setBrotherConnection($0, named: printer.name) })) {
                        Text("USB").tag(Brother.Connection.usb)
                        Text("Network").tag(Brother.Connection.network)
                    }
                }
            }
            if let model = profile?.modelInfo, !model.tested {
                Text("Not yet tested on a \(model.name)\nIt follows Brother's documentation, so tell us how the first label comes out")
                    .font(.callout).foregroundStyle(.secondary)
            }
            LabeledContent("Tape", value: printer.tapeText ?? printer.tape.map { "\($0.name)" } ?? "Unknown until the printer answers")
            LabeledContent("Status", value: printer.statusText)
            Picker("Cutting", selection: Binding(get: { store.cut(for: printer) }, set: { store.setCut($0, for: printer) })) {
                ForEach(Brother.Cut.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help(store.cut(for: printer).help)
        }
    }
}

extension Brother.Cut {
    /// What the choice does, for the Cutting picker's help.
    var help: String {
        switch self {
        case .full: "Every label comes out cut off on its own"
        case .half: "Labels stay on one strip with peel lines between them, and the strip is cut off after the last one"
        case .chain: "Every label is cut off except the last, which stays in the printer and is cut off when the next job starts, so the next job doesn't waste blank tape first"
        case .noCut: "Labels come out as one strip with no cuts, to cut by hand"
        }
    }
}
