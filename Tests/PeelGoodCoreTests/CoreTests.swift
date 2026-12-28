import CoreGraphics
import Foundation
import LabelKit
import PeelGoodCore
import PeelGoodShared
import XCTest

/// PeelGoodCore: one behaviour for the app, the API and the command line. Nothing here prints or
/// touches the app's real settings: settings live in memory or in a throwaway UserDefaults suite.
final class CoreTests: XCTestCase {
    static let label = PrinterInfo(name: "Label_Printer_ITPP941AP", makeAndModel: "MUNBYN ITPP941AP-AirPrint", isDefault: false,
                                   presets: SizeCatalog.standard.filter { $0.width <= 4 && $0.width >= 2 },
                                   customMin: LabelSize(width: 1, height: 1), customMax: LabelSize(width: 4.25, height: 11))
    static let office = PrinterInfo(name: "Canon_TS9500_series", makeAndModel: "Canon TS9500 series", isDefault: true,
                                    presets: [.fourBySix, LabelSize(width: 8.5, height: 11)])
    static let small = PrinterInfo(name: "Small_Printer", makeAndModel: "Tiny 2in", presets: [LabelSize(width: 2, height: 1)])
    static let printers = [office, label, small]

    // MARK: 1. Settings

    /// What the app writes through UserDefaults is what the CLI reads through CFPreferences.
    func testAppWritesWhatTheCommandLineReads() throws {
        let domain = "test.peelgood.core.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let app = AppSettings.userDefaults(defaults, source: domain)
        app.printerName = Self.label.name
        app.setSize(LabelSize(width: 4, height: 4), for: Self.label.name)
        app.setInk(.photo, for: Self.label.name)
        app.setCutoff(0.4, for: Self.label.name)
        app.setNudge(CGPoint(x: 1, y: -0.5), for: Self.label.name)
        app.setToneGamma(0.8, for: Self.label.name)
        app.hiddenPrinters = [Self.small.name]
        defaults.synchronize()

        let cli = AppSettings.preferences(domain: domain)
        XCTAssertFalse(cli.isWritable, "the CLI reads the app's settings")
        XCTAssertEqual(cli.printerName, Self.label.name)
        XCTAssertEqual(cli.hiddenPrinters, [Self.small.name])
        let a = app.options(for: Self.label), c = cli.options(for: Self.label)
        XCTAssertEqual(a.options.size, c.options.size)
        XCTAssertEqual(c.options.size, LabelSize(width: 4, height: 4))
        XCTAssertEqual(c.options.ink, .photo)
        XCTAssertEqual(c.options.cutoff, 0.4, accuracy: 1e-9)
        XCTAssertEqual(c.options.nudgeMM, CGPoint(x: 1, y: -0.5))
        XCTAssertEqual(c.options.toneGamma, 0.8, accuracy: 1e-9)
        XCTAssertEqual(c.saved, ["size", "ink", "cutoff", "nudge", "toneGamma"])
    }

    func testDefaultsAndLegacyKeys() {
        let s = AppSettings.memory(["fit": "fill"])
        XCTAssertEqual(s.countdown, 1.5)
        XCTAssertEqual(s.historyDays, 30)
        XCTAssertEqual(s.tagName, "Printed")
        XCTAssertEqual(s.tagColor, .green)
        XCTAssertTrue(s.tagAfterPrint)
        XCTAssertEqual(s.newFilesAction, .ask)
        XCTAssertEqual(s.options(for: Self.label).options.fit, .cover, "the old app-wide fit still applies, read with 0.5.4's names")
        XCTAssertEqual(s.options(for: Self.label).options.cutoff, 0.5)
    }

    // MARK: 2. Printers and the saved-size fallback

    func testPrintersMatchTheSameWayEverywhere() {
        let r = PrinterResolver(printers: Self.printers)
        XCTAssertEqual(r.find("Label_Printer_ITPP941AP")?.name, Self.label.name, "queue name")
        XCTAssertEqual(r.find("label_printer_itpp941ap")?.name, Self.label.name, "ignoring case")
        XCTAssertEqual(r.find("MUNBYN ITPP941AP")?.name, Self.label.name, "display name")
        XCTAssertEqual(r.find("ts9500")?.name, Self.office.name, "the one that contains it")
        XCTAssertNil(r.find("printer"), "ambiguous")
        XCTAssertNil(r.find("Zebra"))
    }

    func testDefaultPrinterRespectsHiddenPrinters() {
        var r = PrinterResolver(printers: Self.printers)
        XCTAssertEqual(r.defaultChoice?.printer.name, Self.label.name)
        XCTAssertEqual(r.defaultChoice?.source, .labelPrinter)
        XCTAssertFalse(r.eligible.contains { $0.name == Self.small.name }, "can't take 4x6")

        r.chosen = Self.office.name
        XCTAssertEqual(r.defaultChoice?.source, .chosen)
        r.hidden = [Self.office.name, Self.label.name]
        XCTAssertNil(r.defaultChoice, "hidden printers are never the default")
        XCTAssertEqual(r.find(Self.label.name)?.name, Self.label.name, "naming a hidden printer still finds it")
        XCTAssertNil(r.find(Self.label.name, in: .eligible))

        r.hidden = [Self.label.name]
        r.chosen = nil
        XCTAssertEqual(r.defaultChoice?.printer.name, Self.office.name)
        XCTAssertEqual(r.defaultChoice?.source, .firstEligible)
    }

    /// #31: a chosen printer that's gone, or whose sizes can't be read, is never replaced by another.
    func testAMissingChosenPrinterHasNoStandIn() throws {
        let unread = PrinterInfo(name: Self.label.name, makeAndModel: "MUNBYN ITPP941AP", isDefault: true, presets: [])
        for printers in [[Self.office], [Self.office, unread]] {
            let r = PrinterResolver(printers: printers, chosen: Self.label.name)
            XCTAssertNil(r.defaultPrinter)
            let problem = try XCTUnwrap(r.chosenUnavailable)
            XCTAssertThrowsError(try RuleBook().decide(RuleContext(trigger: .drop, fileName: "a.pdf", kind: .pdf), resolver: r,
                                                       defaults: { _ in LabelOptions() })) { XCTAssertEqual($0 as? PrinterUnavailable, problem) }
        }
        XCTAssertNil(PrinterResolver(printers: Self.printers, chosen: Self.label.name).chosenUnavailable)
        let hidden = PrinterResolver(printers: Self.printers, hidden: [Self.label.name], chosen: Self.label.name)
        XCTAssertEqual(hidden.defaultPrinter?.name, Self.office.name, "someone who hides the chosen printer is done with it")
        XCTAssertNil(hidden.chosenUnavailable)
    }

    /// #31: so is a rule's printer, and one that can't take the rule's size.
    func testARulesPrinterAndSizeHaveNoStandIn() throws {
        var rule = Rule(name: "Orders", conditions: [RuleCondition(field: .kind, op: .is, values: [FileKind.pdf.rawValue])])
        func decide(_ printers: [PrinterInfo], chosen: String? = nil, forced: PrinterInfo? = nil, sizeGiven: Bool = false) throws -> RuleDecision? {
            try RuleBook(rules: [rule]).decide(RuleContext(trigger: .watchedFolder, fileName: "a.pdf", kind: .pdf),
                                               resolver: PrinterResolver(printers: printers, chosen: chosen),
                                               defaults: { _ in LabelOptions() }, forcedPrinter: forced, sizeGiven: sizeGiven)
        }
        rule.outcome.printer = Self.label.name
        XCTAssertThrowsError(try decide([Self.office], chosen: Self.office.name)) {
            XCTAssertEqual($0 as? PrinterUnavailable, .rule("Orders", printer: "Label Printer ITPP941AP"))
        }
        XCTAssertEqual(try decide(Self.printers, chosen: "Gone")?.printer.name, Self.label.name, "the rule's printer is enough")
        XCTAssertEqual(try decide([Self.office], forced: Self.office)?.printer.name, Self.office.name, "someone picked this printer")

        rule.outcome.size = "8.5x11"
        XCTAssertThrowsError(try decide(Self.printers)) {
            XCTAssertEqual($0 as? PrinterUnavailable, .size(LabelSize(width: 8.5, height: 11), rule: "Orders", printer: "MUNBYN ITPP941AP"))
        }
        XCTAssertNotNil(try decide(Self.printers, sizeGiven: true))
        XCTAssertEqual(try decide(Self.printers, forced: Self.label)?.notes.count, 1, "on a printer someone picked, it says what it uses")
    }

    /// A saved size the printer can't take falls back to 4x6 with a note; an asked-for size is an error.
    func testSavedSizeFallsBackAskedSizeFails() throws {
        let s = AppSettings.memory()
        s.setSize(LabelSize(width: 8.5, height: 11), for: Self.label.name)
        let r = s.options(for: Self.label)
        XCTAssertEqual(r.options.size, .fourBySix)
        XCTAssertEqual(r.note, "MUNBYN ITPP941AP can't take 8.5 × 11 in labels, so this uses 4 × 6 in")

        XCTAssertThrowsError(try OptionOverrides(size: "8.5x11").apply(to: r.options, on: Self.label)) { e in
            XCTAssertEqual((e as? OptionError)?.code, "unsupported_size")
            XCTAssertEqual((e as? OptionError)?.isUnsupported, true)
        }
        XCTAssertThrowsError(try OptionOverrides(size: "big").apply(to: r.options, on: Self.label)) { e in
            XCTAssertEqual((e as? OptionError)?.code, "invalid_size")
        }
        let o = try OptionOverrides(size: "4x4", fit: "FILL", ink: " Photo").apply(to: r.options, on: Self.label)
        XCTAssertEqual(o.size, LabelSize(width: 4, height: 4))
        XCTAssertEqual(o.fit, .fill, "values ignore case everywhere")
        XCTAssertEqual(o.ink, .photo)
    }

    // MARK: 3. Rules for the command line

    func testRulesDecideForTheCommandLine() throws {
        var rule = Rule(name: "Labels from Terminal", conditions: [RuleCondition(field: .trigger, op: .is, values: [RuleTrigger.cli.rawValue])])
        rule.outcome.ink = .crisp
        rule.outcome.copies = 2
        rule.outcome.printer = "munbyn itpp941ap"
        let book = RuleBook(rules: [rule])
        let r = PrinterResolver(printers: Self.printers, chosen: Self.office.name)
        func decide(_ t: RuleTrigger) throws -> RuleDecision? {
            try book.decide(RuleContext(trigger: t, fileName: "label.pdf", kind: .pdf), resolver: r,
                        defaults: { _ in LabelOptions() })
        }
        let d = try XCTUnwrap(decide(.cli))
        XCTAssertEqual(d.ruleName, "Labels from Terminal")
        XCTAssertEqual(d.printer.name, Self.label.name, "the rule's printer matches like --printer does")
        XCTAssertEqual(d.copies, 2)
        XCTAssertEqual(d.options.ink, .crisp)
        XCTAssertTrue(d.options.snapCodes, "codes snap unless the rule says not to")
        XCTAssertEqual(try decide(.drop)?.isFallback, true)
    }

    /// #15: a rule can leave barcodes off the dot grid; rules saved before then still snap.
    func testRuleSnapToggle() throws {
        func outcome(_ json: String) throws -> RuleOutcome { try JSONDecoder().decode(RuleOutcome.self, from: Data(json.utf8)) }
        XCTAssertNil(try outcome(#"{"copies": 1}"#).snap)
        XCTAssertEqual(try outcome(#"{"snap": false}"#).snap, false)
        var rule = Rule(name: "Customs forms", conditions: [RuleCondition(field: .trigger, op: .is, values: [RuleTrigger.cli.rawValue])])
        rule.outcome.snap = false
        let json = String(decoding: try JSONEncoder().encode(rule.outcome), as: UTF8.self)
        XCTAssertTrue(json.contains(#""snap":false"#), json)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(RuleOutcome()), as: UTF8.self).contains("snap"))
        let d = try XCTUnwrap(RuleBook(rules: [rule]).decide(RuleContext(trigger: .cli, fileName: "cn.pdf", kind: .pdf),
                                                              resolver: PrinterResolver(printers: Self.printers), defaults: { _ in LabelOptions() }))
        XCTAssertFalse(d.options.snapCodes)
        // A call's snap wins over the rule's.
        XCTAssertTrue(try OptionOverrides(snapCodes: true).apply(to: d.options, on: nil).snapCodes)
    }

    /// The CLI reads rules.json and never moves a file it can't read.
    func testRuleBookRoundTripAndReadOnlyLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("core-rules-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("rules.json")
        try RuleBook(rules: [Rule(name: "A", conditions: [RuleCondition(field: .name, op: .contains, values: ["label"])])]).save(to: url)
        XCTAssertEqual(RuleBook.load(from: url, setAsideBroken: false)?.rules.first?.name, "A")
        try Data("{".utf8).write(to: url)
        XCTAssertNil(RuleBook.load(from: url, setAsideBroken: false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "read-only load leaves the file")
        XCTAssertNil(RuleBook.load(from: url))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path + ".broken"), "the app sets it aside")
    }

    /// CLI prints go to History and become Reprint Last Label, under the app's naming.
    func testHistorySaveAndLastPrint() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("core-history-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appendingPathComponent("order-1460-label.label.pdf")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try TestLabel.pattern.writePDF(size: .fourBySix, title: "t", to: pdf)
        let date = ISO8601DateFormatter().date(from: "2026-10-29T20:03:09Z")!
        let saved = try History.save(pdf, source: URL(fileURLWithPath: "/x/order-1460-label.pdf"), in: dir.appendingPathComponent("History"), at: date)
        XCTAssertEqual(saved.lastPathComponent, "2026-10-29T20-03-09Z order-1460-label.label.pdf")
        let entries = History.entries(in: dir.appendingPathComponent("History"))
        XCTAssertEqual(entries.first?.name, "order-1460-label")
        XCTAssertEqual(entries.first?.date, date)
        XCTAssertEqual(entries.first?.labels, 1)

        let s = AppSettings.memory()
        s.lastPrint = AppSettings.LastPrint(file: saved, printer: Self.label.name, size: .fourBySix)
        XCTAssertEqual(s.lastPrint?.file, saved)
        XCTAssertEqual(s.string(SettingsKey.lastFile.rawValue), saved.path, "the keys the app reads")
    }

    // MARK: 4. Rule actions and triggers

    /// Only watched folders follow New files and may Ask; files handed over (the API too) print or preview.
    func testActionsAndEverythingElse() throws {
        var book = RuleBook()
        book.fallback.outcome.action = .review
        book.fallback.outcome.copies = 3
        func decide(_ t: RuleTrigger, _ unattended: RuleAction = .ask) throws -> RuleDecision? {
            try book.decide(RuleContext(trigger: t, fileName: "a.pdf", kind: .pdf), resolver: PrinterResolver(printers: Self.printers),
                        defaults: { _ in LabelOptions() }, unattended: unattended)
        }
        XCTAssertEqual(try decide(.api)?.action, .print, "Everything else's saved action is ignored; the API isn't a watched folder")
        XCTAssertEqual(try decide(.api)?.copies, 1)
        XCTAssertEqual(try decide(.watchedFolder)?.action, .ask)
        XCTAssertEqual(try decide(.watchedFolder, .print)?.action, .print)
        var rule = Rule(name: "Ask", conditions: [RuleCondition(field: .kind, op: .is, values: [FileKind.pdf.rawValue])])
        rule.outcome.action = .ask
        book.rules = [rule]
        XCTAssertEqual(try decide(.api)?.action, .review, "Ask previews for files handed over")
        XCTAssertEqual(try decide(.clipboard)?.action, .review)
        XCTAssertEqual(try decide(.watchedFolder)?.action, .ask)
        XCTAssertFalse(RuleTrigger.api.isUnattended)
    }

    // MARK: 5. Finder tags

    func testTagPrecedence() {
        let general = FinderTag(name: "Printed", color: .green), mine = FinderTag(name: "Returns", color: .red)
        XCTAssertEqual(RuleTag.general.resolve(generalOn: true, general: general), general)
        XCTAssertNil(RuleTag.none.resolve(generalOn: true, general: general), "a rule's None wins over General")
        XCTAssertEqual(RuleTag.custom(mine).resolve(generalOn: true, general: general), mine, "a rule's own tag replaces General's")
        for tag in [RuleTag.general, .none, .custom(mine)] {
            XCTAssertNil(tag.resolve(generalOn: false, general: general), "General off tags nothing")
        }
        XCTAssertNil(RuleTag.general.resolve(generalOn: true, general: FinderTag(name: " ", color: .green)))
        XCTAssertEqual(RuleOutcome().tag, .general, "a new rule follows General")
    }

    /// Issue #47: how much Cover may enlarge a label for its codes. The rule's wins over the printer's; 5% by default.
    func testCoverGrowthPrecedence() throws {
        let settings = AppSettings.memory([:])
        XCTAssertEqual(settings.options(for: Self.label).options.coverGrowthPercent, 5)
        settings.setCoverGrowth(12, for: Self.label.name)
        XCTAssertEqual(settings.options(for: Self.label).options.coverGrowthPercent, 12)

        var rule = Rule(name: "Cover", conditions: [RuleCondition(field: .trigger, op: .is, values: [RuleTrigger.api.rawValue])])
        rule.outcome.fit = .cover
        func growth() throws -> Double? {
            try RuleBook(rules: [rule]).decide(RuleContext(trigger: .api, fileName: "label.pdf", kind: .pdf), resolver: PrinterResolver(printers: Self.printers),
                                               defaults: { _ in settings.options(for: Self.label).options })?.options.coverGrowthPercent
        }
        XCTAssertEqual(try growth(), 12, "the printer's")
        rule.outcome.coverGrowth = 0
        XCTAssertEqual(try growth(), 0, "the rule's")
        rule = try JSONDecoder().decode(Rule.self, from: JSONEncoder().encode(rule))
        XCTAssertEqual(rule.outcome.coverGrowth, 0, "saved with the rule")
    }

    /// Issue #8: the call's fit and scale win over the rule's, which win over the printer's.
    func testPlacementPrecedence() throws {
        var rule = Rule(name: "As designed", conditions: [RuleCondition(field: .trigger, op: .is, values: [RuleTrigger.api.rawValue])])
        rule.outcome.fit = .direct
        rule.outcome.scale = 95
        let book = RuleBook(rules: [rule])
        func decide(_ t: RuleTrigger, printerFit: FitMode, printerScale: Double = 100) throws -> RuleDecision? {
            try book.decide(RuleContext(trigger: t, fileName: "label.pdf", kind: .pdf), resolver: PrinterResolver(printers: Self.printers),
                        defaults: { _ in var o = LabelOptions(); o.fit = printerFit; o.scalePercent = printerScale; return o })
        }
        let byRule = try XCTUnwrap(decide(.api, printerFit: .fill, printerScale: 105))
        XCTAssertEqual(byRule.options.fit, .direct, "the rule's direct wins over the printer's fill")
        XCTAssertEqual(byRule.options.scalePercent, 95, "and its scale over the printer's")
        XCTAssertEqual(try decide(.drop, printerFit: .fitPage)?.options.fit, .fitPage, "Everything else uses the printer's setting")
        XCTAssertEqual(try decide(.drop, printerFit: .direct, printerScale: 105)?.options.scalePercent, 105)
        XCTAssertEqual(LabelOptions().fit, .fill, "default unchanged: trim and enlarge")
        let call = try OptionOverrides(fit: "fill", scalePercent: 110).apply(to: byRule.options, on: nil)
        XCTAssertEqual(call.fit, .fill, "the call wins over the rule")
        XCTAssertEqual(call.scalePercent, 110)
        XCTAssertEqual(try OptionOverrides(fit: "Fit Page").apply(to: LabelOptions(), on: nil).fit, .fitPage)
        XCTAssertEqual(try OptionOverrides(fit: "fit").apply(to: LabelOptions(), on: nil).fit, .fill, "0.5.4's fit is a quiet alias")
        XCTAssertEqual(try OptionOverrides(fit: "as-is").apply(to: LabelOptions(), on: nil).fit, .fitPage)
        XCTAssertThrowsError(try OptionOverrides(fit: "stretch").apply(to: LabelOptions(), on: nil)) { e in
            XCTAssertEqual((e as? OptionError)?.message, "Fit must be fill, fit-page, direct or cover.")
        }
        XCTAssertThrowsError(try OptionOverrides(scalePercent: 1000).apply(to: LabelOptions(), on: nil)) { e in
            XCTAssertEqual((e as? OptionError)?.code, "invalid_scale")
        }
        // Rules and printer settings save today's names.
        let json = String(decoding: try JSONEncoder().encode(rule.outcome), as: UTF8.self)
        XCTAssertTrue(json.contains(#""fit":"direct""#) && json.contains(#""scale":95"#), json)
        XCTAssertEqual(try JSONDecoder().decode(RuleOutcome.self, from: Data(json.utf8)).fit, .direct)
        let settings = AppSettings.memory([:])
        settings.setFit(.direct, for: Self.label.name)
        settings.setScale(97, for: Self.label.name)
        XCTAssertEqual(settings.options(for: Self.label).options.fit, .direct)
        XCTAssertEqual(settings.options(for: Self.label).options.scalePercent, 97)
    }

    /// Placements were renamed after 0.5.4: its fit is now fill, its fill is now cover. Saved settings and
    /// rules from then keep printing exactly as before.
    func testPlacementNamesMigrate() throws {
        // Printer settings: the old key is read with the old meaning; the new key wins once written.
        let old = AppSettings.memory(["fit.\(Self.label.name)": "fill", "fit.\(Self.small.name)": "fit"])
        XCTAssertEqual(old.savedFit(Self.label.name), .cover, "0.5.4's fill covers the label, as before")
        XCTAssertEqual(old.savedFit(Self.small.name), .fill, "0.5.4's fit trims and enlarges, as before")
        XCTAssertEqual(AppSettings.memory(["fit": "fill"]).savedFit(Self.office.name), .cover, "the old app-wide key too")
        old.setFit(.fitPage, for: Self.label.name)
        XCTAssertEqual(old.savedFit(Self.label.name), .fitPage)

        // rules.json version 1: fill → cover, fit → fill; saved again as version 2 with the new names.
        let v1 = #"""
        {"version": 1, "fallback": {"id": "00000000-0000-0000-0000-000000000001", "name": "Everything else", "isEnabled": true, "matchAll": true, "conditions": [], "outcome": {"copies": 1}},
         "rules": [
          {"id": "00000000-0000-0000-0000-000000000002", "name": "Photos", "isEnabled": true, "matchAll": true, "conditions": [], "outcome": {"fit": "fill", "copies": 1}},
          {"id": "00000000-0000-0000-0000-000000000003", "name": "Labels", "isEnabled": true, "matchAll": true, "conditions": [], "outcome": {"fit": "fit", "copies": 1}}]}
        """#
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rules-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("rules.json")
        try Data(v1.utf8).write(to: url)
        XCTAssertTrue(RuleBook.needsMigration(url))
        let book = try XCTUnwrap(RuleBook.load(from: url, setAsideBroken: false), "a version 1 file still loads")
        XCTAssertEqual(book.rules.map(\.outcome.fit), [.cover, .fill])
        try book.save(to: url)
        XCTAssertFalse(RuleBook.needsMigration(url))
        let saved = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        XCTAssertTrue(saved.contains(#""fit" : "cover""#) && saved.contains(#""version" : 2"#), saved)
        XCTAssertEqual(RuleBook.load(from: url, setAsideBroken: false)?.rules.map(\.outcome.fit), [.cover, .fill], "read back the same")
    }

    func testTagJSONIsCompatible() throws {
        func outcome(_ json: String) throws -> RuleOutcome { try JSONDecoder().decode(RuleOutcome.self, from: Data(json.utf8)) }
        XCTAssertEqual(try outcome(#"{"copies": 1}"#).tag, .none, "old files without a tag had it turned off")
        XCTAssertEqual(try outcome(#"{"tag": {"name": "Done", "color": 6}}"#).tag, .custom(FinderTag(name: "Done", color: .red)))
        XCTAssertEqual(try outcome(#"{"tag": "default"}"#).tag, .general)
        XCTAssertEqual(try outcome(#"{"tag": "none"}"#).tag, .none)
        let back = try outcome(String(decoding: try JSONEncoder().encode(RuleOutcome()), as: UTF8.self))
        XCTAssertEqual(back.tag, .general)
    }

    func testFinderTagIsTheOneWriter() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tag-\(UUID().uuidString).pdf")
        try Data("%PDF-1.4\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        FinderTag(name: "Printed", color: .green).apply(to: url)
        FinderTag(name: "Printed", color: .red).apply(to: url)
        FinderTag(name: "Returns", color: .none).apply(to: url)
        XCTAssertEqual(FinderTag.names(on: url), ["Printed", "Returns"], "same name replaced, others kept")
    }

    // MARK: 6. Sizes as people read them

    func testSizeDisplayIsTheSameInTheAppAndTheCommandLine() {
        let metric = LabelSize(parsing: "100x150mm")!
        XCTAssertEqual(metric.primary, "100 × 150 mm", "not 100×150mm in")
        XCTAssertEqual(metric.display, "100 × 150 mm (3.94 × 5.91 in)")
        XCTAssertEqual(LabelSize.fourBySix.primary, "4 × 6 in")
        XCTAssertEqual(LabelSize.fourBySix.display, "4 × 6 in (102 × 152 mm)")
        XCTAssertEqual(TestLabel.title(printer: Self.label, size: metric), "MUNBYN ITPP941AP, 100 × 150 mm")
        XCTAssertEqual(Self.small.displayName, "Tiny 2in")
        XCTAssertEqual(PrinterInfo(name: "My_Printer", presets: []).displayName, "My Printer")
    }

    // MARK: 7. Test labels

    func testTestLabelsPrintAsDrawn() throws {
        var o = LabelOptions()
        o.ink = .photo
        TestLabel.pattern.adjust(&o)
        XCTAssertEqual(o.ink, .crisp)
        XCTAssertEqual(o.crop, .none)
        XCTAssertEqual(o.rotation, .none)
        var w = LabelOptions()
        TestLabel.stepWedge.adjust(&w)
        XCTAssertEqual(w.ink, .photo)
        XCTAssertEqual(w.toneGamma, 1)
        w.ink = .halftone
        w.toneGamma = 0.7
        TestLabel.stepWedge.adjust(&w, keepInk: true, keepToneGamma: true)
        XCTAssertEqual(w.ink, .halftone)
        XCTAssertEqual(w.toneGamma, 0.7)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(TestLabel.stepWedge.fileStem(.fourBySix))-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try TestLabel.stepWedge.writePDF(size: .fourBySix, title: "wedge", to: url)
        let doc = try XCTUnwrap(CGPDFDocument(url as CFURL))
        XCTAssertEqual(doc.numberOfPages, 1)
        XCTAssertEqual(doc.page(at: 1)?.getBoxRect(.mediaBox).size, CGSize(width: 288, height: 432))
    }

    // MARK: 8. Paths

    func testPathsAndServerInfo() throws {
        XCTAssertEqual(AppPaths.history, AppPaths.support.appendingPathComponent("History", isDirectory: true))
        XCTAssertEqual(AppPaths.rulesFile.lastPathComponent, "rules.json")
        XCTAssertEqual(AppPaths.token.deletingLastPathComponent(), AppPaths.serverInfo.deletingLastPathComponent())
        XCTAssertEqual(AppIdentity.bundleID, "com.fermium.peelgood")
        if AppPaths.override == nil { XCTAssertTrue(AppPaths.isScratchRun, "tests never use the real folders") }

        let info = ServerInfo(port: 47311, pid: ProcessInfo.processInfo.processIdentifier, http: true, mcp: false, tokenPath: "/t", version: "1")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("server-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONEncoder().encode(info).write(to: url)
        let back = try XCTUnwrap(ServerInfo.load(from: url))
        XCTAssertEqual(back, info)
        XCTAssertEqual(back.mcpURL, "http://127.0.0.1:47311/mcp")
        XCTAssertTrue(back.isAlive)
    }

    /// The old bundle ID's settings are copied into an empty new domain once, never over existing ones.
    /// Two fixed throwaway domains, emptied before and after; the real ones are never touched.
    func testDefaultsMigration() {
        let old = "com.fermium.peelgood-test.migration-old", new = "com.fermium.peelgood-test.migration-new"
        func clear(_ d: String) {
            CFPreferencesSetMultiple(nil, DefaultsMigration.keys(in: d) as CFArray, d as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            CFPreferencesSynchronize(d as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        clear(old); clear(new)
        defer { clear(old); clear(new) }
        XCTAssertEqual(DefaultsMigration.copy(from: old, to: new), 0, "nothing to copy")
        XCTAssertEqual(AppSettings.defaultDomain(current: new, legacy: old), new)

        let oldSettings = AppSettings.preferences(domain: old, writable: true)
        oldSettings.set("Label_Printer", SettingsKey.printer.rawValue)
        oldSettings.set(2.5, SettingsKey.countdown.rawValue)
        XCTAssertEqual(AppSettings.defaultDomain(current: new, legacy: old), old, "the CLI falls back to the old domain")

        XCTAssertEqual(DefaultsMigration.copy(from: old, to: new), 2)
        let newSettings = AppSettings.preferences(domain: new)
        XCTAssertEqual(newSettings.printerName, "Label_Printer")
        XCTAssertEqual(newSettings.countdown, 2.5)
        XCTAssertEqual(AppSettings.preferences(domain: old).printerName, "Label_Printer", "the old domain stays")
        XCTAssertEqual(AppSettings.defaultDomain(current: new, legacy: old), new)

        oldSettings.set("Other", SettingsKey.printer.rawValue)
        XCTAssertEqual(DefaultsMigration.copy(from: old, to: new), 0, "only once")
        XCTAssertEqual(newSettings.printerName, "Label_Printer")
    }

    // MARK: 9. Limits

    func testLimitsAndPickerChoices() throws {
        XCTAssertEqual(Limits.choices(Limits.countdownChoices, including: 5), [0, 1.5, 3, 5], "a value MCP set still shows")
        XCTAssertEqual(Limits.choices(Limits.countdownChoices, including: 1.5), Limits.countdownChoices)
        XCTAssertEqual(Limits.choices(Limits.historyChoices, including: 14, keepLast: 0), [1, 7, 14, 30, 90, 365, 0], "Forever stays last")
        XCTAssertEqual(Limits.countdownTitle(0), "Immediately")
        XCTAssertEqual(Limits.countdownTitle(4.5), "After 4.5 s")
        XCTAssertEqual(Limits.historyTitle(14), "14 days")
        XCTAssertEqual(Limits.inks, InkMode.allCases.map(\.rawValue))
        XCTAssertNoThrow(try OptionOverrides.copies(Limits.copies.upperBound))
        XCTAssertThrowsError(try OptionOverrides.copies(Limits.copies.upperBound + 1))
        XCTAssertThrowsError(try OptionOverrides(cutoff: 0.1).apply(to: LabelOptions(), on: nil))
        XCTAssertThrowsError(try OptionOverrides(nudgeMM: CGPoint(x: 11, y: 0)).apply(to: LabelOptions(), on: nil))
    }

    /// A Zebra's darkness and speed are saved per printer; nothing saved, or darkness 0, changes nothing.
    func testZPLTuningIsSavedPerPrinter() {
        let s = AppSettings.memory()
        XCTAssertEqual(s.zplTuning("Zebra_1"), ZPL.Tuning())
        XCTAssertTrue(s.zplTuning("Zebra_1").isEmpty)
        s.setDarkness(10, for: "Zebra_1")
        s.setPrintSpeed(3, for: "Zebra_1")
        XCTAssertEqual(s.zplTuning("Zebra_1"), ZPL.Tuning(darkness: 10, speed: 3))
        XCTAssertEqual(s.zplTuning("Zebra_2"), ZPL.Tuning(), "per printer")
        s.setDarkness(0, for: "Zebra_1")
        XCTAssertNil(s.savedDarkness("Zebra_1"), "0 is stored as nothing")
        XCTAssertNil(s.string("darkness.Zebra_1"))
        s.setPrintSpeed(nil, for: "Zebra_1")
        XCTAssertTrue(s.zplTuning("Zebra_1").isEmpty)
    }

    func testZebrasAreRememberedBySerial() throws {
        let s = AppSettings.memory()
        XCTAssertTrue(s.scanForZebras, "the scan at launch is on until turned off")
        let gx = Zebra.Profile(serial: "99J000000001", host: "192.168.1.216", product: "GX420t", dotsPerMM: 8,
                               headDots: 832, maximumLength: 39, discoveryID: "123456")
        s.remember(gx)
        var moved = gx
        moved.host = "192.168.1.40"
        s.remember(moved)
        XCTAssertEqual(s.zebraPrinters, [moved], "same serial: updated, not added")

        let listed = s.printers(cups: [Self.label], zebraStatus: [:])
        XCTAssertEqual(listed.map(\.name), [Self.label.name, "Zebra_99J000000001"])
        XCTAssertEqual(listed[1].zebraHost, "192.168.1.40")

        // One printer with two connections: USB first unless the user prefers the network.
        var both = moved
        both.usbSerial = "99J000000001"
        XCTAssertEqual(both.links, [.usb(id: "99J000000001"), .network("192.168.1.40")])
        both.prefers = .network
        XCTAssertEqual(both.printer().zebraLink, .network("192.168.1.40"))
        XCTAssertEqual(both.printer().zebraHost, "192.168.1.40")
        var usbOnly = both
        usbOnly.host = nil
        XCTAssertEqual(usbOnly.links, [.usb(id: "99J000000001")], "the preference only orders what exists")
        let old = #"[{"serial":"99J000000001","host":"192.168.1.216","product":"GX420t","dotsPerMM":8,"headDots":832,"maximumLength":39}]"#
        XCTAssertEqual(try JSONDecoder().decode([Zebra.Profile].self, from: Data(old.utf8))[0].links, [.network("192.168.1.216")], "printers saved before USB still load")
        XCTAssertTrue(listed[1].isLabelPrinter)
        XCTAssertEqual(s.options(for: listed[1]).options.dpi, 203.2, accuracy: 1e-9, "composed at the printer's resolution")

        // A scan finds it back at its old address (moved there), a new one, and an ignored one.
        func found(_ host: String, _ serial: String) -> Zebra.Found {
            var reply = [UInt8](repeating: 0, count: 120)
            reply[0...2] = [0x3A, 0x2C, 0x2E]
            for (i, b) in serial.utf8.enumerated() { reply[62 + i] = b }
            return Zebra.Found(reply: reply, from: host)!
        }
        s.ignoredZebras = ["999"]
        let seen = s.reconcile([found("192.168.1.216", "123456"), found("192.168.1.50", "777"), found("192.168.1.60", "999")])
        XCTAssertEqual(seen.map(\.isKnown), [true, false, false])
        XCTAssertEqual(seen.filter(\.isNew).map(\.found.host), ["192.168.1.50"])
        XCTAssertEqual(seen[0].displayName, "Zebra GX420t", "a known printer is named without asking it")
        XCTAssertEqual(s.zebraPrinters[0].host, "192.168.1.216")
        let onUSB = PrinterInfo(name: "Zebra_99J000000002", presets: [], zebraLinks: [.usb(id: "99J000000002")])
        XCTAssertEqual(PrinterResolver.match("zebra://usb/99J000000002", in: [onUSB])?.name, onUSB.name, "a USB id finds the remembered printer")
        XCTAssertEqual(PrinterResolver.match("zebra://192.168.1.216", in: s.printers(cups: []))?.name, "Zebra_99J000000001",
                       "an address finds the remembered printer, not a stand-in")

        s.forgetZebra(named: "Zebra_99J000000001")
        XCTAssertTrue(s.zebraPrinters.isEmpty)
        XCTAssertNil(s.string(SettingsKey.zebraPrinters.rawValue))
    }

    /// "18mm" on a tape printer: the tape alone, each label as long as its page (#39). Elsewhere it isn't a size.
    func testATapeWidthAloneTakesTheLengthFromEachPage() throws {
        let brother = Brother.Profile(serial: "D5G936714", model: "PT-P750W", host: "192.168.1.60",
                                      tape: Brother.Model.ptP750W.tape(widthMM: 18)).printer()
        let o = try OptionOverrides(size: "18mm").apply(to: LabelOptions(), on: brother)
        XCTAssertTrue(o.tapeLengthFromPage)
        XCTAssertEqual(o.size.tapeMM?.width, 18)
        XCTAssertFalse(try OptionOverrides(size: "18x85.8mm").apply(to: o, on: brother).tapeLengthFromPage)
        XCTAssertThrowsError(try OptionOverrides(size: "18mm").apply(to: LabelOptions(), on: Self.label))
        XCTAssertThrowsError(try OptionOverrides(size: "9mm").apply(to: LabelOptions(), on: brother), "9 mm tape isn't loaded")
        XCTAssertNil(OptionOverrides.tapeWidth("4x6"))
        XCTAssertEqual(OptionOverrides.tapeWidth("3.5mm"), 3.5)
    }
}
