import FermiumTesting
import Foundation
import Testing

@Suite struct CopyRulesTests {
    @Test func userFacingStringsFollowTheCopyRules() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PeelGoodApp", isDirectory: true)
        let list = root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("packaging/copy-frozen.txt")
        let frozen = try String(contentsOf: list, encoding: .utf8).split(separator: "\n").map { "/" + $0 }
        let walker = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var files: [URL] = []
        while let url = walker.nextObject() as? URL {
            if url.pathExtension == "swift", !frozen.contains(where: url.path.contains) { files.append(url) }
        }
        let markers = ["View", "Pane", "Window", "Menu", "Settings", "About"]
        let ui = files.filter { file in markers.contains { file.path.contains($0) } }
        let violations = CopyRules.check(sources: files, uiFiles: ui, allow: [
            "Peel Good Inc.", "Quit Peel Good Inc.", "Add a Peel Good Inc. printer", "Peel Good Inc. Logs",
            "Peel Good Inc. stops printing to it and forgets its settings here\\nThe printer isn't changed",
            "Peel Good Inc. prints to Zebras on USB and on your network directly, in ZPL",
            "is printed to Peel Good Inc.", "isn't printed to Peel Good Inc.",
        ])
        #expect(violations.isEmpty, "\(violations.map(\.description).joined(separator: "\n"))")
    }
}
