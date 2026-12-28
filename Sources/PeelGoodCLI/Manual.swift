import Foundation
import LabelKit
import PeelGoodCore
import PeelGoodShared

/// One description of the command line, used everywhere: the parser, `--help`, shell
/// completions, the man page and the manual in Settings > CLI. Change a command here and
/// all of them follow.

public struct CLIOption: Sendable, Hashable {
    public enum Completion: Sendable, Hashable { case none, file, directory, printers, sizes, choices }

    public var name: String
    public var short: Character?
    /// Placeholder for the value ("WxH"); nil for a plain flag.
    public var value: String?
    public var help: String
    public var choices: [String]
    public var completion: Completion
    public var hidden: Bool

    public init(_ name: String, short: Character? = nil, value: String? = nil, help: String, choices: [String] = [],
                completion: Completion = .none, hidden: Bool = false) {
        self.name = name
        self.short = short
        self.value = value
        self.help = help
        self.choices = choices
        self.completion = choices.isEmpty ? completion : .choices
        self.hidden = hidden
    }

    public var takesValue: Bool { value != nil }

    /// "-s, --size WxH"
    public var signature: String {
        let long = "--\(name)" + (value.map { " \($0)" } ?? "")
        return short.map { "-\($0), \(long)" } ?? long
    }
}

public struct CLIArgument: Sendable, Hashable {
    public var name: String
    public var help: String
    public var variadic: Bool
    public var optional: Bool
    public var completion: CLIOption.Completion
    public var choices: [String]

    public init(_ name: String, help: String, variadic: Bool = false, optional: Bool = false,
                completion: CLIOption.Completion = .none, choices: [String] = []) {
        self.name = name
        self.help = help
        self.variadic = variadic
        self.optional = optional
        self.completion = choices.isEmpty ? completion : .choices
        self.choices = choices
    }

    /// "<file>…", "[printer]"
    public var signature: String {
        let core = "<\(name)>" + (variadic ? "…" : "")
        return optional ? "[\(core)]" : core
    }
}

public struct CLIExample: Sendable, Hashable {
    public var command: String
    public var comment: String
    public init(_ command: String, _ comment: String) {
        self.command = command
        self.comment = comment
    }
}

public struct CLICommand: Sendable, Hashable {
    public enum Group: String, Sendable, CaseIterable { case labels = "Labels", printers = "Printers", app = "App", shell = "Shell" }

    public var name: String
    public var aliases: [String]
    public var group: Group
    public var summary: String
    public var discussion: String
    public var arguments: [CLIArgument]
    public var options: [CLIOption]
    public var examples: [CLIExample]
    public var hidden: Bool

    public init(_ name: String, aliases: [String] = [], group: Group, summary: String, discussion: String = "",
                arguments: [CLIArgument] = [], options: [CLIOption] = [], examples: [CLIExample] = [], hidden: Bool = false) {
        self.name = name
        self.aliases = aliases
        self.group = group
        self.summary = summary
        self.discussion = discussion
        self.arguments = arguments
        self.options = options
        self.examples = examples
        self.hidden = hidden
    }

    /// "peelgood print [options] <file>…"
    public func usage(tool: String = Manual.tool) -> String {
        ([tool, name] + (options.contains { !$0.hidden } ? ["[options]"] : []) + arguments.map(\.signature)).joined(separator: " ")
    }

    public var visibleOptions: [CLIOption] { options.filter { !$0.hidden } }
}

public enum ExitCode: Int32, Sendable, CaseIterable {
    case ok = 0
    case failure = 1
    case usage = 2
    case printer = 3
    case input = 4
    case unhealthy = 5

    public var meaning: String {
        switch self {
        case .ok: "Success."
        case .failure: "Something went wrong while making or sending a label."
        case .usage: "The command line couldn't be understood."
        case .printer: "No printer, an unknown printer, or a size the printer can't take."
        case .input: "A file couldn't be read."
        case .unhealthy: "doctor found a problem."
        }
    }
}

public enum Manual {
    public static let tool = "peelgood"
    public static let names = [tool]

    // MARK: Shared options

    static func choices<T: RawRepresentable & CaseIterable>(_: T.Type) -> [String] where T.RawValue == String {
        T.allCases.map(\.rawValue)
    }

    /// Ink modes and their help come from LabelKit, so new ones show up in help and completions by themselves.
    static var inkSummary: String {
        "How grays print: " + InkMode.allCases.map { "\($0.rawValue) (\($0.help))" }.joined(separator: ", ") + "."
    }

    public static let printer = CLIOption("printer", short: "p", value: "NAME", help: "Printer queue. Default: the one chosen in the app, else your label printer.",
                                          completion: .printers)
    public static let size = CLIOption("size", short: "s", value: "WxH", help: "Label size in inches, or with mm (100x150mm). On tape, width x length (18x85.8mm), or the tape width alone (18mm) for labels as long as their pages, on one strip. Default: the app's size for the printer, else 4x6.",
                                       completion: .sizes)
    public static let copies = CLIOption("copies", short: "n", value: "N", help: "Copies of each label, \(Limits.describe(Limits.copies)).")
    public static let rules = CLIOption("rules", help: "Apply the app's rules (on when the app has any).")
    public static let fileSet = CLIOption("file-set", value: "FILE", help: "Try the file set in this JSON file, before any the app has.", completion: .file)
    public static let noRules = CLIOption("no-rules", help: "Ignore the app's rules and file sets.")
    public static let noFileSettings = CLIOption("no-file-settings", help: "Ignore the print settings saved in the files (Peel Good label metadata).")
    public static let noHistory = CLIOption("no-history", help: "Don't save the print to History or Reprint Last Label.")
    public static let dryRun = CLIOption("dry-run", help: "Do everything but print: show the lp command instead.")
    public static let out = CLIOption("out", short: "o", value: "DIR", help: "Folder for the label PDF and PNG previews.", completion: .directory)
    public static let ink = CLIOption("ink", value: "MODE", help: inkSummary, choices: choices(InkMode.self))
    public static let cutoff = CLIOption("cutoff", value: "\(Int(Limits.cutoff.lowerBound * 100))-\(Int(Limits.cutoff.upperBound * 100))", help: "Black and white cutoff in percent. Default 50.")
    public static let toneGamma = CLIOption("tone-gamma", value: "G", help: "Printer dot gain for photo and halftone: coverage c prints as c^G. Default 0.65, 1 turns it off.")
    public static let nudge = CLIOption("nudge", value: "X,Y", help: "Shift in mm, +x right, +y down. Default: the app's calibration.")
    public static let darkness = CLIOption("darkness", value: "N",
                                           help: "Zebra only: added to the printer's own darkness for these labels, \(Limits.darkness.lowerBound) to \(Limits.darkness.upperBound) (ZPL ^MD). Applied while printing, then reset. Not saved to the printer. Default: the app's setting, else 0.")
    public static let printSpeed = CLIOption("print-speed", value: "IPS",
                                             help: "Zebra only: print speed for these labels in inches per second, \(Limits.printSpeed.lowerBound) to \(Limits.printSpeed.upperBound), or printer for its own (ZPL ^PR). Slower prints darker. Applied while printing, then reset. Not saved to the printer. Default: the app's setting, else the printer's.")

    public static let cut = CLIOption("cut", value: "MODE", help: "Tape printers only: full cuts each label off, half leaves the labels on one strip with peel lines between them, chain cuts each label and leaves the last one for the next job, none doesn't cut. Default: the rule's, else the app's setting for the printer, else half.",
                                      choices: Brother.Cut.allCases.map(\.rawValue))

    public static let layout: [CLIOption] = [
        printer, size,
        CLIOption("fit", value: "MODE", help: "fill trims white margins and enlarges to the label edges; fit-page prints the whole page, shrunk only if needed; direct prints at physical size (see --scale), clipping what doesn't fit; cover trims and covers the label, or fills it where covering would cut off a barcode. fit and as-is still work. Default: the rule's, else the printer's, else fill.", choices: choices(FitMode.self)),
        CLIOption("scale", value: "PERCENT", help: "With --fit direct: percent of physical size, \(Int(Limits.scalePercent.lowerBound)) to \(Int(Limits.scalePercent.upperBound)). Default 100 (1 mm on the page is 1 mm on the label)."),
        CLIOption("crop", value: "MODE", help: "auto finds the label or code on the page, content trims margins, none keeps the page.",
                  choices: choices(CropMode.self)),
        CLIOption("pad", value: "MM", help: "Padding around the crop in mm. Default 2."),
        CLIOption("rotate", value: "MODE", help: "Turn the page to match the label: auto, none, cw or ccw. Default auto.", choices: choices(RotationMode.self)),
        ink, cutoff, toneGamma, nudge, darkness, printSpeed,
        CLIOption("no-snap", help: "Don't fit barcodes to the printer's dot grid."),
        cut,
    ]

    public static let globalOptions: [CLIOption] = [
        CLIOption("json", help: "Machine-readable output on stdout."),
        CLIOption("verbose", short: "v", help: "More detail: crop, scale, code analysis."),
        CLIOption("quiet", short: "q", help: "Only errors."),
        CLIOption("no-color", help: "Plain text. Also NO_COLOR=1."),
        CLIOption("help", short: "h", help: "Help for a command."),
    ]

    static let files = CLIArgument("file", help: "PDF, SVG, PNG, JPEG, HEIC or TIFF.", variadic: true, completion: .file)

    // MARK: Commands

    public static let commands: [CLICommand] = [
        CLICommand("print", aliases: ["p"], group: .labels, summary: "Print files as labels",
                   discussion: "Finds the label on each page, fits it to the label size and sends it to the printer. Every page becomes a label. When the app has rules, the first file's matching rule picks the printer, size, fit, ink and copies, as if it were dropped. Print settings saved in the files (Peel Good label metadata, as Millet's tape labels carry) win over the rules, and options you pass win over both. All the files print as one job, as a drop of several files does in the app: one PDF, sent once with the copies, saved to History once and made Reprint Last Label. Files that make up a file set (see `peelgood help file-sets`) print page by page in groups, each file by its own rule.",
                   arguments: [files],
                   options: layout + [copies, dryRun, rules, noRules, fileSet, noFileSettings, noHistory,
                                      CLIOption("out", short: "o", value: "DIR", help: "Also keep the label PDF here.", completion: .directory)],
                   examples: [
                       CLIExample("peelgood print order-1460-label.pdf", "Print on your label printer with the app's settings"),
                       CLIExample("peelgood print return.png --size 4x6 --copies 2", "Two copies at 4x6"),
                       CLIExample("peelgood print label.pdf --dry-run", "See what would be sent"),
                       CLIExample("peelgood print ~/Downloads/*.pdf --printer Label_Printer", "Print a batch on a named printer"),
                       CLIExample("peelgood print label.pdf --no-rules --no-history", "Only the printer's settings, and leave no trace"),
                       CLIExample("peelgood print -p Brother_D5G936714 front.pdf back.pdf", "Tape labels that carry their own size, cut and ink"),
                   ]),
        CLICommand("preview", group: .labels, summary: "Make the label without printing",
                   discussion: "Writes the label PDF and one PNG per page, then lists them. Nothing is sent to a printer. The app's rules apply as they do for print, so the preview shows what print will do. For a file set it lists the pages in the order they print and writes them all to one PDF.",
                   arguments: [files],
                   options: layout + [rules, noRules, fileSet, noFileSettings, CLIOption("out", short: "o", value: "DIR", help: "Folder for the files. Default: a temporary folder.", completion: .directory),
                                      CLIOption("open", help: "Open the label PDF in Preview when done.")],
                   examples: [
                       CLIExample("peelgood preview label.pdf", "Write the label PDF and PNGs to a temporary folder"),
                       CLIExample("peelgood preview photo.jpg --ink photo -o out", "Dithered, into ./out"),
                       CLIExample("peelgood preview label.pdf --json | jq '.files[0].pdf'", "The PDF's path, for scripts"),
                       CLIExample("peelgood preview batch-*.pdf --file-set orders.json", "Try a file set before you add it"),
                   ]),
        CLICommand("test-label", group: .labels, summary: "Print a calibration label",
                   discussion: "A border 2 mm in, rulers and a QR code. Use it to check offset and scale, then set a nudge in the app.",
                   options: [printer, size, nudge, darkness, printSpeed, cut, copies, dryRun, out],
                   examples: [
                       CLIExample("peelgood test-label", "On your label printer at its size"),
                       CLIExample("peelgood test-label --size 2x1 --dry-run", "Check a small roll without printing"),
                   ]),
        CLICommand("step-wedge", aliases: ["wedge"], group: .labels, summary: "Print a gray ramp to compare ink modes",
                   discussion: "Steps from white to black in 10% stops, plus a smooth gradient. Print it once per ink mode to pick one for photos.",
                   options: [printer, size, ink, cutoff, toneGamma, nudge, darkness, printSpeed, cut, copies, dryRun, out],
                   examples: [
                       CLIExample("peelgood step-wedge --ink photo", "See how dithering renders grays"),
                       CLIExample("peelgood step-wedge --ink crisp --cutoff 40 --dry-run", "Try a lower cutoff without printing"),
                   ]),
        CLICommand("info", group: .labels, summary: "Show the print settings saved in files",
                   discussion: "Reads the Peel Good label metadata in each PDF, SVG or PNG: the tape or label it's for, its cut, ink and codes, and anything Peel Good ignores in it. Nothing is printed. The format is described in docs/label-print-metadata.md.",
                   arguments: [files],
                   examples: [CLIExample("peelgood info front.pdf", "What front.pdf says about printing it"),
                              CLIExample("peelgood info *.svg --json", "For scripts")]),
        CLICommand("printers", aliases: ["ls"], group: .printers, summary: "List printers",
                   options: [CLIOption("names", help: "Queue names only, one per line.")],
                   examples: [CLIExample("peelgood printers", "Every printer, label printers marked"),
                              CLIExample("peelgood printers --json", "For scripts")]),
        CLICommand("add-brother", group: .printers, summary: "Add a Brother P-touch printer to the app",
                   discussion: "Asks the running app to add a Brother tape printer, as Settings > Printers > Add Brother Printer does. Needs the app's HTTP API on (Settings > API). A printer added over USB and again by address is one printer with both connections. Nothing prints.",
                   arguments: [CLIArgument("target", help: "usb for the one on USB (usb/ID for one of several), or its address or host name.")],
                   examples: [CLIExample("peelgood add-brother usb", "The one plugged in"),
                              CLIExample("peelgood add-brother 192.168.1.60", "On the network")]),
        CLICommand("remove-brother", group: .printers, summary: "Remove a Brother printer from the app",
                   discussion: "Asks the running app to forget a Brother printer and its settings there. The printer isn't changed. Needs the app's HTTP API on.",
                   arguments: [CLIArgument("printer", help: "Name, display name or serial number.", completion: .printers)],
                   examples: [CLIExample("peelgood remove-brother Brother_D5G936714", "Forget it")]),
        CLICommand("sizes", group: .printers, summary: "List label sizes a printer takes",
                   arguments: [CLIArgument("printer", help: "Printer queue. Default: your label printer.", optional: true, completion: .printers)],
                   options: [CLIOption("names", help: "Supported sizes only, one per line.")],
                   examples: [CLIExample("peelgood sizes", "Sizes for your label printer"),
                              CLIExample("peelgood sizes Label_Printer --json", "For a named printer, as JSON")]),
        CLICommand("file-sets", group: .app, summary: "List file sets",
                   discussion: "A file set prints files that belong together as one job, page by page in groups: for each order its note, then its label. It's JSON with these fields. name: what you call it. files: a regular expression for the file name, where group 1 is what the files share and group 2 says which file it is. order: the group 2 values, in print order. keys: regular expressions for page text, each with a group; pages where the same key finds the same value print together, and earlier keys win. wait: seconds a watched folder holds a file for the others, 1 to 60, 3 if left out. isEnabled: false turns it off. Every page prints once, and pages that match nothing print last.",
                   examples: [CLIExample("peelgood file-sets", "What the app has"),
                              CLIExample("peelgood file-sets --json", "As JSON")]),
        CLICommand("add-file-set", group: .app, summary: "Add or change a file set in the app",
                   discussion: "Asks the running app to save the file set in a JSON file, in place of one with the same name. Needs the app's HTTP API on (Settings > API). `peelgood help file-sets` describes the file, and `peelgood preview --file-set` tries it first.",
                   arguments: [CLIArgument("file", help: "JSON file with one file set.", completion: .file)],
                   examples: [CLIExample("peelgood add-file-set orders.json", "Save it")]),
        CLICommand("remove-file-set", group: .app, summary: "Delete a file set from the app",
                   discussion: "Asks the running app to delete a file set. Needs the app's HTTP API on.",
                   arguments: [CLIArgument("name", help: "The set's name.")],
                   examples: [CLIExample("peelgood remove-file-set Orders", "Delete it")]),
        CLICommand("doctor", group: .app, summary: "Check printers, CUPS, the app and its API",
                   discussion: "Runs read-only checks and says what to fix. Exits 5 when a check fails.",
                   examples: [CLIExample("peelgood doctor", "Check everything")]),
        CLICommand("history", group: .app, summary: "List recent prints",
                   discussion: "Labels the app and `peelgood print` printed, newest first. They're kept in \(AppIdentity.supportFolderDisplay)/History.",
                   options: [CLIOption("limit", short: "n", value: "N", help: "How many. Default 10."),
                             CLIOption("paths", help: "Full paths only, one per line.")],
                   examples: [CLIExample("peelgood history", "The last 10 prints"),
                              CLIExample("peelgood preview \"$(peelgood history -n 1 --paths)\"", "Preview the last label again")]),
        CLICommand("version", group: .app, summary: "Show the version",
                   examples: [CLIExample("peelgood version --json", "Version and paths as JSON")]),
        CLICommand("completions", group: .shell, summary: "Print a shell completion script",
                   discussion: "Homebrew installs completions for you. Otherwise add the line for your shell.",
                   arguments: [CLIArgument("shell", help: "zsh, bash or fish.", choices: Completions.Shell.allCases.map(\.rawValue))],
                   examples: [
                       CLIExample(Completions.Shell.zsh.installLine, "zsh: add to ~/.zshrc"),
                       CLIExample(Completions.Shell.bash.installLine, "bash: add to ~/.bash_profile"),
                       CLIExample(Completions.Shell.fish.installLine, "fish: run once"),
                   ]),
        CLICommand("help", group: .shell, summary: "Help for a command",
                   arguments: [CLIArgument("command", help: "A command name.", optional: true,
                                           choices: ["print", "preview", "info", "test-label", "step-wedge", "printers", "add-brother", "remove-brother", "sizes", "file-sets", "add-file-set", "remove-file-set", "doctor", "history", "version", "completions"])],
                   examples: [CLIExample("peelgood help print", "Options and examples for print")]),
        CLICommand("man-page", group: .shell, summary: "Print the man page in roff",
                   options: [CLIOption("release", value: "VERSION", help: "Version to print in the footer.", hidden: true)], hidden: true),
    ]

    public static var visibleCommands: [CLICommand] { commands.filter { !$0.hidden } }

    public static func command(_ name: String) -> CLICommand? {
        commands.first { $0.name == name || $0.aliases.contains(name) }
    }

    public static let environment: [(name: String, help: String)] = [
        ("PEELGOOD_PRINTER", "Printer to use when --printer isn't given."),
        ("NO_COLOR", "Turns off color, like --no-color."),
        ("CLICOLOR_FORCE", "Color even when output isn't a terminal."),
        ("PEELGOOD_DEFAULTS_DOMAIN", "Settings domain to read defaults from. Only Reprint Last Label is written back. Default \(AppIdentity.bundleID); none turns it off."),
        ("PEELGOOD_SUPPORT_DIR", "The app's data folder. Default \(AppIdentity.supportFolderDisplay)."),
    ]

    /// The old flag-only form, still accepted.
    public static let legacy: [(old: String, new: String)] = [
        ("peelgood file.pdf --print", "peelgood print file.pdf"),
        ("peelgood file.pdf --dry-run", "peelgood print file.pdf --dry-run"),
        ("peelgood file.pdf", "peelgood preview file.pdf -o out"),
        ("peelgood --list-printers", "peelgood printers"),
        ("peelgood --list-sizes --printer P", "peelgood sizes P"),
        ("peelgood --test-label --print", "peelgood test-label"),
        ("peelgood --step-wedge --print", "peelgood step-wedge"),
    ]
}
