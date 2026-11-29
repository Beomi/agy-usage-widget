@testable import AgyUsageCore
import Foundation
import XCTest

final class AgyCLIParsingAndClientTests: XCTestCase {
    private static let sampleCLIOutput = #"""
    {
      "conversation_id": "",
      "status": "SUCCESS",
      "response": "Gemini Models\tWeekly Limit Remaining\t74%\t2026-12-03T07:26:58Z\n",
      "duration_seconds": 0,
      "num_turns": 0,
      "usage": {
        "input_tokens": 0,
        "output_tokens": 0,
        "thinking_tokens": 0,
        "cache_read_tokens": 0,
        "total_tokens": 0
      },
      "command": {
        "name": "usage",
        "data": {
          "description": "Within each group, models share a weekly limit and a 5-hour limit.",
          "groups": [
            {
              "name": "Gemini Models",
              "buckets": [
                {
                  "id": "gemini-weekly",
                  "name": "Weekly Limit Remaining",
                  "window": "weekly",
                  "remaining_fraction": 0.7399129867553711,
                  "reset_time": "2026-12-03T07:26:58Z"
                },
                {
                  "id": "gemini-5h",
                  "name": "Five Hour Limit Remaining",
                  "window": "5h",
                  "remaining_fraction": 0.9639720320701599,
                  "reset_time": "2026-11-29T17:37:26Z"
                }
              ]
            },
            {
              "name": "Claude and GPT models",
              "buckets": [
                {
                  "id": "3p-weekly",
                  "name": "Weekly Limit Remaining",
                  "window": "weekly",
                  "remaining_fraction": 1,
                  "reset_time": "2026-12-06T13:12:54Z"
                },
                {
                  "id": "3p-5h",
                  "name": "Five Hour Limit Remaining",
                  "window": "5h",
                  "remaining_fraction": 1,
                  "reset_time": "2026-11-29T18:12:54Z"
                }
              ]
            }
          ]
        }
      }
    }
    """#

    func testParseOfficialAgyUsageJSON() throws {
        let data = Data(Self.sampleCLIOutput.utf8)
        let snapshot = try AgyCLIParser.parseUsageJSON(data)

        XCTAssertEqual(snapshot.resolvedSourceLabel, "agy CLI")
        XCTAssertEqual(snapshot.groups.count, 2)
        XCTAssertEqual(snapshot.groups[0].displayName, "Gemini Models")
        // 5h bucket should be sorted before weekly bucket
        XCTAssertEqual(snapshot.groups[0].buckets.map(\.id), ["gemini-5h", "gemini-weekly"])
        XCTAssertEqual(snapshot.groups[0].buckets[0].label, "5h Limit")
        XCTAssertEqual(snapshot.groups[0].buckets[0].remainingPercent, 96)
        XCTAssertNotNil(snapshot.groups[0].buckets[0].resetTime)
        XCTAssertEqual(snapshot.groups[0].buckets[1].label, "Weekly Limit")
        XCTAssertEqual(snapshot.groups[0].buckets[1].remainingPercent, 74)

        XCTAssertEqual(snapshot.headlineBucket?.id, "gemini-5h")
        XCTAssertEqual(snapshot.secondaryHeadlineBucket?.id, "gemini-weekly")
    }

    func testParseUsageJSONHandlesLeadingLogNoise() throws {
        let noisy = "Warning: telemetry notice\n" + Self.sampleCLIOutput + "\n"
        let snapshot = try AgyCLIParser.parseUsageJSON(Data(noisy.utf8))
        XCTAssertEqual(snapshot.headlinePercent, 96)
    }

    func testParseUsageJSONRejectsNonSuccessStatus() {
        let payload = #"{"status":"ERROR","error":"Not authenticated"}"#
        XCTAssertThrowsError(try AgyCLIParser.parseUsageJSON(Data(payload.utf8))) { error in
            guard case AgyCLIError.invalidOutput(let msg) = error else {
                XCTFail("Expected invalidOutput error, got \(error)")
                return
            }
            XCTAssertTrue(msg.contains("Not authenticated"))
        }
    }

    func testParseUsageJSONRejectsEmptyGroups() {
        let payload = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}"#
        XCTAssertThrowsError(try AgyCLIParser.parseUsageJSON(Data(payload.utf8))) { error in
            XCTAssertEqual(error as? AgyCLIError, .emptyQuotaResponse)
        }
    }

    func testCLIClientExecutesOfficialCommandAndParsesSnapshot() async throws {
        let fakeExecutor = StubCLIExecutor { executable, args, extraEnv, timeout in
            XCTAssertEqual(executable, "/Users/test/.local/bin/agy")
            XCTAssertEqual(args, ["-p", "/usage", "--output-format", "json", "--print-timeout", "15s"])
            XCTAssertEqual(extraEnv, ["AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1"])
            XCTAssertEqual(timeout, 15)
            return AgyCLIResult(exitCode: 0, stdout: Data(Self.sampleCLIOutput.utf8))
        }

        let client = AgyCLIClient(
            executor: fakeExecutor,
            fileExists: { $0 == "/Users/test/.local/bin/agy" },
            homeDirectory: URL(fileURLWithPath: "/Users/test"),
            environment: [:],
            timeoutSeconds: 15
        )

        let snapshot = try await client.fetchQuotaSnapshot()
        XCTAssertEqual(snapshot.headlinePercent, 96)
        XCTAssertEqual(snapshot.secondaryHeadlineBucket?.remainingPercent, 74)
    }

    func testCLIClientOmitsForceFileTokenStorageEnvWhenDisabled() async throws {
        let fakeExecutor = StubCLIExecutor { _, _, extraEnv, _ in
            XCTAssertTrue(extraEnv.isEmpty)
            return AgyCLIResult(exitCode: 0, stdout: Data(Self.sampleCLIOutput.utf8))
        }

        let client = AgyCLIClient(
            executor: fakeExecutor,
            fileExists: { $0 == "/Users/test/.local/bin/agy" },
            homeDirectory: URL(fileURLWithPath: "/Users/test"),
            environment: [:]
        )

        let snapshot = try await client.fetchQuotaSnapshot(forceFileTokenStorage: false)
        XCTAssertEqual(snapshot.headlinePercent, 96)
    }

    func testProcessExecutorPassesExtraEnvironmentToSubprocess() async throws {
        let executor = ProcessAgyCLIExecutor()
        let result = try await executor.execute(
            executablePath: "/usr/bin/env",
            arguments: [],
            extraEnvironment: ["AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1"],
            timeoutSeconds: 5
        )
        XCTAssertEqual(result.exitCode, 0)
        let output = String(data: result.stdout, encoding: .utf8) ?? ""
        XCTAssertTrue(output.split(separator: "\n").contains("AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1"))
    }

    func testCLIClientThrowsWhenBinaryNotFound() async {
        let fakeExecutor = StubCLIExecutor { _, _, _, _ in
            XCTFail("Executor should not be called when binary is missing")
            return AgyCLIResult(exitCode: 0, stdout: Data())
        }

        let client = AgyCLIClient(
            executor: fakeExecutor,
            fileExists: { _ in false },
            homeDirectory: URL(fileURLWithPath: "/Users/test"),
            environment: [:]
        )

        do {
            _ = try await client.fetchQuotaSnapshot()
            XCTFail("Expected cliNotFound error")
        } catch let error as AgyCLIError {
            if case .cliNotFound = error {
                // Expected
            } else {
                XCTFail("Unexpected AgyCLIError: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCLIClientSurfacesNonZeroExitCode() async {
        let fakeExecutor = StubCLIExecutor { _, _, _, _ in
            AgyCLIResult(exitCode: 1, stdout: Data(), stderr: Data("Please sign in with agy".utf8))
        }

        let client = AgyCLIClient(
            executor: fakeExecutor,
            fileExists: { $0 == "/opt/homebrew/bin/agy" },
            homeDirectory: URL(fileURLWithPath: "/Users/test"),
            environment: [:]
        )

        do {
            _ = try await client.fetchQuotaSnapshot()
            XCTFail("Expected executionFailed error")
        } catch let error as AgyCLIError {
            XCTAssertEqual(error, .executionFailed(exitCode: 1, message: "Please sign in with agy"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

struct StubCLIExecutor: AgyCLIExecuting {
    let handler: @Sendable (String, [String], [String: String], Int) async throws -> AgyCLIResult

    func execute(
        executablePath: String,
        arguments: [String],
        extraEnvironment: [String: String],
        timeoutSeconds: Int
    ) async throws -> AgyCLIResult {
        try await handler(executablePath, arguments, extraEnvironment, timeoutSeconds)
    }
}
