import AppKit
import LabelKit
import PeelGoodCore
import SwiftUI

/// The sheet for one rule: "If [all] of these are true … Then print it on …". Edits a copy; OK commits.
struct RuleEditorView: View {
    let printers: [PrinterInfo]
    /// The default printer, whose sizes apply when the rule doesn't pick a printer.
    let current: PrinterInfo?
    /// A printer's own settings, shown as "Default (…)".
    let defaults: (PrinterInfo) -> LabelOptions
    /// The Store's settings, for General's Finder tag. Nil in previews: tagging off.
    let settings: AppSettings?
    let onCommit: (Rule) -> Void
    @State private var draft: Rule
    @Environment(\.dismiss) private var dismiss

    init(rule: Rule, printers: [PrinterInfo], current: PrinterInfo?,
         defaults: @escaping (PrinterInfo) -> LabelOptions = { _ in LabelOptions() }, settings: AppSettings? = nil,
         onCommit: @escaping (Rule) -> Void) {
        // A rule may name its printer by display name; the picker's tags are queue names.
        var rule = rule
        if let name = rule.outcome.printer, let p = PrinterResolver.match(name, in: printers) { rule.outcome.printer = p.name }
        _draft = State(initialValue: rule)
        self.printers = printers
        self.current = current
        self.defaults = defaults
        self.settings = settings
        self.onCommit = onCommit
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $draft.name, prompt: Text(suggestedName))
                }
                conditionsSection
                OutcomeSections(outcome: $draft.outcome, printers: printers, current: current, defaults: defaults, settings: settings)
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if !draft.incompleteConditions.isEmpty {
                    Label("Fill in or remove the marked conditions", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("OK") {
                    var rule = draft
                    if rule.name.trimmingCharacters(in: .whitespaces).isEmpty { rule.name = suggestedName }
                    onCommit(rule)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.incompleteConditions.isEmpty || draft.conditions.isEmpty)
            }
            .padding(16)
        }
        .frame(width: 600, height: 700)
    }

    /// "Comes from amazon.com", from the first condition.
    private var suggestedName: String {
        guard let first = draft.conditions.first, first.isComplete else { return "Untitled Rule" }
        let p = RuleSummary.phrase(first)
        return p.prefix(1).uppercased() + p.dropFirst()
    }

    private var conditionsSection: some View {
        Section {
            ForEach($draft.conditions) { $condition in
                ConditionRow(condition: $condition, canRemove: draft.conditions.count > 1,
                             onAdd: { insert(after: condition.id) },
                             onRemove: { draft.conditions.removeAll { $0.id == condition.id } })
            }
        } header: {
            HStack(spacing: 6) {
                Text("If")
                Picker("Match", selection: $draft.matchAll) {
                    Text("all").tag(true)
                    Text("any").tag(false)
                }
                .labelsHidden().fixedSize()
                .accessibilityLabel("Match all or any conditions")
                Text("of these are true:")
            }
            .font(.body).foregroundStyle(.primary)
            .textCase(nil)
        }
    }

    private func insert(after id: RuleCondition.ID) {
        let i = (draft.conditions.firstIndex { $0.id == id } ?? draft.conditions.count - 1) + 1
        // A new row starts on a field the rule doesn't use yet.
        let used = Set(draft.conditions.map(\.field))
        let field = RuleCondition.Field.allCases.first { !used.contains($0) } ?? .name
        draft.conditions.insert(field.starter, at: i)
    }
}

/// "[Source website] [is] [amazon.com ×]  (−)(+)"
struct ConditionRow: View {
    @Binding var condition: RuleCondition
    let canRemove: Bool
    let onAdd: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Picker("Field", selection: Binding(get: { condition.field }, set: { condition.change(to: $0) })) {
                ForEach(RuleCondition.Field.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden().fixedSize()

            if condition.field.ops.count > 1 {
                Picker("Comparison", selection: $condition.op) {
                    ForEach(condition.field.ops, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
            } else {
                Text(condition.op.title)
            }

            value.frame(maxWidth: .infinity, alignment: .leading)

            if !condition.isComplete {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help(condition.field == .folder ? "Choose a folder" : "Add at least one value")
                    .accessibilityLabel("Incomplete condition")
            }
            Button(action: onRemove) { Image(systemName: "minus.circle.fill") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .disabled(!canRemove)
                .help("Remove condition").accessibilityLabel("Remove condition")
            Button(action: onAdd) { Image(systemName: "plus.circle.fill") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .help("Add condition").accessibilityLabel("Add condition")
        }
    }

    @ViewBuilder private var value: some View {
        let field = condition.field
        if !condition.op.takesValue {
            EmptyView()
        } else if field.usesTokens {
            TokenField(tokens: $condition.values, placeholder: field.tokenPlaceholder,
                       normalize: field == .source ? RuleContext.normalizedDomain : { $0.trimmingCharacters(in: .whitespaces) })
                .accessibilityLabel(field.title)
        } else if field == .pageCount {
            HStack(spacing: 4) {
                TextField("Pages", value: $condition.number, format: .number)
                    .labelsHidden().frame(width: 44).multilineTextAlignment(.trailing)
                Stepper("Pages", value: $condition.number, in: 0...999).labelsHidden()
                Text(condition.number == 1 ? "page" : "pages")
            }
        } else if field == .folder {
            HStack(spacing: 6) {
                if let path = condition.values.first, !path.isEmpty {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 16, height: 16)
                    Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        .help(path)
                }
                Button("Choose…") { chooseFolder() }
            }
        } else {
            Picker(field.title, selection: Binding(get: { condition.values.first ?? "" }, set: { condition.values = [$0] })) {
                ForEach(field.choices, id: \.0) { Text($0.1).tag($0.0) }
            }
            .labelsHidden().fixedSize()
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        if let path = condition.values.first { panel.directoryURL = URL(fileURLWithPath: path) }
        if panel.runModal() == .OK, let url = panel.url { condition.values = [url.path] }
    }
}

/// "Then print it": printer, size, scaling, ink, what happens, copies; then the Finder tag.
/// Every field starts at Default and says what it inherits.
struct OutcomeSections: View {
    @Binding var outcome: RuleOutcome
    let printers: [PrinterInfo]
    let current: PrinterInfo?
    let defaults: (PrinterInfo) -> LabelOptions
    var settings: AppSettings? = nil

    private var targetPrinter: PrinterInfo? {
        outcome.printer.flatMap { PrinterResolver.match($0, in: printers) } ?? (outcome.printer == nil ? current : nil)
    }

    private var sizes: [LabelSize] {
        guard let p = targetPrinter else { return SizeCatalog.standard.filter { $0.width >= 2 } }
        return SizeCatalog.entries(for: p).filter(\.isSupported).map(\.size)
    }

    /// "Default (4 × 6 in)", from the target printer's settings.
    private func inherited(_ value: (LabelOptions) -> String) -> String {
        targetPrinter.map { "Default (\(value(defaults($0))))" } ?? "Default"
    }

    var body: some View {
        Section("Then print it") {
            Picker("Printer", selection: $outcome.printer) {
                Text(current.map { "Default printer (\($0.displayName))" } ?? "Default printer").tag(String?.none)
                Divider()
                ForEach(printers, id: \.name) { p in
                    Label(p.displayName, systemImage: p.isLabelPrinter ? "printer.dotmatrix" : "photo").tag(Optional(p.name))
                }
                if let name = outcome.printer, !printers.contains(where: { $0.name == name }) {
                    Text(RuleSummary.printerName(name, printers: printers)).tag(Optional(name))
                }
            }

            LabeledContent("Label size") {
                SizePopUp(selection: Binding(get: { outcome.labelSize }, set: { outcome.size = $0?.description }), sizes: sizes,
                          defaultTitle: inherited { $0.size.primary },
                          unsupported: outcome.labelSize.flatMap { sizes.contains($0) ? nil : ($0, "Not supported by this printer") })
            }

            Picker("Scaling", selection: $outcome.fit) {
                Text(inherited { $0.fit.title }).tag(FitMode?.none)
                Divider()
                ForEach(FitMode.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }

            if outcome.fit == .direct {
                LabeledContent("Scale") {
                    HStack {
                        Toggle("Printer's", isOn: Binding(get: { outcome.scale == nil }, set: { outcome.scale = $0 ? nil : 100 }))
                            .toggleStyle(.checkbox)
                        if outcome.scale != nil {
                            NumberField(value: Binding(get: { outcome.scale ?? 100 },
                                                       set: { outcome.scale = min(max($0, Limits.scalePercent.lowerBound), Limits.scalePercent.upperBound) }),
                                        range: Limits.scalePercent, step: 1, decimals: 0, unit: "%")
                        }
                    }
                }
                .help("100% prints 1 mm on the page as 1 mm on the label")
            }

            if outcome.fit == .cover {
                LabeledContent("Enlarge for barcodes") {
                    HStack {
                        Toggle("Printer's", isOn: Binding(get: { outcome.coverGrowth == nil }, set: { outcome.coverGrowth = $0 ? nil : LabelOptions.defaultCoverGrowth }))
                            .toggleStyle(.checkbox)
                        if outcome.coverGrowth != nil {
                            NumberField(value: Binding(get: { outcome.coverGrowth ?? LabelOptions.defaultCoverGrowth }, set: { outcome.coverGrowth = $0 }),
                                        range: Limits.coverGrowth, step: 1, decimals: 0, unit: "%")
                        }
                    }
                }
                .help("The most a label may grow to line its barcodes up with the printer's dots")
            }

            Toggle("Snap barcodes to the printer's dots", isOn: Binding(get: { outcome.snap ?? true }, set: { outcome.snap = $0 ? nil : false }))
                .help("Lines barcode bars up with the printer's dots")

            Picker("Ink", selection: $outcome.ink) {
                Text(inherited { $0.ink.title }).tag(InkMode?.none)
                Divider()
                ForEach(InkMode.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            .disabled(targetPrinter.map { !$0.isLabelPrinter } ?? false)
            .help("Label printers only")

            if targetPrinter?.isTapePrinter == true || outcome.cut != nil {
                Picker("Cutting", selection: $outcome.cut) {
                    Text(inherited { $0.cut.title }).tag(Brother.Cut?.none)
                    Divider()
                    ForEach(Brother.Cut.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                .help("Tape printers only")
            }

            VStack(alignment: .leading, spacing: 4) {
                Picker("When a file matches", selection: $outcome.action) {
                    Text("Default").tag(RuleAction?.none)
                    Divider()
                    ForEach(RuleAction.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                Text(actionNote).font(.caption).foregroundStyle(.secondary)
            }

            LabeledContent("Copies") {
                HStack(spacing: 4) {
                    Text("\(outcome.copies)").monospacedDigit()
                    Stepper("Copies", value: $outcome.copies, in: Limits.copies).labelsHidden()
                }
            }
        }

        Section("After printing") {
            VStack(alignment: .leading, spacing: 4) {
                Picker("Finder tag", selection: Binding(get: { TagMode(outcome.tag) }, set: { mode in
                    switch mode {
                    case .general: outcome.tag = .general
                    case .none: outcome.tag = .none
                    case .custom: outcome.tag = .custom(outcome.tag.custom ?? FinderTag(name: general.tag.name, color: general.tag.color))
                    }
                })) {
                    Text("Default (\(general.on ? general.tag.name : "None"))").tag(TagMode.general)
                    Text("None").tag(TagMode.none)
                    Text("Custom").tag(TagMode.custom)
                }
                if !general.on {
                    Text("Finder tags are off in General").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let tag = outcome.tag.custom {
                HStack {
                    TextField("Tag", text: Binding(get: { tag.name }, set: { outcome.tag = .custom(FinderTag(name: $0, color: tag.color)) }))
                    TagColorDots(color: Binding(get: { tag.color }, set: { outcome.tag = .custom(FinderTag(name: tag.name, color: $0)) }))
                }
                .padding(.leading, 20)
                .disabled(!general.on)
            }
        }
    }

    private enum TagMode: Hashable {
        case general, none, custom
        init(_ t: RuleTag) {
            switch t {
            case .general: self = .general
            case .none: self = .none
            case .custom: self = .custom
            }
        }
    }

    /// General > After Printing: whether tagging is on, and its tag.
    private var general: (on: Bool, tag: FinderTag) {
        guard let settings else { return (false, FinderTag(name: AppSettings.Default.tagName, color: AppSettings.Default.tagColor)) }
        return (settings.tagAfterPrint, settings.generalTag)
    }

    private var actionNote: String {
        switch outcome.action {
        case nil: "Follows Before printing in General\nFiles in watched folders follow New files"
        case .print?: "You can still cancel during the countdown"
        case .review?: "Check the labels, then click Print"
        case .ask?: "Files in watched folders send a notification\nOther files show the preview"
        }
    }
}

extension FinderTag.Color {
    var swatch: SwiftUI.Color {
        switch self {
        case .none: .secondary
        case .gray: .gray
        case .green: .green
        case .purple: .purple
        case .blue: .blue
        case .yellow: .yellow
        case .red: .red
        case .orange: .orange
        }
    }
}

/// `NSTokenField` for domains, names and code text. Commas or Return finish a token.
struct TokenField: NSViewRepresentable {
    @Binding var tokens: [String]
    var placeholder: String
    var normalize: (String) -> String

    func makeNSView(context: Context) -> NSTokenField {
        let field = NSTokenField()
        field.delegate = context.coordinator
        field.placeholderString = placeholder
        field.tokenStyle = .rounded
        field.objectValue = tokens
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTokenField, context: Context) {
        context.coordinator.parent = self
        guard field.currentEditor() == nil, (field.objectValue as? [String]) != tokens else { return }
        field.objectValue = tokens
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTokenFieldDelegate {
        var parent: TokenField
        init(_ parent: TokenField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) { sync(note) }
        func controlTextDidEndEditing(_ note: Notification) { sync(note) }

        func tokenField(_ tokenField: NSTokenField, shouldAdd tokens: [Any], at index: Int) -> [Any] {
            tokens.compactMap { ($0 as? String).map(parent.normalize) }.filter { !$0.isEmpty }
        }

        private func sync(_ note: Notification) {
            guard let field = note.object as? NSTokenField else { return }
            let values = (field.objectValue as? [String] ?? []).map(parent.normalize).filter { !$0.isEmpty }
            if values != parent.tokens { parent.tokens = values }
        }
    }
}
