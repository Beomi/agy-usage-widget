import CryptoKit
import Foundation

/// Lightweight ephemeral HTTP client for Google Cloud Code Assist / Antigravity quota APIs.
public actor QuotaAPIClient {
    public static let dailyBaseURL = "https://daily-cloudcode-pa.googleapis.com"
    public static let prodBaseURL = "https://cloudcode-pa.googleapis.com"
    public static let userInfoURL = "https://www.googleapis.com/oauth2/v2/userinfo"

    private struct CachedSessionMetadata {
        let tokenFingerprint: String
        let fetchedAt: Date
        let email: String?
        let projectId: String?
        let tierName: String?
    }

    private let session: URLSession
    private var metadataCache: CachedSessionMetadata?
    private let metadataTTL: TimeInterval = 30 * 60

    public init(session: URLSession = OAuthTokenHTTPClient.makeEphemeralSession()) {
        self.session = session
    }

    public func clearCache() {
        metadataCache = nil
    }

    public func fetchQuotaSnapshot(
        token: OAuthToken,
        settings: AppSettings,
        authMode: AuthMode
    ) async throws -> QuotaSnapshot {
        let metadata = await resolveMetadata(token: token, settings: settings)
        let configuredProject = settings.customProjectId.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveProject = !configuredProject.isEmpty
            ? configuredProject
            : (metadata.projectId ?? token.quotaProjectId)

        let baseURLs = endpointBaseURLs(for: settings.endpointChannel)
        var lastError: Error?

        // 1. Primary: v1internal:retrieveUserQuotaSummary
        for baseURL in baseURLs {
            do {
                let data = try await postJSON(
                    urlString: "\(baseURL)/v1internal:retrieveUserQuotaSummary",
                    body: [:],
                    accessToken: token.accessToken,
                    userAgent: settings.customUserAgent
                )
                let groups = try QuotaAPIParser.parseQuotaSummary(data)
                if !groups.isEmpty {
                    return QuotaSnapshot(
                        fetchedAt: Date(),
                        accountEmail: metadata.email,
                        tierName: metadata.tierName,
                        projectId: effectiveProject,
                        authMode: authMode,
                        resolvedSourceLabel: token.sourceLabel,
                        groups: groups,
                        errorMessage: nil
                    )
                }
            } catch let error as QuotaAPIError {
                if case .unauthorized = error {
                    throw error
                }
                lastError = error
            } catch {
                lastError = error
            }
        }

        // 2. Fallback: v1internal:retrieveUserQuota
        for baseURL in baseURLs {
            do {
                var body: [String: Any] = [:]
                if let effectiveProject, !effectiveProject.isEmpty {
                    body["project"] = effectiveProject
                }
                let data = try await postJSON(
                    urlString: "\(baseURL)/v1internal:retrieveUserQuota",
                    body: body,
                    accessToken: token.accessToken,
                    userAgent: settings.customUserAgent
                )
                let groups = try QuotaAPIParser.parseRetrieveUserQuota(data)
                if !groups.isEmpty {
                    return QuotaSnapshot(
                        fetchedAt: Date(),
                        accountEmail: metadata.email,
                        tierName: metadata.tierName,
                        projectId: effectiveProject,
                        authMode: authMode,
                        resolvedSourceLabel: token.sourceLabel,
                        groups: groups,
                        errorMessage: nil
                    )
                }
            } catch let error as QuotaAPIError {
                if case .unauthorized = error {
                    throw error
                }
                lastError = error
            } catch {
                lastError = error
            }
        }

        // 3. Final fallback: v1internal:fetchAvailableModels
        for baseURL in baseURLs {
            do {
                let data = try await postJSON(
                    urlString: "\(baseURL)/v1internal:fetchAvailableModels",
                    body: [:],
                    accessToken: token.accessToken,
                    userAgent: settings.customUserAgent
                )
                let groups = try QuotaAPIParser.parseAvailableModels(data)
                if !groups.isEmpty {
                    return QuotaSnapshot(
                        fetchedAt: Date(),
                        accountEmail: metadata.email,
                        tierName: metadata.tierName,
                        projectId: effectiveProject,
                        authMode: authMode,
                        resolvedSourceLabel: token.sourceLabel,
                        groups: groups,
                        errorMessage: nil
                    )
                }
            } catch let error as QuotaAPIError {
                if case .unauthorized = error {
                    throw error
                }
                lastError = error
            } catch {
                lastError = error
            }
        }

        throw lastError ?? QuotaAPIError.emptyQuotaResponse
    }

    private func resolveMetadata(token: OAuthToken, settings: AppSettings) async -> CachedSessionMetadata {
        let fingerprint = sha256Hex(token.accessToken)
        if let cache = metadataCache,
           cache.tokenFingerprint == fingerprint,
           Date().timeIntervalSince(cache.fetchedAt) < metadataTTL {
            return cache
        }

        async let emailTask = fetchUserEmail(accessToken: token.accessToken)
        async let codeAssistTask = fetchLoadCodeAssist(token: token, settings: settings)

        let email = await emailTask
        let codeAssist = await codeAssistTask

        let resolved = CachedSessionMetadata(
            tokenFingerprint: fingerprint,
            fetchedAt: Date(),
            email: email ?? token.accountEmail,
            projectId: codeAssist?.projectId ?? token.quotaProjectId,
            tierName: codeAssist?.tierName
        )
        metadataCache = resolved
        return resolved
    }

    private func fetchUserEmail(accessToken: String) async -> String? {
        guard let url = URL(string: Self.userInfoURL) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            return nil
        }
        return QuotaAPIParser.parseUserInfo(data)?.email
    }

    private func fetchLoadCodeAssist(
        token: OAuthToken,
        settings: AppSettings
    ) async -> QuotaAPIParser.LoadCodeAssistMetadata? {
        let body: [String: Any] = [
            "metadata": [
                "ideType": "ANTIGRAVITY",
                "platform": "PLATFORM_UNSPECIFIED",
                "pluginType": "GEMINI"
            ]
        ]

        for baseURL in endpointBaseURLs(for: settings.endpointChannel) {
            if let data = try? await postJSON(
                urlString: "\(baseURL)/v1internal:loadCodeAssist",
                body: body,
                accessToken: token.accessToken,
                userAgent: settings.customUserAgent
            ),
               let parsed = try? QuotaAPIParser.parseLoadCodeAssist(data) {
                return parsed
            }
        }
        return nil
    }

    private func endpointBaseURLs(for channel: EndpointChannel) -> [String] {
        switch channel {
        case .auto:
            return [Self.dailyBaseURL, Self.prodBaseURL]
        case .daily:
            return [Self.dailyBaseURL]
        case .production:
            return [Self.prodBaseURL]
        }
    }

    private func postJSON(
        urlString: String,
        body: [String: Any],
        accessToken: String,
        userAgent: String
    ) async throws -> Data {
        guard let url = URL(string: urlString) else {
            throw QuotaAPIError.invalidResponse("Invalid URL: \(urlString)")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        let trimmedUA = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedUA.isEmpty {
            request.setValue(trimmedUA, forHTTPHeaderField: "User-Agent")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw QuotaAPIError.invalidResponse("Missing HTTP response")
        }

        switch http.statusCode {
        case 200..<300:
            return data
        case 401:
            throw QuotaAPIError.unauthorized(extractErrorMessage(from: data) ?? "Unauthorized")
        case 403:
            throw QuotaAPIError.forbidden(extractErrorMessage(from: data) ?? "Forbidden")
        default:
            throw QuotaAPIError.httpError(
                http.statusCode,
                extractErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
            )
        }
    }

    private func extractErrorMessage(from data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errorDict = json["error"] as? [String: Any],
               let message = errorDict["message"] as? String {
                return message
            }
            if let message = json["message"] as? String {
                return message
            }
        }
        if let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return String(text.prefix(160))
        }
        return nil
    }

    private func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
