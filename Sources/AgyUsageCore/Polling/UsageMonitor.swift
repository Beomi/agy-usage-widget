import Combine
import Foundation

/// Low-overhead polling engine driving 1-minute quota refreshes and persisting the latest snapshot.
@MainActor
public final class UsageMonitor: ObservableObject {
    @Published public private(set) var snapshot: QuotaSnapshot?
    @Published public private(set) var isRefreshing: Bool = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var isOAuthSignedIn: Bool = false
    @Published public private(set) var hasOAuthClientConfig: Bool = false
    @Published public private(set) var detectedComputerSources: [String] = []
    @Published public var settings: AppSettings

    private let computerAuth: ComputerAuthProvider
    private let googleOAuth: GoogleOAuthProvider
    private let apiClient: QuotaAPIClient
    private let snapshotStore: SnapshotStore
    private let defaults: UserDefaults
    private let onSnapshotUpdated: ((QuotaSnapshot, Bool) -> Void)?

    private var timer: DispatchSourceTimer?
    private var activeTask: Task<Void, Never>?
    private var isPausedForSleep = false
    private var lastWidgetReloadAt: Date = .distantPast

    public init(
        settings: AppSettings? = nil,
        defaults: UserDefaults = .standard,
        computerAuth: ComputerAuthProvider = ComputerAuthProvider(),
        googleOAuth: GoogleOAuthProvider = GoogleOAuthProvider(),
        apiClient: QuotaAPIClient = QuotaAPIClient(),
        snapshotStore: SnapshotStore = .shared,
        onSnapshotUpdated: ((QuotaSnapshot, Bool) -> Void)? = nil
    ) {
        let loadedSettings = settings ?? AppSettings.load(from: defaults)
        self.settings = loadedSettings
        self.defaults = defaults
        self.computerAuth = computerAuth
        self.googleOAuth = googleOAuth
        self.apiClient = apiClient
        self.snapshotStore = snapshotStore
        self.onSnapshotUpdated = onSnapshotUpdated
        self.snapshot = snapshotStore.load()
    }

    deinit {
        timer?.cancel()
        activeTask?.cancel()
    }

    public func start() {
        Task {
            await refreshAuthStatus()
        }
        rescheduleTimer()
        refreshNow()
    }

    public func stop() {
        timer?.cancel()
        timer = nil
        activeTask?.cancel()
        activeTask = nil
    }

    public func pauseForSleep() {
        isPausedForSleep = true
        timer?.cancel()
        timer = nil
    }

    public func resumeFromWake() {
        guard isPausedForSleep else { return }
        isPausedForSleep = false
        rescheduleTimer()
        refreshNow()
    }

    public func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        let previousInterval = settings.pollingIntervalSeconds
        let previousAuthMode = settings.authMode
        let previousSource = settings.computerSource
        let previousKeychain = settings.allowSystemKeychainLookup
        let previousChannel = settings.endpointChannel
        let previousProject = settings.customProjectId

        mutate(&settings)
        settings.save(to: defaults)

        if settings.pollingIntervalSeconds != previousInterval, !isPausedForSleep {
            rescheduleTimer()
        }

        if settings.authMode != previousAuthMode
            || settings.computerSource != previousSource
            || settings.allowSystemKeychainLookup != previousKeychain
            || settings.endpointChannel != previousChannel
            || settings.customProjectId != previousProject {
            Task {
                await computerAuth.clearCache()
                await apiClient.clearCache()
                await refreshAuthStatus()
                refreshNow()
            }
        }
    }

    public func refreshAuthStatus() async {
        let signedIn = await googleOAuth.hasSignedInToken()
        let hasConfig = await googleOAuth.loadClientConfig() != nil
        let sources = await computerAuth.detectedSourcesSummary(
            allowSystemKeychainLookup: settings.allowSystemKeychainLookup
        )
        isOAuthSignedIn = signedIn
        hasOAuthClientConfig = hasConfig
        detectedComputerSources = sources
    }

    public func loadOAuthClientConfig() async -> OAuthClientConfig? {
        await googleOAuth.loadClientConfig()
    }

    public func saveOAuthClientConfig(_ config: OAuthClientConfig) async throws {
        try await googleOAuth.saveClientConfig(config)
        await refreshAuthStatus()
    }

    public func signInWithGoogle(openURL: @escaping @Sendable (URL) -> Void) async throws {
        _ = try await googleOAuth.signIn(openURL: openURL)
        await apiClient.clearCache()
        await refreshAuthStatus()
        updateSettings { $0.authMode = .independentOAuth }
    }

    public func signOutGoogle() async {
        await googleOAuth.signOut()
        await apiClient.clearCache()
        await refreshAuthStatus()
        if settings.authMode == .independentOAuth {
            lastError = AuthError.notSignedIn.errorDescription
        }
    }

    public func refreshNow() {
        guard !isRefreshing else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.performRefresh()
        }
    }

    /// Directly executes one refresh cycle (useful for deterministic unit testing).
    public func performRefresh() async {
        isRefreshing = true
        defer { isRefreshing = false }

        let currentSettings = settings
        do {
            let freshSnapshot = try await fetchWithAuthRetry(settings: currentSettings)
            let previousHeadline = snapshot?.headlinePercent
            let headlineChanged = previousHeadline != freshSnapshot.headlinePercent
            let fifteenMinutesElapsed = Date().timeIntervalSince(lastWidgetReloadAt) >= 15 * 60
            let shouldReloadWidget = headlineChanged || fifteenMinutesElapsed

            snapshot = freshSnapshot
            lastError = nil
            try? snapshotStore.save(freshSnapshot)

            if shouldReloadWidget {
                lastWidgetReloadAt = Date()
            }
            onSnapshotUpdated?(freshSnapshot, shouldReloadWidget)
        } catch is CancellationError {
            return
        } catch {
            let message = error.localizedDescription
            lastError = message
            if let existing = snapshot {
                let updatedWithError = QuotaSnapshot(
                    fetchedAt: existing.fetchedAt,
                    accountEmail: existing.accountEmail,
                    tierName: existing.tierName,
                    projectId: existing.projectId,
                    authMode: currentSettings.authMode,
                    resolvedSourceLabel: existing.resolvedSourceLabel,
                    groups: existing.groups,
                    errorMessage: message
                )
                snapshot = updatedWithError
                try? snapshotStore.save(updatedWithError)
                onSnapshotUpdated?(updatedWithError, false)
            } else {
                let emptyError = QuotaSnapshot(
                    fetchedAt: Date(),
                    authMode: currentSettings.authMode,
                    resolvedSourceLabel: currentSettings.authMode.displayName,
                    groups: [],
                    errorMessage: message
                )
                snapshot = emptyError
                try? snapshotStore.save(emptyError)
                onSnapshotUpdated?(emptyError, false)
            }
        }
        await refreshAuthStatus()
    }

    private func fetchWithAuthRetry(settings: AppSettings) async throws -> QuotaSnapshot {
        let initialToken = try await resolveToken(settings: settings, forceRefresh: false)
        do {
            return try await apiClient.fetchQuotaSnapshot(
                token: initialToken,
                settings: settings,
                authMode: settings.authMode
            )
        } catch QuotaAPIError.unauthorized {
            let refreshedToken = try await resolveToken(settings: settings, forceRefresh: true)
            return try await apiClient.fetchQuotaSnapshot(
                token: refreshedToken,
                settings: settings,
                authMode: settings.authMode
            )
        }
    }

    private func resolveToken(settings: AppSettings, forceRefresh: Bool) async throws -> OAuthToken {
        switch settings.authMode {
        case .computerAuto:
            return try await computerAuth.resolveToken(
                preferredSource: settings.computerSource,
                allowSystemKeychainLookup: settings.allowSystemKeychainLookup,
                forceRefresh: forceRefresh
            )
        case .independentOAuth:
            return try await googleOAuth.validAccessToken(forceRefresh: forceRefresh)
        }
    }

    private func rescheduleTimer() {
        timer?.cancel()
        timer = nil

        let interval = max(15, settings.pollingIntervalSeconds)
        let newTimer = DispatchSource.makeTimerSource(queue: .main)
        newTimer.schedule(
            deadline: .now() + .seconds(interval),
            repeating: .seconds(interval),
            leeway: .seconds(5)
        )
        newTimer.setEventHandler { [weak self] in
            self?.refreshNow()
        }
        newTimer.resume()
        timer = newTimer
    }
}
