import AppKit
import Foundation
import Observation

/// One recorded value. `value` is nil when the sensor stopped reporting a number (e.g. "unavailable").
/// Encoded as `[time, value]` to keep the history file small.
struct HistorySample: Codable, Hashable, Sendable {
    var time: TimeInterval
    var value: Double?

    init(time: TimeInterval, value: Double?) {
        self.time = time
        self.value = value
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        time = try c.decode(Double.self)
        value = try c.decodeIfPresent(Double.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(time.rounded())
        if let value { try c.encode(value) } else { try c.encodeNil() }
    }
}

enum Trend: Sendable {
    case rising, falling, steady
}

/// Calculations on a time-ordered list of samples.
enum HistoryMath {
    static let retention: TimeInterval = 24 * 3600
    /// Unchanged values are recorded this often, so gaps show when the app wasn't running.
    static let heartbeat: TimeInterval = 60
    /// Samples further apart than this aren't joined. Allows for the slowest refresh interval (5 minutes).
    static let maxGap: TimeInterval = 660
    static let trendWindow: TimeInterval = 30 * 60
    static let trendMinimumSpan: TimeInterval = 3 * 60

    static func append(_ value: Double?, at time: TimeInterval, to samples: inout [HistorySample]) {
        if let last = samples.last {
            guard time > last.time else { return }
            if last.value == value, value == nil || time - last.time < heartbeat { return }
        } else if value == nil {
            return
        }
        samples.append(HistorySample(time: time, value: value))
    }

    static func prune(_ samples: inout [HistorySample], now: TimeInterval) {
        let cutoff = now - retention
        let expired = samples.firstIndex { $0.time >= cutoff } ?? samples.count
        if expired > 0 { samples.removeFirst(expired) }
    }

    /// Turns Home Assistant's list of changes into regular samples: each value holds until the next change.
    static func expand(_ changes: [HistorySample], until end: TimeInterval) -> [HistorySample] {
        let minimumSpacing: TimeInterval = 10  // some sensors change every second
        let holdSpacing: TimeInterval = 300
        var out: [HistorySample] = []
        for change in changes where change.time <= end {
            if let last = out.last {
                if last.value != nil, change.value != nil {
                    if change.time - last.time < minimumSpacing {
                        out[out.count - 1].value = change.value
                        continue
                    }
                    hold(last, until: change.time, spacing: holdSpacing, in: &out)
                } else if last.value == nil, change.value == nil {
                    continue
                } else if last.value != nil {
                    hold(last, until: change.time, spacing: holdSpacing, in: &out)
                }
            }
            out.append(change)
        }
        if let last = out.last, last.value != nil { hold(last, until: end, spacing: holdSpacing, in: &out) }
        return out
    }

    private static func hold(_ sample: HistorySample, until end: TimeInterval, spacing: TimeInterval,
                             in out: inout [HistorySample]) {
        var time = sample.time + spacing
        while time < end - 1 {
            out.append(HistorySample(time: time, value: sample.value))
            time += spacing
        }
        // Repeat the value just before it changes, so the graph steps instead of sloping.
        if end - 1 > (out.last?.time ?? sample.time) { out.append(HistorySample(time: end - 1, value: sample.value)) }
    }

    /// Adds `extra` samples only where `samples` has nothing for longer than `maxGap`.
    static func fillGaps(in samples: [HistorySample], with extra: [HistorySample]) -> [HistorySample] {
        var out: [HistorySample] = []
        var next = 0
        var previous = -TimeInterval.infinity
        for sample in samples + [HistorySample(time: .infinity, value: nil)] {
            let isGap = sample.time - previous > maxGap
            while next < extra.count, extra[next].time < sample.time {
                if isGap, extra[next].time > previous { out.append(extra[next]) }
                next += 1
            }
            if sample.time < .infinity { out.append(sample) }
            previous = sample.time
        }
        return out
    }

    /// Splits samples into unbroken runs. Missing values, long gaps and (optionally) negative values end a run.
    static func segments(_ samples: some Sequence<HistorySample>, since: TimeInterval,
                         negativeIsGap: Bool) -> [[(time: TimeInterval, value: Double)]] {
        var out: [[(time: TimeInterval, value: Double)]] = []
        var run: [(time: TimeInterval, value: Double)] = []
        for s in samples where s.time >= since {
            guard let v = s.value, !(negativeIsGap && v < 0) else {
                if !run.isEmpty { out.append(run) }
                run = []
                continue
            }
            if let last = run.last, s.time - last.time > maxGap {
                out.append(run)
                run = []
            }
            run.append((s.time, v))
        }
        if !run.isEmpty { out.append(run) }
        return out
    }

    /// Thins a run for drawing, keeping the ends and each bucket's lowest and highest values.
    static func downsample(_ run: [(time: TimeInterval, value: Double)],
                           bucket: TimeInterval) -> [(time: TimeInterval, value: Double)] {
        guard run.count > 4, bucket > 0 else { return run }
        var keep = IndexSet([0, run.count - 1])
        var start = 0
        while start < run.count {
            let id = (run[start].time / bucket).rounded(.down)
            var end = start, low = start, high = start
            while end < run.count, (run[end].time / bucket).rounded(.down) == id {
                if run[end].value < run[low].value { low = end }
                if run[end].value > run[high].value { high = end }
                end += 1
            }
            keep.insert(low)
            keep.insert(high)
            start = end
        }
        return keep.map { run[$0] }
    }

    /// Fits a line to the latest unbroken run in the last 30 minutes. Returns nil without enough recent data.
    /// Changes that are tiny compared with the day's range, or lost in jitter, count as steady.
    static func trend(_ samples: [HistorySample], now: TimeInterval, negativeIsGap: Bool) -> Trend? {
        guard let last = samples.last, let lastValue = last.value, now - last.time <= maxGap,
              !(negativeIsGap && lastValue < 0) else { return nil }
        let runs = segments(samples, since: now - trendWindow, negativeIsGap: negativeIsGap)
        guard let run = runs.last, let first = run.first else { return nil }
        let span = last.time - first.time
        guard span >= trendMinimumSpan else { return nil }

        // Resample evenly: samples cluster where the value changes, which would skew the fit.
        let count = 31
        var ys: [Double] = []
        var i = 0
        for n in 0..<count {
            let t = first.time + span * Double(n) / Double(count - 1)
            while i + 1 < run.count, run[i + 1].time <= t { i += 1 }
            ys.append(run[i].value)
        }
        let meanX = 0.5
        let meanY = ys.reduce(0, +) / Double(count)
        var sxy = 0.0, sxx = 0.0
        for (n, y) in ys.enumerated() {
            let dx = Double(n) / Double(count - 1) - meanX
            sxy += dx * (y - meanY)
            sxx += dx * dx
        }
        let change = sxy / sxx  // x runs 0...1, so the slope is the change over the span
        var squares = 0.0
        for (n, y) in ys.enumerated() {
            let fit = meanY + change * (Double(n) / Double(count - 1) - meanX)
            squares += (y - fit) * (y - fit)
        }
        let jitter = (squares / Double(count)).squareRoot()

        let values = samples.compactMap(\.value).filter { !(negativeIsGap && $0 < 0) }
        let range = (values.max() ?? 0) - (values.min() ?? 0)
        guard range > 0, abs(change) >= range * 0.01, abs(change) >= jitter * 2 else { return .steady }
        return change > 0 ? .rising : .falling
    }
}

/// Remembers the last 24 hours of numeric sensor values, and saves them so they survive a restart.
@MainActor
@Observable
final class HistoryStore {
    private(set) var series: [String: [HistorySample]] = [:]

    /// When each sensor was last fetched by this run of the app.
    @ObservationIgnored private var lastFetched: [String: Date] = [:]
    /// Sensors that may be missing values Home Assistant has.
    @ObservationIgnored private(set) var needsBackfill: Set<String> = []
    @ObservationIgnored private var lastSave = Date()
    @ObservationIgnored private let fileURL: URL
    private static let saveInterval: TimeInterval = 5 * 60

    init(fileURL: URL = ConfigStore.directoryURL.appending(path: "history.json")) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: [HistorySample]].self, from: data) {
            series = saved
            prune()
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        }
    }

    /// Records freshly fetched states, keyed as in `EntityStore`. Ignores anything that isn't a numeric sensor.
    func record(_ states: [String: HAEntityState], at date: Date = Date()) {
        let time = date.timeIntervalSince1970
        for (key, state) in states where state.domain == "sensor" && state.deviceClass != "timestamp" {
            var samples = series[key] ?? []
            let before = samples.count
            HistoryMath.append(state.numericValue, at: time, to: &samples)
            if samples.count != before { series[key] = samples }

            // Newly started, newly added, or back after sleep or a lost connection.
            let away = lastFetched[key].map { date.timeIntervalSince($0) } ?? .infinity
            if away > HistoryMath.maxGap, state.isPossiblyNumeric { needsBackfill.insert(key) }
            lastFetched[key] = date
        }
        if abs(date.timeIntervalSince(lastSave)) >= Self.saveInterval {
            prune()
            save()
        }
    }

    /// Fills gaps with Home Assistant's own history. `changes` lacks sensors it doesn't record.
    func backfill(_ keys: [String], with changes: [String: [HistorySample]], at date: Date) {
        let now = date.timeIntervalSince1970
        for key in keys {
            needsBackfill.remove(key)
            guard let list = changes[key], list.contains(where: { $0.value != nil }) else { continue }
            var merged = HistoryMath.fillGaps(in: series[key] ?? [], with: HistoryMath.expand(list, until: now))
            HistoryMath.prune(&merged, now: now)
            series[key] = merged.isEmpty ? nil : merged
        }
        save()
    }

    private func prune() {
        let now = Date().timeIntervalSince1970
        series = series.compactMapValues { samples in
            var kept = samples
            HistoryMath.prune(&kept, now: now)
            return kept.isEmpty ? nil : kept
        }
    }

    func save() {
        lastSave = Date()
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(series).write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            NSLog("HassMenu: failed to save history: \(error)")
        }
    }
}
