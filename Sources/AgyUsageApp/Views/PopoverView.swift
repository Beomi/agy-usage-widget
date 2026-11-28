#if canImport(AgyUsageCore)
import AgyUsageCore
#endif
import AppKit
import SwiftUI

struct PopoverView: View {
    @ObservedObject var monitor: UsageMonitor
    @ObservedObject var updater: AutoUpdateController
    @State private var showSettings: Bool
    private let onToggleFloatingWidget: () -> Void
    private let onQuit: () -> Void

    init(
        monitor: UsageMonitor,
        updater: AutoUpdateController,
        initialShowSettings: Bool = false,
        onToggleFloatingWidget: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.monitor = monitor
        self.updater = updater
        self._showSettings = State(initialValue: initialShowSettings)
        self.onToggleFloatingWidget = onToggleFloatingWidget
        self.onQuit = onQuit
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if showSettings {
                SettingsView(monitor: monitor, updater: updater)
            } else {
                mainQuotaBody
            }

            Divider()
            footerBar
        }
        .frame(width: 312, height: 370)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Agy Usage")
                        .font(.system(size: 13.5, weight: .semibold))
                    if let tier = monitor.snapshot?.tierName, !tier.isEmpty {
                        Text(tier)
                            .font(.system(size: 9.5, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text(subtitleText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                monitor.refreshNow()
            } label: {
                Image(systemName: monitor.isRefreshing ? "hourglass" : "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help("Refresh quota now")

            Button {
                onToggleFloatingWidget()
            } label: {
                Image(systemName: monitor.settings.showFloatingWidget ? "pip.fill" : "pip")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(monitor.settings.showFloatingWidget ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(monitor.settings.showFloatingWidget ? "Hide floating desktop widget" : "Show floating desktop widget")

            Button {
                showSettings.toggle()
            } label: {
                Image(systemName: showSettings ? "xmark.circle.fill" : "gearshape")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(showSettings ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(showSettings ? "Back to usage" : "Settings")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var mainQuotaBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let err = monitor.lastError ?? monitor.snapshot?.errorMessage {
                    errorBanner(err)
                }

                if let snapshot = monitor.snapshot, !snapshot.groups.isEmpty {
                    ForEach(snapshot.groups) { group in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(group.displayName)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)

                            ForEach(group.buckets) { bucket in
                                bucketRow(bucket)
                            }
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                    }
                } else {
                    emptyStateCard
                }
            }
            .padding(12)
        }
    }

    private func bucketRow(_ bucket: QuotaBucket) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(bucket.label)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer()
                if let reset = bucket.formattedResetCountdown() {
                    Text("Resets \(reset)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Text("\(bucket.remainingPercent)%")
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(statusColor(bucket.statusLevel))
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                    Capsule()
                        .fill(statusColor(bucket.statusLevel))
                        .frame(width: max(3, geo.size.width * bucket.remainingFraction))
                }
            }
            .frame(height: 6)
        }
    }

    private var emptyStateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "person.badge.key")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                Text("Connect an Account")
                    .font(.system(size: 13, weight: .semibold))
            }
            Text("Use your Mac's existing Antigravity/Gemini CLI session automatically, or sign in with your own Google OAuth client.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Use Computer Auth") {
                    monitor.updateSettings { $0.authMode = .computerAuto }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Google OAuth Setup") {
                    showSettings = true
                    monitor.updateSettings { $0.authMode = .independentOAuth }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            if let snapshot = monitor.snapshot {
                Text("Updated \(formattedTime(snapshot.fetchedAt)) • \(intervalLabel)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else {
                Text("Interval: \(intervalLabel)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let source = monitor.snapshot?.resolvedSourceLabel, !source.isEmpty {
                Text(source)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }

            Button("Quit") {
                onQuit()
            }
            .buttonStyle(.borderless)
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var subtitleText: String {
        if let email = monitor.snapshot?.accountEmail, !email.isEmpty {
            return email
        }
        return monitor.settings.authMode.displayName
    }

    private var intervalLabel: String {
        let secs = monitor.settings.pollingIntervalSeconds
        if secs < 60 { return "\(secs)s" }
        return "\(secs / 60)m"
    }

    private func formattedTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    private func statusColor(_ level: QuotaStatusLevel) -> Color {
        switch level {
        case .healthy: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
}
