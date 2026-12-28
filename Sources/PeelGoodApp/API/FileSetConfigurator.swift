import FermiumAPI
import Foundation
import LabelKit
import PeelGoodCore

/// File sets over MCP, the HTTP API and the command line. There's no editor in Settings.
extension AppConfigurator {
    func listFileSets() throws -> [[String: Any]] { try rules.fileSets.map(Self.object) }

    /// Adds a set, or changes the one with that name: fields left out keep their value.
    func saveFileSet(_ input: [String: Any]) throws -> [String: Any] {
        guard let name = input["name"] as? String, !name.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw APIError.badRequest("A file set needs a name", code: "invalid_file_set")
        }
        let known = Set(FileSet.fields)
        if let extra = input.keys.sorted().first(where: { !known.contains($0) }) {
            throw APIError.badRequest("A file set has no \(extra). Use \(FileSet.fields.joined(separator: ", "))", code: "invalid_file_set")
        }
        let i = rules.fileSets.firstIndex { $0.isNamed(name) }
        var merged = try i.map { try Self.object(rules.fileSets[$0]) } ?? [:]
        merged.merge(input) { _, new in new }
        let set: FileSet
        do {
            set = try JSONDecoder().decode(FileSet.self, from: JSONSerialization.data(withJSONObject: merged))
        } catch {
            throw APIError.badRequest("That isn't a valid file set: \(Self.describe(error))", code: "invalid_file_set")
        }
        try Self.option { try set.check() }
        if let i { rules.fileSets[i] = set } else { rules.fileSets.append(set) }
        Log.notice(.api, "\(i == nil ? "added" : "changed") file set \(set.name): \(Self.dump(set))")
        return try Self.object(set)
    }

    func deleteFileSet(_ name: String) throws -> String {
        guard let i = rules.fileSets.firstIndex(where: { $0.isNamed(name) }) else {
            throw APIError.notFound("No file set named \(name)", code: "file_set_not_found")
        }
        let set = rules.fileSets.remove(at: i)
        Log.notice(.api, "deleted file set \(set.name): \(Self.dump(set))")
        return "Deleted \(set.name)"
    }
}
