#if canImport(AgyUsageCore)
import AgyUsageCore
#endif
import AppKit
import Foundation

@MainActor
final class AutoUpdateController: ObservableObject {
    private static let lastCheckKey = "com.beomi.AgyUsageWidget.lastUpdateCheckAt"
    private static let weeklyInterval: TimeInterval = 7 * 24 * 60 * 60
    private static let pollTickSeconds: Int = 6 * 60 * 60

    @Published private(set) var isChecking: Bool = false
    @Published private(set) var isInstalling: Bool = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var availableUpdate: ReleaseUpdateInfo?

    let currentVersionString: String

    private let client: GitHubReleaseClient
    private let defaults: UserDefaults
    private var autoUpdateEnabled: Bool = true
    private var periodicTimer: DispatchSourceTimer?
    private var launchCheckTask: Task<Void, Never>?
    private var failedTagInSession: String?

    init(
        client: GitHubReleaseClient = GitHubReleaseClient(),
        defaults: UserDefaults = .standard,
        bundle: Bundle = .main
    ) {
        self.client = client
        self.defaults = defaults
        self.currentVersionString = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
    }

    deinit {
        periodicTimer?.cancel()
        launchCheckTask?.cancel()
    }

    func start(autoUpdateEnabled: Bool) {
        self.autoUpdateEnabled = autoUpdateEnabled
        reschedulePeriodicTimer()

        guard autoUpdateEnabled else { return }
        launchCheckTask?.cancel()
        launchCheckTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.checkForUpdates(automatic: true)
        }
    }

    func stop() {
        periodicTimer?.cancel()
        periodicTimer = nil
        launchCheckTask?.cancel()
        launchCheckTask = nil
    }

    func setAutoUpdateEnabled(_ enabled: Bool) {
        self.autoUpdateEnabled = enabled
        if enabled {
            reschedulePeriodicTimer()
        } else {
            launchCheckTask?.cancel()
            launchCheckTask = nil
        }
    }

    func checkForUpdatesNow() {
        Task { [weak self] in
            await self?.checkForUpdates(automatic: false)
        }
    }

    func checkForUpdatesIfWeeklyDue() {
        guard autoUpdateEnabled else { return }
        let lastCheck = defaults.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
        if Date().timeIntervalSince(lastCheck) >= Self.weeklyInterval {
            Task { [weak self] in
                await self?.checkForUpdates(automatic: true)
            }
        }
    }

    func checkForUpdates(automatic: Bool) async {
        guard !isChecking && !isInstalling else { return }
        if automatic && !autoUpdateEnabled { return }

        isChecking = true
        if !automatic {
            statusMessage = "Checking GitHub Releases…"
        }

        do {
            let latest = try await client.fetchLatestRelease()
            defaults.set(Date(), forKey: Self.lastCheckKey)
            isChecking = false

            guard let currentVersion = SemanticVersion(currentVersionString) else {
                if !automatic {
                    statusMessage = "Current version (\(currentVersionString)) is invalid."
                }
                return
            }

            if latest.version > currentVersion {
                availableUpdate = latest
                if automatic && failedTagInSession == latest.tagName {
                    return
                }
                await installUpdate(latest, automatic: automatic)
            } else {
                availableUpdate = nil
                if !automatic {
                    statusMessage = "Up to date (v\(currentVersionString))"
                }
            }
        } catch {
            isChecking = false
            if !automatic {
                statusMessage = error.localizedDescription
            }
        }
    }

    func installUpdate(_ release: ReleaseUpdateInfo, automatic: Bool) async {
        guard !isInstalling else { return }
        isInstalling = true
        statusMessage = "Downloading \(release.tagName)…"

        do {
            let appURL = Bundle.main.bundleURL
            guard appURL.pathExtension == "app" else {
                throw UpdateCheckError.destinationNotWritable(appURL.path)
            }
            let parentDir = appURL.deletingLastPathComponent()
            guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
                throw UpdateCheckError.destinationNotWritable(appURL.path)
            }

            let zipData = try await client.downloadData(from: release.zipDownloadURL)

            if let checksumURL = release.checksumDownloadURL {
                let checksumData = try await client.downloadData(from: checksumURL)
                if let checksumText = String(data: checksumData, encoding: .utf8),
                   let expectedHash = GitHubReleaseClient.expectedSHA256(
                       for: release.zipAssetName,
                       in: checksumText
                   ) {
                    let actualHash = GitHubReleaseClient.sha256Hex(of: zipData)
                    if actualHash.lowercased() != expectedHash.lowercased() {
                        throw UpdateCheckError.checksumMismatch(expected: expectedHash, actual: actualHash)
                    }
                }
            }

            statusMessage = "Installing \(release.tagName)…"

            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("AgyUsageUpdate-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

            let zipFileURL = tempRoot.appendingPathComponent(release.zipAssetName)
            let extractDir = tempRoot.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            try zipData.write(to: zipFileURL, options: .atomic)

            try await runProcess(
                executablePath: "/usr/bin/ditto",
                arguments: ["-x", "-k", zipFileURL.path, extractDir.path]
            )

            guard let extractedApp = findAppBundle(in: extractDir) else {
                throw UpdateCheckError.extractionFailed("No .app bundle found in archive.")
            }

            do {
                try await runProcess(
                    executablePath: "/usr/bin/codesign",
                    arguments: ["--verify", "--deep", "--strict", extractedApp.path]
                )
            } catch {
                throw UpdateCheckError.codeSignatureInvalid(error.localizedDescription)
            }

            try launchReplacementScript(
                sourceApp: extractedApp,
                destinationApp: appURL,
                tempRoot: tempRoot
            )

            NSApplication.shared.terminate(nil)
        } catch {
            isInstalling = false
            failedTagInSession = release.tagName
            statusMessage = automatic
                ? "Auto-update failed: \(error.localizedDescription)"
                : error.localizedDescription
        }
    }

    private func reschedulePeriodicTimer() {
        periodicTimer?.cancel()
        periodicTimer = nil

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + .seconds(Self.pollTickSeconds),
            repeating: .seconds(Self.pollTickSeconds),
            leeway: .seconds(300)
        )
        timer.setEventHandler { [weak self] in
            self?.checkForUpdatesIfWeeklyDue()
        }
        timer.resume()
        periodicTimer = timer
    }

    private func findAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        if let direct = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            if let app = direct.first(where: { $0.pathExtension == "app" }) {
                return app
            }
            for item in direct where item.hasDirectoryPath {
                if let nested = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil),
                   let app = nested.first(where: { $0.pathExtension == "app" }) {
                    return app
                }
            }
        }
        return nil
    }

    private func runProcess(executablePath: String, arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments
            let errPipe = Pipe()
            process.standardError = errPipe
            process.standardOutput = Pipe()
            process.terminationHandler = { proc in
                if proc.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(proc.terminationStatus)"
                    continuation.resume(throwing: UpdateCheckError.extractionFailed(errText))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    private func launchReplacementScript(sourceApp: URL, destinationApp: URL, tempRoot: URL) throws {
        let script = """
        #!/bin/sh
        set -e
        PID="$1"
        SRC="$2"
        DST="$3"
        TMP="$4"
        BACKUP="${DST}.backup.$$"
        while kill -0 "$PID" 2>/dev/null; do
          sleep 0.2
        done
        mv "$DST" "$BACKUP"
        if /usr/bin/ditto "$SRC" "$DST"; then
          rm -rf "$BACKUP"
        else
          rm -rf "$DST"
          mv "$BACKUP" "$DST"
          rm -rf "$TMP"
          exit 1
        fi
        rm -rf "$TMP"
        /usr/bin/open "$DST"
        """

        let scriptURL = tempRoot.appendingPathComponent("apply_update.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            scriptURL.path,
            String(ProcessInfo.processInfo.processIdentifier),
            sourceApp.path,
            destinationApp.path,
            tempRoot.path
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
