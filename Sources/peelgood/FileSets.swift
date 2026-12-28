import Foundation
import PeelGoodCLI
import PeelGoodCore
import PeelGoodShared

/// file-sets, add-file-set and remove-file-set. Listing reads the app's rules file; the running app makes the
/// changes, over its HTTP API, because it keeps the rules in memory and saves them itself.
struct FileSetCommand {
    let ctx: Context

    func list() -> ExitCode {
        let sets = RuleBook.load(from: AppPaths.rulesFile, setAsideBroken: false)?.fileSets ?? []
        if ctx.json { ctx.emit(sets); return .ok }
        let s = ctx.out
        if sets.isEmpty { ctx.say("No file sets. `\(ctx.tool) help add-file-set` shows how to add one") }
        for set in sets {
            ctx.say("\(s.bold(set.name))\(set.isEnabled ? "" : s.dim(" (off)"))")
            ctx.say("  \(s.dim("files")) \(set.files)")
            ctx.say("  \(s.dim("order")) \(set.order.joined(separator: ", "))")
            for key in set.keys { ctx.say("  \(s.dim("key"))   \(key)") }
        }
        return .ok
    }

    func add(_ path: String) throws -> ExitCode {
        let set = try Self.read(path)
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(set)) as? [String: Any]
        let reply = try ctx.askApp("POST", "/v1/file-sets", body: body)
        if ctx.json { ctx.emit(JSONSerializationBox(reply as? [String: Any] ?? [:])); return .ok }
        ctx.say("\(ctx.out.ok) \(ctx.out.green("Saved \(set.name)"))")
        return .ok
    }

    func remove(_ name: String) throws -> ExitCode {
        let reply = try ctx.askApp("DELETE", "/v1/file-sets/" + Context.escaped(name), body: nil)
        let message = (reply as? [String: Any])?["message"] as? String ?? "Deleted \(name)"
        if ctx.json { ctx.emit(JSONSerializationBox(["message": message])); return .ok }
        ctx.say("\(ctx.out.ok) \(message)")
        return .ok
    }

    /// A file set from a JSON file, checked.
    static func read(_ path: String) throws -> FileSet {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard let data = try? Data(contentsOf: url) else { throw CLIError("can't read \(tilde(url.path))", code: .input) }
        do {
            let set = try JSONDecoder().decode(FileSet.self, from: data)
            try set.check()
            return set
        } catch let e as OptionError {
            throw CLIError(e.message, code: .input)
        } catch {
            throw CLIError("\(url.lastPathComponent) isn't a file set", hint: "It's JSON with name, files, order and keys, as the README shows.", code: .input)
        }
    }
}
