import FermiumAPI
import Foundation
@testable import PeelGoodApp

struct ToolOutcome {
    var isError: Bool?
    var parts: [MCPToolResult.Part]

    var text: String {
        parts.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
    }

    var imageCount: Int {
        parts.filter { if case .png = $0 { true } else { false } }.count
    }
}

func callTool(_ name: String, _ arguments: JSONValue = [:]) async -> ToolOutcome {
    guard let tool = MCPTools.tools.first(where: { $0.name == name }) else {
        return ToolOutcome(isError: true, parts: [.text("No tool named \(name).")])
    }
    do {
        let result = try await tool.call(arguments)
        return ToolOutcome(isError: result.isError ? true : nil, parts: result.parts)
    } catch let e as APIError {
        return ToolOutcome(isError: true, parts: [.text("\(e.message) (\(e.code))")])
    } catch {
        return ToolOutcome(isError: true, parts: [.text("\(error)")])
    }
}
