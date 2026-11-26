import Foundation

/// Read-only credential discovery provider for existing Antigravity, Gemini CLI, and gcloud sessions on this Mac.
public actor ComputerAuthProvider {
    public struct SearchPaths: Sendable, Equatable {
        public let antigravityCLIToken: URL
        public let geminiCLICredentials: URL
        public let antigravityIDEDatabases: [URL]
        public let gcloudADC: URL

        public init(
            antigravityCLIToken: URL,
            geminiCLICredentials: URL,
            antigravityIDEDatabases: [URL],
            gcloudADC: URL
        ) {
            self.antigravityCLIToken = antigravityCLIToken
            self.geminiCLICredentials = geminiCLICredentials
            self.antigravityIDEDatabases = antigravityIDEDatabases
            self.gcloudADC = gcloudADC
        }

        public static func standard(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> SearchPaths {
            SearchPaths(
                antigravityCLIToken: homeDirectory
                    .appendingPathComponent(".gemini", isDirectory: true)
                    .appendingPathComponent("antigravity-cli", isDirectory: true)
                    .appendingPathComponent("antigravity-oauth-token", isDirectory: false),
                geminiCLICredentials: homeDirectory
                    .appendingPathComponent(".gemini", isDirectory: true)
                    .appendingPathComponent("oauth_creds.json", isDirectory: false),
                antigravityIDEDatabases: [
                    homeDirectory
                        .appendingPathComponent("Library", isDirectory: true)
                        .appendingPathComponent("Application Support", isDirectory: true)
                        .appendingPathComponent("Antigravity", isDirectory: true)
                        .appendingPathComponent("User", isDirectory: true)
                        .appendingPathComponent("globalStorage", isDirectory: true)
                        .appendingPathComponent("state.vscdb", isDirectory: false),
                    homeDirectory
                        .appendingPathComponent(".config", isDirectory: true)
                        .appendingPathComponent("Antigravity IDE", isDirectory: true)
                        .appendingPathComponent("User", isDirectory: true)
                        .appendingPathComponent("globalStorage", isDirectory: true)
                        .appendingPathComponent("state.vscdb", isDirectory: false)
                ],
                gcloudADC: homeDirectory
                    .appendingPathComponent(".config", isDirectory: true)
                    .appendingPathComponent("gcloud", isDirectory: true)
                    .appendingPathComponent("application_default_credentials.json", isDirectory: false)
            )
        }
    }

    private let paths: SearchPaths
    private let keychain: KeychainReading
    private let session: URLSession
    private var cachedRefreshedToken: OAuthToken?
    private var cachedSourceKey: String?

    public init(
        paths: SearchPaths = .standard(),
        keychain: KeychainReading = KeychainStore.shared,
        session: URLSession = OAuthTokenHTTPClient.makeEphemeralSession()
    ) {
        self.paths = paths
        self.keychain = keychain
        self.session = session
    }

    public func clearCache() {
        cachedRefreshedToken = nil
        cachedSourceKey = nil
    }

    /// Resolves a usable OAuth token in read-only Computer Auth mode.
    public func resolveToken(
        preferredSource: ComputerAuthSource,
        allowSystemKeychainLookup: Bool,
        forceRefresh: Bool = false
    ) async throws -> OAuthToken {
        let cacheKey = "\(preferredSource.rawValue)|\(allowSystemKeychainLookup)"
        if !forceRefresh,
           cachedSourceKey == cacheKey,
           let cached = cachedRefreshedToken,
           !cached.isExpired() {
            return cached
        }

        let candidates = sourceOrder(for: preferredSource, allowKeychain: allowSystemKeychainLookup)
        var lastError: Error?
        var expiredFallback: OAuthToken?

        for source in candidates {
            do {
                if var token = try loadRawToken(for: source) {
                    if (forceRefresh || token.isExpired()), token.refreshToken != nil, token.clientId != nil {
                        token = try await OAuthTokenHTTPClient.refreshToken(token, session: session)
                    } else if token.accessToken.isEmpty {
                        throw AuthError.invalidCredentialFormat("No active access token in \(token.sourceLabel).")
                    } else if preferredSource == .auto && token.isExpired() {
                        // Prefer skipping expired non-refreshable tokens if another live source exists.
                        if expiredFallback == nil {
                            expiredFallback = token
                        }
                        continue
                    }
                    cachedRefreshedToken = token
                    cachedSourceKey = cacheKey
                    return token
                }
            } catch {
                lastError = error
                if preferredSource != .auto {
                    throw error
                }
            }
        }

        if let expiredFallback {
            return expiredFallback
        }

        if preferredSource != .auto {
            throw lastError ?? AuthError.sourceUnavailable(preferredSource.displayName)
        }
        throw lastError ?? AuthError.noComputerCredentialsFound
    }

    /// Returns a human-readable summary of available local sources without querying external Keychain unless opted-in.
    public func detectedSourcesSummary(allowSystemKeychainLookup: Bool) -> [String] {
        var found: [String] = []
        if FileManager.default.fileExists(atPath: paths.antigravityCLIToken.path) {
            found.append("Antigravity CLI")
        }
        if FileManager.default.fileExists(atPath: paths.geminiCLICredentials.path) {
            found.append("Gemini CLI")
        }
        if paths.antigravityIDEDatabases.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            found.append("Antigravity IDE DB")
        }
        if FileManager.default.fileExists(atPath: paths.gcloudADC.path) {
            found.append("gcloud ADC")
        }
        if allowSystemKeychainLookup,
           keychain.load(
               service: KeychainStore.externalAntigravityService,
               account: KeychainStore.externalAntigravityAccount
           ) != nil {
            found.append("macOS Keychain")
        }
        return found
    }

    private func sourceOrder(for preferred: ComputerAuthSource, allowKeychain: Bool) -> [ComputerAuthSource] {
        switch preferred {
        case .auto:
            var list: [ComputerAuthSource] = []
            if allowKeychain {
                list.append(.antigravityKeychain)
            }
            list.append(contentsOf: [.antigravityCLI, .geminiCLI, .antigravityIDE, .gcloudADC])
            return list
        case .antigravityCLI, .antigravityIDE, .geminiCLI, .gcloudADC, .antigravityKeychain:
            return [preferred]
        }
    }

    private func loadRawToken(for source: ComputerAuthSource) throws -> OAuthToken? {
        switch source {
        case .auto:
            return nil
        case .antigravityCLI:
            let url = paths.antigravityCLIToken
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let data = try Data(contentsOf: url)
            return try CredentialParsers.parseAntigravityTokenData(data, sourceLabel: "Antigravity CLI")

        case .geminiCLI:
            let url = paths.geminiCLICredentials
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let data = try Data(contentsOf: url)
            return try CredentialParsers.parseGeminiCLICredentials(data, sourceLabel: "Gemini CLI")

        case .antigravityIDE:
            for dbURL in paths.antigravityIDEDatabases {
                guard FileManager.default.fileExists(atPath: dbURL.path) else { continue }
                if let rawValue = try SQLiteReader.readItemTableValue(
                    databasePath: dbURL.path,
                    key: "antigravityUnifiedStateSync.oauthToken"
                ),
                   let data = rawValue.data(using: .utf8) {
                    return try CredentialParsers.parseAntigravityTokenData(data, sourceLabel: "Antigravity IDE")
                }
            }
            return nil

        case .gcloudADC:
            let url = paths.gcloudADC
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let data = try Data(contentsOf: url)
            return try CredentialParsers.parseGcloudADC(data, sourceLabel: "gcloud ADC")

        case .antigravityKeychain:
            guard let data = keychain.load(
                service: KeychainStore.externalAntigravityService,
                account: KeychainStore.externalAntigravityAccount
            ) else {
                return nil
            }
            return try CredentialParsers.parseAntigravityTokenData(data, sourceLabel: "macOS Keychain")
        }
    }
}
