import Foundation

/// Independent Google OAuth 2.0 PKCE provider storing client configuration and tokens in the app's Keychain.
public actor GoogleOAuthProvider {
    public static let scopes = [
        "https://www.googleapis.com/auth/cloud-platform",
        "https://www.googleapis.com/auth/userinfo.email",
        "https://www.googleapis.com/auth/userinfo.profile",
        "openid"
    ]

    private let keychain: KeychainStore
    private let session: URLSession
    private var inMemoryToken: OAuthToken?

    public init(
        keychain: KeychainStore = .shared,
        session: URLSession = OAuthTokenHTTPClient.makeEphemeralSession()
    ) {
        self.keychain = keychain
        self.session = session
    }

    public func loadClientConfig() -> OAuthClientConfig? {
        if let data = keychain.load(
            service: KeychainStore.appService,
            account: KeychainStore.oauthClientConfigAccount
        ),
           let decoded = try? JSONDecoder().decode(OAuthClientConfig.self, from: data),
           !decoded.clientId.isEmpty {
            return decoded
        }

        let env = ProcessInfo.processInfo.environment
        if let envClientId = env["AGY_OAUTH_CLIENT_ID"], !envClientId.isEmpty {
            return OAuthClientConfig(
                clientId: envClientId,
                clientSecret: env["AGY_OAUTH_CLIENT_SECRET"]
            )
        }
        return nil
    }

    public func saveClientConfig(_ config: OAuthClientConfig) throws {
        guard !config.clientId.isEmpty else {
            throw AuthError.invalidClientConfig("Client ID cannot be empty.")
        }
        let data = try JSONEncoder().encode(config)
        try keychain.save(
            service: KeychainStore.appService,
            account: KeychainStore.oauthClientConfigAccount,
            data: data
        )
    }

    public func hasSignedInToken() -> Bool {
        loadStoredToken() != nil
    }

    public func loadStoredToken() -> OAuthToken? {
        if let inMemoryToken {
            return inMemoryToken
        }
        guard let data = keychain.load(
            service: KeychainStore.appService,
            account: KeychainStore.oauthTokenAccount
        ) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let token = try? decoder.decode(OAuthToken.self, from: data) else {
            return nil
        }
        inMemoryToken = token
        return token
    }

    /// Runs the interactive Google OAuth 2.0 + PKCE browser flow via a loopback `127.0.0.1` callback server.
    public func signIn(openURL: @escaping @Sendable (URL) -> Void) async throws -> OAuthToken {
        guard let config = loadClientConfig() else {
            throw AuthError.missingOAuthClientConfig
        }

        let verifier = PKCEHelper.generateCodeVerifier()
        let challenge = PKCEHelper.codeChallenge(for: verifier)
        let state = PKCEHelper.generateState()

        let server = LoopbackOAuthServer()
        defer { server.stop() }
        let port = try await server.start()
        let redirectURI = "http://127.0.0.1:\(port)/oauth2callback"

        guard var components = URLComponents(string: config.authURI) else {
            throw AuthError.invalidClientConfig("Invalid authorization URI: \(config.authURI)")
        }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]

        guard let authURL = components.url else {
            throw AuthError.invalidClientConfig("Could not construct Google OAuth URL.")
        }

        openURL(authURL)
        let code = try await server.waitForCallback(expectedState: state, timeout: 180)
        let token = try await OAuthTokenHTTPClient.exchangeAuthorizationCode(
            code: code,
            codeVerifier: verifier,
            redirectURI: redirectURI,
            config: config,
            session: session
        )
        try saveToken(token)
        return token
    }

    /// Returns a valid access token, refreshing silently with the stored refresh_token if expired or forced.
    public func validAccessToken(forceRefresh: Bool = false) async throws -> OAuthToken {
        guard let stored = loadStoredToken() else {
            throw AuthError.notSignedIn
        }
        if !forceRefresh && !stored.isExpired() {
            return stored
        }

        let config = loadClientConfig()
        let refreshed = try await OAuthTokenHTTPClient.refreshToken(
            stored,
            fallbackClientConfig: config,
            tokenURI: config?.tokenURI ?? OAuthClientConfig.defaultTokenURI,
            session: session
        )
        try saveToken(refreshed)
        return refreshed
    }

    public func signOut() async {
        let token = loadStoredToken()
        if let revokeTarget = token?.refreshToken ?? token?.accessToken {
            await OAuthTokenHTTPClient.revokeToken(revokeTarget, session: session)
        }
        inMemoryToken = nil
        keychain.delete(
            service: KeychainStore.appService,
            account: KeychainStore.oauthTokenAccount
        )
    }

    private func saveToken(_ token: OAuthToken) throws {
        inMemoryToken = token
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(token)
        try keychain.save(
            service: KeychainStore.appService,
            account: KeychainStore.oauthTokenAccount,
            data: data
        )
    }
}
