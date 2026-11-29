import Foundation

public enum AgyCLIError: LocalizedError, Sendable, Equatable {
    case cliNotFound(searchedPaths: [String])
    case executionFailed(exitCode: Int32, message: String)
    case timedOut(seconds: Int)
    case invalidOutput(String)
    case emptyQuotaResponse

    public var errorDescription: String? {
        switch self {
        case .cliNotFound(let searchedPaths):
            let hint = searchedPaths.isEmpty ? "Install Antigravity CLI (agy)." : "Searched: \(searchedPaths.joined(separator: ", "))."
            return "Antigravity CLI (agy) not found. \(hint)"
        case .executionFailed(let exitCode, let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "agy CLI failed with exit code \(exitCode)."
            }
            return "agy CLI failed (\(exitCode)): \(trimmed)"
        case .timedOut(let seconds):
            return "agy CLI timed out after \(seconds)s."
        case .invalidOutput(let message):
            return "Invalid agy CLI output: \(message)"
        case .emptyQuotaResponse:
            return "agy CLI returned no quota buckets. Sign in by running `agy` in Terminal."
        }
    }
}

/// Parser for `agy -p '/usage' --output-format json` stdout payloads.
public enum AgyCLIParser {
    private struct UsageEnvelope: Decodable {
        let status: String?
        let response: String?
        let error: String?
        let command: CommandPayload?
    }

    private struct CommandPayload: Decodable {
        let name: String?
        let data: UsageCommandData?
    }

    private struct UsageCommandData: Decodable {
        let description: String?
        let groups: [UsageGroupPayload]?
    }

    private struct UsageGroupPayload: Decodable {
        let name: String
        let description: String?
        let buckets: [UsageBucketPayload]?
    }

    private struct UsageBucketPayload: Decodable {
        let id: String?
        let name: String?
        let description: String?
        let window: String?
        let remaining_fraction: Double?
        let reset_time: String?
    }

    public static func parseUsageJSON(
        _ data: Data,
        fetchedAt: Date = Date(),
        sourceLabel: String = "agy CLI"
    ) throws -> QuotaSnapshot {
        let jsonData = extractJSONObjectData(from: data) ?? data
        let envelope: UsageEnvelope
        do {
            envelope = try JSONDecoder().decode(UsageEnvelope.self, from: jsonData)
        } catch {
            let preview = String(data: data.prefix(160), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = preview.isEmpty ? error.localizedDescription : preview
            throw AgyCLIError.invalidOutput(detail)
        }

        if let status = envelope.status, status.uppercased() != "SUCCESS" {
            let msg = envelope.error ?? envelope.response ?? "status=\(status)"
            throw AgyCLIError.invalidOutput(msg)
        }

        guard let rawGroups = envelope.command?.data?.groups, !rawGroups.isEmpty else {
            throw AgyCLIError.emptyQuotaResponse
        }

        let groups: [QuotaGroup] = rawGroups.compactMap { rawGroup in
            let parsedBuckets: [QuotaBucket] = (rawGroup.buckets ?? []).compactMap { rawBucket in
                guard let fraction = rawBucket.remaining_fraction else { return nil }
                let id = (rawBucket.id?.isEmpty == false)
                    ? rawBucket.id!
                    : "\(slugify(rawGroup.name))-\(slugify(rawBucket.window ?? rawBucket.name ?? "bucket"))"
                let label = normalizeBucketLabel(rawBucket.name, window: rawBucket.window)
                let resetDate = rawBucket.reset_time.flatMap(parseISO8601Date)
                return QuotaBucket(
                    id: id,
                    label: label,
                    remainingFraction: fraction,
                    resetTime: resetDate,
                    window: rawBucket.window
                )
            }
            .sorted(by: sortBuckets)

            guard !parsedBuckets.isEmpty else { return nil }
            return QuotaGroup(
                id: slugify(rawGroup.name),
                displayName: rawGroup.name,
                buckets: parsedBuckets
            )
        }

        guard !groups.isEmpty else {
            throw AgyCLIError.emptyQuotaResponse
        }

        return QuotaSnapshot(
            fetchedAt: fetchedAt,
            resolvedSourceLabel: sourceLabel,
            groups: groups,
            errorMessage: nil
        )
    }

    /// Extracts the outermost JSON object `{ ... }` if stdout includes extra prefix/suffix lines.
    private static func extractJSONObjectData(from data: Data) -> Data? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        guard let firstBrace = text.firstIndex(of: "{"),
              let lastBrace = text.lastIndex(of: "}"),
              firstBrace <= lastBrace else {
            return nil
        }
        return String(text[firstBrace...lastBrace]).data(using: .utf8)
    }

    private static func normalizeBucketLabel(_ rawName: String?, window: String?) -> String {
        let trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lower = trimmed.lowercased()
        let win = window?.lowercased() ?? ""

        if win == "5h" || lower.contains("five hour") || lower.contains("5-hour") || lower.contains("5h") {
            return "5h Limit"
        }
        if win == "weekly" || win == "7d" || lower.contains("weekly") {
            return "Weekly Limit"
        }
        return trimmed.isEmpty ? "Quota" : trimmed
    }

    private static func sortBuckets(_ lhs: QuotaBucket, _ rhs: QuotaBucket) -> Bool {
        let lhsOrder = bucketSortRank(lhs)
        let rhsOrder = bucketSortRank(rhs)
        if lhsOrder != rhsOrder {
            return lhsOrder < rhsOrder
        }
        return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
    }

    private static func bucketSortRank(_ bucket: QuotaBucket) -> Int {
        let win = bucket.window?.lowercased() ?? ""
        if win == "5h" || bucket.label.localizedCaseInsensitiveContains("5h") {
            return 0
        }
        if win == "weekly" || win == "7d" || bucket.label.localizedCaseInsensitiveContains("weekly") {
            return 1
        }
        return 2
    }

    private static func slugify(_ text: String) -> String {
        let lowered = text.lowercased()
        let allowed = lowered.map { ch -> Character in
            (ch.isLetter || ch.isNumber) ? ch : "-"
        }
        let collapsed = String(allowed)
            .split(separator: "-")
            .joined(separator: "-")
        return collapsed.isEmpty ? "group" : collapsed
    }

    public static func parseISO8601Date(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) {
            return date
        }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: trimmed)
    }
}
