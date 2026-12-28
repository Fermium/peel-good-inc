import Foundation
import LabelKit

/// Files that belong together and print as one job, page by page in groups: "for each order, the note, then its
/// label, then its form" (#47). Saved next to the rules in rules.json. Everything in it is the user's:
/// Peel Good knows no shop or carrier.
public struct FileSet: Codable, Hashable, Sendable {
    /// What it's addressed by; two sets can't share one.
    public var name: String
    public var isEnabled = true
    /// Matches a file name. Its first group is what the files of one set share, its second says which file it is.
    public var files: String
    /// The second groups of `files`, in the order they print. A file that isn't listed isn't in the set.
    public var order: [String]
    /// Patterns for page text. Pages where the same key finds the same value print together. Earlier keys win.
    public var keys: [String]
    /// Seconds a watched folder holds a file for the rest of its set.
    public var wait: Double = FileSet.defaultWait

    public static let defaultWait = 3.0
    public static let fields = ["name", "isEnabled", "files", "order", "keys", "wait"]

    public init(name: String, isEnabled: Bool = true, files: String, order: [String], keys: [String], wait: Double = FileSet.defaultWait) {
        self.name = name
        self.isEnabled = isEnabled
        self.files = files
        self.order = order
        self.keys = keys
        self.wait = wait
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        files = try c.decode(String.self, forKey: .files)
        order = try c.decode([String].self, forKey: .order)
        keys = try c.decode([String].self, forKey: .keys)
        wait = try c.decodeIfPresent(Double.self, forKey: .wait) ?? Self.defaultWait
    }

    /// The wait as used, whatever a hand-edited file says.
    public var waitUsed: Double { min(max(wait, Limits.fileSetWait.lowerBound), Limits.fileSetWait.upperBound) }

    public func isNamed(_ other: String) -> Bool {
        name.caseInsensitiveCompare(other.trimmingCharacters(in: .whitespaces)) == .orderedSame
    }

    // MARK: Checking

    /// Throws when the set can't work, saying what to change. Run before a set is saved or tried.
    public func check() throws {
        func fail(_ message: String) -> OptionError { OptionError(code: "invalid_file_set", message: message) }
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw fail("A file set needs a name") }
        func groups(_ pattern: String, _ what: String) throws -> Int {
            guard !pattern.isEmpty, let r = try? NSRegularExpression(pattern: pattern) else { throw fail("\(what) isn't a valid pattern: \(pattern)") }
            return r.numberOfCaptureGroups
        }
        guard try groups(files, "files") >= 2 else {
            throw fail("files needs two groups in ( ): what the files of one set share, then which file it is")
        }
        guard order.count >= 2, order.allSatisfy({ !$0.isEmpty }), Set(order.map { $0.lowercased() }).count == order.count else {
            throw fail("order needs two or more different names, in the order they print")
        }
        guard !keys.isEmpty else { throw fail("keys needs at least one pattern for the text that links pages") }
        for key in keys where try groups(key, "A key") < 1 {
            throw fail("A key needs a group in ( ) around the text that links pages: \(key)")
        }
        guard Limits.fileSetWait.contains(wait) else {
            throw fail("wait must be \(Int(Limits.fileSetWait.lowerBound)) to \(Int(Limits.fileSetWait.upperBound)) seconds")
        }
    }

    // MARK: File names

    public struct Member: Equatable, Sendable {
        /// What the files share, as in the file name.
        public var shared: String
        /// Index in `order`.
        public var part: Int
    }

    /// Where a file belongs, by its name alone; nil when it isn't in this set or the set is off.
    public func member(_ url: URL) -> Member? {
        guard isEnabled, let regex = try? NSRegularExpression(pattern: files, options: .caseInsensitive), regex.numberOfCaptureGroups >= 2 else { return nil }
        var clock = PatternClock(seconds: 1)
        guard let m = clock.matches(regex, in: url.lastPathComponent)?.first, let shared = m[0], let part = m[1],
              let i = order.firstIndex(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) else { return nil }
        return Member(shared: shared, part: i)
    }
}

/// Runs patterns against a deadline. A badly written pattern can take practically forever on some text; this one
/// really stops, rather than leaving a thread behind.
struct PatternClock {
    let deadline: Date
    private(set) var ranOver = false

    init(seconds: TimeInterval) { deadline = Date().addingTimeInterval(seconds) }

    /// Each match's groups, or nil once time is up.
    mutating func matches(_ regex: NSRegularExpression, in text: String) -> [[String?]]? {
        let ns = text as NSString
        var out: [[String?]] = [], over = ranOver || Date() > deadline
        if !over {
            regex.enumerateMatches(in: text, options: .reportProgress, range: NSRange(location: 0, length: ns.length)) { match, _, stop in
                if Date() > deadline { over = true; stop.pointee = true; return }
                guard let match else { return }
                out.append((1..<max(1, match.numberOfRanges)).map {
                    let r = match.range(at: $0)
                    return r.location == NSNotFound ? nil : ns.substring(with: r)
                })
            }
        }
        ranOver = over
        return over ? nil : out
    }
}

// MARK: Pages

/// The files of one set, and the order their pages print in.
public struct FileSetPages: Equatable, Sendable {
    /// A page of one of `files`, both counted from 0.
    public struct Page: Hashable, Sendable {
        public var file: Int
        public var page: Int
        public init(file: Int, page: Int) { (self.file, self.page) = (file, page) }
    }

    /// The set's name.
    public var set: String
    /// What the file names share.
    public var shared: String
    /// In the set's order.
    public var files: [URL]
    /// Every page of every file, once, in the order they print.
    public var pages: [Page]
    public var notes: [String] = []

    /// What History calls the labels: the name the files share.
    public var source: URL { files[0].deletingLastPathComponent().appendingPathComponent("\(shared).pdf") }

    /// "orders-label.pdf page 2", for each label as it prints.
    public var printOrder: [String] { pages.map { "\(files[$0.file].lastPathComponent) page \($0.page + 1)" } }

    // MARK: Reading

    /// The set all of `files` make up together, with its files in order: two or more, each a different one of `order`.
    public static func find(_ files: [URL], in sets: [FileSet]) -> (set: FileSet, shared: String, files: [URL])? {
        guard files.count > 1 else { return nil }
        for set in sets {
            let members = files.compactMap { url in set.member(url).map { (url: url, member: $0) } }
            guard members.count == files.count, Set(members.map { $0.member.shared.lowercased() }).count == 1,
                  Set(members.map(\.member.part)).count == files.count else { continue }
            return (set, members[0].member.shared, members.sorted { $0.member.part < $1.member.part }.map(\.url))
        }
        return nil
    }

    /// Said when some of the files are a set but the others keep them from printing as one.
    static func mixed(_ files: [URL], in sets: [FileSet]) -> String? {
        guard files.count > 2 || (files.count == 2 && files[0] != files[1]) else { return nil }
        for set in sets {
            let shared = files.compactMap { set.member($0)?.shared.lowercased() }
            if shared.count > Set(shared).count {
                return "These files aren't exactly one “\(set.name)” set, so they print one after another"
            }
        }
        return nil
    }

    /// Seconds the keys may take on all the text of a set.
    nonisolated(unsafe) static var keyLimit: TimeInterval = 5

    /// The pages in print order when the files make up a set. Otherwise nil, with a note when that needs saying.
    /// Reads the files' text, so not on the main thread.
    public static func read(_ files: [URL], sets: [FileSet]) -> (pages: FileSetPages?, note: String?) {
        guard let found = find(files, in: sets) else { return (nil, mixed(files, in: sets)) }
        var texts: [[String]] = []
        for file in found.files {
            guard let t = FileFacts.pageTexts(in: file) else {
                return (nil, "The text in \(file.lastPathComponent) couldn't be read in time, so these files print one after another")
            }
            texts.append(t)
        }
        guard let sorted = arrange(texts, keys: found.set.keys) else {
            return (nil, "The keys of “\(found.set.name)” took too long to match, so these files print one after another")
        }
        return (FileSetPages(set: found.set.name, shared: found.shared, files: found.files, pages: sorted.pages, notes: sorted.notes), nil)
    }

    /// The order the pages print in, from their text. Groups follow the first file's pages. A page where no key
    /// finds anything stays with the page before it. What matches nothing in the first file prints last.
    /// - Returns: nil when the keys took too long.
    static func arrange(_ files: [[String]], keys: [String]) -> (pages: [Page], notes: [String])? {
        struct Group { var values: [Set<String>]; var pages: [Page]; var isMatched: Bool }
        let patterns = keys.compactMap { try? NSRegularExpression(pattern: $0) }
        var clock = PatternClock(seconds: keyLimit)
        var groups: [Group] = []
        var followed = 0

        for (f, texts) in files.enumerated() {
            var current: Int?
            for (p, text) in texts.enumerated() {
                // What each key finds, without spaces or case: "LX 0000 0001 1GB" and "lx000000011gb" are the same.
                var values: [Set<String>] = []
                for pattern in patterns {
                    guard let found = clock.matches(pattern, in: text) else { return nil }
                    values.append(Set(found.compactMap { $0.lazy.compactMap { $0 }.first }.map { $0.filter { !$0.isWhitespace }.lowercased() }.filter { !$0.isEmpty }))
                }
                let hasKey = values.contains { !$0.isEmpty }
                if hasKey {
                    // The first key that links it to a group decides.
                    current = values.indices.lazy.compactMap { k in groups.firstIndex { !$0.values[k].isDisjoint(with: values[k]) } }.first
                } else if current != nil {
                    followed += 1
                }
                if current == nil {
                    groups.append(Group(values: patterns.map { _ in [] }, pages: [], isMatched: f == 0 && hasKey))
                    current = groups.count - 1
                }
                for k in values.indices { groups[current!].values[k].formUnion(values[k]) }
                groups[current!].pages.append(Page(file: f, page: p))
            }
        }
        let last = groups.filter { !$0.isMatched }.flatMap(\.pages)
        var notes: [String] = []
        if !last.isEmpty { notes.append("\(last.count) page\(last.count == 1 ? " doesn't match the others and prints" : "s don't match the others and print") last") }
        if followed > 0 { notes.append("\(followed) page\(followed == 1 ? " has" : "s have") no key text and print\(followed == 1 ? "s" : "") after the page before \(followed == 1 ? "it" : "them")") }
        return (groups.filter(\.isMatched).flatMap(\.pages) + last, notes)
    }

    // MARK: Printing

    public struct PagesChanged: Error, CustomStringConvertible {
        public var description: String { "The files changed while Peel Good was reading them, so nothing printed\nTry again" }
    }

    /// Every file's labels, in the order they print. Throws unless each page is there exactly once.
    public func arrange<T>(_ perFile: [[T]]) throws -> [T] {
        let all = perFile.indices.flatMap { f in perFile[f].indices.map { Page(file: f, page: $0) } }
        guard all.count == pages.count, Set(all) == Set(pages) else { throw PagesChanged() }
        return pages.map { perFile[$0.file][$0.page] }
    }

    public static let ownSettings = "These files carry their own print settings, so they print one after another"
    public static let disagreement = "The rules for these files use different printers, sizes, copies or cuts, so they print one after another"

    /// One decision for the job from each file's own rule, or nil when they can't share a job: it has one printer,
    /// label size, cut and number of copies. It names every rule and takes the most careful action.
    public func decision(_ perFile: [RuleDecision], copiesGiven: Bool = false) -> RuleDecision? {
        guard let first = perFile.first, perFile.allSatisfy({
            $0.printer.name == first.printer.name && $0.options.size == first.options.size && (copiesGiven || $0.copies == first.copies)
                && (!first.printer.isTapePrinter || $0.options.cut == first.options.cut)
        }) else { return nil }
        func distinct(_ list: [String]) -> [String] { list.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
        var d = first
        d.isFallback = perFile.allSatisfy(\.isFallback)
        if !d.isFallback { d.rule.name = distinct(perFile.map(\.ruleName)).joined(separator: ", ") }
        d.notes = distinct(perFile.flatMap(\.notes))
        d.action = [.ask, .review].first { a in perFile.contains { $0.action == a } } ?? .print
        return d
    }
}
