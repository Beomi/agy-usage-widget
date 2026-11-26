import SwiftUI
import WidgetKit

struct AgyUsageEntry: TimelineEntry {
    let date: Date
    let snapshot: QuotaSnapshot?
}

struct AgyUsageProvider: TimelineProvider {
    func placeholder(in context: Context) -> AgyUsageEntry {
        AgyUsageEntry(
            date: Date(),
            snapshot: QuotaSnapshot(
                fetchedAt: Date(),
                accountEmail: "dev@example.com",
                tierName: "Pro",
                authMode: .computerAuto,
                resolvedSourceLabel: "Antigravity CLI",
                groups: [
                    QuotaGroup(
                        id: "gemini",
                        displayName: "Gemini Models",
                        buckets: [
                            QuotaBucket(
                                id: "gemini-5h",
                                label: "5h Limit",
                                remainingFraction: 0.84,
                                resetTime: Date().addingTimeInterval(3600),
                                window: "5h"
                            ),
                            QuotaBucket(
                                id: "gemini-weekly",
                                label: "Weekly Limit",
                                remainingFraction: 0.91,
                                resetTime: Date().addingTimeInterval(86400 * 3),
                                window: "7d"
                            )
                        ]
                    )
                ]
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (AgyUsageEntry) -> Void) {
        let entry = AgyUsageEntry(date: Date(), snapshot: SnapshotStore.shared.load())
        completion(entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AgyUsageEntry>) -> Void) {
        let now = Date()
        let entry = AgyUsageEntry(date: now, snapshot: SnapshotStore.shared.load())
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }
}

struct AgyUsageWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: AgyUsageEntry

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallView
            default:
                mediumView
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Agy Quota")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let fetchedAt = entry.snapshot?.fetchedAt {
                    Text(fetchedAt, style: .time)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            if let bucket = entry.snapshot?.headlineBucket {
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    Gauge(value: bucket.remainingFraction) {
                        EmptyView()
                    } currentValueLabel: {
                        Text("\(bucket.remainingPercent)%")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(color(for: bucket.statusLevel))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(bucket.label)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                        if let reset = bucket.formattedResetCountdown(from: entry.date) {
                            Text("Resets \(reset)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
                Text(entry.snapshot?.resolvedSourceLabel ?? "")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Spacer()
                Text(entry.snapshot?.errorMessage ?? "Open Agy Usage to connect")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                Spacer()
            }
        }
        .padding(2)
    }

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Agy Usage")
                    .font(.system(size: 12, weight: .semibold))
                if let email = entry.snapshot?.accountEmail, !email.isEmpty {
                    Text(email)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let fetchedAt = entry.snapshot?.fetchedAt {
                    Text(fetchedAt, style: .time)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            if let snapshot = entry.snapshot, !snapshot.allBuckets.isEmpty {
                let buckets = Array(snapshot.allBuckets.prefix(3))
                VStack(spacing: 6) {
                    ForEach(buckets) { bucket in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(bucket.label)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                if let reset = bucket.formattedResetCountdown(from: entry.date) {
                                    Text(reset)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Text("\(bucket.remainingPercent)%")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(color(for: bucket.statusLevel))
                            }
                            ProgressView(value: bucket.remainingFraction)
                                .tint(color(for: bucket.statusLevel))
                        }
                    }
                }
            } else {
                Spacer()
                Text(entry.snapshot?.errorMessage ?? "No quota snapshot yet. Launch Agy Usage app.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(2)
    }

    private func color(for level: QuotaStatusLevel) -> Color {
        switch level {
        case .healthy: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
}

struct AgyUsageWidget: Widget {
    let kind: String = "com.beomi.AgyUsageWidget.Widget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: AgyUsageProvider()) { entry in
            AgyUsageWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Agy Usage")
        .description("Shows remaining Antigravity & Gemini quota.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
