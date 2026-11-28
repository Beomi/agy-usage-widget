import Foundation

/// Authentication mechanism used to query Antigravity / Gemini usage quota.
public enum AuthMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case computerAuto = "computer_auto"
    case independentOAuth = "independent_oauth"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .computerAuto:
            return "Computer Auth"
        case .independentOAuth:
            return "Google OAuth"
        }
    }
}

/// Specific local credential source when running in Computer Auth mode.
public enum ComputerAuthSource: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto = "auto"
    case antigravityCLI = "antigravity_cli"
    case antigravityIDE = "antigravity_ide"
    case geminiCLI = "gemini_cli"
    case gcloudADC = "gcloud_adc"
    case antigravityKeychain = "antigravity_keychain"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto:
            return "Auto-detect"
        case .antigravityCLI:
            return "Antigravity CLI Token"
        case .antigravityIDE:
            return "Antigravity IDE DB"
        case .geminiCLI:
            return "Gemini CLI (~/.gemini)"
        case .gcloudADC:
            return "gcloud ADC"
        case .antigravityKeychain:
            return "macOS Keychain (Opt-in)"
        }
    }
}

/// Backend channel preference for Cloud Code Assist quota queries.
public enum EndpointChannel: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto = "auto"
    case daily = "daily"
    case production = "production"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto:
            return "Auto (Daily -> Prod)"
        case .daily:
            return "Daily"
        case .production:
            return "Production"
        }
    }
}

/// Visual health threshold for remaining quota.
public enum QuotaStatusLevel: String, Codable, Sendable, Equatable {
    case healthy
    case warning
    case critical
}

/// Single rate-limit bucket (e.g., 5h window, weekly window, or per-model bucket).
public struct QuotaBucket: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let label: String
    public let modelId: String?
    public let remainingFraction: Double
    public let resetTime: Date?
    public let window: String?
    public let tokenType: String?

    public init(
        id: String,
        label: String,
        modelId: String? = nil,
        remainingFraction: Double,
        resetTime: Date? = nil,
        window: String? = nil,
        tokenType: String? = nil
    ) {
        self.id = id
        self.label = label
        self.modelId = modelId
        self.remainingFraction = min(max(remainingFraction, 0.0), 1.0)
        self.resetTime = resetTime
        self.window = window
        self.tokenType = tokenType
    }

    public var remainingPercent: Int {
        Int((remainingFraction * 100.0).rounded())
    }

    public var usedPercent: Int {
        max(0, 100 - remainingPercent)
    }

    public var statusLevel: QuotaStatusLevel {
        if remainingFraction > 0.50 {
            return .healthy
        } else if remainingFraction >= 0.20 {
            return .warning
        } else {
            return .critical
        }
    }

    /// Formats the remaining duration until `resetTime` relative to `now`.
    public func formattedResetCountdown(from now: Date = Date()) -> String? {
        guard let resetTime else { return nil }
        let delta = resetTime.timeIntervalSince(now)
        if delta <= 0 {
            return "Resetting"
        }
        let totalMinutes = Int(delta / 60)
        if totalMinutes < 1 {
            return "<1m"
        }
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }
}

/// Logical group of quota buckets (e.g., Gemini Models, Claude & GPT).
public struct QuotaGroup: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let displayName: String
    public let buckets: [QuotaBucket]

    public init(id: String, displayName: String, buckets: [QuotaBucket]) {
        self.id = id
        self.displayName = displayName
        self.buckets = buckets
    }

    public var lowestRemainingFraction: Double? {
        buckets.map(\.remainingFraction).min()
    }
}

/// Immutable point-in-time snapshot shared across Menu Bar, Floating Widget, and WidgetKit.
public struct QuotaSnapshot: Codable, Sendable, Equatable {
    public let fetchedAt: Date
    public let accountEmail: String?
    public let tierName: String?
    public let projectId: String?
    public let authMode: AuthMode
    public let resolvedSourceLabel: String
    public let groups: [QuotaGroup]
    public let errorMessage: String?

    public init(
        fetchedAt: Date = Date(),
        accountEmail: String? = nil,
        tierName: String? = nil,
        projectId: String? = nil,
        authMode: AuthMode,
        resolvedSourceLabel: String,
        groups: [QuotaGroup],
        errorMessage: String? = nil
    ) {
        self.fetchedAt = fetchedAt
        self.accountEmail = accountEmail
        self.tierName = tierName
        self.projectId = projectId
        self.authMode = authMode
        self.resolvedSourceLabel = resolvedSourceLabel
        self.groups = groups
        self.errorMessage = errorMessage
    }

    public var allBuckets: [QuotaBucket] {
        groups.flatMap(\.buckets)
    }

    /// Primary group buckets: prefers Gemini group if present, otherwise all buckets.
    private var primaryGroupBuckets: [QuotaBucket] {
        groups
            .first(where: {
                $0.id.localizedCaseInsensitiveContains("gemini")
                    || $0.displayName.localizedCaseInsensitiveContains("gemini")
            })?
            .buckets ?? allBuckets
    }

    /// 5-hour rate-limit bucket, if present.
    public var fiveHourBucket: QuotaBucket? {
        let candidates = primaryGroupBuckets
        return candidates.first(where: Self.isFiveHourBucket)
            ?? allBuckets.first(where: Self.isFiveHourBucket)
    }

    /// Weekly (7-day) rate-limit bucket, if present.
    public var weeklyBucket: QuotaBucket? {
        let candidates = primaryGroupBuckets
        return candidates.first(where: Self.isWeeklyBucket)
            ?? allBuckets.first(where: Self.isWeeklyBucket)
    }

    /// Primary headline bucket: prefers Gemini 5h/primary bucket, otherwise lowest remaining bucket.
    public var headlineBucket: QuotaBucket? {
        let all = allBuckets
        guard !all.isEmpty else { return nil }

        if let fiveHour = fiveHourBucket {
            return fiveHour
        }

        let geminiBuckets = primaryGroupBuckets
        return geminiBuckets.min(by: { $0.remainingFraction < $1.remainingFraction })
            ?? all.min(by: { $0.remainingFraction < $1.remainingFraction })
    }

    /// Secondary headline bucket for compact dual display (Weekly bucket when distinct from headline).
    public var secondaryHeadlineBucket: QuotaBucket? {
        guard let weekly = weeklyBucket else { return nil }
        if let primary = headlineBucket, primary.id == weekly.id {
            return nil
        }
        return weekly
    }

    public var headlinePercent: Int? {
        headlineBucket?.remainingPercent
    }

    private static func isFiveHourBucket(_ bucket: QuotaBucket) -> Bool {
        bucket.window?.lowercased() == "5h"
            || bucket.id.localizedCaseInsensitiveContains("5h")
            || bucket.label.localizedCaseInsensitiveContains("5h")
            || bucket.label.localizedCaseInsensitiveContains("five hour")
    }

    private static func isWeeklyBucket(_ bucket: QuotaBucket) -> Bool {
        let win = bucket.window?.lowercased()
        return win == "7d"
            || win == "weekly"
            || bucket.id.localizedCaseInsensitiveContains("weekly")
            || bucket.id.localizedCaseInsensitiveContains("7d")
            || bucket.label.localizedCaseInsensitiveContains("weekly")
            || bucket.label.localizedCaseInsensitiveContains("7d")
    }
}

/// Persistent user preferences stored in UserDefaults.
public struct AppSettings: Codable, Sendable, Equatable {
    public static let userDefaultsKey = "com.beomi.AgyUsageWidget.settings"

    public var authMode: AuthMode
    public var computerSource: ComputerAuthSource
    public var allowSystemKeychainLookup: Bool
    public var pollingIntervalSeconds: Int
    public var endpointChannel: EndpointChannel
    public var customProjectId: String
    public var customUserAgent: String
    public var showFloatingWidget: Bool
    public var showPercentageInMenuBar: Bool
    public var autoUpdateEnabled: Bool

    public init(
        authMode: AuthMode = .computerAuto,
        computerSource: ComputerAuthSource = .auto,
        allowSystemKeychainLookup: Bool = false,
        pollingIntervalSeconds: Int = 60,
        endpointChannel: EndpointChannel = .auto,
        customProjectId: String = "",
        customUserAgent: String = "antigravity/2.24.0 macos/arm64",
        showFloatingWidget: Bool = false,
        showPercentageInMenuBar: Bool = true,
        autoUpdateEnabled: Bool = true
    ) {
        self.authMode = authMode
        self.computerSource = computerSource
        self.allowSystemKeychainLookup = allowSystemKeychainLookup
        self.pollingIntervalSeconds = pollingIntervalSeconds
        self.endpointChannel = endpointChannel
        self.customProjectId = customProjectId
        self.customUserAgent = customUserAgent
        self.showFloatingWidget = showFloatingWidget
        self.showPercentageInMenuBar = showPercentageInMenuBar
        self.autoUpdateEnabled = autoUpdateEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case authMode
        case computerSource
        case allowSystemKeychainLookup
        case pollingIntervalSeconds
        case endpointChannel
        case customProjectId
        case customUserAgent
        case showFloatingWidget
        case showPercentageInMenuBar
        case autoUpdateEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        self.authMode = try container.decodeIfPresent(AuthMode.self, forKey: .authMode) ?? defaults.authMode
        self.computerSource = try container.decodeIfPresent(ComputerAuthSource.self, forKey: .computerSource) ?? defaults.computerSource
        self.allowSystemKeychainLookup = try container.decodeIfPresent(Bool.self, forKey: .allowSystemKeychainLookup) ?? defaults.allowSystemKeychainLookup
        self.pollingIntervalSeconds = try container.decodeIfPresent(Int.self, forKey: .pollingIntervalSeconds) ?? defaults.pollingIntervalSeconds
        self.endpointChannel = try container.decodeIfPresent(EndpointChannel.self, forKey: .endpointChannel) ?? defaults.endpointChannel
        self.customProjectId = try container.decodeIfPresent(String.self, forKey: .customProjectId) ?? defaults.customProjectId
        self.customUserAgent = try container.decodeIfPresent(String.self, forKey: .customUserAgent) ?? defaults.customUserAgent
        self.showFloatingWidget = try container.decodeIfPresent(Bool.self, forKey: .showFloatingWidget) ?? defaults.showFloatingWidget
        self.showPercentageInMenuBar = try container.decodeIfPresent(Bool.self, forKey: .showPercentageInMenuBar) ?? defaults.showPercentageInMenuBar
        self.autoUpdateEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoUpdateEnabled) ?? defaults.autoUpdateEnabled
    }

    public static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: userDefaultsKey),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.userDefaultsKey)
        }
    }
}
