import Foundation
import XCTest
@testable import PeelGoodCore

/// ChannelShipper bulk downloads print order by order (#47). The fixtures are synthetic (`make-fixtures`): two orders,
/// #9001 abroad with a customs form and #9002 at home, with the label pages the other way round.
final class BulkOrdersTests: XCTestCase {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/BulkOrders")
    static func file(_ kind: String) -> URL { folder.appendingPathComponent("orders-2026-01-01-12-00-00-\(kind).pdf") }

    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/\(name)") }

    private func order(_ notes: [String], _ labels: [String], _ customs: [String] = []) -> (pages: [String], notes: [String]) {
        let r = BulkOrders.order(notes: notes, labels: labels, customs: customs)
        return (r.pages.map { "\(["note", "label", "cn"][$0.kind.rawValue])\($0.page + 1)" }, r.notes)
    }

    private func note(_ order: String, _ ref: String) -> String { "Order Number: \(order)\nChannel Ref: \(ref)\nDespatch Date: 01/01/2026" }
    private func label(_ ref: String, _ tracking: String = "") -> String { "\(tracking)\nCustomer Ref:\n\(ref)\nPost by the end of" }

    func testNamesOfABulkDownload() {
        XCTAssertEqual(BulkOrders.identify(Self.file("label"))?.set, "orders-2026-01-01-12-00-00")
        XCTAssertEqual(BulkOrders.identify(Self.file("cn"))?.kind, .customs)
        XCTAssertEqual(BulkOrders.identify(url("orders-2026-01-01-12-00-00-despatch-note (1).pdf"))?.kind, .despatchNote)
        for other in ["order-1505-label.pdf", "orders-2026-01-01-label.pdf", "orders-2026-01-01-12-00-00-label.png", "label.pdf"] {
            XCTAssertNil(BulkOrders.identify(url(other)), other)
        }
        XCTAssertTrue(BulkOrders.isSet([Self.file("label"), Self.file("despatch-note")]), "not every download has customs forms")
        XCTAssertFalse(BulkOrders.isSet([Self.file("label")]))
        XCTAssertFalse(BulkOrders.isSet([Self.file("cn"), Self.file("despatch-note")]), "no labels")
        XCTAssertFalse(BulkOrders.isSet([Self.file("label"), url("orders-2026-01-02-12-00-00-despatch-note.pdf")]), "two downloads")
        XCTAssertFalse(BulkOrders.isSet([Self.file("label"), Self.file("despatch-note"), url("other.pdf")]))
    }

    func testTheFilesPrintOrderByOrder() throws {
        let bulk = try XCTUnwrap(BulkOrders.read([Self.file("cn"), Self.file("label"), Self.file("despatch-note")]))
        XCTAssertEqual(bulk.files, [Self.file("despatch-note"), Self.file("label"), Self.file("cn")])
        // #9001: note 1, label 2, customs form 1. #9002: note 2, label 1.
        XCTAssertEqual(bulk.pages, [.init(file: 0, page: 0), .init(file: 1, page: 1), .init(file: 2, page: 0), .init(file: 0, page: 1), .init(file: 1, page: 0)])
        XCTAssertEqual(bulk.notes, [])
        XCTAssertEqual(bulk.source.lastPathComponent, "orders-2026-01-01-12-00-00.pdf")
        XCTAssertEqual(bulk.arrange([["n1", "n2"], ["l1", "l2"], ["c1"]]), ["n1", "l2", "c1", "n2", "l1"])
        XCTAssertEqual(bulk.arrange([["n1", "n2"], ["l1", "l2", "l3"], ["c1"]]), ["n1", "n2", "l1", "l2", "l3", "c1"], "no page is dropped")
    }

    func testMatchesByReferenceThenOrderNumber() {
        XCTAssertEqual(order([note("1", "#20"), note("2", "#2")], [label("2 / #2"), label("1 / #20")]).pages, ["note1", "label2", "note2", "label1"],
                       "#2 isn't #20")
        XCTAssertEqual(order([note("501", "#9"), note("502", "#8")], [label("502"), label("501")]).pages, ["note1", "label2", "note2", "label1"])
        XCTAssertEqual(order([note("1", "#2"), note("2", "#1")], [label("2 / #1"), label("1 / #2")]).pages, ["note1", "label2", "note2", "label1"])
    }

    func testSeveralPagesForOneOrder() {
        let one = "AB 1234 5678 9GB", two = "AB 1234 5678 8GB"
        let r = order([note("1", "#1"), "2 SKU-2 More items", note("2", "#2")],
                      [label("1 / #1", one), label("2 / #2"), label("1 / #1", two)], ["\(two)\nCN23", "more", "AB123456789GB\nCN23"])
        XCTAssertEqual(r.pages, ["note1", "note2", "label1", "cn3", "label3", "cn1", "cn2", "note3", "label2"])
        XCTAssertEqual(r.notes, [])
    }

    func testNothingIsDroppedWhenAPageMatchesNothing() {
        let r = order([note("1", "#1"), note("3", "#3")], [label("2 / #2"), label("1 / #1"), "no text"], ["AB 1234 5678 9GB"])
        XCTAssertEqual(r.pages, ["note1", "label2", "note2", "label1", "label3", "cn1"])
        XCTAssertEqual(r.notes, ["2 labels have no despatch note and print last", "1 customs form matches no label and prints last"])
        XCTAssertEqual(order([], [label("1", "AB 1234 5678 9GB"), label("2")], ["AB 1234 5678 9GB"]).pages, ["label1", "cn1", "label2"], "labels and customs forms only")
        XCTAssertEqual(order([], [label("1")]).notes, [])
    }
}
