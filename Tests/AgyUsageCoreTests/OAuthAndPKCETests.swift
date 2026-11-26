@testable import AgyUsageCore
import Foundation
import XCTest

final class OAuthAndPKCETests: XCTestCase {
    func testPKCERFC7636KnownVector() {
        // RFC 7636 Appendix B test vector
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let expectedChallenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        XCTAssertEqual(PKCEHelper.codeChallenge(for: verifier), expectedChallenge)
    }

    func testParseClientSecretJSONInstalledAndWeb() throws {
        let installedJSON = Data("""
        {
          "installed": {
            "client_id": "abc.apps.googleusercontent.com",
            "client_secret": "secret-1",
            "auth_uri": "https://accounts.google.com/o/oauth2/auth",
            "token_uri": "https://oauth2.googleapis.com/token"
          }
        }
        """.utf8)
        let installed = try OAuthClientConfig.fromClientSecretJSON(installedJSON)
        XCTAssertEqual(installed.clientId, "abc.apps.googleusercontent.com")
        XCTAssertEqual(installed.clientSecret, "secret-1")

        let webJSON = Data(#"{"web":{"client_id":"web.apps.googleusercontent.com"}}"#.utf8)
        let web = try OAuthClientConfig.fromClientSecretJSON(webJSON)
        XCTAssertEqual(web.clientId, "web.apps.googleusercontent.com")
        XCTAssertNil(web.clientSecret)
    }

    func testLoopbackOAuthServerSuccessAndStateMismatch() async throws {
        let server = LoopbackOAuthServer()
        defer { server.stop() }
        let port = try await server.start()

        let callbackTask = Task {
            try await server.waitForCallback(expectedState: "expected-state-123", timeout: 5)
        }

        let callbackURL = URL(string: "http://127.0.0.1:\(port)/oauth2callback?code=auth-code-xyz&state=expected-state-123")!
        let (_, response) = try await URLSession.shared.data(from: callbackURL)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)

        let receivedCode = try await callbackTask.value
        XCTAssertEqual(receivedCode, "auth-code-xyz")

        // State mismatch test
        let server2 = LoopbackOAuthServer()
        defer { server2.stop() }
        let port2 = try await server2.start()
        let mismatchTask = Task {
            try await server2.waitForCallback(expectedState: "good-state", timeout: 5)
        }
        let badURL = URL(string: "http://127.0.0.1:\(port2)/oauth2callback?code=c&state=wrong-state")!
        let (_, badResp) = try await URLSession.shared.data(from: badURL)
        XCTAssertEqual((badResp as? HTTPURLResponse)?.statusCode, 400)

        do {
            _ = try await mismatchTask.value
            XCTFail("Expected oauthStateMismatch")
        } catch let err as AuthError {
            XCTAssertEqual(err, .oauthStateMismatch)
        }
    }

    func testRefreshTokenPreservesExistingRefreshToken() async throws {
        let initial = OAuthToken(
            accessToken: "ya29.old",
            refreshToken: "1//keep-me",
            expiresAt: .distantPast,
            clientId: "cid-1",
            sourceLabel: "Google OAuth"
        )

        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data(#"{"access_token":"ya29.new","expires_in":3600,"token_type":"Bearer"}"#.utf8)
            )
        }

        let refreshed = try await OAuthTokenHTTPClient.refreshToken(
            initial,
            session: MockURLProtocol.makeSession()
        )
        XCTAssertEqual(refreshed.accessToken, "ya29.new")
        XCTAssertEqual(refreshed.refreshToken, "1//keep-me")
        XCTAssertFalse(refreshed.isExpired())
    }
}
