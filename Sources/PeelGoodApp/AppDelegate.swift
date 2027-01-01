import AppKit
import LabelKit
import PeelGoodCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, JobPresenter, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate, NSMenuDelegate, NSDraggingDestination {
    let store = Store()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var job: PrintJob?
    private var waiting: [PrintJob] = []
    private var dropZoneWatch: Timer?
    private var dragEnteredAt: Date?
    private var lastBounce = Date.distantPast
    private lazy var settings = SettingsWindowController(store: store, testLabel: { [weak self] printer in self?.startTestLabel(on: printer, review: false) })

    static let holdForPrinterChoice: TimeInterval = 0.8

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Screenshots.runIfRequested(store: store) { return }
        About.startUpdates()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let lastRun = Lifecycle.lastRun()
        Log.notice(.app, "Peel Good Inc. \(version) started, \(store.printers.count) printers, default \(store.printer?.name ?? "none")")
        Lifecycle.launched(version: version, lastRun: lastRun)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.wantsLayer = true
        setIcon(filled: false)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        if let button = statusItem.button {
            let target = StatusDropView(frame: button.bounds)
            target.autoresizingMask = [.width, .height]
            target.delegate = self
            target.registerForDraggedTypes(Intake.pasteboardTypes)
            button.addSubview(target)
            button.window?.registerForDraggedTypes(Intake.pasteboardTypes)
            button.window?.delegate = self
            Log.info(.drop, "drop targets registered for \(Intake.pasteboardTypes.count) types")
        } else {
            Log.error(.drop, "status item has no button; drops won't work")
        }

        popover.behavior = .transient
        popover.delegate = self
        popover.animates = true

        History.prune(keepingDays: store.historyDays)
        Notifier.shared.setUp()
        ZebraSetup.scanAtLaunch(store: store)
        BrotherSetup.scanAtLaunch(store: store)
        PDFServices.repair()
        VirtualPrinterController.shared.onDocument = { [weak self] file, _ in self?.printOnDefault([file], trigger: .printDialog) }
        if store.virtualPrinter { VirtualPrinterController.shared.start() }
        Notifier.shared.onAction = { [weak self] files, print in
            self?.printOnDefault(files, trigger: .watchedFolder, override: print ? .print : .review)
        }
        FolderWatcher.shared.onFiles = { [weak self] files in self?.printOnDefault(files, trigger: .watchedFolder) }
        FolderWatcher.shared.start()
        Notifier.shared.onRemoteAction = { source, item, print in
            guard let id = UUID(uuidString: source) else { return }
            if print { RemoteController.shared.printNow(item, source: id) } else { self.settings.show(tab: "Remote") }
        }
        RemoteController.shared.start(store: store)
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        let api = AppLabelService(store: store)
        api.presenter = self
        APIController.shared.attach(api)

        if CommandLine.arguments.contains("-previewTestLabel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { self.startTestLabel(on: self.store.printer, review: true) } }
        }
        if let i = CommandLine.arguments.firstIndex(of: "-showSettings") {
            let tab = CommandLine.arguments.dropFirst(i + 1).first.flatMap { $0.hasPrefix("-") ? nil : $0 }
            settings.show(tab: tab)
        }
        if CommandLine.arguments.contains("-showLogs") { LogWindow.show() }

    }

    func applicationWillTerminate(_ notification: Notification) {
        RuleEngine.shared.save()
        Lifecycle.quitting()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Log.info(.intake, "asked to open \(urls.map(\.lastPathComponent).joined(separator: ", ")) from \(Set(urls.map { $0.deletingLastPathComponent().path }).sorted().joined(separator: ", "))")
        printOnDefault(urls.filter(Intake.isSupported), trigger: .openWith)
    }

    private lazy var menuBarIcon: NSImage? = Self.menuBarIcon(from: Bundle.main.url(forResource: "icon", withExtension: "svg").flatMap(NSImage.init(contentsOf:)))

    /// The menu bar icon: the brand art as a template image, 18 pt tall (the demo clips draw it too).
    static func menuBarIcon(from art: NSImage?) -> NSImage? {
        guard let art else {
            let symbol = NSImage(systemSymbolName: "printer", accessibilityDescription: "Peel Good Inc.")
            symbol?.isTemplate = true
            return symbol
        }
        let height: CGFloat = 18
        let size = NSSize(width: (height * art.size.width / art.size.height).rounded(), height: height)
        let icon = NSImage(size: size)
        for scale in [1, 2, 3] {
            let w = Int(size.width) * scale, h = Int(size.height) * scale
            guard let rgba = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rgba)
            art.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
            NSGraphicsContext.restoreGraphicsState()
            guard let data = rgba.bitmapData else { continue }
            let rowBytes = rgba.bytesPerRow
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * rowBytes + x * 4
                    let a = Double(data[i + 3]) / 255
                    guard a > 0 else { continue }
                    let lum = (0.299 * Double(data[i]) + 0.587 * Double(data[i + 1]) + 0.114 * Double(data[i + 2])) / 255 / a
                    let ink = max(0, min(1, (0.82 - lum) / 0.12)) * a
                    data[i] = 0; data[i + 1] = 0; data[i + 2] = 0
                    data[i + 3] = UInt8((ink * 255).rounded())
                }
            }
            rgba.size = size
            icon.addRepresentation(rgba)
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "Peel Good Inc."
        return icon
    }

    private func setIcon(filled: Bool) {
        statusItem.button?.image = menuBarIcon
        statusItem.button?.alphaValue = filled ? 0.75 : 1
    }

    private func bounceIcon() {
        guard let layer = statusItem.button?.layer else { return }
        let bounce = CAKeyframeAnimation(keyPath: "transform.translation.y")
        bounce.values = [0, 3, -1, 0]
        bounce.duration = 0.35
        layer.add(bounce, forKey: "bounce")
    }

    private func shake() {
        guard let layer = statusItem.button?.layer else { return }
        let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shake.values = [0, -4, 4, -3, 3, 0]
        shake.duration = 0.3
        layer.add(shake, forKey: "shake")
    }

    private static func operation(for sender: NSDraggingInfo) -> NSDragOperation {
        let mask = sender.draggingSourceOperationMask
        return [NSDragOperation.copy, .generic, .link, .move].first { mask.contains($0) } ?? []
    }

    private static func describe(_ sender: NSDraggingInfo) -> String {
        let types = sender.draggingPasteboard.types?.map(\.rawValue).joined(separator: ", ") ?? "none"
        let items = sender.draggingPasteboard.pasteboardItems?.count ?? 0
        return "\(items) item(s), source ops 0x\(String(sender.draggingSourceOperationMask.rawValue, radix: 16)), seq \(sender.draggingSequenceNumber): \(types)"
    }

    private var lastUpdateOperation: NSDragOperation?

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard Intake.canRead(sender.draggingPasteboard) else {
            Log.warning(.drop, "drag entered, nothing printable: \(Self.describe(sender))")
            shake()
            return []
        }
        let operation = Self.operation(for: sender)
        guard !operation.isEmpty else {
            Log.warning(.drop, "drag entered, source allows no operation we accept: \(Self.describe(sender))")
            shake()
            return []
        }
        if dragEnteredAt == nil, Date().timeIntervalSince(lastBounce) > 0.6 {
            Log.info(.drop, "drag entered (op 0x\(String(operation.rawValue, radix: 16))): \(Self.describe(sender))")
            bounceIcon()
            lastBounce = Date()
        } else {
            Log.debug(.drop, "drag entered again (op 0x\(String(operation.rawValue, radix: 16)))")
        }
        lastUpdateOperation = operation
        setIcon(filled: true)
        dragEnteredAt = dragEnteredAt ?? Date()
        if NSEvent.modifierFlags.contains(.command) { showDropZones() }
        return operation
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = Intake.canRead(sender.draggingPasteboard) ? Self.operation(for: sender) : []
        if operation != lastUpdateOperation {
            if operation.isEmpty {
                Log.warning(.drop, "drag updated, refusing: \(Self.describe(sender))")
            } else {
                Log.debug(.drop, "drag updated, accepting (op 0x\(String(operation.rawValue, radix: 16)))")
            }
            lastUpdateOperation = operation
        }
        guard !operation.isEmpty else { return [] }
        let enteredAt = dragEnteredAt ?? Date()
        dragEnteredAt = enteredAt
        if NSEvent.modifierFlags.contains(.command) || Date().timeIntervalSince(enteredAt) >= Self.holdForPrinterChoice {
            showDropZones()
        }
        return operation
    }

    func draggingExited(_ sender: NSDraggingInfo?) {
        Log.debug(.drop, "drag exited\(dragEnteredAt == nil ? " (not hovering)" : "")")
        dragEnteredAt = nil
        lastUpdateOperation = nil
        setIcon(filled: false)
    }

    func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        Log.debug(.drop, "prepare for drop: \(Self.describe(sender))")
        return true
    }

    func draggingEnded(_ sender: NSDraggingInfo) {
        Log.debug(.drop, "drag ended")
        dragEnteredAt = nil
        lastUpdateOperation = nil
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dragEnteredAt = nil
        lastUpdateOperation = nil
        setIcon(filled: false)
        let review = NSEvent.modifierFlags.contains(.option)
        Log.info(.drop, "dropped\(review ? " with ⌥" : ""): \(Self.describe(sender))")
        Task {
            let files = await Intake.files(from: sender.draggingPasteboard, name: "Dropped")
            Log.info(.drop, "drop gave \(files.count) file(s): \(files.map(\.lastPathComponent).joined(separator: ", "))")
            if files.isEmpty { shake() } else { printOnDefault(files, review: review) }
        }
        return true
    }

    private func showDropZones() {
        store.refresh()
        let printers = store.eligiblePrinters
        guard printers.count > 1, job == nil, !popover.isShown else { return }
        let view = DropZonesView(printers: printers, current: store.printer?.name, sizeFor: { [store] in store.size(for: $0) }) { [weak self] files, printer in
            self?.printOnDefault(files, forcedPrinter: printer)
        }
        show(NSHostingController(rootView: view))
        dropZoneWatch?.invalidate()
        dropZoneWatch = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                if NSEvent.pressedMouseButtons == 0 {
                    timer.invalidate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        if self.job == nil { self.popover.performClose(nil) }
                    }
                }
            }
        }
    }

    private func printOnDefault(_ files: [URL], review: Bool = false, trigger: RuleTrigger = .drop, forcedPrinter: PrinterInfo? = nil,
                                override: RuleAction? = nil) {
        guard let first = files.first else { return }
        store.refresh()
        Task {
            let plan: JobPlan
            do {
                guard let p = try await JobFlow.plan(files, trigger: trigger, store: store, engine: .shared, forcedPrinter: forcedPrinter,
                                                     review: review, action: override) else {
                    throw NSError(domain: "PeelGood", code: 1, userInfo: [NSLocalizedDescriptionKey: "No label printer found"])
                }
                plan = p
            } catch {
                Log.error(.rules, "\(first.lastPathComponent) didn't print: \(error)")
                // Nobody may be at the Mac for a watched folder: the file waits behind a notification with Print.
                if trigger == .watchedFolder, let error = error as? PrinterUnavailable {
                    Notifier.shared.ask(files, detail: error.description)
                } else {
                    await ModalAlert.show(error)
                }
                return
            }
            // A watched file set that can't be one job: each file on its own, by its own rule, as if it had come alone.
            if trigger == .watchedFolder, files.count > 1, plan.fileSet == nil {
                files.forEach { printOnDefault([$0], review: review, trigger: trigger, forcedPrinter: forcedPrinter, override: override) }
                return
            }
            if plan.action == .ask {
                Notifier.shared.ask(files, detail: "Print on \(plan.printer.displayName) at \(plan.options.size.display)?")
                return
            }
            present(JobFlow.makeJob(plan, store: store))
        }
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        job?.awaitsAnswer != true
    }

    func present(_ job: PrintJob) {
        dropZoneWatch?.invalidate()
        if let current = self.job, current.phase != .done {
            if case .failed = current.phase {
                Log.warning(.job, "replacing a failed job (\(current.files.map(\.lastPathComponent).joined(separator: ", ")))")
            } else {
                Log.info(.job, "queued \(job.files.map(\.lastPathComponent).joined(separator: ", ")) behind the job on screen")
                waiting.append(job)
                return
            }
        }
        Sounds.play(Sounds.dropped, if: store.playSounds)
        job.onFinish = { [weak self, weak job] in
            guard let self, self.job === job else { return }
            self.job = nil
            if !self.waiting.isEmpty {
                self.present(self.waiting.removeFirst())
            } else {
                self.popover.performClose(nil)
            }
        }
        self.job = job
        Log.info(.job, "start: \(job.files.map(\.lastPathComponent).joined(separator: ", ")) on \(job.printer.name) at \(job.options.size), \(job.reviewFirst ? "review first" : "countdown \(job.countdownSeconds)s")")
        let sizes = SizeCatalog.entries(for: job.printer).filter(\.isSupported).map(\.size)
        show(NSHostingController(rootView: JobView(job: job, sizes: sizes)))
        NSApp.activate()
        job.start()
    }

    private func show(_ controller: NSViewController) {
        guard let button = statusItem.button else { return }
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        if !popover.isShown { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }

    private func afterMenuCloses(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
    }

    @objc func printAsLabel(_ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        Task {
            let files = await Intake.files(from: pboard, name: "Service")
            Log.info(.intake, "service gave \(files.count) file(s)")
            if files.isEmpty { shake() } else { printOnDefault(files, trigger: .openWith) }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        store.refresh()
        menu.removeAllItems()
        let current = store.printer

        for p in store.eligiblePrinters {
            let state = p.problem != nil || p.state == .stopped ? " (\(p.statusText.lowercased()))" : ""
            let item = item("\(p.displayName)\(state)", #selector(choosePrinter(_:)), "")
            item.representedObject = p.name
            item.state = p.name == current?.name ? .on : .off
            item.image = NSImage(systemSymbolName: p.isLabelPrinter ? "printer.dotmatrix" : "photo", accessibilityDescription: nil)
            item.subtitle = store.size(for: p).display
            menu.addItem(item)
        }

        if let current {
            let sizes = NSMenu()
            let supported = SizeCatalog.entries(for: current).filter(\.isSupported).map(\.size)
            for (s, title) in zip(supported, SizeMenu.titles(supported, fontSize: NSFont.menuFont(ofSize: 0).pointSize)) {
                let item = SizeMenu.item(s, title, action: #selector(chooseSize(_:)))
                item.target = self
                item.state = s == store.size(for: current) ? .on : .off
                sizes.addItem(item)
            }
            let size = item("Label Size", #selector(noop), "")
            size.submenu = sizes
            menu.addItem(size)
        }

        menu.addItem(.separator())
        let clipboard = item("Print Clipboard", #selector(printClipboard), "", symbol: "doc.on.clipboard")
        clipboard.isEnabled = Intake.canRead(.general)
        menu.addItem(clipboard)
        menu.addItem(item("Print File…", #selector(openFile), "o", symbol: "folder"))
        let reprint = item("Reprint Last Label", #selector(reprintLast), "r", symbol: "arrow.clockwise")
        reprint.isEnabled = store.lastPrint != nil
        menu.addItem(reprint)
        addRemoteItems(to: menu)
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(showSettings), ",", symbol: "gearshape"))
        let logs = item("Logs…", #selector(showLogs), ",", symbol: "list.bullet.rectangle")
        logs.keyEquivalentModifierMask = [.command, .option]
        logs.isAlternate = true
        menu.addItem(logs)
        menu.addItem(item("Check for Updates…", #selector(checkForUpdates), "", symbol: "arrow.triangle.2.circlepath"))
        menu.addItem(item("Quit Peel Good Inc.", #selector(NSApplication.terminate(_:)), "q", target: NSApp, symbol: "power"))
    }

    private func item(_ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil, symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target ?? self
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    @objc private func noop() {}

    @objc private func checkForUpdates() { About.checkForUpdates() }

    @objc private func choosePrinter(_ sender: NSMenuItem) {
        store.printer = store.eligiblePrinters.first { $0.name == sender.representedObject as? String }
    }

    @objc private func chooseSize(_ sender: NSMenuItem) {
        guard let p = store.printer, let s = sender.representedObject as? LabelSize else { return }
        store.setSize(s, for: p)
    }

    @objc private func printClipboard() {
        afterMenuCloses {
            Task {
                let files = await Intake.files(from: .general, name: "Clipboard")
                if files.isEmpty { self.shake() } else { self.printOnDefault(files, trigger: .clipboard) }
            }
        }
    }

    @objc private func openFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = Intake.fileTypes
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        afterMenuCloses { self.printOnDefault(urls, trigger: .openWith) }
    }

    @objc private func reprintLast() {
        let review = NSEvent.modifierFlags.contains(.option)
        do {
            guard let plan = try JobFlow.reprintPlan(store: store, review: review) else { return }
            afterMenuCloses { self.present(JobFlow.makeJob(plan, store: self.store)) }
        } catch {
            Log.error(.job, "couldn't reprint the last label: \(error)")
            Task { await ModalAlert.show(error) }
        }
    }

    @objc private func showLogs() {
        afterMenuCloses { LogWindow.show() }
    }

    private func addRemoteItems(to menu: NSMenu) {
        let remote = RemoteController.shared
        guard !remote.sources.isEmpty else { return }
        menu.addItem(.separator())
        let waiting = remote.waitingCount
        if waiting > 0 { menu.addItem(item("\(waiting) Remote Label\(waiting == 1 ? "" : "s") Waiting…", #selector(showRemote), "", symbol: "tray.and.arrow.down")) }
        let paused = remote.sources.allSatisfy(\.isPaused)
        menu.addItem(item(paused ? "Resume Remote Sources" : "Pause Remote Sources", #selector(toggleRemote), "", symbol: paused ? "play" : "pause"))
    }

    @objc private func showRemote() {
        afterMenuCloses { self.settings.show(tab: "Remote") }
    }

    @objc private func toggleRemote() {
        let remote = RemoteController.shared
        remote.setAllPaused(!remote.sources.allSatisfy(\.isPaused))
    }

    @objc private func showSettings() {
        afterMenuCloses { self.settings.show() }
    }

    func startTestLabel(on printer: PrinterInfo?, review: Bool) {
        guard let printer, let plan = JobFlow.testLabelPlan(printer: printer, store: store, review: review) else { return }
        present(JobFlow.makeJob(plan, store: store))
    }
}

final class StatusDropView: NSView {
    weak var delegate: NSDraggingDestination?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { delegate?.draggingEntered?(sender) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { delegate?.draggingUpdated?(sender) ?? [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { delegate?.draggingExited?(sender) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { delegate?.prepareForDragOperation?(sender) ?? true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { delegate?.performDragOperation?(sender) ?? false }
    override func draggingEnded(_ sender: NSDraggingInfo) { delegate?.draggingEnded?(sender) }
}
