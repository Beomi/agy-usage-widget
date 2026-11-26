@testable import AgyUsageCore
import Foundation
import SQLite3
import XCTest

final class ProtobufAndCredentialTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgyUsageCredTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testDecodeNestedAntigravityProtobufToken() throws {
        // Build inner protobuf:
        // field 1 (string): "ya29.test-access-token"
        // field 2 (string): "1//test-refresh-token"
        // field 3 (varint): 1_800_000_000
        // field 4 (string): "Bearer"
        var inner = Data()
        inner.append(pbString(field: 1, value: "ya29.test-access-token"))
        inner.append(pbString(field: 2, value: "1//test-refresh-token"))
        inner.append(pbVarint(field: 3, value: 1_800_000_000))
        inner.append(pbString(field: 4, value: "Bearer"))

        let innerB64 = inner.base64EncodedString()
        var sentinelEntry = Data()
        sentinelEntry.append(pbString(field: 1, value: "oauthTokenInfoSentinelKey"))
        sentinelEntry.append(pbString(field: 2, value: innerB64))

        var outer = Data()
        outer.append(pbBytes(field: 1, value: sentinelEntry))

        let outerB64Data = Data(outer.base64EncodedString().utf8)
        let token = try CredentialParsers.parseAntigravityTokenData(outerB64Data, sourceLabel: "Antigravity IDE")

        XCTAssertEqual(token.accessToken, "ya29.test-access-token")
        XCTAssertEqual(token.refreshToken, "1//test-refresh-token")
        XCTAssertEqual(token.tokenType, "Bearer")
        XCTAssertEqual(token.expiresAt?.timeIntervalSince1970 ?? 0, 1_800_000_000, accuracy: 0.5)
    }

    func testSQLiteReaderReadsItemTableValueReadOnly() throws {
        let dbURL = tempDir.appendingPathComponent("state.vscdb")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let createSQL = "CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT);"
        XCTAssertEqual(sqlite3_exec(db, createSQL, nil, nil, nil), SQLITE_OK)

        let payload = #"{"access_token":"ya29.sqlite-token","refresh_token":"1//sqlite-refresh"}"#
        let insertSQL = "INSERT INTO ItemTable (key, value) VALUES ('antigravityUnifiedStateSync.oauthToken', '\(payload)');"
        XCTAssertEqual(sqlite3_exec(db, insertSQL, nil, nil, nil), SQLITE_OK)

        let readValue = try SQLiteReader.readItemTableValue(
            databasePath: dbURL.path,
            key: "antigravityUnifiedStateSync.oauthToken"
        )
        XCTAssertEqual(readValue, payload)
        let missingValue = try SQLiteReader.readItemTableValue(databasePath: dbURL.path, key: "missing.key")
        XCTAssertNil(missingValue)
    }

    func testParseGeminiCLICredentialsMillisecondsAndSeconds() throws {
        let msJSON = Data(#"{"access_token":"ya29.cli-ms","refresh_token":"1//cli-r","expiry_date":1800000000000}"#.utf8)
        let tokenMs = try CredentialParsers.parseGeminiCLICredentials(msJSON)
        XCTAssertEqual(tokenMs.accessToken, "ya29.cli-ms")
        XCTAssertEqual(tokenMs.expiresAt?.timeIntervalSince1970 ?? 0, 1_800_000_000, accuracy: 0.5)

        let sJSON = Data(#"{"access_token":"ya29.cli-s","expiry_date":1800000000}"#.utf8)
        let tokenS = try CredentialParsers.parseGeminiCLICredentials(sJSON)
        XCTAssertEqual(tokenS.expiresAt?.timeIntervalSince1970 ?? 0, 1_800_000_000, accuracy: 0.5)
    }

    func testParseGcloudADCMarksExpiredForRefresh() throws {
        let adcJSON = Data("""
        {
          "client_id": "12345.apps.googleusercontent.com",
          "client_secret": "sec-abc",
          "quota_project_id": "my-gcp-project",
          "refresh_token": "1//adc-refresh",
          "type": "authorized_user"
        }
        """.utf8)
        let token = try CredentialParsers.parseGcloudADC(adcJSON)
        XCTAssertEqual(token.clientId, "12345.apps.googleusercontent.com")
        XCTAssertEqual(token.clientSecret, "sec-abc")
        XCTAssertEqual(token.quotaProjectId, "my-gcp-project")
        XCTAssertEqual(token.refreshToken, "1//adc-refresh")
        XCTAssertTrue(token.isExpired())
    }

    func testComputerAuthProviderPriorityAndKeychainOptIn() async throws {
        let cliPath = tempDir.appendingPathComponent("antigravity-oauth-token")
        let geminiPath = tempDir.appendingPathComponent("oauth_creds.json")
        let idePath = tempDir.appendingPathComponent("state.vscdb")
        let adcPath = tempDir.appendingPathComponent("adc.json")

        let paths = ComputerAuthProvider.SearchPaths(
            antigravityCLIToken: cliPath,
            geminiCLICredentials: geminiPath,
            antigravityIDEDatabases: [idePath],
            gcloudADC: adcPath
        )

        // Only Keychain has data, but opt-in is false -> should fail with noComputerCredentialsFound
        let kc = MockKeychain(items: [
            "\(KeychainStore.externalAntigravityService):\(KeychainStore.externalAntigravityAccount)":
                Data(#"{"access_token":"ya29.from-keychain"}"#.utf8)
        ])
        let provider = ComputerAuthProvider(paths: paths, keychain: kc, session: MockURLProtocol.makeSession())

        do {
            _ = try await provider.resolveToken(preferredSource: .auto, allowSystemKeychainLookup: false)
            XCTFail("Expected noComputerCredentialsFound when keychain opt-in is false")
        } catch let error as AuthError {
            XCTAssertEqual(error, .noComputerCredentialsFound)
        }

        // Enabling Keychain opt-in finds it and takes priority in .auto mode
        let kcToken = try await provider.resolveToken(preferredSource: .auto, allowSystemKeychainLookup: true)
        XCTAssertEqual(kcToken.accessToken, "ya29.from-keychain")

        // When Keychain lookup is disabled, Gemini CLI and Antigravity CLI are discovered in priority order
        await provider.clearCache()
        try Data(#"{"access_token":"ya29.from-gemini-cli","expiry_date":4102444800000}"#.utf8).write(to: geminiPath)
        let geminiToken = try await provider.resolveToken(preferredSource: .auto, allowSystemKeychainLookup: false)
        XCTAssertEqual(geminiToken.accessToken, "ya29.from-gemini-cli")

        // Writing expired non-refreshable Antigravity CLI token skips it in favor of live Gemini CLI
        await provider.clearCache()
        try Data(#"{"auth_method":"consumer","token":{"access_token":"ya29.expired-agy","expiry":"2020-01-01T00:00:00+09:00"}}"#.utf8).write(to: cliPath)
        let skippedExpired = try await provider.resolveToken(preferredSource: .auto, allowSystemKeychainLookup: false)
        XCTAssertEqual(skippedExpired.accessToken, "ya29.from-gemini-cli")

        // Writing non-expired Antigravity CLI token takes priority over Gemini CLI
        await provider.clearCache()
        try Data(#"{"access_token":"ya29.from-agy-cli"}"#.utf8).write(to: cliPath)
        let agyToken = try await provider.resolveToken(preferredSource: .auto, allowSystemKeychainLookup: false)
        XCTAssertEqual(agyToken.accessToken, "ya29.from-agy-cli")
    }

    func testParseGoKeyringBase64AndNestedAntigravityJSON() throws {
        let nestedJSON = """
        {
          "auth_method": "consumer",
          "id_token_email": "dev@example.com",
          "token": {
            "access_token": "ya29.kc-access",
            "refresh_token": "1//kc-refresh",
            "expiry": "2026-11-26T18:20:08.617333+09:00",
            "expires_in": 3599,
            "token_type": "Bearer"
          }
        }
        """
        let keyringPayload = Data(("go-keyring-base64:" + Data(nestedJSON.utf8).base64EncodedString()).utf8)
        let kcToken = try CredentialParsers.parseAntigravityTokenData(keyringPayload, sourceLabel: "macOS Keychain")

        XCTAssertEqual(kcToken.accessToken, "ya29.kc-access")
        XCTAssertEqual(kcToken.refreshToken, "1//kc-refresh")
        XCTAssertEqual(kcToken.accountEmail, "dev@example.com")
        XCTAssertEqual(kcToken.tokenType, "Bearer")
        XCTAssertNotNil(kcToken.expiresAt)

        let plainNestedToken = try CredentialParsers.parseAntigravityTokenData(
            Data(nestedJSON.utf8),
            sourceLabel: "Antigravity CLI"
        )
        XCTAssertEqual(plainNestedToken.accessToken, "ya29.kc-access")
        XCTAssertEqual(plainNestedToken.accountEmail, "dev@example.com")
    }

    // MARK: - Protobuf Test Encoding Helpers

    private func pbString(field: UInt64, value: String) -> Data {
        pbBytes(field: field, value: Data(value.utf8))
    }

    private func pbBytes(field: UInt64, value: Data) -> Data {
        var out = encodeVarint((field << 3) | 2)
        out.append(encodeVarint(UInt64(value.count)))
        out.append(value)
        return out
    }

    private func pbVarint(field: UInt64, value: UInt64) -> Data {
        var out = encodeVarint((field << 3) | 0)
        out.append(encodeVarint(value))
        return out
    }

    private func encodeVarint(_ value: UInt64) -> Data {
        var v = value
        var data = Data()
        while true {
            let byte = UInt8(v & 0x7F)
            v >>= 7
            if v == 0 {
                data.append(byte)
                break
            } else {
                data.append(byte | 0x80)
            }
        }
        return data
    }
}
