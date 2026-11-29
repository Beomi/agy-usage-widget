import Foundation

public struct AgyCLIResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data, stderr: Data = Data()) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public protocol AgyCLIExecuting: Sendable {
    func execute(
        executablePath: String,
        arguments: [String],
        extraEnvironment: [String: String],
        timeoutSeconds: Int
    ) async throws -> AgyCLIResult
}

/// Default subprocess executor running the official `agy` binary.
public struct ProcessAgyCLIExecutor: AgyCLIExecuting {
    public init() {}

    public func execute(
        executablePath: String,
        arguments: [String],
        extraEnvironment: [String: String] = [:],
        timeoutSeconds: Int
    ) async throws -> AgyCLIResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments

                // GUI apps launched from Finder/LaunchServices do not inherit shell PATH.
                var env = ProcessInfo.processInfo.environment
                let home = FileManager.default.homeDirectoryForCurrentUser.path
                let extraPaths = [
                    "\(home)/.local/bin",
                    "/opt/homebrew/bin",
                    "/usr/local/bin",
                    "/usr/bin",
                    "/bin"
                ]
                let existingPath = env["PATH"] ?? ""
                let mergedPaths = (extraPaths + existingPath.split(separator: ":").map(String.init))
                    .reduce(into: [String]()) { acc, dir in
                        if !dir.isEmpty && !acc.contains(dir) {
                            acc.append(dir)
                        }
                    }
                env["PATH"] = mergedPaths.joined(separator: ":")
                for (key, value) in extraEnvironment {
                    env[key] = value
                }
                process.environment = env

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe
                process.standardInput = FileHandle.nullDevice

                let stateLock = NSLock()
                var timedOut = false
                var stdoutData = Data()
                var stderrData = Data()

                let ioGroup = DispatchGroup()

                do {
                    try process.run()
                } catch {
                    continuation.resume(
                        throwing: AgyCLIError.executionFailed(exitCode: -1, message: error.localizedDescription)
                    )
                    return
                }

                // Read stdout and stderr concurrently to avoid pipe buffer deadlocks.
                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    stateLock.lock()
                    stdoutData = data
                    stateLock.unlock()
                    ioGroup.leave()
                }

                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    stateLock.lock()
                    stderrData = data
                    stateLock.unlock()
                    ioGroup.leave()
                }

                let watchdogSeconds = max(5, timeoutSeconds + 5)
                let watchdog = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                watchdog.schedule(deadline: .now() + .seconds(watchdogSeconds))
                watchdog.setEventHandler {
                    stateLock.lock()
                    timedOut = true
                    stateLock.unlock()
                    if process.isRunning {
                        process.terminate()
                    }
                }
                watchdog.resume()

                process.waitUntilExit()
                watchdog.cancel()
                ioGroup.wait()

                stateLock.lock()
                let didTimeOut = timedOut
                let finalStdout = stdoutData
                let finalStderr = stderrData
                stateLock.unlock()

                if didTimeOut {
                    continuation.resume(throwing: AgyCLIError.timedOut(seconds: timeoutSeconds))
                } else {
                    continuation.resume(
                        returning: AgyCLIResult(
                            exitCode: process.terminationStatus,
                            stdout: finalStdout,
                            stderr: finalStderr
                        )
                    )
                }
            }
        }
    }
}

/// Official `agy` CLI client querying usage via `agy -p '/usage' --output-format json`.
public actor AgyCLIClient {
    private let executor: AgyCLIExecuting
    private let fileExists: @Sendable (String) -> Bool
    private let homeDirectory: URL
    private let environment: [String: String]
    private let timeoutSeconds: Int

    public init(
        executor: AgyCLIExecuting = ProcessAgyCLIExecutor(),
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        timeoutSeconds: Int = 20
    ) {
        self.executor = executor
        self.fileExists = fileExists
        self.homeDirectory = homeDirectory
        self.environment = environment
        self.timeoutSeconds = timeoutSeconds
    }

    public func resolveExecutablePath(customPath: String) -> String? {
        let trimmedCustom = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            let expanded = expandTilde(trimmedCustom)
            return fileExists(expanded) ? expanded : nil
        }

        for candidate in standardSearchPaths() {
            if fileExists(candidate) {
                return candidate
            }
        }
        return nil
    }

    public func fetchQuotaSnapshot(
        customCLIPath: String = "",
        forceFileTokenStorage: Bool = true
    ) async throws -> QuotaSnapshot {
        let trimmedCustom = customCLIPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let executablePath = resolveExecutablePath(customPath: trimmedCustom) else {
            let searched = trimmedCustom.isEmpty ? standardSearchPaths() : [expandTilde(trimmedCustom)]
            throw AgyCLIError.cliNotFound(searchedPaths: searched)
        }

        let arguments = [
            "-p", "/usage",
            "--output-format", "json",
            "--print-timeout", "\(timeoutSeconds)s"
        ]
        let extraEnvironment: [String: String] = forceFileTokenStorage
            ? ["AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1"]
            : [:]

        let result = try await executor.execute(
            executablePath: executablePath,
            arguments: arguments,
            extraEnvironment: extraEnvironment,
            timeoutSeconds: timeoutSeconds
        )

        if result.exitCode != 0 {
            let stderrText = String(data: result.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let stdoutText = String(data: result.stdout, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = !stderrText.isEmpty ? stderrText : stdoutText
            throw AgyCLIError.executionFailed(
                exitCode: result.exitCode,
                message: String(detail.prefix(200))
            )
        }

        return try AgyCLIParser.parseUsageJSON(
            result.stdout,
            fetchedAt: Date(),
            sourceLabel: "agy CLI"
        )
    }

    private func standardSearchPaths() -> [String] {
        var candidates: [String] = [
            homeDirectory.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "/usr/bin/agy"
        ]

        if let envPath = environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent("agy").path
                if !candidates.contains(candidate) {
                    candidates.append(candidate)
                }
            }
        }
        return candidates
    }

    private func expandTilde(_ path: String) -> String {
        if path == "~" {
            return homeDirectory.path
        }
        if path.hasPrefix("~/") {
            return homeDirectory.appendingPathComponent(String(path.dropFirst(2))).path
        }
        return path
    }
}
