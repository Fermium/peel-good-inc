import CryptoKit
import Foundation
import XCTest

struct GoldenContext {
    var port: Int
    var token: String
    var version: String
}

struct GoldenRule {
    let name: String
    let summary: String
    let apply: (String, GoldenContext) -> String
}

enum GoldenFile {
    static let fixtures: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures", isDirectory: true)

    static var recording: Bool { ProcessInfo.processInfo.environment["GOLDEN_RECORD"] == "1" }

    private static let uuid = try! NSRegularExpression(pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")
    private static let date = try! NSRegularExpression(pattern: "\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?(Z|[+-]\\d{2}:?\\d{2})?")
    private static let retry = try! NSRegularExpression(pattern: "Try again in \\d+ seconds")

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    static func temporaryPaths() -> [String] {
        var paths = Set<String>()
        for base in [NSTemporaryDirectory(), FileManager.default.temporaryDirectory.path] {
            var p = base
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            paths.insert(p)
            if p.hasPrefix("/private") { paths.insert(String(p.dropFirst("/private".count))) } else { paths.insert("/private" + p) }
            paths.insert(URL(fileURLWithPath: p).resolvingSymlinksInPath().path)
        }
        return paths.sorted { $0.count > $1.count }
    }

    static let rules: [GoldenRule] = [
        GoldenRule(name: "token", summary: "the live bearer token becomes <token>") { text, ctx in
            ctx.token.isEmpty ? text : text.replacingOccurrences(of: ctx.token, with: "<token>")
        },
        GoldenRule(name: "temp-path", summary: "the temporary directory (with and without /private) becomes <tmp>") { text, _ in
            temporaryPaths().reduce(text) { $0.replacingOccurrences(of: $1, with: "<tmp>") }
        },
        GoldenRule(name: "port", summary: "the random loopback port becomes <port>") { text, ctx in
            let regex = try! NSRegularExpression(pattern: "(?<![0-9])\(ctx.port)(?![0-9])")
            return replace(regex, in: text, with: "<port>")
        },
        GoldenRule(name: "app-version", summary: "the version of the test host bundle, which follows the Xcode in use, becomes <version>") { text, ctx in
            let regex = try! NSRegularExpression(pattern: "(?<![0-9.])\(NSRegularExpression.escapedPattern(for: ctx.version))(?![0-9]|\\.[0-9])")
            return replace(regex, in: text, with: "<version>")
        },
        GoldenRule(name: "uuid", summary: "session ids, job ids and rule ids become <uuid>") { text, _ in
            replace(uuid, in: text, with: "<uuid>")
        },
        GoldenRule(name: "date", summary: "ISO 8601 timestamps become <date>") { text, _ in
            replace(date, in: text, with: "<date>")
        },
        GoldenRule(name: "retry-seconds", summary: "the wait in the rate limit message becomes <n>") { text, _ in
            replace(retry, in: text, with: "Try again in <n> seconds")
        },
    ]

    static func normalise(_ text: String, _ ctx: GoldenContext) -> String {
        rules.reduce(text) { $1.apply($0, ctx) }
    }

    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func check(_ name: String, _ actual: String, file: StaticString = #filePath, line: UInt = #line) {
        let url = fixtures.appendingPathComponent(name + ".golden")
        if recording {
            do {
                try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
                try Data(actual.utf8).write(to: url)
            } catch {
                XCTFail("could not record \(name): \(error)", file: file, line: line)
            }
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            XCTFail("missing golden \(name). Run with GOLDEN_RECORD=1 to create it.", file: file, line: line)
            return
        }
        let expected = String(decoding: data, as: UTF8.self)
        if expected != actual {
            XCTFail("golden \(name) differs\n" + diff(expected, actual), file: file, line: line)
        }
    }

    static func diff(_ expected: String, _ actual: String) -> String {
        let a = expected.components(separatedBy: "\n"), b = actual.components(separatedBy: "\n")
        var out: [String] = []
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : nil, y = i < b.count ? b[i] : nil
            if x == y { continue }
            if let x { out.append("  line \(i + 1) - \(x.prefix(300))") }
            if let y { out.append("  line \(i + 1) + \(y.prefix(300))") }
            if out.count >= 24 { out.append("  ..."); break }
        }
        return out.joined(separator: "\n")
    }
}
