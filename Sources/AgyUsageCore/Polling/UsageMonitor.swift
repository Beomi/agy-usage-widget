import Combine
import Foundation

/// Low-overhead polling engine querying quota via the official `agy` CLI and persisting the latest snapshot.
@MainActor
public final class UsageMonitor: ObservableObject {
    @Published public private(set) var snapshot: QuotaSnapshot?
    @Published public private(set) var isRefreshing: Bool = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var detectedCLIPath: String?
    @Published public var settings: AppSettings

    private let cliClient: AgyCLIClient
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
        cliClient: AgyCLIClient = AgyCLIClient(),
        snapshotStore: SnapshotStore = .shared,
        onSnapshotUpdated: ((QuotaSnapshot, Bool) -> Void)? = nil
    ) {
        let loadedSettings = settings ?? AppSettings.load(from: defaults)
        self.settings = loadedSettings
        self.defaults = defaults
        self.cliClient = cliClient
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
            await refreshCLIStatus()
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
        if settings.pollingIntervalSeconds > 0 {
            refreshNow()
        }
    }

    public func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        let previousInterval = settings.pollingIntervalSeconds
        let previousCLIPath = settings.customCLIPath
        let previousForceFileTokenStorage = settings.forceFileTokenStorage

        mutate(&settings)
        settings.save(to: defaults)

        if settings.pollingIntervalSeconds != previousInterval, !isPausedForSleep {
            rescheduleTimer()
        }

        if settings.customCLIPath != previousCLIPath {
            Task {
                await refreshCLIStatus()
                refreshNow()
            }
        } else if settings.forceFileTokenStorage != previousForceFileTokenStorage {
            refreshNow()
        }
    }

    public func refreshCLIStatus() async {
        detectedCLIPath = await cliClient.resolveExecutablePath(customPath: settings.customCLIPath)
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
            let freshSnapshot = try await cliClient.fetchQuotaSnapshot(
                customCLIPath: currentSettings.customCLIPath,
                forceFileTokenStorage: currentSettings.forceFileTokenStorage
            )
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
                    resolvedSourceLabel: "agy CLI",
                    groups: [],
                    errorMessage: message
                )
                snapshot = emptyError
                try? snapshotStore.save(emptyError)
                onSnapshotUpdated?(emptyError, false)
            }
        }
        await refreshCLIStatus()
    }

    private func rescheduleTimer() {
        timer?.cancel()
        timer = nil

        guard settings.pollingIntervalSeconds > 0 else {
            return
        }

        let interval = max(60, settings.pollingIntervalSeconds)
        let newTimer = DispatchSource.makeTimerSource(queue: .main)
        newTimer.schedule(
            deadline: .now() + .seconds(interval),
            repeating: .seconds(interval),
            leeway: .seconds(10)
        )
        newTimer.setEventHandler { [weak self] in
            self?.refreshNow()
        }
        newTimer.resume()
        timer = newTimer
    }
}
