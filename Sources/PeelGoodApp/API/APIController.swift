import AppKit
import Combine
import FermiumAPI
import FermiumCore
import PeelGoodShared

@MainActor
final class APIController: ObservableObject {
    static let shared = APIController()

    enum Status: Equatable {
        case off, starting
        case running(port: Int)
        case failed(String)
    }

    private enum Key {
        static let http = "apiHTTPEnabled", mcp = "apiMCPEnabled", port = "apiPort"
        static let mcpLocalFiles = "apiMCPLocalFiles", mcpSettingsGrant = "apiMCPSettingsGrant", mcpSettingsUntil = "apiMCPSettingsUntil"
        static let mcpSettingsEnded = "apiMCPSettingsEnded"
        static let legacySettings = "apiMCPSettings", legacyAutoOff = "apiMCPSettingsAutoOff"
    }

    static let settingsGrant: TimeInterval = 45 * 60

    @Published private(set) var status: Status = .off
    @Published private(set) var token: String
    private(set) var service: LabelService?

    private let defaults = UserDefaults.standard
    private var server: APIServer?
    private var serverPort = 0
    private var serverID = UUID()
    private var applying: Task<Void, Never>?

    var httpEnabled: Bool {
        get { defaults.bool(forKey: Key.http) }
        set { objectWillChange.send(); defaults.set(newValue, forKey: Key.http); flush(); Log.notice(.api, "HTTP API \(newValue ? "on" : "off")"); apply() }
    }

    var mcpEnabled: Bool {
        get { defaults.bool(forKey: Key.mcp) }
        set { objectWillChange.send(); defaults.set(newValue, forKey: Key.mcp); flush(); Log.notice(.api, "MCP server \(newValue ? "on" : "off")"); apply() }
    }

    var mcpCanUseLocalFiles: Bool {
        get { defaults.bool(forKey: Key.mcpLocalFiles) }
        set { objectWillChange.send(); defaults.set(newValue, forKey: Key.mcpLocalFiles); flush(); Log.notice(.api, "MCP local files \(newValue ? "allowed" : "not allowed")") }
    }

    nonisolated static var mcpCanUseLocalFilesNow: Bool { UserDefaults.standard.bool(forKey: Key.mcpLocalFiles) }

    enum SettingsGrant: String, CaseIterable {
        case off, timed, always

        var title: String {
            switch self {
            case .off: "Off"
            case .timed: "For 45 Minutes"
            case .always: "Always"
            }
        }
    }

    var mcpSettingsGrant: SettingsGrant {
        get {
            let grant = SettingsGrant(rawValue: defaults.string(forKey: Key.mcpSettingsGrant) ?? "") ?? .off
            if grant == .timed, let until = mcpSettingsUntil, until <= Date() { return .off }
            return grant
        }
        set {
            objectWillChange.send()
            defaults.set(newValue.rawValue, forKey: Key.mcpSettingsGrant)
            mcpSettingsUntil = newValue == .timed ? Date().addingTimeInterval(Self.settingsGrant) : nil
            defaults.removeObject(forKey: Key.mcpSettingsEnded)
            flush()
            Log.notice(.api, "MCP settings changes: \(newValue.title.lowercased())" + (mcpSettingsUntil.map { ", until \($0.formatted(date: .omitted, time: .shortened))" } ?? ""))
            scheduleSettingsExpiry()
        }
    }

    var mcpCanChangeSettings: Bool {
        get { mcpSettingsGrant != .off }
        set {
            if !newValue { mcpSettingsGrant = .off } else if mcpSettingsGrant == .off { mcpSettingsGrant = .timed }
        }
    }

    private(set) var mcpSettingsUntil: Date? {
        get { defaults.object(forKey: Key.mcpSettingsUntil) as? Date }
        set { defaults.set(newValue, forKey: Key.mcpSettingsUntil) }
    }

    var mcpSettingsEnded: Date? { defaults.object(forKey: Key.mcpSettingsEnded) as? Date }

    private func flush() { defaults.synchronize() }

    private var settingsExpiry: Task<Void, Never>?

    private func scheduleSettingsExpiry() {
        settingsExpiry?.cancel()
        guard defaults.string(forKey: Key.mcpSettingsGrant) == SettingsGrant.timed.rawValue else { return }
        guard let until = mcpSettingsUntil else {
            mcpSettingsUntil = Date().addingTimeInterval(Self.settingsGrant)
            return scheduleSettingsExpiry()
        }
        settingsExpiry = Task { [weak self] in
            let wait = until.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, let self else { return }
            self.objectWillChange.send()
            self.defaults.set(SettingsGrant.off.rawValue, forKey: Key.mcpSettingsGrant)
            self.defaults.set(until, forKey: Key.mcpSettingsEnded)
            self.mcpSettingsUntil = nil
            self.flush()
            Log.notice(.api, "MCP settings changes turned off after 45 minutes")
        }
    }

    func migrateSettingsGrant() {
        guard defaults.object(forKey: Key.mcpSettingsGrant) == nil,
              defaults.object(forKey: Key.legacySettings) != nil || defaults.object(forKey: Key.legacyAutoOff) != nil else { return }
        let on = defaults.bool(forKey: Key.legacySettings)
        let autoOff = defaults.object(forKey: Key.legacyAutoOff) as? Bool ?? true
        let grant: SettingsGrant = !on ? .off : autoOff ? .timed : .always
        defaults.set(grant.rawValue, forKey: Key.mcpSettingsGrant)
        if grant != .timed { mcpSettingsUntil = nil }
        defaults.removeObject(forKey: Key.legacySettings)
        defaults.removeObject(forKey: Key.legacyAutoOff)
        Log.notice(.api, "MCP settings permission moved to the pop-up: \(grant.title)")
    }

    private(set) var configurator: AppConfigurator?

    var port: Int {
        get {
            let saved = defaults.integer(forKey: Key.port)
            return Self.validPorts.contains(saved) ? saved : APISettings.defaultPort
        }
        set {
            guard Self.validPorts.contains(newValue), newValue != port else { return }
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.port)
            Log.notice(.api, "port set to \(newValue)")
            apply()
        }
    }

    static let validPorts = 1024...65535

    var activePort: Int {
        if case .running(let p) = status { return p }
        return port
    }

    var isRunning: Bool { if case .running = status { true } else { false } }

    private init() {
        token = APISettings.loadOrCreateToken()
        defer { migrateSettingsGrant(); scheduleSettingsExpiry() }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            APISettings.removeServerInfo()
        }
    }

    func attach(_ service: LabelService, configurator custom: AppConfigurator? = nil) {
        let args = ProcessInfo.processInfo.arguments
        let dev = args.contains("-apiMock") || args.contains("-apiDryRun")
        if args.contains("-apiMock") {
            Log.notice(.api, "using the mock label service (-apiMock)")
            self.service = MockLabelService()
        } else {
            if args.contains("-apiDryRun"), let app = service as? AppLabelService {
                Log.notice(.api, "dry run: jobs won't reach a printer (-apiDryRun)")
                app.sender = PrintJob.dryRunSender
            }
            self.service = service
        }
        JobBoardSlot.set(self.service!.board)
        let store = (service as? AppLabelService)?.store ?? Store()
        configurator = custom ?? (dev ? AppConfigurator(store: store, rules: RuleEngine(fileURL: nil), folders: .inMemory())
                           : AppConfigurator(store: store, rules: .shared, folders: .live))
        (self.service as? AppLabelService)?.rules = configurator!.rules
        apply()
    }

    func regenerateToken() {
        token = server?.rotateToken() ?? APISettings.regenerateToken()
    }

    func apply() {
        let previous = applying
        applying = Task {
            await previous?.value
            await reconcile()
        }
    }

    private func reconcile() async {
        let http = httpEnabled, mcp = mcpEnabled, token = token
        let wanted = service != nil && (http || mcp)
        server?.state.update { $0.http = http; $0.mcp = mcp; $0.token = token }

        if let running = server, !wanted || serverPort != port {
            server = nil
            serverID = UUID()
            await running.stop()
            Log.notice(.api, "server stopped")
            APISettings.removeServerInfo()
            status = .off
        }
        if wanted && server == nil {
            await start()
        } else if wanted, case .running(let p) = status {
            APISettings.writeServerInfo(port: p, http: http, mcp: mcp)
        }
        if !wanted { status = .off }
    }

    private func start() async {
        let port = port
        status = .starting
        PeelGoodServer.configureLogging()
        let id = UUID()
        serverID = id
        let handler = PeelGoodHandler(board: { JobBoardSlot.board })
        let server = APIServer(configuration: PeelGoodServer.configuration(port: port, tokenStore: TokenStore(url: PeelGoodShared.AppPaths.token)),
                               handler: handler, onExit: { error in
            Task { @MainActor in APIController.shared.serverExited(id: id, port: port, error: error) }
        })
        handler.attach(server.state)
        server.state.update { [http = httpEnabled, mcp = mcpEnabled, token] in $0.http = http; $0.mcp = mcp; $0.token = token }
        self.server = server
        serverPort = port
        do {
            let bound = try await server.start()
            guard serverID == id else { return }
            status = .running(port: bound)
            APISettings.writeServerInfo(port: bound, http: httpEnabled, mcp: mcpEnabled)
            Log.notice(.api, "server running on 127.0.0.1:\(bound) (HTTP API \(httpEnabled ? "on" : "off"), MCP \(mcpEnabled ? "on" : "off"))")
        } catch {
            guard serverID == id else { return }
            fail(port: port, error: error)
        }
    }

    private func serverExited(id: UUID, port: Int, error: Error?) {
        guard serverID == id, case .running = status else { return }
        fail(port: port, error: error)
    }

    private func fail(port: Int, error: Error?) {
        server = nil
        serverID = UUID()
        APISettings.removeServerInfo()
        let message = error.map(Self.describe) ?? "Server stopped"
        Log.error(.api, "server on port \(port) stopped: \(message)")
        status = .failed(message)
    }

    private static func describe(_ error: Error) -> String {
        let text = "\(error)"
        if text.contains("Address already in use") || text.contains("errno: 48") { return "Port is already in use" }
        return text
    }
}
