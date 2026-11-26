@testable import AgyUsageCore
import Foundation
import XCTest

final class QuotaAPIParsingTests: XCTestCase {
    func testParseQuotaSummaryGroupedAndFlat() throws {
        let groupedJSON = Data("""
        {
          "groups": [
            {
              "groupId": "gemini-group",
              "displayName": "Gemini Models",
              "buckets": [
                {
                  "bucketId": "gemini-5h",
                  "displayName": "5h Limit",
                  "remainingFraction": 0.72,
                  "resetTime": "2026-11-26T12:00:00Z",
                  "window": "5h"
                },
                {
                  "bucketId": "gemini-weekly",
                  "displayName": "Weekly Limit",
                  "remainingFraction": 0.91,
                  "resetTime": "2026-12-01T00:00:00.250Z",
                  "window": "7d"
                }
              ]
            }
          ]
        }
        """.utf8)

        let groups = try QuotaAPIParser.parseQuotaSummary(groupedJSON)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].buckets.count, 2)
        XCTAssertEqual(groups[0].buckets[0].remainingPercent, 72)
        XCTAssertEqual(groups[0].buckets[1].remainingPercent, 91)

        let flatJSON = Data("""
        {
          "buckets": [
            {
              "bucketId": "gemini-5h",
              "remainingFraction": 0.45,
              "resetTime": "2026-11-26T12:00:00Z"
            },
            {
              "bucketId": "3p-weekly",
              "remainingFraction": 0.88
            }
          ]
        }
        """.utf8)
        let flatGroups = try QuotaAPIParser.parseQuotaSummary(flatJSON)
        XCTAssertEqual(flatGroups.count, 2)
        XCTAssertEqual(flatGroups.first?.id, "gemini")
    }

    func testClientFallsBackFromDailyEmptyToRetrieveUserQuotaAndPropagates401() async throws {
        let client = QuotaAPIClient(session: MockURLProtocol.makeSession())
        let token = OAuthToken(accessToken: "ya29.mock", sourceLabel: "Gemini CLI")
        let settings = AppSettings(endpointChannel: .auto)

        MockURLProtocol.handler = { request in
            let url = request.url!.absoluteString
            if url.contains("userinfo") {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"email":"coder@example.com"}"#.utf8)
                )
            }
            if url.contains("loadCodeAssist") {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"cloudaicompanionProject":"proj-123","currentTier":{"name":"Pro"}}"#.utf8)
                )
            }
            if url.contains("retrieveUserQuotaSummary") {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"groups":[]}"#.utf8)
                )
            }
            if url.contains("retrieveUserQuota") {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"buckets":[{"modelId":"gemini-2.5-pro","remainingFraction":0.64,"resetTime":"2026-11-26T15:00:00Z"}]}"#.utf8)
                )
            }
            XCTFail("Unexpected URL: \(url)")
            return (HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        }

        let snapshot = try await client.fetchQuotaSnapshot(token: token, settings: settings, authMode: .computerAuto)
        XCTAssertEqual(snapshot.accountEmail, "coder@example.com")
        XCTAssertEqual(snapshot.tierName, "Pro")
        XCTAssertEqual(snapshot.projectId, "proj-123")
        XCTAssertEqual(snapshot.headlinePercent, 64)

        // Verify 401 propagates as QuotaAPIError.unauthorized
        await client.clearCache()
        MockURLProtocol.handler = { request in
            let url = request.url!.absoluteString
            if url.contains("userinfo") || url.contains("loadCodeAssist") {
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!,
                Data(#"{"error":{"message":"Invalid Credentials"}}"#.utf8)
            )
        }

        do {
            _ = try await client.fetchQuotaSnapshot(token: token, settings: settings, authMode: .computerAuto)
            XCTFail("Expected unauthorized error")
        } catch let error as QuotaAPIError {
            guard case .unauthorized = error else {
                return XCTFail("Expected .unauthorized, got \(error)")
            }
        }
    }

    func testParseAvailableModelsFallback() throws {
        let json = Data("""
        {
          "models": {
            "gemini-2.5-flash": {
              "displayName": "Gemini 2.5 Flash",
              "quotaInfo": {
                "remainingFraction": 0.95,
                "resetTime": "2026-11-26T18:00:00Z"
              }
            }
          }
        }
        """.utf8)
        let groups = try QuotaAPIParser.parseAvailableModels(json)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].buckets[0].remainingPercent, 95)
    }
}
