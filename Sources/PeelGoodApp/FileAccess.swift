import FermiumAPI
import Foundation
import LabelKit
import os

enum FileAccess {
    enum Outcome: Equatable, Sendable {
        case readable
        case failed(Int32)
        case waiting
    }

    nonisolated(unsafe) static var limit: TimeInterval = 10
    static let queue = DispatchQueue(label: "PeelGood.file-access", qos: .userInitiated, attributes: .concurrent)
    private static let overdue = OSAllocatedUnfairLock(initialState: [String: Int]())

    static func probe(_ url: URL, limit: TimeInterval = limit) async -> Outcome {
        let key = gate(for: url)
        if overdue.withLock({ ($0[key] ?? 0) > 0 }) { return .waiting }
        let call = Call()
        let path = url.path
        return await Bounded.run(on: queue, limit: limit) {
            let fd = open(path, O_RDONLY | O_CLOEXEC)
            let outcome: Outcome = fd >= 0 ? .readable : .failed(errno)
            if fd >= 0 { close(fd) }
            if call.finish() { overdue.withLock { $0[key, default: 1] -= 1; if $0[key] == 0 { $0[key] = nil } } }
            return outcome
        } fallback: {
            if call.giveUp() { overdue.withLock { $0[key, default: 0] += 1 } }
            return .waiting
        }
    }

    static func check(_ urls: [URL], limit: TimeInterval = limit) async throws {
        for url in urls {
            let outcome = await probe(url, limit: limit)
            if let error = error(for: url, outcome) {
                Log.warning(.api, "\(url.lastPathComponent): \(error.message)")
                throw error
            }
        }
    }

    static func error(for url: URL, _ outcome: Outcome) -> APIError? {
        let folder = url.deletingLastPathComponent().lastPathComponent
        switch outcome {
        case .readable:
            return nil
        case .waiting:
            return APIError(status: 503, code: "file_access_waiting", message: "macOS hasn't let Peel Good Inc. read files in \u{201C}\(folder)\u{201D} yet. It may be asking on screen: click Allow, or turn on Peel Good Inc. in System Settings > Privacy & Security > Files and Folders. Then try again. Nothing printed.")
        case .failed(let code) where code == EPERM || code == EACCES:
            return APIError(status: 403, code: "file_access_denied", message: "Peel Good Inc. isn't allowed to read files in \u{201C}\(folder)\u{201D}. Turn it on in System Settings > Privacy & Security > Files and Folders, then try again.")
        case .failed(let code):
            return APIError.unprocessable("Couldn't open \(url.lastPathComponent): \(String(cString: strerror(code))).", code: "unreadable")
        }
    }

    private static func gate(for url: URL) -> String {
        let standard = url.standardizedFileURL
        let isFolder = (try? standard.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        return (isFolder ? standard : standard.deletingLastPathComponent()).path
    }

    private final class Call: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false, abandoned = false
        func finish() -> Bool { lock.withLock { finished = true; return abandoned } }
        func giveUp() -> Bool { lock.withLock { if finished { return false }; abandoned = true; return true } }
    }
}
