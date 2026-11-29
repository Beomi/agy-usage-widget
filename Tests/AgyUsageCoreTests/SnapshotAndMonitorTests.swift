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
            resolvedSourceLabel: "agy CLI",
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
        XCTAssertEqual(loaded?.resolvedSourceLabel, "agy CLI")
        XCTAssertEqual(loaded?.headlinePercent, 83)
    }

    func testHeadlineAndWeeklyBucketSelection() {
        let dualSnapshot = QuotaSnapshot(
            resolvedSourceLabel: "agy CLI",
            groups: [
                QuotaGroup(
                    id: "gemini",
                    displayName: "Gemini Models",
                    buckets: [
                        QuotaBucket(id: "gemini-5h", label: "5h Limit", remainingFraction: 0.72, window: "5h"),
                        QuotaBucket(id: "gemini-weekly", label: "Weekly Limit", remainingFraction: 0.41, window: "weekly")
                    ]
                )
            ]
        )
        XCTAssertEqual(dualSnapshot.fiveHourBucket?.id, "gemini-5h")
        XCTAssertEqual(dualSnapshot.weeklyBucket?.id, "gemini-weekly")
        XCTAssertEqual(dualSnapshot.headlineBucket?.id, "gemini-5h")
        XCTAssertEqual(dualSnapshot.secondaryHeadlineBucket?.id, "gemini-weekly")

        let weeklyOnlySnapshot = QuotaSnapshot(
            resolvedSourceLabel: "agy CLI",
            groups: [
                QuotaGroup(
                    id: "gemini",
                    displayName: "Gemini Models",
                    buckets: [
                        QuotaBucket(id: "gemini-weekly", label: "Weekly Limit", remainingFraction: 0.41, window: "weekly")
                    ]
                )
            ]
        )
        XCTAssertEqual(weeklyOnlySnapshot.headlineBucket?.id, "gemini-weekly")
        XCTAssertNil(weeklyOnlySnapshot.secondaryHeadlineBucket)
    }

    func testLegacySettingsPollingIntervalMigratesUpToFiveMinutes() throws {
        let legacyJSON = #"{"pollingIntervalSeconds":60,"showFloatingWidget":true,"showPercentageInMenuBar":true,"autoUpdateEnabled":true}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.pollingIntervalSeconds, 300)
        XCTAssertTrue(decoded.showFloatingWidget)
        XCTAssertTrue(decoded.forceFileTokenStorage)

        let manualJSON = #"{"pollingIntervalSeconds":0,"forceFileTokenStorage":false}"#
        let decodedManual = try JSONDecoder().decode(AppSettings.self, from: Data(manualJSON.utf8))
        XCTAssertEqual(decodedManual.pollingIntervalSeconds, 0)
        XCTAssertFalse(decodedManual.forceFileTokenStorage)
    }

    @MainActor
    func testUsageMonitorRefreshSuccessAndStaleRetentionOnError() async {
        actor FailFlag {
            var shouldFail = false
            var capturedEnvs: [[String: String]] = []
            func set(_ value: Bool) { shouldFail = value }
            func recordEnv(_ env: [String: String]) { capturedEnvs.append(env) }
        }
        let flag = FailFlag()

        let successPayload = Data(#"""
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {"id": "gemini-5h", "name": "Five Hour Limit Remaining", "window": "5h", "remaining_fraction": 0.79}
                  ]
                }
              ]
            }
          }
        }
        """#.utf8)

        let executor = StubCLIExecutor { _, _, extraEnv, _ in
            await flag.recordEnv(extraEnv)
            if await flag.shouldFail {
                return AgyCLIResult(exitCode: 1, stdout: Data(), stderr: Data("temporary failure".utf8))
            }
            return AgyCLIResult(exitCode: 0, stdout: successPayload)
        }

        let cliClient = AgyCLIClient(
            executor: executor,
            fileExists: { $0 == "/usr/local/bin/agy" },
            homeDirectory: URL(fileURLWithPath: "/Users/test"),
            environment: [:]
        )

        let store = SnapshotStore(baseDirectoryURL: tempDir)
        let suiteName = "AgyMonitorTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let monitor = UsageMonitor(
            settings: AppSettings(pollingIntervalSeconds: 300),
            defaults: defaults,
            cliClient: cliClient,
            snapshotStore: store
        )

        await monitor.performRefresh()
        XCTAssertNil(monitor.lastError)
        XCTAssertEqual(monitor.snapshot?.headlinePercent, 79)
        XCTAssertEqual(monitor.detectedCLIPath, "/usr/local/bin/agy")

        // Disable forceFileTokenStorage and verify env is omitted on next refresh
        monitor.settings.forceFileTokenStorage = false
        await monitor.performRefresh()

        let recorded = await flag.capturedEnvs
        XCTAssertEqual(recorded, [
            ["AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1"],
            [:]
        ])

        // Simulate transient CLI error -> stale groups are retained while errorMessage is surfaced
        await flag.set(true)

        await monitor.performRefresh()
        XCTAssertNotNil(monitor.lastError)
        XCTAssertEqual(monitor.snapshot?.headlinePercent, 79)
        XCTAssertNotNil(monitor.snapshot?.errorMessage)
    }
}
