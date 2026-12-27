import SwiftUI
import Charts
import GroundLoop

/// 6-month usage history sheet for one account. Pulls snapshots from
/// UsageHistoryStore and draws one line per metric using Swift Charts.
struct HistoryChartView: View {
    let account: LLMAccount
    var onClose: () -> Void

    @State private var snapshots: [HistorySnapshot] = []
    @State private var range: HistoryRange = .month

    enum HistoryRange: String, CaseIterable, Identifiable {
        case week = "1W"
        case month = "1M"
        case quarter = "3M"
        case sixMonths = "6M"

        var id: String { rawValue }

        var interval: TimeInterval {
            switch self {
            case .week: return 60 * 60 * 24 * 7
            case .month: return 60 * 60 * 24 * 30
            case .quarter: return 60 * 60 * 24 * 90
            case .sixMonths: return 60 * 60 * 24 * 180
            }
        }
    }

    private var filtered: [HistorySnapshot] {
        let cutoff = Date().addingTimeInterval(-range.interval)
        return snapshots
            .filter { $0.capturedAt >= cutoff }
            .sorted { $0.capturedAt < $1.capturedAt }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(account.service.displayName) history")
                        .font(.headline)
                    Text(account.label)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close history")
            }

            Picker("Range", selection: $range) {
                ForEach(HistoryRange.allCases) { r in
                    Text(r.rawValue).tag(r)
                }
            }
            .pickerStyle(.segmented)

            if filtered.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.title2)
                        .foregroundColor(.secondary)
                    Text("No history yet")
                        .font(.subheadline)
                    Text("History is recorded as you use the app. Come back after a few refreshes.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
            } else {
                let countsByMetric = Dictionary(grouping: filtered, by: \.metricLabel)
                    .mapValues(\.count)
                let needMoreSamples = countsByMetric.values.allSatisfy { $0 < 2 }
                let yUpper = autoYUpperBound(for: filtered)

                Chart(filtered) { point in
                    LineMark(
                        x: .value("Date", point.capturedAt),
                        y: .value("Used %", point.usedPercent)
                    )
                    .foregroundStyle(by: .value("Metric", point.metricLabel))
                    .interpolationMethod(.monotone)

                    AreaMark(
                        x: .value("Date", point.capturedAt),
                        y: .value("Used %", point.usedPercent)
                    )
                    .foregroundStyle(by: .value("Metric", point.metricLabel))
                    .opacity(0.12)
                    .interpolationMethod(.monotone)

                    // Always render the dot so a single sample is visible —
                    // LineMark/AreaMark draw nothing for a 1-point series.
                    PointMark(
                        x: .value("Date", point.capturedAt),
                        y: .value("Used %", point.usedPercent)
                    )
                    .foregroundStyle(by: .value("Metric", point.metricLabel))
                    .symbolSize(36)
                }
                .chartXScale(domain: Date().addingTimeInterval(-range.interval)...Date())
                .chartYScale(domain: 0...yUpper)
                .chartYAxis {
                    AxisMarks(position: .trailing) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                if v < 1 {
                                    Text(String(format: "%.2f%%", v))
                                } else if v < 10 {
                                    Text(String(format: "%.1f%%", v))
                                } else {
                                    Text("\(Int(v))%")
                                }
                            }
                        }
                    }
                }
                .chartLegend(position: .bottom, alignment: .leading, spacing: 8)
                .frame(height: 220)

                if needMoreSamples {
                    Text("Only one sample so far — lines will appear once a second refresh records.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: account.id) {
            snapshots = await UsageHistoryStore.shared.snapshots(forAccount: account.id)
        }
    }

    /// Auto-zoom the Y axis so chronically-near-zero metrics (like a fresh
    /// Cursor billing cycle at 0.5%) are still visually meaningful.
    private func autoYUpperBound(for points: [HistorySnapshot]) -> Double {
        let maxUsed = points.map(\.usedPercent).max() ?? 0
        if maxUsed <= 1 { return max(maxUsed * 1.5, 1) }
        if maxUsed <= 10 { return ceil(maxUsed / 2) * 2 + 1 }
        if maxUsed <= 50 { return min(100, ceil(maxUsed / 10) * 10 + 5) }
        return 100
    }
}
