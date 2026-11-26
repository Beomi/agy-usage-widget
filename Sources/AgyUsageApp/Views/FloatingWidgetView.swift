#if canImport(AgyUsageCore)
import AgyUsageCore
#endif
import SwiftUI

struct FloatingWidgetView: View {
    @ObservedObject var monitor: UsageMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("Agy Quota")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                if let fetchedAt = monitor.snapshot?.fetchedAt {
                    Text(fetchedAt, style: .time)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Button {
                    monitor.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Refresh now")
            }

            if let snapshot = monitor.snapshot, !snapshot.allBuckets.isEmpty {
                let topBuckets = Array(snapshot.allBuckets.prefix(2))
                VStack(spacing: 7) {
                    ForEach(topBuckets) { bucket in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(bucket.label)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                if let reset = bucket.formattedResetCountdown() {
                                    Text(reset)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Text("\(bucket.remainingPercent)%")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(color(for: bucket.statusLevel))
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.12))
                                    Capsule()
                                        .fill(color(for: bucket.statusLevel))
                                        .frame(width: max(2, geo.size.width * bucket.remainingFraction))
                                }
                            }
                            .frame(height: 5)
                        }
                    }
                }
            } else {
                Spacer()
                HStack {
                    Spacer()
                    Text(monitor.lastError ?? "Waiting for quota…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 232, height: 116)
    }

    private func color(for level: QuotaStatusLevel) -> Color {
        switch level {
        case .healthy: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
}
