#if canImport(AgyUsageCore)
import AgyUsageCore
#endif
import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject var monitor: UsageMonitor
    @ObservedObject var updater: AutoUpdateController

    @State private var cliPathInput: String = ""
    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                cliSection
                generalSection
            }
            .padding(12)
        }
        .task {
            cliPathInput = monitor.settings.customCLIPath
            await monitor.refreshCLIStatus()
        }
    }

    private var cliSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Antigravity CLI (agy)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if monitor.detectedCLIPath != nil {
                    Text("Ready")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.green)
                } else {
                    Text("Not Found")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                }
            }

            if let path = monitor.detectedCLIPath {
                Text("Binary: \(path)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            } else {
                Text("Install the official `agy` CLI and sign in via Terminal, or choose its path below.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                TextField("Optional custom agy path (auto-detected if empty)", text: $cliPathInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))

                Button("Browse…") {
                    browseForCLIBinary()
                }
                .controlSize(.small)

                Button("Apply") {
                    monitor.updateSettings { $0.customCLIPath = cliPathInput }
                }
                .controlSize(.small)
            }

            Toggle("Force file token storage", isOn: Binding(
                get: { monitor.settings.forceFileTokenStorage },
                set: { val in monitor.updateSettings { $0.forceFileTokenStorage = val } }
            ))
            .font(.system(size: 11.5))
            .toggleStyle(.checkbox)

            Text("Sets `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1` when running `agy`. Queries quota via `agy -p '/usage' --output-format json` without reading tokens or calling internal APIs.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Polling & Display")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            HStack {
                Text("Refresh Interval")
                    .font(.system(size: 11.5))
                Spacer()
                Picker("", selection: Binding(
                    get: { monitor.settings.pollingIntervalSeconds },
                    set: { sec in monitor.updateSettings { $0.pollingIntervalSeconds = sec } }
                )) {
                    Text("Manual").tag(0)
                    Text("2 min").tag(120)
                    Text("5 min").tag(300)
                    Text("10 min").tag(600)
                    Text("15 min").tag(900)
                    Text("30 min").tag(1800)
                }
                .labelsHidden()
                .frame(width: 110)
                .controlSize(.small)
            }

            Toggle("Show percentage in menu bar", isOn: Binding(
                get: { monitor.settings.showPercentageInMenuBar },
                set: { val in monitor.updateSettings { $0.showPercentageInMenuBar = val } }
            ))
            .font(.system(size: 11.5))
            .toggleStyle(.checkbox)

            Toggle("Show floating desktop widget", isOn: Binding(
                get: { monitor.settings.showFloatingWidget },
                set: { val in monitor.updateSettings { $0.showFloatingWidget = val } }
            ))
            .font(.system(size: 11.5))
            .toggleStyle(.checkbox)

            Toggle("Launch at login", isOn: $launchAtLogin)
                .font(.system(size: 11.5))
                .toggleStyle(.checkbox)
                .onChange(of: launchAtLogin) { _, newValue in
                    do {
                        if newValue {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                    } catch {
                        launchAtLogin = (SMAppService.mainApp.status == .enabled)
                    }
                }

            Divider()

            Toggle("Auto-update from GitHub Releases (weekly & on launch)", isOn: Binding(
                get: { monitor.settings.autoUpdateEnabled },
                set: { val in monitor.updateSettings { $0.autoUpdateEnabled = val } }
            ))
            .font(.system(size: 11.5))
            .toggleStyle(.checkbox)

            HStack(spacing: 8) {
                Text("Version v\(updater.currentVersionString)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(updater.isChecking ? "Checking…" : (updater.isInstalling ? "Updating…" : "Check Now")) {
                    updater.checkForUpdatesNow()
                }
                .controlSize(.small)
                .disabled(updater.isChecking || updater.isInstalling)
            }

            if let status = updater.statusMessage {
                Text(status)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private func browseForCLIBinary() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.message = "Select the official `agy` CLI executable"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        cliPathInput = url.path
        monitor.updateSettings { $0.customCLIPath = url.path }
    }
}
