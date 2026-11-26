import Foundation

/// Errors thrown by Google Cloud Code Assist / Antigravity quota endpoints.
public enum QuotaAPIError: LocalizedError, Sendable, Equatable {
    case unauthorized(String)
    case forbidden(String)
    case httpError(Int, String)
    case emptyQuotaResponse
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized(let detail):
            return "Authentication expired or rejected (401): \(detail)"
        case .forbidden(let detail):
            return "Access denied (403): \(detail)"
        case .httpError(let code, let detail):
            return "Quota API HTTP \(code): \(detail)"
        case .emptyQuotaResponse:
            return "Quota API returned no model quota buckets for this account."
        case .invalidResponse(let detail):
            return "Unable to decode quota response: \(detail)"
        }
    }
}

/// Wire DTOs and normalizers for Google Cloud Code Assist quota endpoints.
public enum QuotaAPIParser {
    public struct UserInfo: Decodable, Sendable {
        public let email: String?
        public let name: String?
    }

    public struct LoadCodeAssistMetadata: Sendable, Equatable {
        public let projectId: String?
        public let tierName: String?
    }

    private struct RawLoadCodeAssistResponse: Decodable {
        enum ProjectField: Decodable {
            case string(String)
            case object(String?)

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let str = try? container.decode(String.self) {
                    self = .string(str)
                    return
                }
                if let dict = try? container.decode([String: String].self) {
                    self = .object(dict["id"] ?? dict["projectId"])
                    return
                }
                self = .object(nil)
            }

            var value: String? {
                switch self {
                case .string(let s): return s.isEmpty ? nil : s
                case .object(let s): return (s?.isEmpty == false) ? s : nil
                }
            }
        }

        struct Tier: Decodable {
            let id: String?
            let name: String?
        }

        let cloudaicompanionProject: ProjectField?
        let currentTier: Tier?
        let allowedTiers: [Tier]?
    }

    private struct SummaryBucketDTO: Decodable {
        let bucketId: String?
        let displayName: String?
        let remainingFraction: Double?
        let resetTime: String?
        let window: String?
        let modelId: String?
        let tokenType: String?
    }

    private struct SummaryGroupDTO: Decodable {
        let groupId: String?
        let displayName: String?
        let buckets: [SummaryBucketDTO]?
    }

    private struct RetrieveUserQuotaSummaryResponse: Decodable {
        let groups: [SummaryGroupDTO]?
        let buckets: [SummaryBucketDTO]?
    }

    private struct RetrieveUserQuotaResponse: Decodable {
        struct BucketDTO: Decodable {
            let modelId: String?
            let tokenType: String?
            let remainingFraction: Double?
            let resetTime: String?
            let remainingAmount: String?
            let limit: String?
            let displayName: String?
        }

        let buckets: [BucketDTO]?
    }

    private struct FetchAvailableModelsResponse: Decodable {
        struct QuotaInfo: Decodable {
            let remainingFraction: Double?
            let resetTime: String?
        }

        struct ModelEntry: Decodable {
            let displayName: String?
            let quotaInfo: QuotaInfo?
        }

        let models: [String: ModelEntry]?
    }

    public static func parseLoadCodeAssist(_ data: Data) throws -> LoadCodeAssistMetadata {
        let decoded = try JSONDecoder().decode(RawLoadCodeAssistResponse.self, from: data)
        let tier = decoded.currentTier?.name ?? decoded.currentTier?.id
            ?? decoded.allowedTiers?.first?.name ?? decoded.allowedTiers?.first?.id
        return LoadCodeAssistMetadata(
            projectId: decoded.cloudaicompanionProject?.value,
            tierName: tier
        )
    }

    public static func parseUserInfo(_ data: Data) -> UserInfo? {
        try? JSONDecoder().decode(UserInfo.self, from: data)
    }

    public static func parseQuotaSummary(_ data: Data) throws -> [QuotaGroup] {
        let decoded = try JSONDecoder().decode(RetrieveUserQuotaSummaryResponse.self, from: data)
        var groups: [QuotaGroup] = []

        if let rawGroups = decoded.groups {
            for (index, rawGroup) in rawGroups.enumerated() {
                let buckets = (rawGroup.buckets ?? []).enumerated().compactMap { idx, dto in
                    convertSummaryBucket(dto, fallbackIndex: idx, groupPrefix: rawGroup.groupId ?? "group-\(index)")
                }
                if !buckets.isEmpty {
                    let groupId = rawGroup.groupId ?? "group-\(index)"
                    let title = rawGroup.displayName ?? humanizeGroupId(groupId)
                    groups.append(QuotaGroup(id: groupId, displayName: title, buckets: buckets))
                }
            }
        }

        if groups.isEmpty, let flatBuckets = decoded.buckets {
            let converted = flatBuckets.enumerated().compactMap { idx, dto in
                convertSummaryBucket(dto, fallbackIndex: idx, groupPrefix: "summary")
            }
            if !converted.isEmpty {
                groups = groupFlatSummaryBuckets(converted)
            }
        }

        return groups
    }

    public static func parseRetrieveUserQuota(_ data: Data) throws -> [QuotaGroup] {
        let decoded = try JSONDecoder().decode(RetrieveUserQuotaResponse.self, from: data)
        guard let rawBuckets = decoded.buckets, !rawBuckets.isEmpty else {
            return []
        }

        var grouped: [String: [QuotaBucket]] = [:]
        var groupTitles: [String: String] = [:]

        for (index, dto) in rawBuckets.enumerated() {
            guard let fraction = dto.remainingFraction else { continue }
            let modelId = dto.modelId ?? "model-\(index)"
            let groupKey = modelFamilyKey(for: modelId)
            groupTitles[groupKey] = modelFamilyTitle(for: groupKey)

            let reset = dto.resetTime.flatMap { CredentialParsers.parseISO8601Date($0) }
            let label = dto.displayName ?? humanizeModelId(modelId, tokenType: dto.tokenType)
            let bucket = QuotaBucket(
                id: "\(modelId)-\(dto.tokenType ?? "\(index)")",
                label: label,
                modelId: modelId,
                remainingFraction: fraction,
                resetTime: reset,
                window: nil,
                tokenType: dto.tokenType
            )
            grouped[groupKey, default: []].append(bucket)
        }

        return orderedGroups(grouped: grouped, titles: groupTitles)
    }

    public static func parseAvailableModels(_ data: Data) throws -> [QuotaGroup] {
        let decoded = try JSONDecoder().decode(FetchAvailableModelsResponse.self, from: data)
        guard let models = decoded.models, !models.isEmpty else {
            return []
        }

        var grouped: [String: [QuotaBucket]] = [:]
        var groupTitles: [String: String] = [:]

        for (modelId, entry) in models.sorted(by: { $0.key < $1.key }) {
            guard let quotaInfo = entry.quotaInfo,
                  let fraction = quotaInfo.remainingFraction else {
                continue
            }
            let groupKey = modelFamilyKey(for: modelId)
            groupTitles[groupKey] = modelFamilyTitle(for: groupKey)
            let reset = quotaInfo.resetTime.flatMap { CredentialParsers.parseISO8601Date($0) }
            let bucket = QuotaBucket(
                id: modelId,
                label: entry.displayName ?? humanizeModelId(modelId, tokenType: nil),
                modelId: modelId,
                remainingFraction: fraction,
                resetTime: reset
            )
            grouped[groupKey, default: []].append(bucket)
        }

        return orderedGroups(grouped: grouped, titles: groupTitles)
    }

    private static func convertSummaryBucket(
        _ dto: SummaryBucketDTO,
        fallbackIndex: Int,
        groupPrefix: String
    ) -> QuotaBucket? {
        guard let fraction = dto.remainingFraction else { return nil }
        let bucketId = dto.bucketId ?? dto.modelId ?? "\(groupPrefix)-bucket-\(fallbackIndex)"
        let reset = dto.resetTime.flatMap { CredentialParsers.parseISO8601Date($0) }
        let label = dto.displayName ?? humanizeBucketId(bucketId, window: dto.window)
        return QuotaBucket(
            id: bucketId,
            label: label,
            modelId: dto.modelId,
            remainingFraction: fraction,
            resetTime: reset,
            window: dto.window ?? inferWindow(from: bucketId),
            tokenType: dto.tokenType
        )
    }

    private static func groupFlatSummaryBuckets(_ buckets: [QuotaBucket]) -> [QuotaGroup] {
        var grouped: [String: [QuotaBucket]] = [:]
        var titles: [String: String] = [:]
        for bucket in buckets {
            let idLower = bucket.id.lowercased()
            let key: String
            let title: String
            if idLower.contains("gemini") {
                key = "gemini"
                title = "Gemini Models"
            } else if idLower.contains("3p") || idLower.contains("claude") || idLower.contains("gpt") {
                key = "3p"
                title = "Claude & GPT Models"
            } else {
                key = "other"
                title = "Quota"
            }
            titles[key] = title
            grouped[key, default: []].append(bucket)
        }
        return orderedGroups(grouped: grouped, titles: titles)
    }

    private static func orderedGroups(
        grouped: [String: [QuotaBucket]],
        titles: [String: String]
    ) -> [QuotaGroup] {
        let priority = ["gemini", "gemini-pro", "gemini-flash", "3p", "other"]
        let sortedKeys = grouped.keys.sorted { lhs, rhs in
            let lIdx = priority.firstIndex(of: lhs) ?? Int.max
            let rIdx = priority.firstIndex(of: rhs) ?? Int.max
            if lIdx != rIdx { return lIdx < rIdx }
            return lhs < rhs
        }
        return sortedKeys.compactMap { key in
            guard let buckets = grouped[key], !buckets.isEmpty else { return nil }
            return QuotaGroup(id: key, displayName: titles[key] ?? humanizeGroupId(key), buckets: buckets)
        }
    }

    private static func modelFamilyKey(for modelId: String) -> String {
        let lower = modelId.lowercased()
        if lower.contains("gemini") && lower.contains("pro") {
            return "gemini-pro"
        }
        if lower.contains("gemini") && lower.contains("flash") {
            return "gemini-flash"
        }
        if lower.contains("gemini") {
            return "gemini"
        }
        if lower.contains("claude") || lower.contains("gpt") || lower.contains("o1") || lower.contains("o3") {
            return "3p"
        }
        return "other"
    }

    private static func modelFamilyTitle(for key: String) -> String {
        switch key {
        case "gemini": return "Gemini Models"
        case "gemini-pro": return "Gemini Pro"
        case "gemini-flash": return "Gemini Flash"
        case "3p": return "Claude & GPT Models"
        default: return "Other Models"
        }
    }

    private static func humanizeGroupId(_ groupId: String) -> String {
        let lower = groupId.lowercased()
        if lower.contains("gemini") { return "Gemini Models" }
        if lower.contains("3p") || lower.contains("claude") || lower.contains("gpt") {
            return "Claude & GPT Models"
        }
        return groupId.replacingOccurrences(of: "-", with: " ").capitalized
    }

    private static func humanizeBucketId(_ bucketId: String, window: String?) -> String {
        let lower = bucketId.lowercased()
        if lower.contains("5h") || window == "5h" {
            return "5h Limit"
        }
        if lower.contains("weekly") || lower.contains("7d") || window == "7d" {
            return "Weekly Limit"
        }
        return bucketId.replacingOccurrences(of: "-", with: " ").capitalized
    }

    private static func humanizeModelId(_ modelId: String, tokenType: String?) -> String {
        let base = modelId
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
        if let tokenType, !tokenType.isEmpty, tokenType.uppercased() != "REQUESTS" {
            return "\(base) (\(tokenType.lowercased()))"
        }
        return base
    }

    private static func inferWindow(from bucketId: String) -> String? {
        let lower = bucketId.lowercased()
        if lower.contains("5h") { return "5h" }
        if lower.contains("weekly") || lower.contains("7d") { return "7d" }
        return nil
    }
}
