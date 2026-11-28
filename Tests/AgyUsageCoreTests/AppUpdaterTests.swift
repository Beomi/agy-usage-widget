@testable import AgyUsageCore
import Foundation
import XCTest

final class AppUpdaterTests: XCTestCase {
    func testSemanticVersionComparison() {
        XCTAssertEqual(SemanticVersion("1.0"), SemanticVersion("1.0.0"))
        XCTAssertEqual(SemanticVersion("v1.0"), SemanticVersion("1.0"))
        XCTAssertTrue(SemanticVersion("1.0.1")! > SemanticVersion("1.0")!)
        XCTAssertTrue(SemanticVersion("v1.1")! > SemanticVersion("1.0.9")!)
        XCTAssertTrue(SemanticVersion("1.10.0")! > SemanticVersion("1.2.0")!)
        XCTAssertFalse(SemanticVersion("1.0")! > SemanticVersion("v1.0.0")!)
        XCTAssertNil(SemanticVersion(""))
        XCTAssertNil(SemanticVersion("invalid"))
    }

    func testAppSettingsDefaultsAutoUpdateTrueForLegacyPayload() throws {
        let legacyJSON = Data("""
        {
          "authMode": "computer_auto",
          "computerSource": "auto",
          "allowSystemKeychainLookup": false,
          "pollingIntervalSeconds": 60,
          "endpointChannel": "auto",
          "customProjectId": "",
          "customUserAgent": "antigravity/2.24.0 macos/arm64",
          "showFloatingWidget": true,
          "showPercentageInMenuBar": true
        }
        """.utf8)

        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        XCTAssertTrue(decoded.autoUpdateEnabled)
        XCTAssertTrue(decoded.showFloatingWidget)
    }

    func testParseGitHubReleaseAndVerifySHA256() async throws {
        let payload = Data("fake-zip-bytes".utf8)
        let expectedHash = GitHubReleaseClient.sha256Hex(of: payload)
        let checksumText = """
        deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef  AgyUsageWidget-1.1-arm64.dmg
        \(expectedHash)  AgyUsageWidget-1.1-arm64.zip
        """

        let releaseJSON = Data("""
        {
          "tag_name": "v1.1",
          "html_url": "https://github.com/Beomi/agy-usage-widget/releases/tag/v1.1",
          "assets": [
            {
              "name": "AgyUsageWidget-1.1-arm64.dmg",
              "browser_download_url": "https://example.com/AgyUsageWidget-1.1-arm64.dmg"
            },
            {
              "name": "AgyUsageWidget-1.1-arm64.zip",
              "browser_download_url": "https://example.com/AgyUsageWidget-1.1-arm64.zip"
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://example.com/SHA256SUMS.txt"
            }
          ]
        }
        """.utf8)

        let session = MockURLProtocol.makeSession()
        MockURLProtocol.handler = { request in
            let url = request.url!.absoluteString
            if url.contains("/releases/latest") {
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, releaseJSON)
            }
            if url.hasSuffix("SHA256SUMS.txt") {
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(checksumText.utf8))
            }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, payload)
        }

        let client = GitHubReleaseClient(session: session)
        let info = try await client.fetchLatestRelease(preferredArch: "arm64")
        XCTAssertEqual(info.tagName, "v1.1")
        XCTAssertEqual(info.version, SemanticVersion("1.1"))
        XCTAssertEqual(info.zipAssetName, "AgyUsageWidget-1.1-arm64.zip")
        XCTAssertNotNil(info.checksumDownloadURL)

        let downloadedZip = try await client.downloadData(from: info.zipDownloadURL)
        let downloadedChecksums = String(data: try await client.downloadData(from: info.checksumDownloadURL!), encoding: .utf8)!
        let parsedHash = GitHubReleaseClient.expectedSHA256(for: info.zipAssetName, in: downloadedChecksums)
        XCTAssertEqual(parsedHash, GitHubReleaseClient.sha256Hex(of: downloadedZip))
    }
}
