import AppKit
import CoreServices
import CryptoKit
import SwiftUI
import UserNotifications
import LabelKit
import PeelGoodCore

/// Watches folders (not their subfolders) for new printable files and hands each one over once:
/// after it has finished downloading, and never the same contents twice.
@MainActor
final class FolderWatcher: ObservableObject {
    static let shared = FolderWatcher()

    @Published var folders: [URL] {
        didSet {
            settings.watchedFolders = folders
            restart()
        }
    }

    /// One file, or the files of one file set.
    var onFiles: ([URL]) -> Void {
        get { collector.onFiles }
        set { collector.onFiles = newValue }
    }
    private lazy var collector = FileSetCollector(sets: { RuleEngine.shared.fileSets }) { [weak self] in
        (self?.pending ?? []).map { URL(fileURLWithPath: $0) }
    }

    private var stream: FSEventStreamRef?
    private var pending = Set<String>()
    private var seen: [String]
    private static let partial: Set<String> = ["crdownload", "download", "part", "partial", "tmp"]

    private let settings = AppSettings.userDefaults(.standard)

    private init() {
        folders = settings.watchedFolders
        seen = settings.watchedSeen
    }

    func start() {
        restart()
        // After an update macOS may ask again whether the app can read these folders. Ask now, while someone is
        // likely at the Mac, rather than when a file lands (issue #10).
        for folder in folders {
            Task {
                if case .failed(let code) = await FileAccess.probe(folder) {
                    Log.warning(.files, "can't read \(folder.lastPathComponent): \(String(cString: strerror(code)))")
                }
            }
        }
    }

    /// How long a new file waits for macOS to let the app read its folder before it's skipped.
    nonisolated(unsafe) static var accessLimit: TimeInterval = 600
    nonisolated(unsafe) static var hashLimit: TimeInterval = 60

    /// Waits, without holding a thread, until the file can be opened. macOS holds `open()` while it asks whether the
    /// app may read the folder; that used to park a Swift concurrency thread per file, for good (issue #10).
    private func waitForAccess(_ url: URL) async -> Bool {
        let folder = url.deletingLastPathComponent().lastPathComponent
        let started = Date()
        var told = false
        while true {
            switch await FileAccess.probe(url) {
            case .readable:
                if told { Log.info(.files, "\(url.lastPathComponent): \(folder) can be read now") }
                return true
            case .failed(let code):
                Log.error(.files, "\(url.lastPathComponent): can't read it: \(String(cString: strerror(code)))")
                if code == EPERM || code == EACCES {
                    Notifier.shared.tell(title: "Peel Good Inc. can't read \(folder)",
                                         body: "Turn on Peel Good Inc. in System Settings › Privacy & Security › Files and Folders, then add \(url.lastPathComponent) again")
                }
                return false
            case .waiting:
                if !told {
                    told = true
                    Log.warning(.files, "\(url.lastPathComponent): waiting for macOS to let Peel Good Inc. read \(folder)")
                    Notifier.shared.tell(title: "Peel Good Inc. needs to read \(folder)",
                                         body: "macOS is asking whether Peel Good Inc. may read files in \(folder)\nClick Allow, and \(url.lastPathComponent) waits up to \(Int(Self.accessLimit / 60)) minutes")
                }
                if Date().timeIntervalSince(started) > Self.accessLimit {
                    Log.error(.files, "\(url.lastPathComponent): \(folder) still can't be read after \(Int(Self.accessLimit)) s; skipped")
                    Notifier.shared.tell(title: "\(url.lastPathComponent) wasn't printed",
                                         body: "Peel Good Inc. still can't read \(folder)\nAllow it in System Settings › Privacy & Security › Files and Folders, then drop the file on the menu bar icon")
                    return false
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func restart() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        guard !folders.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
            let flagList = Array(UnsafeBufferPointer(start: flags, count: count))
            MainActor.assumeIsolated { watcher.handle(list, flagList) }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(nil, callback, &context, folders.map(\.path) as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags)
        guard let stream else {
            Log.error(.files, "couldn't watch \(folders.map(\.path).joined(separator: ", "))")
            return
        }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        Log.info(.files, "watching \(folders.map(\.lastPathComponent).joined(separator: ", "))")
    }

    private func handle(_ paths: [String], _ flags: [FSEventStreamEventFlags]) {
        let watched = Set(folders.map { $0.standardizedFileURL.path })
        for (path, flag) in zip(paths, flags) {
            let isFile = flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile) != 0
            let arrived = flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed) != 0
            let url = URL(fileURLWithPath: path)
            guard isFile, arrived, watched.contains(url.deletingLastPathComponent().standardizedFileURL.path),
                  !url.lastPathComponent.hasPrefix("."), !Self.partial.contains(url.pathExtension.lowercased()),
                  Intake.isSupported(url), FileManager.default.fileExists(atPath: path), !pending.contains(path) else { continue }
            pending.insert(path)
            Task { await settle(url) }
        }
    }

    /// Waits until the size stops changing, then hands the file over unless it's been seen.
    private func settle(_ url: URL) async {
        defer { pending.remove(url.path) }
        var last = -1
        for _ in 0..<90 {
            try? await Task.sleep(for: .milliseconds(700))
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return }
            if size > 0 && size == last { break }
            last = size
        }
        guard await waitForAccess(url) else { return }
        let hashing = Self.hashLimit
        guard let hash = await Bounded.run(on: FileAccess.queue, limit: hashing, { Self.sha256(url) }, fallback: {
            Log.error(.files, "\(url.lastPathComponent): reading it took over \(Int(hashing)) s; skipped")
            return nil
        }) else { return }
        guard !seen.contains(hash) else {
            Log.info(.files, "\(url.lastPathComponent) arrived again, already handled")
            return
        }
        seen.append(hash)
        if seen.count > 500 { seen.removeFirst(seen.count - 500) }
        settings.watchedSeen = seen
        Log.info(.files, "new file in \(url.deletingLastPathComponent().lastPathComponent): \(url.lastPathComponent)")
        collector.add(url)
    }
}

/// Holds the files of a file set until they're all there, so they print as one job. Any other file goes straight on.
@MainActor
final class FileSetCollector {
    var onFiles: ([URL]) -> Void = { _ in }
    /// Replaces the set's own wait, in tests.
    var wait: Duration?
    private let sets: () -> [FileSet]
    /// Files that are there but still being written.
    private let arriving: () -> [URL]
    private var held: [Key: [URL]] = [:]
    private var timers: [Key: Task<Void, Never>] = [:]

    private struct Key: Hashable { var folder, set, shared: String }

    init(sets: @escaping () -> [FileSet], arriving: @escaping () -> [URL]) { (self.sets, self.arriving) = (sets, arriving) }

    private func place(_ url: URL) -> (key: Key, set: FileSet)? {
        for set in sets() {
            if let m = set.member(url) {
                return (Key(folder: url.deletingLastPathComponent().path, set: set.name, shared: m.shared.lowercased()), set)
            }
        }
        return nil
    }

    func add(_ url: URL) {
        guard let (key, set) = place(url) else { return onFiles([url]) }
        held[key, default: []].append(url)
        timers[key]?.cancel()
        if Set(held[key]!.compactMap { set.member($0)?.part }).count == set.order.count { return release(key) }
        let pause = wait ?? .seconds(set.waitUsed)
        Log.info(.files, "\(url.lastPathComponent): waiting up to \(pause) for the rest of \"\(set.name)\"")
        timers[key] = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: pause)
                if Task.isCancelled { return }
            } while self?.arriving().contains { self?.place($0)?.key == key } == true
            self?.release(key)
        }
    }

    private func release(_ key: Key) {
        timers[key] = nil
        let files = held.removeValue(forKey: key) ?? []
        if FileSetPages.find(files, in: sets()) != nil { onFiles(files) } else { files.forEach { onFiles([$0]) } }
    }
}

extension FolderWatcher {
    /// SHA-256 of a file, read in 1 MB chunks.
    nonisolated static func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// "Label ready" notifications with Print and Preview buttons, for files that arrive on their own.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    var onAction: ([URL], _ print: Bool) -> Void = { _, _ in }
    /// A notification for a remote label: its source and item, and whether Print was pressed.
    var onRemoteAction: (_ source: String, _ item: String, _ print: Bool) -> Void = { _, _, _ in }

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let print = UNNotificationAction(identifier: "print", title: "Print", options: [])
        let preview = UNNotificationAction(identifier: "preview", title: "Preview", options: [.foreground])
        let settings = UNNotificationAction(identifier: "settings", title: "Open Settings", options: [.foreground])
        center.setNotificationCategories([UNNotificationCategory(identifier: "label", actions: [print, preview], intentIdentifiers: []),
                                          UNNotificationCategory(identifier: "remote", actions: [print, settings], intentIdentifiers: [])])
    }

    func ask(_ files: [URL], detail: String) {
        guard let first = files.first else { return }
        let title = first.lastPathComponent + (files.count > 1 ? " and \(files.count - 1) more" : "")
        post(title: title, body: detail, category: "label", id: first.path, info: ["paths": files.map(\.path)], file: title)
    }

    /// Asks about a remote label. Settings › Remote lists it too, in case notifications are off.
    func askRemote(name: String, detail: String, source: String, item: String) {
        post(title: name, body: detail, category: "remote", id: "\(source)#\(item)", info: ["remoteSource": source, "remoteItem": item], file: name)
    }

    /// Says something went wrong and needs a look, with no buttons.
    func tell(title: String, body: String) {
        post(title: title, body: body, category: "", id: title, info: [:], file: title)
    }

    private func post(title: String, body: String, category: String, id: String, info: [String: Any], file: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error { Log.error(.files, "notifications: \(error.localizedDescription)") }
            guard granted else {
                Log.warning(.files, "notifications are off; open Peel Good Inc. to print \(file)")
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = category
            content.userInfo = info
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let print = response.actionIdentifier == "print"
        let info = response.notification.request.content.userInfo
        if let source = info["remoteSource"] as? String, let item = info["remoteItem"] as? String {
            await MainActor.run { onRemoteAction(source, item, print) }
            return
        }
        // "path" is from a notification posted by 0.9.3 or earlier.
        guard let paths = info["paths"] as? [String] ?? (info["path"] as? String).map({ [$0] }) else { return }
        await MainActor.run { onAction(paths.map { URL(fileURLWithPath: $0) }, print) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

/// Rules > Watched Folders: the folders, + and −, and what new files do when no rule says otherwise.
struct WatchedFoldersSection: View {
    enum Folders {
        /// `FolderWatcher.shared`, saved and watched.
        case live
        /// A fixed list kept in memory (screenshots, previews).
        case preview([URL])
    }

    let folders: Folders
    let store: Store?
    @ObservedObject private var watcher = FolderWatcher.shared
    @State private var previewList: [URL] = []
    @State private var selection: URL?

    init(folders: Folders, store: Store?) {
        self.folders = folders
        self.store = store
    }

    private var list: [URL] {
        if case .live = folders { return watcher.folders }
        return previewList
    }

    private func set(_ urls: [URL]) {
        if case .live = folders { watcher.folders = urls } else { previewList = urls }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Watched Folders").font(.headline)
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(list, id: \.self) { folder in
                        HStack(spacing: 8) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path)).resizable().frame(width: 18, height: 18)
                            Text(folder.lastPathComponent)
                            Text((folder.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        .help(folder.path)
                        .tag(folder)
                    }
                    if list.isEmpty {
                        Text("No folders\nClick + to watch one")
                            .font(.callout).foregroundStyle(.secondary)
                            .selectionDisabled()
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .frame(height: 74)
                .onDeleteCommand(perform: removeSelected)
                Divider()
                HStack(spacing: 0) {
                    Button(action: add) { Image(systemName: "plus").frame(width: 24, height: 20) }
                        .help("Watch a folder").accessibilityLabel("Add Folder")
                    Divider().frame(height: 16)
                    Button(action: removeSelected) { Image(systemName: "minus").frame(width: 24, height: 20) }
                        .disabled(selection == nil)
                        .help("Stop watching the selected folder").accessibilityLabel("Remove Folder")
                    Spacer()
                    if let store { NewFilesPicker(store: store) }
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 6).padding(.vertical, 4)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
            Text("New files in these folders go through the rules\nAsk sends a notification with Print and Preview")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { if case .preview(let urls) = folders { previewList = urls } }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Watch"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url, !list.contains(url) else { return }
        set(list + [url])
    }

    private func removeSelected() {
        guard let selection else { return }
        set(list.filter { $0 != selection })
        self.selection = nil
    }
}

/// "New files: Ask / Print / Show preview", the default for watched folders.
private struct NewFilesPicker: View {
    @ObservedObject var store: Store

    var body: some View {
        Picker("New files", selection: Binding(get: { store.newFilesAction }, set: { store.newFilesAction = $0 })) {
            Text(RuleAction.ask.title).tag(RuleAction.ask)
            Text(RuleAction.print.title).tag(RuleAction.print)
            Text(RuleAction.review.title).tag(RuleAction.review)
        }
        .fixedSize()
        .font(.callout)
    }
}
