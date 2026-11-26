import Foundation

/// OAuth 2.0 credential container returned by either Computer Auth or Independent Google OAuth.
public struct OAuthToken: Codable, Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date?
    public let tokenType: String
    public let scope: String?
    public let clientId: String?
    public let clientSecret: String?
    public let quotaProjectId: String?
    public let accountEmail: String?
    public let sourceLabel: String

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        tokenType: String = "Bearer",
        scope: String? = nil,
        clientId: String? = nil,
        clientSecret: String? = nil,
        quotaProjectId: String? = nil,
        accountEmail: String? = nil,
        sourceLabel: String
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.tokenType = tokenType
        self.scope = scope
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.quotaProjectId = quotaProjectId
        self.accountEmail = accountEmail
        self.sourceLabel = sourceLabel
    }

    public func isExpired(bufferSeconds: TimeInterval = 120, now: Date = Date()) -> Bool {
        if accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        guard let expiresAt else {
            return false
        }
        return expiresAt.timeIntervalSince(now) <= bufferSeconds
    }

    public func replacingAccessToken(
        _ newAccessToken: String,
        refreshToken newRefreshToken: String? = nil,
        expiresAt newExpiresAt: Date?,
        tokenType newTokenType: String? = nil,
        scope newScope: String? = nil
    ) -> OAuthToken {
        OAuthToken(
            accessToken: newAccessToken,
            refreshToken: newRefreshToken ?? self.refreshToken,
            expiresAt: newExpiresAt,
            tokenType: newTokenType ?? self.tokenType,
            scope: newScope ?? self.scope,
            clientId: self.clientId,
            clientSecret: self.clientSecret,
            quotaProjectId: self.quotaProjectId,
            accountEmail: self.accountEmail,
            sourceLabel: self.sourceLabel
        )
    }
}

/// Google OAuth 2.0 desktop client configuration for PKCE login.
public struct OAuthClientConfig: Codable, Sendable, Equatable {
    public static let defaultAuthURI = "https://accounts.google.com/o/oauth2/v2/auth"
    public static let defaultTokenURI = "https://oauth2.googleapis.com/token"

    public let clientId: String
    public let clientSecret: String?
    public let authURI: String
    public let tokenURI: String

    public init(
        clientId: String,
        clientSecret: String? = nil,
        authURI: String = OAuthClientConfig.defaultAuthURI,
        tokenURI: String = OAuthClientConfig.defaultTokenURI
    ) {
        self.clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientSecret = (trimmedSecret?.isEmpty == false) ? trimmedSecret : nil
        self.authURI = authURI
        self.tokenURI = tokenURI
    }

    /// Parses standard Google Cloud `client_secret.json` (`installed` or `web` root key).
    public static func fromClientSecretJSON(_ data: Data) throws -> OAuthClientConfig {
        struct ClientBlock: Decodable {
            let client_id: String
            let client_secret: String?
            let auth_uri: String?
            let token_uri: String?
        }
        struct Wrapper: Decodable {
            let installed: ClientBlock?
            let web: ClientBlock?
        }

        let decoder = JSONDecoder()
        if let wrapper = try? decoder.decode(Wrapper.self, from: data),
           let block = wrapper.installed ?? wrapper.web,
           !block.client_id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return OAuthClientConfig(
                clientId: block.client_id,
                clientSecret: block.client_secret,
                authURI: block.auth_uri ?? defaultAuthURI,
                tokenURI: block.token_uri ?? defaultTokenURI
            )
        }

        if let direct = try? decoder.decode(ClientBlock.self, from: data),
           !direct.client_id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return OAuthClientConfig(
                clientId: direct.client_id,
                clientSecret: direct.client_secret,
                authURI: direct.auth_uri ?? defaultAuthURI,
                tokenURI: direct.token_uri ?? defaultTokenURI
            )
        }

        throw AuthError.invalidClientConfig("Expected a Google OAuth client JSON containing 'installed' or 'web' with 'client_id'.")
    }
}

/// Errors produced during authentication discovery, decoding, or OAuth flows.
public enum AuthError: LocalizedError, Sendable, Equatable {
    case noComputerCredentialsFound
    case sourceUnavailable(String)
    case invalidCredentialFormat(String)
    case missingOAuthClientConfig
    case invalidClientConfig(String)
    case notSignedIn
    case oauthCancelled
    case oauthTimeout
    case oauthStateMismatch
    case oauthServerFailed(String)
    case tokenExchangeFailed(String)
    case tokenRefreshFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noComputerCredentialsFound:
            return "No local Antigravity, Gemini CLI, or gcloud credentials found. Sign in via agy/gemini or switch to Google OAuth."
        case .sourceUnavailable(let source):
            return "Selected credential source is unavailable: \(source)"
        case .invalidCredentialFormat(let detail):
            return "Unable to parse local credential: \(detail)"
        case .missingOAuthClientConfig:
            return "Google OAuth Client ID is not configured. Add a Client ID or import client_secret.json in Settings."
        case .invalidClientConfig(let detail):
            return detail
        case .notSignedIn:
            return "Not signed in to Google OAuth. Open Settings to sign in."
        case .oauthCancelled:
            return "Google sign-in was cancelled."
        case .oauthTimeout:
            return "Timed out waiting for Google OAuth callback."
        case .oauthStateMismatch:
            return "Google OAuth state verification failed."
        case .oauthServerFailed(let detail):
            return "Local OAuth callback server failed: \(detail)"
        case .tokenExchangeFailed(let detail):
            return "OAuth token exchange failed: \(detail)"
        case .tokenRefreshFailed(let detail):
            return "OAuth token refresh failed: \(detail)"
        }
    }
}
