import SwiftUI
import GroundLoop

struct MetricRowView: View {
    let metric: UsageMetric
    var onHide: (() -> Void)? = nil

    @State private var isHovering = false

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(metric.label)
                        .font(.system(size: 12, weight: .medium))
                    if let resetsAt = metric.period?.resetsAt {
                        Text(resetCountdown(from: context.date, to: resetsAt))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .layoutPriority(-1)
                    }
                    Spacer(minLength: 0)
                    if let onHide {
                        Button(action: onHide) {
                            Image(systemName: "eye.slash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Hide this metric")
                        .accessibilityLabel("Hide \(metric.label)")
                        .opacity(isHovering ? 1 : 0)
                    }
                    Text(formattedValue)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .layoutPriority(1)
                }
                .lineLimit(1)
                .help("\(metric.label) · \(formattedValue)")
                bar(pace: metric.paceFraction(now: context.date))
                if let hitAt = metric.projectedLimitDate(now: context.date) {
                    Label(
                        "At current rate, limit hit at \(Self.formatHitTime(hitAt, now: context.date))",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
        }
    }

    private func bar(pace: Double?) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(.primary.opacity(0.09))
                    .frame(height: 5)

                RoundedRectangle(cornerRadius: 3)
                    .fill(barColor.gradient)
                    .frame(
                        width: geo.size.width * min(metric.usedPercent / 100, 1.0),
                        height: 5
                    )

                if let pace {
                    Capsule()
                        .fill(Color.secondary)
                        .frame(width: 2, height: 9)
                        .offset(x: min(geo.size.width * pace, geo.size.width - 2))
                        .help("Even pace: where usage would be if spread evenly over the window")
                }
            }
            .frame(height: 9)
        }
        .frame(height: 9)
        // The bar is drawn from shapes, so VoiceOver sees nothing unless the
        // whole bar is exposed as one element with a spoken value.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(metric.label) usage")
        .accessibilityValue(barAccessibilityValue(pace: pace))
    }

    private func barAccessibilityValue(pace: Double?) -> String {
        let used = Int(metric.usedPercent.rounded())
        let remaining = max(0, 100 - used)
        var value = "\(used)% used, \(remaining)% remaining"
        if let pace {
            value += ", even pace \(Int((pace * 100).rounded()))%"
        }
        return value
    }

    static func formatHitTime(_ date: Date, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
        return formatter.string(from: date)
    }

    private func resetCountdown(from now: Date, to resetsAt: Date) -> String {
        let interval = resetsAt.timeIntervalSince(now)
        if interval <= 0 {
            return "Resets now"
        }

        let totalMinutes = Int(interval / 60)
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let minutes = totalMinutes % 60

        let parts: String
        if days > 0 {
            parts = "\(days)d \(hours)h"
        } else if hours > 0 {
            parts = "\(hours)h \(minutes)m"
        } else {
            parts = "\(max(minutes, 1))m"
        }
        return "Resets in \(parts)"
    }

    private var formattedValue: String {
        switch metric.format {
        case .percent:
            String(format: "%.0f%%", metric.usedPercent)
        case .dollars(let used, let limit):
            String(format: "$%.2f / $%.2f", used, limit)
        case .count(let used, let limit, let suffix):
            "\(used)/\(limit) \(suffix)"
        }
    }

    private var barColor: Color {
        if metric.usedPercent >= 90 { return .red }
        if metric.usedPercent >= 75 { return .orange }
        return PanelStyle.accent(scheme)
    }
}
