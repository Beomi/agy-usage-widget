import Foundation

/// Parsers for local Antigravity, Gemini CLI, and gcloud ADC credential formats.
public enum CredentialParsers {
    /// Parses `~/.gemini/antigravity-cli/antigravity-oauth-token`, Keychain payloads, or `state.vscdb` values.
    /// Supports JSON, nested JSON (`{"token": {...}}`), `go-keyring-base64:`, Base64-wrapped JSON/Protobuf, and raw Protobuf.
    public static func parseAntigravityTokenData(_ data: Data, sourceLabel: String) throws -> OAuthToken {
        return try parseAntigravityTokenData(data, sourceLabel: sourceLabel, depth: 0)
    }

    private static func parseAntigravityTokenData(
        _ data: Data,
        sourceLabel: String,
        depth: Int
    ) throws -> OAuthToken {
        guard depth <= 4 else {
            throw AuthError.invalidCredentialFormat("Unrecognized Antigravity token format in \(sourceLabel).")
        }

        // 1. Direct JSON (flat or nested)
        if let token = parseFlexibleTokenJSON(data, sourceLabel: sourceLabel) {
            return token
        }

        // 2. UTF-8 string: handle go-keyring-base64:/base64: prefixes, raw ya29., or raw Base64
        if let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            if text.hasPrefix("ya29.") {
                return OAuthToken(accessToken: text, sourceLabel: sourceLabel)
            }

            let base64Candidate: String
            if let range = text.range(of: "go-keyring-base64:", options: [.anchored, .caseInsensitive]) {
                base64Candidate = String(text[range.upperBound...])
            } else if let range = text.range(of: "base64:", options: [.anchored, .caseInsensitive]) {
                base64Candidate = String(text[range.upperBound...])
            } else {
                base64Candidate = text
            }

            if let decoded = ProtobufDecoder.decodeBase64Flexible(base64Candidate), decoded != data {
                if let nested = try? parseAntigravityTokenData(decoded, sourceLabel: sourceLabel, depth: depth + 1) {
                    return nested
                }
            }
        }

        // 3. Raw Protobuf
        if let fields = ProtobufDecoder.extractTokenFields(from: data),
           let token = makeToken(from: fields, sourceLabel: sourceLabel) {
            return token
        }

        throw AuthError.invalidCredentialFormat("Unrecognized Antigravity token format in \(sourceLabel).")
    }

    /// Parses `~/.gemini/oauth_creds.json` written by `@google/gemini-cli`.
    public static func parseGeminiCLICredentials(_ data: Data, sourceLabel: String = "Gemini CLI") throws -> OAuthToken {
        guard let token = parseFlexibleTokenJSON(data, sourceLabel: sourceLabel) else {
            throw AuthError.invalidCredentialFormat("Invalid Gemini CLI oauth_creds.json.")
        }
        return token
    }

    /// Parses `~/.config/gcloud/application_default_credentials.json` (`authorized_user`).
    public static func parseGcloudADC(_ data: Data, sourceLabel: String = "gcloud ADC") throws -> OAuthToken {
        struct ADCFile: Decodable {
            let type: String?
            let client_id: String?
            let client_secret: String?
            let refresh_token: String?
            let quota_project_id: String?
        }

        let decoder = JSONDecoder()
        guard let adc = try? decoder.decode(ADCFile.self, from: data) else {
            throw AuthError.invalidCredentialFormat("Invalid gcloud application_default_credentials.json.")
        }
        if let type = adc.type, type != "authorized_user" {
            throw AuthError.invalidCredentialFormat("Unsupported gcloud ADC type '\(type)'; expected 'authorized_user'.")
        }
        guard let refreshToken = adc.refresh_token?.trimmingCharacters(in: .whitespacesAndNewlines),
              !refreshToken.isEmpty,
              let clientId = adc.client_id?.trimmingCharacters(in: .whitespacesAndNewlines),
              !clientId.isEmpty else {
            throw AuthError.invalidCredentialFormat("gcloud ADC is missing refresh_token or client_id.")
        }

        // ADC files store a refresh_token without an access_token; mark expired so it refreshes immediately.
        return OAuthToken(
            accessToken: "",
            refreshToken: refreshToken,
            expiresAt: .distantPast,
            tokenType: "Bearer",
            scope: nil,
            clientId: clientId,
            clientSecret: adc.client_secret,
            quotaProjectId: adc.quota_project_id,
            sourceLabel: sourceLabel
        )
    }

    private static func makeToken(from fields: ProtobufDecoder.ExtractedFields, sourceLabel: String) -> OAuthToken? {
        let access = fields.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let refresh = fields.refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !access.isEmpty || (refresh?.isEmpty == false) else {
            return nil
        }
        return OAuthToken(
            accessToken: access,
            refreshToken: refresh,
            expiresAt: access.isEmpty ? .distantPast : fields.expiresAt,
            tokenType: fields.tokenType ?? "Bearer",
            sourceLabel: sourceLabel
        )
    }

    private static func parseFlexibleTokenJSON(_ data: Data, sourceLabel: String) -> OAuthToken? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let outerEmail = nonEmptyString(root["id_token_email"]) ?? nonEmptyString(root["email"])
        let outerProject = nonEmptyString(root["quota_project_id"]) ?? nonEmptyString(root["project_id"])

        if let direct = buildToken(
            from: root,
            outerEmail: outerEmail,
            outerProject: outerProject,
            sourceLabel: sourceLabel
        ) {
            return direct
        }

        // Check standard nested token containers (e.g., Antigravity {"auth_method":"consumer","token":{...}})
        let preferredKeys = ["token", "oauth_token", "oauthToken", "credentials"]
        for key in preferredKeys {
            if let nested = root[key] as? [String: Any],
               let parsed = buildToken(
                   from: nested,
                   outerEmail: outerEmail,
                   outerProject: outerProject,
                   sourceLabel: sourceLabel
               ) {
                return parsed
            }
        }

        for (_, value) in root {
            if let nested = value as? [String: Any],
               let parsed = buildToken(
                   from: nested,
                   outerEmail: outerEmail,
                   outerProject: outerProject,
                   sourceLabel: sourceLabel
               ) {
                return parsed
            }
        }

        return nil
    }

    private static func buildToken(
        from obj: [String: Any],
        outerEmail: String?,
        outerProject: String?,
        sourceLabel: String
    ) -> OAuthToken? {
        let accessToken = nonEmptyString(obj["access_token"])
            ?? nonEmptyString(obj["accessToken"])
            ?? nonEmptyString(obj["token"])
            ?? ""
        let refreshToken = nonEmptyString(obj["refresh_token"])
            ?? nonEmptyString(obj["refreshToken"])

        guard !accessToken.isEmpty || (refreshToken?.isEmpty == false) else {
            return nil
        }

        let expiresAt = parseFlexibleExpiry(from: obj)
            ?? (accessToken.isEmpty ? .distantPast : nil)

        let tokenType = nonEmptyString(obj["token_type"])
            ?? nonEmptyString(obj["tokenType"])
            ?? "Bearer"
        let scope = nonEmptyString(obj["scope"])
        let clientId = nonEmptyString(obj["client_id"]) ?? nonEmptyString(obj["clientId"])
        let clientSecret = nonEmptyString(obj["client_secret"]) ?? nonEmptyString(obj["clientSecret"])
        let quotaProject = nonEmptyString(obj["quota_project_id"])
            ?? nonEmptyString(obj["project_id"])
            ?? outerProject
        let innerEmail = nonEmptyString(obj["id_token_email"]) ?? nonEmptyString(obj["email"])

        return OAuthToken(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            tokenType: tokenType,
            scope: scope,
            clientId: clientId,
            clientSecret: clientSecret,
            quotaProjectId: quotaProject,
            accountEmail: outerEmail ?? innerEmail,
            sourceLabel: sourceLabel
        )
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseFlexibleExpiry(from obj: [String: Any]) -> Date? {
        let candidateKeys = ["expiry_date", "expires_at", "expiry", "expiresAt"]
        for key in candidateKeys {
            guard let raw = obj[key] else { continue }
            if let num = raw as? Double, num > 0 {
                let seconds = num > 1_000_000_000_000 ? num / 1000.0 : num
                return Date(timeIntervalSince1970: seconds)
            }
            if let num = raw as? Int, num > 0 {
                let dbl = Double(num)
                let seconds = dbl > 1_000_000_000_000 ? dbl / 1000.0 : dbl
                return Date(timeIntervalSince1970: seconds)
            }
            if let str = raw as? String, let date = parseISO8601Date(str) {
                return date
            }
        }
        return nil
    }

    public static func parseISO8601Date(_ string: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) {
            return date
        }

        // Normalize microsecond/nanosecond precision (e.g. .617333+09:00) to milliseconds (.617+09:00)
        if let normalized = normalizeSubsecondDigits(in: string),
           let date = fractional.date(from: normalized) {
            return date
        }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: string)
    }

    private static func normalizeSubsecondDigits(in string: String) -> String? {
        guard let dotIndex = string.firstIndex(of: ".") else { return nil }
        let afterDot = string.index(after: dotIndex)
        var fracEnd = afterDot
        while fracEnd < string.endIndex, string[fracEnd].isNumber {
            fracEnd = string.index(after: fracEnd)
        }
        let digitCount = string.distance(from: afterDot, to: fracEnd)
        guard digitCount > 3 else { return nil }
        let msEnd = string.index(afterDot, offsetBy: 3)
        return String(string[..<msEnd]) + String(string[fracEnd...])
    }
}
