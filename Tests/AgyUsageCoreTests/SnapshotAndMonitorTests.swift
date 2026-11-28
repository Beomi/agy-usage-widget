@testable import AgyUsageCore
import Foundation
import XCTest

final class SnapshotAndMonitorTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgyUsageMonitorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testSnapshotStoreAtomicRoundTrip() throws {
        let store = SnapshotStore(baseDirectoryURL: tempDir)
        let snapshot = QuotaSnapshot(
            fetchedAt: Date(timeIntervalSince1970: 1_795_000_000),
            accountEmail: "user@example.com",
            tierName: "Ultra",
            projectId: "proj-1",
            authMode: .computerAuto,
            resolvedSourceLabel: "Antigravity CLI",
            groups: [
                QuotaGroup(
                    id: "gemini",
                    displayName: "Gemini Models",
                    buckets: [
                        QuotaBucket(
                            id: "gemini-5h",
                            label: "5h Limit",
                            remainingFraction: 0.83,
                            resetTime: Date(timeIntervalSince1970: 1_795_010_000),
                            window: "5h"
                        )
                    ]
                )
            ]
        )

        try store.save(snapshot)
        let loaded = store.load()
        XCTAssertEqual(loaded?.accountEmail, "user@example.com")
        XCTAssertEqual(loaded?.headlinePercent, 83)
        XCTAssertEqual(loaded?.tierName, "Ultra")
    }

    func testHeadlineAndWeeklyBucketSelection() {
        let dualSnapshot = QuotaSnapshot(
            authMode: .computerAuto,
            resolvedSourceLabel: "Antigravity CLI",
            groups: [
                QuotaGroup(
                    id: "gemini",
                    displayName: "Gemini Models",
                    buckets: [
                        QuotaBucket(id: "gemini-5h", label: "5h Limit", remainingFraction: 0.72, window: "5h"),
                        QuotaBucket(id: "gemini-weekly", label: "Weekly Limit", remainingFraction: 0.41, window: "7d")
                    ]
                )
            ]
        )
        XCTAssertEqual(dualSnapshot.fiveHourBucket?.id, "gemini-5h")
        XCTAssertEqual(dualSnapshot.weeklyBucket?.id, "gemini-weekly")
        XCTAssertEqual(dualSnapshot.headlineBucket?.id, "gemini-5h")
        XCTAssertEqual(dualSnapshot.secondaryHeadlineBucket?.id, "gemini-weekly")

        let weeklyOnlySnapshot = QuotaSnapshot(
            authMode: .computerAuto,
            resolvedSourceLabel: "Antigravity CLI",
            groups: [
                QuotaGroup(
                    id: "gemini",
                    displayName: "Gemini Models",
                    buckets: [
                        QuotaBucket(id: "gemini-weekly", label: "Weekly Limit", remainingFraction: 0.41, window: "7d")
                    ]
                )
            ]
        )
        XCTAssertEqual(weeklyOnlySnapshot.headlineBucket?.id, "gemini-weekly")
        XCTAssertNil(weeklyOnlySnapshot.secondaryHeadlineBucket)
    }

    @MainActor
    func testUsageMonitorRefreshSuccessAndStaleRetentionOnError() async throws {
        let credPath = tempDir.appendingPathComponent("antigravity-oauth-token")
        try Data(#"{"access_token":"ya29.monitor-token"}"#.utf8).write(to: credPath)

        let paths = ComputerAuthProvider.SearchPaths(
            antigravityCLIToken: credPath,
            geminiCLICredentials: tempDir.appendingPathComponent("missing1"),
            antigravityIDEDatabases: [tempDir.appendingPathComponent("missing2")],
            gcloudADC: tempDir.appendingPathComponent("missing3")
        )

        let session = MockURLProtocol.makeSession()
        let computerAuth = ComputerAuthProvider(paths: paths, keychain: MockKeychain(), session: session)
        let apiClient = QuotaAPIClient(session: session)
        let store = SnapshotStore(baseDirectoryURL: tempDir)
        let suiteName = "AgyMonitorTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        MockURLProtocol.handler = { request in
            let url = request.url!.absoluteString
            if url.contains("userinfo") {
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"email":"m@example.com"}"#.utf8))
            }
            if url.contains("loadCodeAssist") {
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"cloudaicompanionProject":"p-1"}"#.utf8))
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data(#"{"groups":[{"groupId":"gemini","buckets":[{"bucketId":"gemini-5h","remainingFraction":0.79,"window":"5h"}]}]}"#.utf8)
            )
        }

        let monitor = UsageMonitor(
            settings: AppSettings(authMode: .computerAuto, pollingIntervalSeconds: 60),
            defaults: defaults,
            computerAuth: computerAuth,
            apiClient: apiClient,
            snapshotStore: store
        )

        await monitor.performRefresh()
        XCTAssertNil(monitor.lastError)
        XCTAssertEqual(monitor.snapshot?.headlinePercent, 79)

        // Simulate transient server error -> stale groups are retained while errorMessage is surfaced
        MockURLProtocol.handler = { request in
            return (
                HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!,
                Data(#"{"error":{"message":"Service Unavailable"}}"#.utf8)
            )
        }

        await monitor.performRefresh()
        XCTAssertNotNil(monitor.lastError)
        XCTAssertEqual(monitor.snapshot?.headlinePercent, 79)
        XCTAssertNotNil(monitor.snapshot?.errorMessage)
    }

    @MainActor
    func testUsageMonitorRetries401AfterTokenRefresh() async throws {
        let credPath = tempDir.appendingPathComponent("oauth_creds.json")
        try Data(#"{"access_token":"ya29.stale","refresh_token":"1//r","client_id":"cid","expiry_date":4102444800000}"#.utf8)
            .write(to: credPath)

        let paths = ComputerAuthProvider.SearchPaths(
            antigravityCLIToken: tempDir.appendingPathComponent("missing1"),
            geminiCLICredentials: credPath,
            antigravityIDEDatabases: [tempDir.appendingPathComponent("missing2")],
            gcloudADC: tempDir.appendingPathComponent("missing3")
        )

        let session = MockURLProtocol.makeSession()
        let computerAuth = ComputerAuthProvider(paths: paths, keychain: MockKeychain(), session: session)
        let apiClient = QuotaAPIClient(session: session)
        let store = SnapshotStore(baseDirectoryURL: tempDir)
        let suiteName = "AgyMonitor401Test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var quotaCalls = 0
        MockURLProtocol.handler = { request in
            let url = request.url!.absoluteString
            if url.contains("oauth2.googleapis.com/token") {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"access_token":"ya29.fresh","expires_in":3600,"token_type":"Bearer"}"#.utf8)
                )
            }
            if url.contains("userinfo") || url.contains("loadCodeAssist") {
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
            }
            quotaCalls += 1
            if quotaCalls == 1 {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"error":{"message":"Expired"}}"#.utf8)
                )
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data(#"{"groups":[{"groupId":"gemini","buckets":[{"bucketId":"gemini-5h","remainingFraction":0.66,"window":"5h"}]}]}"#.utf8)
            )
        }

        let monitor = UsageMonitor(
            settings: AppSettings(authMode: .computerAuto),
            defaults: defaults,
            computerAuth: computerAuth,
            apiClient: apiClient,
            snapshotStore: store
        )

        await monitor.performRefresh()
        XCTAssertNil(monitor.lastError)
        XCTAssertEqual(monitor.snapshot?.headlinePercent, 66)
    }
}
