import Charts
import SwiftUI

enum HistoryRange: Int, CaseIterable, Identifiable {
    case day = 24, twelve = 12, six = 6, four = 4, one = 1

    var id: Int { rawValue }
    var seconds: TimeInterval { Double(rawValue) * 3600 }

    private var tickInterval: TimeInterval {
        switch self {
        case .day: return 6 * 3600
        case .twelve: return 3 * 3600
        case .six: return 2 * 3600
        case .four: return 3600
        case .one: return 15 * 60
        }
    }

    /// Round clock times (midnight, 6 AM…; or quarter hours) between two dates.
    func ticks(from start: Date, to end: Date) -> [Date] {
        let midnight = Calendar.current.startOfDay(for: start)
        return stride(from: midnight, through: end, by: tickInterval).filter { $0 >= start }
    }
}

/// A graph of a sensor's recorded values, with a choice of time range.
struct HistoryGraphView: View {
    let entry: MenuEntry
    let state: HAEntityState?
    let samples: [HistorySample]

    @AppStorage("historyRangeHours") private var range: HistoryRange = .day
    @State private var hovered: Point?

    private struct Point: Identifiable, Equatable {
        let id: Int
        let date: Date
        let value: Double
        let segment: Int
        let isAlone: Bool
    }

    var body: some View {
        let now = Date()
        let start = now.addingTimeInterval(-range.seconds)
        let points = makePoints(since: start)

        VStack(alignment: .leading, spacing: 6) {
            Picker("Time range", selection: $range) {
                ForEach(HistoryRange.allCases) { Text("\($0.rawValue)h").tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            if points.isEmpty {
                Text(samples.isEmpty ? "No history recorded yet" : "No values in this period")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 110)
            } else {
                chart(points, from: start, to: now)
                    .frame(height: 110)
                caption(points)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .onChange(of: range) { _, _ in hovered = nil }
    }

    private func chart(_ points: [Point], from start: Date, to end: Date) -> some View {
        let domain = yDomain(points)
        return Chart {
            ForEach(points) { p in
                LineMark(x: .value("Time", p.date), y: .value("Value", p.value),
                         series: .value("Run", p.segment))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                if p.isAlone {
                    PointMark(x: .value("Time", p.date), y: .value("Value", p.value))
                        .symbolSize(16)
                }
            }
            if let hovered {
                RuleMark(x: .value("Time", hovered.date))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("Time", hovered.date), y: .value("Value", hovered.value))
                    .symbolSize(50)
            }
        }
        .foregroundStyle(Color.accentColor)
        .chartXScale(domain: start...end)
        .chartYScale(domain: domain)
        .chartXAxis {
            AxisMarks(values: range.ticks(from: start, to: end)) { mark in
                AxisGridLine()
                // A label too close to the right edge would be cut off.
                if let date = mark.as(Date.self), end.timeIntervalSince(date) > range.seconds * (range == .one ? 0.2 : 0.14) {
                    AxisValueLabel(format: range == .one ? .dateTime.hour().minute() : .dateTime.hour())
                }
            }
        }
        .chartYAxis {
            if entry.showAsDuration {
                AxisMarks(values: durationTicks(upTo: domain.upperBound)) { mark in
                    AxisGridLine()
                    AxisValueLabel { if let v = mark.as(Double.self) { Text(StateFormatter.duration(v)) } }
                }
            } else {
                AxisMarks(values: .automatic(desiredCount: 4))
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let location) = phase, let frame = proxy.plotFrame,
                              let date: Date = proxy.value(atX: location.x - geo[frame].minX) else {
                            hovered = nil
                            return
                        }
                        hovered = points.min {
                            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
                        }
                    }
            }
        }
    }

    private func caption(_ points: [Point]) -> Text {
        if let hovered {
            return Text("\(hovered.date.formatted(date: .omitted, time: .shortened)):  \(label(hovered.value))")
        }
        let values = points.map(\.value)
        return Text("Low \(label(values.min() ?? 0))  ·  High \(label(values.max() ?? 0))")
    }

    // MARK: Data

    /// Durations are plotted in seconds, everything else in the sensor's own unit.
    private func makePoints(since start: Date) -> [Point] {
        let scale = entry.showAsDuration ? StateFormatter.secondsPerUnit(state?.unit) : 1
        let runs = HistoryMath.segments(samples, since: start.timeIntervalSince1970,
                                        negativeIsGap: entry.showAsDuration)
        var out: [Point] = []
        for (segment, run) in runs.enumerated() {
            let thinned = HistoryMath.downsample(run, bucket: range.seconds / 150)
            for s in thinned {
                out.append(Point(id: out.count, date: Date(timeIntervalSince1970: s.time),
                                 value: s.value * scale, segment: segment, isAlone: thinned.count == 1))
            }
        }
        return out
    }

    private func label(_ value: Double) -> String {
        entry.showAsDuration ? StateFormatter.duration(value) : StateFormatter.number(value, unit: state?.unit)
    }

    private func yDomain(_ points: [Point]) -> ClosedRange<Double> {
        let values = points.map(\.value)
        let low = values.min() ?? 0, high = values.max() ?? 1
        if entry.showAsDuration { return 0...max(high * 1.05, 60) }
        let pad = high > low ? (high - low) * 0.08 : max(abs(high) * 0.02, 0.5)
        return (low - pad)...(high + pad)
    }

    /// Ticks at round numbers of minutes or hours, at most five of them.
    private func durationTicks(upTo top: Double) -> [Double] {
        let steps: [Double] = [1, 5, 10, 15, 30, 60, 120, 180, 360, 720, 1440].map { $0 * 60 }
        let step = steps.first { top / $0 <= 4 } ?? (top / 4)
        return Array(stride(from: 0, through: top, by: step))
    }
}
