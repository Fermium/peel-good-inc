import Foundation
import LabelKit

/// The printer a print should go to can't take it. The print waits or fails; it never goes to another printer.
public enum PrinterUnavailable: Error, Equatable, LocalizedError, CustomStringConvertible {
    /// The printer chosen in the app.
    case chosen(String)
    case rule(String, printer: String)
    /// The printer is there but doesn't take the rule's size.
    case size(LabelSize, rule: String, printer: String)
    /// The printer the last label went to.
    case last(String)

    public var message: String {
        switch self {
        case .chosen(let printer), .last(let printer): "Peel Good can't print to \(printer)"
        case .rule(let rule, let printer): "Peel Good can't print to \(printer), the printer for “\(rule)”"
        case .size(let size, let rule, let printer): "\(printer) can't take \(size.primary) labels, the size for “\(rule)”"
        }
    }

    public var fix: String {
        switch self {
        case .chosen: "Connect the printer or choose another in Settings"
        case .rule: "Connect the printer or change the rule"
        case .size: "Change the rule's size or printer"
        case .last: "Connect the printer and try again"
        }
    }

    public var description: String { "\(message)\n\(fix)" }
    public var errorDescription: String? { message }
    public var recoverySuggestion: String? { fix }
}
