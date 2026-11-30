import FermiumAPI
import Foundation
import PeelGoodShared
import XCTest
@testable import PeelGoodApp

final class GoldenDocsTests: GoldenTestCase {
    func testOpenAPIDocument() async throws {
        let r = await h.golden("docs-openapi-json", h.get("/openapi.json", authorised: false))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.header("Content-Type"), "application/json; charset=utf-8")
        XCTAssertEqual(r.body, PeelGoodAPI.description.openAPIJSON(port: h.port))
        let withToken = await h.send(h.get("/openapi.json"))
        XCTAssertEqual(withToken?.body, r.body)
    }

    func testDocsPage() async throws {
        let r = await h.golden("docs-html-page", h.get("/", authorised: false))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.header("Content-Type"), "text/html; charset=utf-8")
        XCTAssertEqual(r.text, PeelGoodAPI.description.docsHTML(port: h.port, theme: .paper, intro: PeelGoodAPI.intro(port: h.port)))
    }

    func testHeadRequests() async throws {
        var r = await h.golden("docs-head-page", RawRequest(method: "HEAD", path: "/"), mode: .headersOnly)
        XCTAssertEqual(r.status, 200)
        r = await h.golden("docs-head-openapi", RawRequest(method: "HEAD", path: "/openapi.json"), mode: .headersOnly)
        XCTAssertEqual(r.status, 200)
    }
}

final class GoldenConstantsTests: XCTestCase {
    func testTokenFilePathAndDefaultPort() {
        XCTAssertEqual(APISettings.tokenURL, AppPaths.token)
        XCTAssertEqual(APISettings.tokenURL.lastPathComponent, "token")
        XCTAssertEqual(APISettings.tokenURL.deletingLastPathComponent().standardizedFileURL, AppPaths.support.standardizedFileURL)
        XCTAssertEqual(APISettings.serverInfoURL, AppPaths.serverInfo)
        XCTAssertEqual(APISettings.serverInfoURL.lastPathComponent, "server.json")
        XCTAssertEqual(APISettings.folder, AppPaths.support)
        XCTAssertEqual(AppIdentity.supportFolderDisplay, "~/Library/Application Support/" + AppIdentity.folderName)
        XCTAssertEqual(PeelGoodAPI.shellTokenPath, "~/Library/Application\\ Support/" + AppIdentity.folderName.replacingOccurrences(of: " ", with: "\\ ") + "/token")
        XCTAssertEqual(APISettings.defaultPort, 47311)
        XCTAssertTrue(APIController.validPorts.contains(APISettings.defaultPort))
    }

    func testTokenFormat() {
        let token = APISettings.loadOrCreateToken()
        XCTAssertGreaterThanOrEqual(token.count, 32)
        XCTAssertEqual(token, token.trimmingCharacters(in: .whitespacesAndNewlines))
        let attributes = try? FileManager.default.attributesOfItem(atPath: APISettings.tokenURL.path)
        XCTAssertEqual((attributes?[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testLimits() {
        XCTAssertEqual(UploadLimits.requestsPerMinute, 120)
        XCTAssertEqual(UploadLimits.printsPerMinute, 30)
        XCTAssertEqual(UploadLimits.maxBodyBytes, 64 * 1024 * 1024)
        XCTAssertEqual(UploadLimits.maxFileBytes, 25 * 1024 * 1024)
        XCTAssertEqual(UploadLimits.maxFiles, 10)
        XCTAssertEqual(UploadLimits.maxLabels, 50)
    }
}
