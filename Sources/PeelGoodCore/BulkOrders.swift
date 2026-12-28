import Foundation
import LabelKit
import PDFKit

/// ChannelShipper's bulk download: "orders-<timestamp>-label.pdf", "-cn.pdf" and "-despatch-note.pdf", each with a
/// page (or more) per order. They print per order: despatch note, label, customs form, then the next order (#47).
public struct BulkOrders: Equatable, Sendable {
    public enum Kind: Int, CaseIterable, Sendable { case despatchNote, label, customs }

    /// A page of one of `files`, both counted from 0.
    public struct Page: Hashable, Sendable {
        public var file: Int
        public var page: Int
        public init(file: Int, page: Int) { (self.file, self.page) = (file, page) }
    }

    public var files: [URL]
    /// Every page of every file, once, in the order they print.
    public var pages: [Page]
    /// Pages that couldn't be matched to an order.
    public var notes: [String] = []

    // MARK: File names

    nonisolated(unsafe) private static let name =
        try! Regex(#"^(orders-\d{4}(?:-\d{2}){5})-(label|cn|despatch-note)(?: ?\(\d+\)| \d+)?\.pdf$"#, as: (Substring, Substring, Substring).self).ignoresCase()

    /// The download a file belongs to ("orders-2026-01-01-12-00-00") and which of the three it is.
    public static func identify(_ url: URL) -> (set: String, kind: Kind)? {
        guard let m = url.lastPathComponent.wholeMatch(of: name) else { return nil }
        let kind: Kind = switch m.output.2.lowercased() {
        case "label": .label
        case "cn": .customs
        default: .despatchNote
        }
        return (m.output.1.lowercased(), kind)
    }

    /// "orders-2026-01-01-12-00-00.pdf": what History calls the labels.
    public var source: URL {
        let first = files[0]
        return first.deletingLastPathComponent().appendingPathComponent("\(Self.identify(first)?.set ?? "orders").pdf")
    }

    /// Which of `files` is the label file. Its rule stands for the job.
    public var labelFile: Int { files.firstIndex { Self.identify($0)?.kind == .label } ?? 0 }

    // MARK: Printing

    /// Each file keeps its own rule, but one job has one printer, label size, cut and number of copies.
    public static func agree(_ decisions: [RuleDecision], copiesGiven: Bool = false) -> Bool {
        guard let first = decisions.first else { return true }
        return decisions.allSatisfy {
            $0.printer.name == first.printer.name && $0.options.size == first.options.size && (copiesGiven || $0.copies == first.copies)
                && (!first.printer.isTapePrinter || $0.options.cut == first.options.cut)
        }
    }

    public static let disagreement = "The rules for these files use different printers, sizes or copies, so they aren't grouped by order"

    /// Every file's pages, in the order they print. Pages that don't add up stay file by file: none is dropped.
    public func arrange<T>(_ perFile: [[T]]) -> [T] {
        let all = perFile.indices.flatMap { f in perFile[f].indices.map { Page(file: f, page: $0) } }
        guard Set(all) == Set(pages), all.count == pages.count else { return perFile.flatMap { $0 } }
        return pages.map { perFile[$0.file][$0.page] }
    }

    // MARK: Order

    /// How the files print, or nil unless they are one download's label file with its despatch notes, customs forms or both.
    public static func read(_ files: [URL]) -> BulkOrders? {
        guard isSet(files) else { return nil }
        let files = files.sorted { (identify($0)?.kind.rawValue ?? 0) < (identify($1)?.kind.rawValue ?? 0) }
        var texts: [Kind: [String]] = [:]
        for file in files {
            guard let kind = identify(file)?.kind, let doc = PDFDocument(url: file), doc.pageCount > 0 else { return nil }
            texts[kind] = (0..<doc.pageCount).map { doc.page(at: $0)?.string ?? "" }
        }
        let kinds = files.compactMap { identify($0)?.kind }
        let sorted = order(notes: texts[.despatchNote] ?? [], labels: texts[.label] ?? [], customs: texts[.customs] ?? [])
        return BulkOrders(files: files, pages: sorted.pages.compactMap { kind, page in
            kinds.firstIndex(of: kind).map { Page(file: $0, page: page) }
        }, notes: sorted.notes)
    }

    /// One download's label file and at least one of the other two, each once.
    public static func isSet(_ files: [URL]) -> Bool {
        let ids = files.compactMap(identify)
        return files.count > 1 && ids.count == files.count && Set(ids.map(\.set)).count == 1
            && Set(ids.map(\.kind)).count == files.count && ids.contains { $0.kind == .label }
    }

    /// The order the pages print in, from their text. No page is ever dropped: what matches nothing prints last.
    static func order(notes: [String], labels: [String], customs: [String]) -> (pages: [(kind: Kind, page: Int)], notes: [String]) {
        // A page with no order or tracking number of its own continues the page before it.
        func groups(_ texts: [String], starts: (String) -> Bool) -> [[Int]] {
            texts.indices.reduce(into: [[Int]]()) { out, i in
                if out.isEmpty || starts(texts[i]) { out.append([i]) } else { out[out.count - 1].append(i) }
            }
        }
        let noteGroups = groups(notes) { noteRef($0) != OrderRef() }
        let labelRefs = labels.map(labelRef), tracking = labels.map(trackingNumbers)
        var customsLeft = groups(customs) { !trackingNumbers($0).isEmpty }
        var labelsLeft = Array(labels.indices)
        var pages: [(kind: Kind, page: Int)] = []

        func add(label i: Int) {
            pages.append((.label, i))
            let mine = customsLeft.filter { !tracking[i].isDisjoint(with: trackingNumbers(customs[$0[0]])) }
            customsLeft.removeAll { mine.contains($0) }
            pages += mine.joined().map { (.customs, $0) }
        }
        for (n, group) in noteGroups.enumerated() {
            pages += group.map { (.despatchNote, $0) }
            let ref = noteRef(notes[group[0]])
            // Two notes for one order: its labels follow the last.
            if noteGroups[(n + 1)...].contains(where: { ref.matches(noteRef(notes[$0[0]])) }) { continue }
            let mine = labelsLeft.filter { ref.matches(labelRefs[$0]) }
            labelsLeft.removeAll { mine.contains($0) }
            mine.forEach(add(label:))
        }
        let unmatched = notes.isEmpty ? 0 : labelsLeft.count
        labelsLeft.forEach(add(label:))
        pages += customsLeft.joined().map { (.customs, $0) }

        var messages: [String] = []
        if unmatched > 0 { messages.append("\(unmatched) label\(unmatched == 1 ? " has" : "s have") no despatch note and print\(unmatched == 1 ? "s" : "") last") }
        if !customsLeft.isEmpty {
            let n = customsLeft.count
            messages.append("\(n) customs form\(n == 1 ? " matches" : "s match") no label and print\(n == 1 ? "s" : "") last")
        }
        return (pages, messages)
    }

    // MARK: Page text

    struct OrderRef: Equatable {
        /// The shop's number, without "#".
        var channel: String?
        /// ChannelShipper's own number.
        var order: String?

        /// The channel reference decides when both have one.
        func matches(_ o: OrderRef) -> Bool {
            if let a = channel, let b = o.channel { return a == b }
            if let a = order, let b = o.order { return a == b }
            return false
        }
    }

    /// "Order Number: 501", "Channel Ref: #9001".
    static func noteRef(_ text: String) -> OrderRef {
        OrderRef(channel: text.firstMatch(of: #/Channel Ref:[ \t]*#?([^\s#]+)/#).map { $0.1.lowercased() },
                 order: text.firstMatch(of: #/Order Number:[ \t]*#?([^\s#]+)/#).map { $0.1.lowercased() })
    }

    /// "Customer Ref:" and then "501 / #9001", or either one; also a printed "Channel Ref: #9001".
    static func labelRef(_ text: String) -> OrderRef {
        var ref = noteRef(text)
        guard let line = text.firstMatch(of: #/Customer Ref:\s*([^\n]+)/#)?.1 else { return ref }
        for part in line.split(separator: "/").map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) where !part.isEmpty {
            if part.hasPrefix("#") { ref.channel = ref.channel ?? String(part.dropFirst()) } else { ref.order = ref.order ?? part }
        }
        return ref
    }

    /// International tracking numbers ("LX 0000 0001 1GB"), without spaces.
    static func trackingNumbers(_ text: String) -> Set<String> {
        Set(text.matches(of: #/\b[A-Z]{2}[ ]?(?:[0-9][ ]?){9}[A-Z]{2}\b/#).map { $0.output.filter { $0 != " " } })
    }
}
