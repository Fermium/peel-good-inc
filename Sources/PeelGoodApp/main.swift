import AppKit
import PeelGoodCore
import PeelGoodShared

MainActor.assumeIsolated {
    // Demo clips render offscreen and leave the app's settings and data alone (scripts/render-demo.sh).
    if let dir = DemoClips.outputDirectory() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { await DemoClips.run(into: dir); exit(0) }
        app.run()
        return
    }
    let copiedDefaults = DefaultsMigration.migrateAppDefaults()   // before anything reads settings
    AppPaths.migrate()   // before anything reads or writes the data folders
    if let copiedDefaults { Log.notice(.app, copiedDefaults) }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
