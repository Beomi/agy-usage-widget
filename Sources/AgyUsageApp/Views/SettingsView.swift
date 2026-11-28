#if canImport(AgyUsageCore)
import AgyUsageCore
#endif
import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var monitor: UsageMonitor
    @ObservedObject var updater: AutoUpdateController

    @State private var clientIdInput: String = ""
    @State private var clientSecretInput: String = ""
    @State private var projectIdInput: String = ""
    @State private var oauthStatusMessage: String?
    @State private var isSigningIn: Bool = false
    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                authModeSection
                if monitor.settings.authMode == .computerAuto {
                    computerAuthSection
                } else {
                    googleOAuthSection
                }
                generalSection
            }
            .padding(12)
        }
        .task {
            if let existing = await monitor.loadOAuthClientConfig() {
                clientIdInput = existing.clientId
                clientSecretInput = existing.clientSecret ?? ""
            }
            projectIdInput = monitor.settings.customProjectId
        }
    }

    private var authModeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Authentication Mode")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            Picker("Auth Mode", selection: Binding(
                get: { monitor.settings.authMode },
                set: { mode in monitor.updateSettings { $0.authMode = mode } }
            )) {
                ForEach(AuthMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var computerAuthSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Computer Credentials (Read-Only)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            Picker("Credential Source", selection: Binding(
                get: { monitor.settings.computerSource },
                set: { src in monitor.updateSettings { $0.computerSource = src } }
            )) {
                ForEach(ComputerAuthSource.allCases) { src in
                    Text(src.displayName).tag(src)
                }
            }
            .controlSize(.small)

            Toggle("Allow macOS Keychain lookup (gemini/antigravity)", isOn: Binding(
                get: { monitor.settings.allowSystemKeychainLookup },
                set: { enabled in monitor.updateSettings { $0.allowSystemKeychainLookup = enabled } }
            ))
            .font(.system(size: 11))
            .toggleStyle(.checkbox)

            let detected = monitor.detectedComputerSources
            Text(detected.isEmpty
                 ? "Detected: none found in standard ~/.gemini or ~/.config paths"
                 : "Detected: \(detected.joined(separator: ", "))")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private var googleOAuthSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Independent Google OAuth (PKCE)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if monitor.isOAuthSignedIn {
                    Text("Connected")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.green)
                }
            }

            TextField("OAuth Client ID (Desktop app)", text: $clientIdInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))

            SecureField("Client Secret (optional for Desktop PKCE)", text: $clientSecretInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))

            HStack(spacing: 6) {
                Button("Import JSON…") {
                    importClientSecretJSON()
                }
                .controlSize(.small)

                Button("Save Client") {
                    saveClientConfig()
                }
                .controlSize(.small)
                .disabled(clientIdInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()

                if monitor.isOAuthSignedIn {
                    Button("Sign Out") {
                        Task {
                            await monitor.signOutGoogle()
                            oauthStatusMessage = "Signed out."
                        }
                    }
                    .controlSize(.small)
                }

                Button(isSigningIn ? "Signing In…" : "Sign in with Google") {
                    startGoogleSignIn()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isSigningIn)
            }

            if let oauthStatusMessage {
                Text(oauthStatusMessage)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
                    Text("30s").tag(30)
                    Text("1 min").tag(60)
                    Text("2 min").tag(120)
                    Text("5 min").tag(300)
                }
                .labelsHidden()
                .frame(width: 110)
                .controlSize(.small)
            }

            HStack {
                Text("Endpoint")
                    .font(.system(size: 11.5))
                Spacer()
                Picker("", selection: Binding(
                    get: { monitor.settings.endpointChannel },
                    set: { ch in monitor.updateSettings { $0.endpointChannel = ch } }
                )) {
                    ForEach(EndpointChannel.allCases) { ch in
                        Text(ch.displayName).tag(ch)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
                .controlSize(.small)
            }

            HStack(spacing: 6) {
                TextField("Optional GCP Project ID override", text: $projectIdInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                Button("Apply") {
                    monitor.updateSettings { $0.customProjectId = projectIdInput }
                }
                .controlSize(.small)
            }

            Toggle("Show percentage in menu bar", isOn: Binding(
                get: { monitor.settings.showPercentageInMenuBar },
                set: { val in monitor.updateSettings { $0.showPercentageInMenuBar = val } }
            ))
            .font(.system(size: 11.5))
            .toggleStyle(.checkbox)

            Toggle("Show floating desktop widget (1m updates)", isOn: Binding(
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

    private func saveClientConfig() {
        let config = OAuthClientConfig(clientId: clientIdInput, clientSecret: clientSecretInput)
        Task {
            do {
                try await monitor.saveOAuthClientConfig(config)
                oauthStatusMessage = "OAuth client saved to Keychain."
            } catch {
                oauthStatusMessage = error.localizedDescription
            }
        }
    }

    private func importClientSecretJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Select your Google Cloud OAuth client_secret.json"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let config = try OAuthClientConfig.fromClientSecretJSON(data)
            clientIdInput = config.clientId
            clientSecretInput = config.clientSecret ?? ""
            Task {
                try await monitor.saveOAuthClientConfig(config)
                oauthStatusMessage = "Imported client config from \(url.lastPathComponent)."
            }
        } catch {
            oauthStatusMessage = error.localizedDescription
        }
    }

    private func startGoogleSignIn() {
        let trimmedId = clientIdInput.trimmingCharacters(in: .whitespacesAndNewlines)
        isSigningIn = true
        oauthStatusMessage = "Waiting for Google sign-in in browser…"

        Task {
            defer { isSigningIn = false }
            do {
                if !trimmedId.isEmpty {
                    let config = OAuthClientConfig(clientId: trimmedId, clientSecret: clientSecretInput)
                    try await monitor.saveOAuthClientConfig(config)
                }
                try await monitor.signInWithGoogle { url in
                    DispatchQueue.main.async {
                        NSWorkspace.shared.open(url)
                    }
                }
                oauthStatusMessage = "Google OAuth connected."
            } catch {
                oauthStatusMessage = error.localizedDescription
            }
        }
    }
}
