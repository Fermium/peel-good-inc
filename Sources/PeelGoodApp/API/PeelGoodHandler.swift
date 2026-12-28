import CoreGraphics
import FermiumAPI
import Foundation
import os

final class PeelGoodHandler: APIHandler {
    private let board: @Sendable () -> JobBoard?
    private let state = OSAllocatedUnfairLock<APIServerState?>(initialState: nil)

    init(board: @escaping @Sendable () -> JobBoard?) {
        self.board = board
    }

    func attach(_ state: APIServerState) {
        self.state.withLock { $0 = state }
    }

    func handle(_ request: APIRequest, route: Endpoint, params: [String: String]) async -> APIReply {
        switch route.operationID {
        case "health":
            let s = state.withLock { $0?.snapshot } ?? APIServerState.Snapshot()
            return .json(APIHealth(status: "ok", version: PeelGoodAPI.appVersion, http: s.http, mcp: s.mcp, port: s.port))
        case "listJobs":
            guard let jobs = board() else { return Self.notReady }
            return .json(jobs.jobs.filter { $0.source == APIJob.Source.upload }.map(\.redacted))
        default:
            return await Self.dispatch(request, route: route, params: params)
        }
    }

    static let notReady = APIReply.error(.failed("Peel Good Inc. isn't ready.", code: "not_ready"))

    @MainActor
    private static func dispatch(_ r: APIRequest, route: Endpoint, params: [String: String]) async -> APIReply {
        guard let service = APIController.shared.service else { return notReady }
        do {
            switch route.operationID {
            case "listPrinters":
                return .json(service.printers())
            case "listSizes":
                return .json(try service.sizes(printer: params["name"] ?? ""))
            case "addBrotherPrinter":
                guard let c = APIController.shared.configurator else { return notReady }
                let body = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any]
                guard let target = body?["target"] as? String else {
                    throw APIError.badRequest("Send JSON like {\"target\": \"usb\"} or the printer's address.", code: "invalid_target")
                }
                let added = try await c.addBrother(target)
                return APIReply(status: 200, headers: [("Content-Type", "application/json")],
                                body: Data(AppConfigurator.json(added).utf8))
            case "removeBrotherPrinter":
                guard let c = APIController.shared.configurator else { return notReady }
                return .json(["message": try c.removeBrother(params["name"] ?? "")])
            case "listFileSets":
                guard let c = APIController.shared.configurator else { return notReady }
                return APIReply(status: 200, headers: [("Content-Type", "application/json")], body: Data(AppConfigurator.json(try c.listFileSets()).utf8))
            case "saveFileSet":
                guard let c = APIController.shared.configurator else { return notReady }
                guard let body = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] else {
                    throw APIError.badRequest("Send the file set as JSON.", code: "invalid_file_set")
                }
                return APIReply(status: 200, headers: [("Content-Type", "application/json")], body: Data(AppConfigurator.json(try c.saveFileSet(body)).utf8))
            case "deleteFileSet":
                guard let c = APIController.shared.configurator else { return notReady }
                return .json(["message": try c.deleteFileSet(params["name"] ?? "")])
            case "print":
                let input = try await APIInput.parse(r)
                var job: APIJob?
                defer { input.cleanUp(after: job) }
                job = try await service.print(files: input.files, request: input.request, source: APIJob.Source.upload)
                return .json(job!.redacted, status: job!.status == .waiting ? 202 : 200)
            case "preview":
                let input = try await APIInput.parse(r)
                defer { input.cleanUp() }
                let preview = try await service.preview(files: input.files, request: input.request)
                return try previewReply(preview, r)
            default:
                return .error(.notFound("No endpoint at \(r.path).", code: "no_endpoint"))
            }
        } catch let e as APIError {
            return .error(e.status >= 500 && !["preview_timeout", "compose_timeout"].contains(e.code) ? APIError(status: e.status, code: e.code, message: failedMessage) : e)
        } catch {
            return .error(.failed(failedMessage, code: "internal"))
        }
    }

    static let failedMessage = "Printing failed. See the Peel Good Inc. log for details."

    private static func previewReply(_ preview: APIPreview, _ r: APIRequest) throws -> APIReply {
        let wantsPNG = r.query["format"]?.lowercased() == "png" || (r.header("accept")?.lowercased().hasPrefix("image/png") ?? false)
        guard wantsPNG else { return .json(preview) }
        let index = try r.query["index"].map { try APIInput.int($0, "index") } ?? 0
        guard preview.images.indices.contains(index) else {
            throw APIError.badRequest("Index \(index) is out of range: there are \(preview.images.count) labels.", code: "invalid_index")
        }
        let image = preview.images[index]
        return APIReply(status: 200, headers: [
            ("Content-Type", "image/png"),
            ("X-Label-Count", String(preview.images.count)),
            ("X-Codes-Found", String(preview.codesFound)),
            ("X-Codes-Verified", String(preview.codesVerified)),
        ], body: image.png ?? Data())
    }
}

enum APIInput {
    struct PrintInput: Sendable {
        var files: [URL]
        var request: APIPrintRequest
        var scratch: URL?

        func cleanUp() {
            if let scratch { try? FileManager.default.removeItem(at: scratch) }
        }

        func cleanUp(after job: APIJob?) {
            guard job?.status == .waiting, let scratch else { return cleanUp() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 3600) { try? FileManager.default.removeItem(at: scratch) }
        }
    }

    static func parse(_ r: APIRequest) async throws -> PrintInput {
        try await Task.detached(priority: .userInitiated) { try parseSync(r) }.value
    }

    nonisolated static func parseSync(_ r: APIRequest) throws -> PrintInput {
        let type = r.header("content-type") ?? ""
        var request = APIPrintRequest()
        var uploads: [(name: String, data: Data)] = []

        if let boundary = Multipart.boundary(from: type) {
            let form = try Multipart(data: r.body, boundary: boundary)
            if form.field("path") != nil { throw pathRefused }
            request.printer = form.field("printer")
            request.size = form.field("size")
            request.fit = form.field("fit")
            request.ink = form.field("ink")
            request.scale = try APIPrintRequest.given(form.field("scale")).map { try number($0, "scale") }
            request.rotate = form.field("rotate")
            request.snap = try APIPrintRequest.given(form.field("snap")).map { try bool($0, "snap") }
            request.copies = try APIPrintRequest.given(form.field("copies")).map { try int($0, "copies") }
            for (i, part) in form.files.enumerated() {
                uploads.append((try uploadName(part.filename, contentType: part.contentType, index: i), part.data))
            }
        } else if type.lowercased().hasPrefix("application/json") || type.lowercased().hasPrefix("application/x-www-form-urlencoded") {
            throw APIError(status: 415, code: "upload_required", message: "Send the file as multipart form data (field file) or as the request body.")
        } else if !r.body.isEmpty {
            uploads.append((try uploadName(r.query["filename"], contentType: type, index: 0), r.body))
        }
        if r.query["path"] != nil { throw pathRefused }
        request = try merge(request, query: r.query)
        request.path = nil

        guard !uploads.isEmpty else {
            throw APIError.badRequest("Send a file as multipart form data (field file) or as the request body.", code: "no_file")
        }
        return try save(uploads, request: request)
    }

    nonisolated static let pathRefused = APIError(status: 400, code: "path_not_allowed",
                                                  message: "The HTTP API only prints files sent with the request.")

    nonisolated static func save(_ uploads: [(name: String, data: Data)], request: APIPrintRequest, local: [URL] = []) throws -> PrintInput {
        guard uploads.count + local.count <= UploadLimits.maxFiles else {
            throw APIError(status: 413, code: "too_many_files", message: "Send at most \(UploadLimits.maxFiles) files at a time.")
        }
        for u in uploads where u.data.count > UploadLimits.maxFileBytes {
            throw APIError(status: 413, code: "file_too_large", message: "\(u.name) is larger than \(UploadLimits.maxFileBytes / 1_048_576) MB.")
        }
        let folder = uploads.isEmpty ? nil : Intake.scratchFolder()
        var files = local
        do {
            for (name, data) in uploads {
                var url = folder!.appendingPathComponent(name)
                if files.contains(url) { url = folder!.appendingPathComponent("\(files.count + 1) \(name)") }
                try data.write(to: url)
                files.append(url)
            }
            let pages = files.reduce(0) { $0 + pageCount($1) }
            guard pages <= UploadLimits.maxLabels else {
                throw APIError(status: 413, code: "too_many_pages", message: "That's \(pages) labels. Send at most \(UploadLimits.maxLabels) pages at a time.")
            }
        } catch {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            throw error
        }
        return PrintInput(files: files, request: request, scratch: folder)
    }

    nonisolated static func pageCount(_ url: URL) -> Int {
        guard url.pathExtension.lowercased() == "pdf" else { return 1 }
        return CGPDFDocument(url as CFURL)?.numberOfPages ?? 1
    }

    nonisolated static func resolvePath(_ path: String) throws -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw APIError.badRequest("Path must be absolute: \(path)", code: "relative_path") }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), !isDir.boolValue else {
            throw APIError.notFound("No file at \(expanded).", code: "file_not_found")
        }
        let url = URL(fileURLWithPath: expanded)
        guard Intake.isSupported(url) else {
            throw APIError(status: 415, code: "unsupported_type", message: "\(url.lastPathComponent) isn't a PDF, SVG or image.")
        }
        return url
    }

    nonisolated static func uploadName(_ filename: String?, contentType: String?, index: Int) throws -> String {
        var name = (filename.map { ($0 as NSString).lastPathComponent } ?? "").replacingOccurrences(of: ":", with: "-")
        if name.isEmpty || name.hasPrefix(".") { name = "Upload \(index + 1)" }
        if Intake.isSupported(URL(fileURLWithPath: name)) { return name }
        guard let ext = Intake.format(mimeType: contentType)?.ext else {
            throw APIError(status: 415, code: "unsupported_type", message: "\(filename ?? "The upload") isn't a PDF, SVG or image.")
        }
        return "\(name).\(ext)"
    }

    nonisolated static func merge(_ r: APIPrintRequest, query: [String: String]) throws -> APIPrintRequest {
        let given = APIPrintRequest.given
        var r = r.normalized
        r.path = r.path ?? given(query["path"])
        r.printer = r.printer ?? given(query["printer"])
        r.size = r.size ?? given(query["size"])
        r.fit = r.fit ?? given(query["fit"])
        r.ink = r.ink ?? given(query["ink"])
        r.rotate = r.rotate ?? given(query["rotate"])
        if r.scale == nil, let z = given(query["scale"]) { r.scale = try number(z, "scale") }
        if r.snap == nil, let b = given(query["snap"]) { r.snap = try bool(b, "snap") }
        if r.copies == nil, let c = given(query["copies"]) { r.copies = try int(c, "copies") }
        return r
    }

    nonisolated static func bool(_ text: String, _ name: String) throws -> Bool {
        switch text.trimmingCharacters(in: .whitespaces).lowercased() {
        case "true", "yes", "1", "on": return true
        case "false", "no", "0", "off": return false
        default: throw APIError.badRequest("\(name) must be true or false.", code: "invalid_\(name)")
        }
    }

    nonisolated static func number(_ text: String, _ name: String) throws -> Double {
        guard let n = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")) else {
            throw APIError.badRequest("\(name) must be a number.", code: "invalid_\(name)")
        }
        return n
    }

    nonisolated static func int(_ text: String, _ name: String) throws -> Int {
        guard let n = Int(text.trimmingCharacters(in: .whitespaces)) else {
            throw APIError.badRequest("\(name) must be a whole number.", code: "invalid_\(name)")
        }
        return n
    }
}
