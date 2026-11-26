import Foundation

/// Shared OAuth 2.0 token endpoint client for code exchange, refresh, and revocation.
public enum OAuthTokenHTTPClient {
    public static func makeEphemeralSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }

    public static func exchangeAuthorizationCode(
        code: String,
        codeVerifier: String,
        redirectURI: String,
        config: OAuthClientConfig,
        session: URLSession
    ) async throws -> OAuthToken {
        var params: [String: String] = [
            "client_id": config.clientId,
            "code": code,
            "code_verifier": codeVerifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI
        ]
        if let secret = config.clientSecret, !secret.isEmpty {
            params["client_secret"] = secret
        }

        let response = try await postForm(to: config.tokenURI, params: params, session: session, isExchange: true)
        let expiresAt = response.expires_in.map { Date().addingTimeInterval(TimeInterval($0)) }
        return OAuthToken(
            accessToken: response.access_token,
            refreshToken: response.refresh_token,
            expiresAt: expiresAt,
            tokenType: response.token_type ?? "Bearer",
            scope: response.scope,
            clientId: config.clientId,
            clientSecret: config.clientSecret,
            sourceLabel: "Google OAuth"
        )
    }

    public static func refreshToken(
        _ token: OAuthToken,
        fallbackClientConfig: OAuthClientConfig? = nil,
        tokenURI: String = OAuthClientConfig.defaultTokenURI,
        session: URLSession
    ) async throws -> OAuthToken {
        guard let refreshToken = token.refreshToken, !refreshToken.isEmpty else {
            throw AuthError.tokenRefreshFailed("Credential has no refresh_token.")
        }
        let clientId = token.clientId ?? fallbackClientConfig?.clientId
        guard let clientId, !clientId.isEmpty else {
            throw AuthError.tokenRefreshFailed("Missing client_id required to refresh token.")
        }
        let clientSecret = token.clientSecret ?? fallbackClientConfig?.clientSecret

        var params: [String: String] = [
            "client_id": clientId,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ]
        if let clientSecret, !clientSecret.isEmpty {
            params["client_secret"] = clientSecret
        }

        let response = try await postForm(to: tokenURI, params: params, session: session, isExchange: false)
        let expiresAt = response.expires_in.map { Date().addingTimeInterval(TimeInterval($0)) }
        return token.replacingAccessToken(
            response.access_token,
            refreshToken: response.refresh_token ?? token.refreshToken,
            expiresAt: expiresAt,
            tokenType: response.token_type,
            scope: response.scope
        )
    }

    public static func revokeToken(_ tokenString: String, session: URLSession) async {
        guard !tokenString.isEmpty,
              let url = URL(string: "https://oauth2.googleapis.com/revoke") else {
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formEncodedBody(["token": tokenString])
        _ = try? await session.data(for: request)
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int?
        let token_type: String?
        let scope: String?
    }

    private struct TokenErrorResponse: Decodable {
        let error: String?
        let error_description: String?
    }

    private static func postForm(
        to uriString: String,
        params: [String: String],
        session: URLSession,
        isExchange: Bool
    ) async throws -> TokenResponse {
        guard let url = URL(string: uriString) else {
            throw AuthError.invalidClientConfig("Invalid OAuth token URL: \(uriString)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formEncodedBody(params)

        let (data, response) = try await session.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0

        if !(200..<300).contains(statusCode) {
            let errObj = try? JSONDecoder().decode(TokenErrorResponse.self, from: data)
            let detail = errObj?.error_description ?? errObj?.error ?? "HTTP \(statusCode)"
            throw isExchange ? AuthError.tokenExchangeFailed(detail) : AuthError.tokenRefreshFailed(detail)
        }

        do {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            let detail = "Invalid token JSON response: \(error.localizedDescription)"
            throw isExchange ? AuthError.tokenExchangeFailed(detail) : AuthError.tokenRefreshFailed(detail)
        }
    }

    static func formEncodedBody(_ params: [String: String]) -> Data? {
        var components = URLComponents()
        components.queryItems = params
            .sorted(by: { $0.key < $1.key })
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        return components.percentEncodedQuery?.data(using: .utf8)
    }
}
