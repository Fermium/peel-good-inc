import FermiumAPI
import Foundation
import os
import PeelGoodCore

@MainActor
protocol LabelService: AnyObject {
    func printers() -> [APIPrinter]
    func sizes(printer: String) throws -> [APISize]
    func print(files: [URL], request: APIPrintRequest, source: String) async throws -> APIJob
    func preview(files: [URL], request: APIPrintRequest) async throws -> APIPreview
    func printClipboard(request: APIPrintRequest) async throws -> APIJob
    func reprintLast(copies: Int?) async throws -> APIJob
    func jobs() -> [APIJob]
    nonisolated var board: JobBoard { get }
}

final class JobBoard: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [APIJob]())
    var jobs: [APIJob] { lock.withLock { $0 } }
    func set(_ jobs: [APIJob]) { lock.withLock { $0 = jobs } }
}

enum JobBoardSlot {
    private static let slot = OSAllocatedUnfairLock<JobBoard?>(initialState: nil)
    static var board: JobBoard? { slot.withLock { $0 } }
    static func set(_ board: JobBoard?) { slot.withLock { $0 = board } }
}

struct APIPrinter: Codable, Sendable, Equatable {
    var name: String
    var displayName: String
    var model: String
    var isDefault: Bool
    var isLabelPrinter: Bool
    var state: String
    var size: String
    var fit: String
    var ink: String
    var scale: Double? = nil
    var darkness: Int? = nil
    var printSpeed: Int? = nil
}

struct APISize: Codable, Sendable, Equatable {
    var size: String
    var display: String
    var widthInches: Double
    var heightInches: Double
    var source: String
    var supported: Bool
    var reason: String?
    var current: Bool
}

struct APIPrintRequest: Codable, Sendable, Equatable {
    var path: String?
    var printer: String?
    var size: String?
    var fit: String?
    var ink: String?
    var copies: Int?
    var scale: Double?
    var rotate: String?
    var snap: Bool?

    init(path: String? = nil, printer: String? = nil, size: String? = nil, fit: String? = nil, ink: String? = nil, copies: Int? = nil,
         scale: Double? = nil, rotate: String? = nil, snap: Bool? = nil) {
        self.scale = scale
        self.snap = snap
        self.rotate = Self.given(rotate)
        self.path = Self.given(path)
        self.printer = Self.given(printer)
        self.size = Self.given(size)
        self.fit = Self.given(fit)
        self.ink = Self.given(ink)
        self.copies = copies
    }

    static func given(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    var normalized: APIPrintRequest {
        APIPrintRequest(path: path, printer: printer, size: size, fit: fit, ink: ink, copies: copies, scale: scale, rotate: rotate, snap: snap)
    }
}

struct APICode: Codable, Sendable, Equatable {
    var symbology: String
    var payload: String
    var scannable: Bool
    var severity: String?
    var message: String?
}

struct APIJob: Codable, Sendable, Equatable, Identifiable {
    enum Status: String, Codable, Sendable { case printed, cancelled, failed, waiting }

    var id: String
    var created: Date
    var source: String

    enum Source {
        static let upload = "upload", localFile = "file", clipboard = "clipboard", reprint = "reprint"
    }

    var redacted: APIJob {
        var job = self
        job.savedPDF = nil
        if job.error != nil { job.error = "Printing failed." }
        return job
    }
    var status: Status
    var files: [String]
    var printer: String
    var size: String
    var copies: Int
    var labels: Int
    var codesFound: Int
    var codesVerified: Int
    var codesMissing: [String]
    var warnings: [String]
    var savedPDF: String?
    var printerJobID: String?
    var error: String?
    var rule: String?
    var action: String?
    var labelDetails: [APILabelInfo]?
    var printOrder: [String]?
}

struct APILabelInfo: Codable, Sendable, Equatable {
    var index: Int
    var ink: String
    var scalePercent: Double
    var rotated: Bool
    var fit: String?
    var clippedMM: APIClip?
    var trimmed: Bool?
    var placement: String?
    var codes: [APICode]
    var warnings: [String]

    init(index: Int, ink: String, scalePercent: Double, rotated: Bool, fit: String? = nil, trimmed: Bool? = nil,
         placement: String? = nil, clippedMM: APIClip? = nil, codes: [APICode], warnings: [String]) {
        self.clippedMM = clippedMM
        self.index = index
        self.ink = ink
        self.scalePercent = scalePercent
        self.rotated = rotated
        self.fit = fit
        self.trimmed = trimmed
        self.placement = placement
        self.codes = codes
        self.warnings = warnings
    }
}

struct APIClip: Codable, Sendable, Equatable {
    var left: Double
    var right: Double
    var top: Double
    var bottom: Double
}

struct APILabelPreview: Codable, Sendable, Equatable {
    var info: APILabelInfo
    var width: Int
    var height: Int
    var png: Data?

    init(_ info: APILabelInfo, width: Int, height: Int, png: Data?) {
        self.info = info
        self.width = width
        self.height = height
        self.png = png
    }

    private enum CodingKeys: String, CodingKey { case width, height, png }

    init(from decoder: Decoder) throws {
        info = try APILabelInfo(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = try c.decode(Int.self, forKey: .width)
        height = try c.decode(Int.self, forKey: .height)
        png = try c.decodeIfPresent(Data.self, forKey: .png)
    }

    func encode(to encoder: Encoder) throws {
        try info.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encodeIfPresent(png, forKey: .png)
    }
}

struct APIPreview: Codable, Sendable, Equatable {
    var printer: String
    var size: String
    var rule: String?
    var copies: Int
    var action: String
    var labels: Int
    var codesFound: Int
    var codesVerified: Int
    var codesMissing: [String]
    var warnings: [String]
    var printOrder: [String]?
    var images: [APILabelPreview]
}

struct APIHealth: Codable, Sendable {
    var status: String
    var version: String
    var http: Bool
    var mcp: Bool
    var port: Int
}

extension APIError {
    static func unprocessable(_ message: String, code: String = "unprocessable") -> APIError { .init(status: 422, code: code, message: message) }
    static func failed(_ message: String, code: String = "print_failed") -> APIError { .init(status: 500, code: code, message: message) }

    init(_ e: OptionError) {
        self.init(status: e.isUnsupported ? 422 : 400, code: e.code, message: e.message)
    }

    init(_ e: PrinterUnavailable) {
        if case .size = e {
            self = .unprocessable(e.description, code: "unsupported_size")
        } else {
            self = .notFound(e.description, code: "printer_not_found")
        }
    }
}

extension APIPrintRequest {
    var overrides: OptionOverrides { OptionOverrides(size: size, fit: fit, ink: ink, rotation: rotate, snapCodes: snap, scalePercent: scale) }
}

struct APIErrorBody: Codable, Sendable {
    struct Detail: Codable, Sendable {
        var code: String
        var message: String
    }
    var error: Detail
}
