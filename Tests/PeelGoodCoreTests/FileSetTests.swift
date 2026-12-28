import Foundation
import LabelKit
import XCTest
@testable import PeelGoodCore

/// File sets (#47). The fixtures are synthetic (`make-fixtures`): two orders, #9001 abroad with a customs form and
/// #9002 at home, with the label pages the other way round. The set is the README's example.
final class FileSetTests: XCTestCase {
    static let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    static func file(_ part: String) -> URL { tests.appendingPathComponent("Fixtures/FileSets/orders-2026-01-01-12-00-00-\(part).pdf") }
    static func example() throws -> FileSet {
        let url = tests.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("examples/file-sets/channelshipper.json")
        return try JSONDecoder().decode(FileSet.self, from: Data(contentsOf: url))
    }

    private let set = FileSet(name: "Batches", files: #"^(batch-\d+)-(note|label|form)\.pdf$"#, order: ["note", "label", "form"],
                              keys: [#"Ref (\w+)"#, #"Parcel ([\w ]+)"#])
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/\(name)") }
    private func order(_ files: [[String]], keys: [String]? = nil) throws -> (pages: [String], notes: [String]) {
        let r = try XCTUnwrap(FileSetPages.arrange(files, keys: keys ?? set.keys))
        return (r.pages.map { "\(["note", "label", "form"][$0.file])\($0.page + 1)" }, r.notes)
    }

    // MARK: Files

    func testFilesMakeUpASetOnlyTogether() throws {
        XCTAssertEqual(set.member(url("Batch-7-LABEL.pdf")), FileSet.Member(shared: "Batch-7", part: 1))
        XCTAssertNil(set.member(url("batch-7-other.pdf")))
        var off = set
        off.isEnabled = false
        XCTAssertNil(off.member(url("batch-7-label.pdf")))

        func names(_ files: String...) -> [String]? { FileSetPages.find(files.map(url), in: [set])?.files.map(\.lastPathComponent) }
        XCTAssertEqual(names("batch-7-form.pdf", "batch-7-note.pdf"), ["batch-7-note.pdf", "batch-7-form.pdf"], "in order, and not every file has to be there")
        XCTAssertNil(names("batch-7-label.pdf"))
        XCTAssertNil(names("batch-7-label.pdf", "batch-8-note.pdf"))
        XCTAssertNil(names("batch-7-label.pdf", "batch-7-note.pdf", "photo.png"))

        let mixed = FileSetPages.read([url("batch-7-label.pdf"), url("batch-7-note.pdf"), url("photo.png")], sets: [set])
        XCTAssertNil(mixed.pages)
        XCTAssertEqual(mixed.note, "These files aren't exactly one “Batches” set, so they print one after another")
        XCTAssertNil(FileSetPages.read([url("a.pdf"), url("batch-7-note.pdf")], sets: [set]).note)
    }

    // MARK: Order

    func testPagesPrintInGroups() throws {
        let r = try order([["Ref A", "Ref B"], ["Ref B Parcel 1", "Ref A Parcel 2", "Ref A Parcel 3"], ["Parcel 3", "page 2 of 2", "Parcel 1"]])
        XCTAssertEqual(r.pages, ["note1", "label2", "label3", "form1", "form2", "note2", "label1", "form3"])
        XCTAssertEqual(r.notes, ["1 page has no key text and prints after the page before it"])
    }

    func testUnmatchedPagesPrintLastWithANote() throws {
        var r = try order([["Ref A"], ["Ref Z Parcel 9", "Ref A"], ["Parcel 9", "Parcel 8"]])
        XCTAssertEqual(r.pages, ["note1", "label2", "label1", "form1", "form2"], "a label and its form stay together")
        XCTAssertEqual(r.notes, ["3 pages don't match the others and print last"])
        r = try order([["Ref A"], ["", "Ref A"]])
        XCTAssertEqual(r.pages, ["note1", "label2", "label1"], "nothing before it to stay with")
        XCTAssertEqual(r.notes, ["1 page doesn't match the others and prints last"])
        r = try order([["", ""], [""]])
        XCTAssertEqual(r.pages, ["note1", "note2", "label1"], "no text at all: file by file")
    }

    func testAValueOnlyLinksPagesFoundByTheSameKey() throws {
        // Order 2's parcel is called what order 1's reference is.
        XCTAssertEqual(try order([["Ref 1", "Ref 2"], ["Ref 2 Parcel 1", "Ref 1 Parcel 5"], ["Parcel 1"]], keys: [#"Ref (\w+)"#, #"Parcel (\w+)"#]).pages,
                       ["note1", "label2", "note2", "label1", "form1"])
        XCTAssertEqual(try order([["Ref ab 1"], ["Ref AB1"]], keys: [#"Ref ([\w ]+)"#]).pages, ["note1", "label1"], "spaces and case don't count")
    }

    /// Any input: every page once.
    func testEveryPagePrintsOnce() throws {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let files = (0..<3).map { _ in (0..<Int.random(in: 0...5, using: &random)).map { _ in ["", "Ref A", "Ref B", "Ref B Parcel 1", "Parcel 1", "Parcel 2"].randomElement()! } }
            let pages = try XCTUnwrap(FileSetPages.arrange(files, keys: set.keys)).pages
            XCTAssertEqual(pages.count, files.joined().count)
            XCTAssertEqual(Set(pages).count, pages.count)
        }
        let made = FileSetPages(set: "s", shared: "x", files: [url("a"), url("b")], pages: [.init(file: 1, page: 0), .init(file: 0, page: 0)])
        XCTAssertEqual(try made.arrange([["a1"], ["b1"]]), ["b1", "a1"])
        XCTAssertThrowsError(try made.arrange([["a1", "a2"], ["b1"]]), "a page nobody placed")
        XCTAssertThrowsError(try made.arrange([["a1"], []]))
    }

    func testARunawayKeyStops() {
        let limit = FileSetPages.keyLimit
        defer { FileSetPages.keyLimit = limit }
        FileSetPages.keyLimit = 0.3
        let started = Date()
        XCTAssertNil(FileSetPages.arrange([[String(repeating: "a", count: 40) + "!"], ["a"]], keys: ["((?:a+)+)$"]))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testTheExampleGroupsABulkDownload() throws {
        let example = try Self.example()
        XCTAssertNoThrow(try example.check())
        let r = FileSetPages.read([Self.file("label"), Self.file("cn"), Self.file("despatch-note")], sets: [example])
        let pages = try XCTUnwrap(r.pages)
        XCTAssertEqual(pages.printOrder, ["despatch-note.pdf page 1", "label.pdf page 2", "cn.pdf page 1", "despatch-note.pdf page 2", "label.pdf page 1"]
            .map { "orders-2026-01-01-12-00-00-\($0)" })
        XCTAssertEqual(pages.notes, [])
        XCTAssertEqual(pages.source.lastPathComponent, "orders-2026-01-01-12-00-00.pdf")
        // Labels that carry only one of the two numbers.
        func lines(_ ref: String) -> String { "Customer Ref:\n\(ref)\nPost by" }
        let notes = ["Order Number: 501\nChannel Ref: #9001", "Order Number: 502\nChannel Ref: #9002"]
        XCTAssertEqual(try order([notes, [lines("502"), lines("#9001")]], keys: example.keys).pages, ["note1", "label2", "note2", "label1"])
    }

    // MARK: Checks

    func testASetThatCannotWorkSaysWhy() {
        func message(_ change: (inout FileSet) -> Void) -> String? {
            var s = set
            change(&s)
            do { try s.check(); return nil } catch { return (error as? OptionError)?.message }
        }
        XCTAssertNil(message { _ in })
        XCTAssertEqual(message { $0.name = " " }, "A file set needs a name")
        XCTAssertEqual(message { $0.files = "(" }, "files isn't a valid pattern: (")
        XCTAssertEqual(message { $0.files = "(a)" }, "files needs two groups in ( ): what the files of one set share, then which file it is")
        XCTAssertEqual(message { $0.order = ["a", "A"] }, "order needs two or more different names, in the order they print")
        XCTAssertEqual(message { $0.keys = [] }, "keys needs at least one pattern for the text that links pages")
        XCTAssertEqual(message { $0.keys = ["Ref"] }, "A key needs a group in ( ) around the text that links pages: Ref")
        XCTAssertEqual(message { $0.wait = 0 }, "wait must be 1 to 60 seconds")
    }

    // MARK: rules.json

    /// What 0.9.3 reads and writes: no `fileSets`.
    private struct OldBook: Codable { var version: Int; var rules: [Rule]; var fallback: Rule }

    func testRulesFileKeepsSetsAndOldVersionsKeepRules() throws {
        let rule = Rule(name: "Mine", conditions: [RuleCondition(field: .name, op: .contains, values: ["x"])])
        let book = RuleBook(rules: [rule], fileSets: [set])
        let data = try JSONEncoder().encode(book)
        XCTAssertEqual(try RuleBook.decode(data).fileSets, [set])
        XCTAssertEqual(try JSONDecoder().decode(OldBook.self, from: data).rules, [rule], "0.9.3 reads the rules")
        XCTAssertEqual(book.version, 2, "0.9.3 reads version 2")
        let old = try JSONEncoder().encode(OldBook(version: 2, rules: [rule], fallback: RuleBook.defaultFallback))
        XCTAssertEqual(try RuleBook.decode(old).fileSets, [])
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(RuleBook(rules: [rule])), as: UTF8.self).contains("fileSets"), false)
    }

    func testABadSetNeverCostsTheRules() throws {
        let rule = Rule(name: "Mine", conditions: [])
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(RuleBook(rules: [rule], fileSets: [set]))) as? [String: Any])
        for sets in [[["name": "Half"], (object["fileSets"] as! [Any])[0]], "nonsense", NSNull()] as [Any] {
            object["fileSets"] = sets
            let book = try RuleBook.decode(JSONSerialization.data(withJSONObject: object))
            XCTAssertEqual(book.rules, [rule])
            XCTAssertEqual(book.fileSets, sets is [Any] ? [set] : [])
        }
    }
}
