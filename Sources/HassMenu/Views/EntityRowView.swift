import SwiftUI

/// One entity in the menu: icon, name, state, and the controls appropriate to its domain.
struct EntityRowView: View {
    let entry: MenuEntry
    @Environment(EntityStore.self) private var store
    @State private var showingHistory = false
    @State private var hovering = false

    var body: some View {
        let state = store.state(for: entry)
        let error = store.error(for: entry)
        let samples = store.samples(for: entry)
        let hasHistory = entry.domain == "sensor" && state?.deviceClass != "timestamp"
            && (state?.numericValue != nil || !samples.isEmpty)

        VStack(alignment: .leading, spacing: 4) {
            if hasHistory {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { showingHistory.toggle() }
                } label: {
                    mainLine(state, error: error, samples: samples)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(showingHistory ? "Hides the history graph" : "Shows the history graph")
                if showingHistory {
                    HistoryGraphView(entry: entry, state: state, samples: samples)
                        .padding(.leading, 28)
                        .padding(.bottom, 4)
                }
            } else {
                mainLine(state, error: error, samples: [])
            }

            if let state, !entry.readOnly, !state.isUnavailable {
                EntityExtraControls(entry: entry, state: state)
                    .padding(.leading, 28)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .background {
            if hasHistory, hovering {
                RoundedRectangle(cornerRadius: 5).fill(.quaternary.opacity(0.5)).padding(.horizontal, 5)
            }
        }
        .onHover { hovering = $0 }
        .help(error ?? (hasHistory ? "\(entry.entityID)\nClick to show or hide history" : entry.entityID))
    }

    private func mainLine(_ state: HAEntityState?, error: String?, samples: [HistorySample]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: Icons.symbol(for: entry, state: state))
                .font(.system(size: 14))
                .foregroundStyle(Icons.color(domain: entry.domain, state: state))
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 1) {
                Text(title(state))
                    .lineLimit(1)
                    .foregroundStyle(state?.isUnavailable == true && !entry.showAsDuration ? .secondary : .primary)
                if let sub = subtitle(state) {
                    Text(sub)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if let error {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(error)
            }
            if !samples.isEmpty {
                TrendArrow(trend: HistoryMath.trend(samples, now: Date().timeIntervalSince1970,
                                                    negativeIsGap: entry.showAsDuration))
            }
            if let state {
                EntityTrailingControl(entry: entry, state: state)
            } else if error == nil {
                ProgressView().controlSize(.mini)
            }
        }
    }

    private func title(_ state: HAEntityState?) -> String {
        if !entry.displayName.isEmpty { return entry.displayName }
        if let name = state?.friendlyName, !name.isEmpty { return name }
        return entry.entityID.isEmpty ? "Unconfigured entity" : entry.entityID
    }

    private func subtitle(_ state: HAEntityState?) -> String? {
        guard let state, !state.isUnavailable else { return nil }
        switch entry.domain {
        case "media_player":
            let title = state.attr("media_title")?.stringValue
            let artist = state.attr("media_artist")?.stringValue
            let parts = [title, artist].compactMap { $0 }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: " — ")
        case "climate":
            return state.attr("hvac_action")?.stringValue.map(StateFormatter.humanize)
        case "cover":
            if let pos = state.attr("current_position")?.intValue { return "\(StateFormatter.humanize(state.state)) · \(pos)%" }
            return nil
        default:
            return nil
        }
    }
}

/// Shows an arrow while a sensor is rising or falling, and nothing while it's steady.
struct TrendArrow: View {
    let trend: Trend?

    var body: some View {
        switch trend {
        case .rising: arrow("arrow.up", "Trending up")
        case .falling: arrow("arrow.down", "Trending down")
        case .steady, nil: EmptyView()
        }
    }

    private func arrow(_ symbol: String, _ label: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityLabel(label)
            .help(label)
    }
}

// MARK: - Trailing control (right side of the row)

struct EntityTrailingControl: View {
    let entry: MenuEntry
    let state: HAEntityState
    @Environment(EntityStore.self) private var store

    static let toggleDomains: Set<String> = [
        "light", "switch", "input_boolean", "fan", "automation", "siren", "humidifier", "remote",
    ]

    var body: some View {
        if entry.readOnly || state.isUnavailable {
            stateText
        } else {
            control
        }
    }

    private var stateText: some View {
        Text(StateFormatter.display(state, for: entry))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
    }

    @ViewBuilder
    private var control: some View {
        let domain = entry.domain
        if Self.toggleDomains.contains(domain) {
            Toggle("", isOn: Binding(
                get: { state.state == "on" },
                set: { on in
                    store.call(entry, service: on ? "turn_on" : "turn_off", optimisticState: on ? "on" : "off")
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
        } else {
            switch domain {
            case "lock":
                let locked = state.state == "locked"
                HStack(spacing: 6) {
                    stateText
                    Button(locked ? "Unlock" : "Lock") {
                        store.call(entry, service: locked ? "unlock" : "lock",
                                   optimisticState: locked ? "unlocking" : "locking")
                    }
                    .controlSize(.small)
                }
            case "cover":
                HStack(spacing: 0) {
                    iconButton("chevron.up", help: "Open") { store.call(entry, service: "open_cover", optimisticState: "opening") }
                    iconButton("stop.fill", help: "Stop") { store.call(entry, service: "stop_cover") }
                    iconButton("chevron.down", help: "Close") { store.call(entry, service: "close_cover", optimisticState: "closing") }
                }
            case "scene":
                Button("Activate") { store.call(entry, service: "turn_on") }.controlSize(.small)
            case "script":
                if state.state == "on" {
                    Button("Stop") { store.call(entry, service: "turn_off") }.controlSize(.small)
                } else {
                    Button("Run") { store.call(entry, service: "turn_on") }.controlSize(.small)
                }
            case "button", "input_button":
                Button("Press") { store.call(entry, service: "press") }.controlSize(.small)
            case "select", "input_select":
                let options = state.attr("options")?.stringArray ?? []
                Picker("", selection: Binding(
                    get: { state.state },
                    set: { store.call(entry, service: "select_option", data: ["option": .string($0)], optimisticState: $0) }
                )) {
                    if !options.contains(state.state) { Text(state.state).tag(state.state) }
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .controlSize(.small)
            case "media_player":
                HStack(spacing: 0) {
                    if state.state == "off" {
                        iconButton("power", help: "Turn on") { store.call(entry, service: "turn_on") }
                    } else {
                        iconButton("backward.fill", help: "Previous") { store.call(entry, service: "media_previous_track") }
                        iconButton(state.state == "playing" ? "pause.fill" : "play.fill", help: "Play/Pause") {
                            store.call(entry, service: "media_play_pause",
                                       optimisticState: state.state == "playing" ? "paused" : "playing")
                        }
                        iconButton("forward.fill", help: "Next") { store.call(entry, service: "media_next_track") }
                    }
                }
            case "vacuum":
                HStack(spacing: 0) {
                    iconButton("play.fill", help: "Start") { store.call(entry, service: "start", optimisticState: "cleaning") }
                    iconButton("pause.fill", help: "Pause") { store.call(entry, service: "pause") }
                    iconButton("house.fill", help: "Return to base") { store.call(entry, service: "return_to_base") }
                }
            default:
                stateText
            }
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 22, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}

// MARK: - Extra controls (second line: sliders etc.)

struct EntityExtraControls: View {
    let entry: MenuEntry
    let state: HAEntityState
    @Environment(EntityStore.self) private var store

    var body: some View {
        switch entry.domain {
        case "light":
            if state.state == "on", let b = state.attr("brightness")?.doubleValue {
                CommitSlider(value: (b / 255 * 100).rounded(), range: 1...100, step: 1,
                             label: { "\(Int($0))%" }) { pct in
                    store.call(entry, service: "turn_on", data: ["brightness_pct": .number(pct.rounded())])
                }
            }
        case "fan":
            if state.state == "on", let p = state.attr("percentage")?.doubleValue {
                let step = state.attr("percentage_step")?.doubleValue ?? 1
                CommitSlider(value: p, range: 0...100, step: step, label: { "\(Int($0))%" }) { v in
                    store.call(entry, service: "set_percentage", data: ["percentage": .number(v.rounded())])
                }
            }
        case "cover":
            // SUPPORT_SET_POSITION = 4
            if state.supportedFeatures & 4 != 0, let pos = state.attr("current_position")?.doubleValue {
                CommitSlider(value: pos, range: 0...100, step: 1, label: { "\(Int($0))%" }) { v in
                    store.call(entry, service: "set_cover_position", data: ["position": .number(v.rounded())])
                }
            }
        case "media_player":
            if state.state != "off", let vol = state.attr("volume_level")?.doubleValue {
                HStack(spacing: 4) {
                    Image(systemName: "speaker.fill").font(.caption).foregroundStyle(.secondary)
                    CommitSlider(value: (vol * 100).rounded(), range: 0...100, step: 1, label: { "\(Int($0))%" }) { v in
                        store.call(entry, service: "volume_set", data: ["volume_level": .number(v / 100)])
                    }
                }
            }
        case "input_number", "number":
            if let value = Double(state.state) {
                let minV = state.attr("min")?.doubleValue ?? 0
                let maxV = state.attr("max")?.doubleValue ?? 100
                let step = state.attr("step")?.doubleValue ?? 1
                let unit = state.attr("unit_of_measurement")?.stringValue ?? ""
                if maxV > minV {
                    CommitSlider(value: value, range: minV...maxV, step: step,
                                 label: { StateFormatter.number($0) + (unit.isEmpty ? "" : " \(unit)") }) { v in
                        store.call(entry, service: "set_value", data: ["value": .number(v)])
                    }
                }
            }
        case "climate":
            ClimateControls(entry: entry, state: state)
        default:
            EmptyView()
        }
    }
}

/// A slider that only calls Home Assistant when the user lets go.
struct CommitSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    let label: (Double) -> String
    let onCommit: (Double) -> Void

    @State private var editing: Double?

    var body: some View {
        HStack(spacing: 6) {
            Slider(
                value: Binding(get: { min(max(editing ?? value, range.lowerBound), range.upperBound) },
                               set: { editing = snap($0) }),
                in: range
            ) { began in
                if !began, let v = editing {
                    onCommit(v)
                    Task {
                        try? await Task.sleep(for: .seconds(3))
                        editing = nil
                    }
                }
            }
            .controlSize(.small)
            Text(label(editing ?? value))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .trailing)
        }
        .onChange(of: value) { _, _ in editing = nil }
    }

    /// Rounds to the step without using Slider's `step:` (which draws tick marks on macOS).
    private func snap(_ v: Double) -> Double {
        guard step > 0 else { return v }
        let snapped = range.lowerBound + ((v - range.lowerBound) / step).rounded() * step
        return min(max(snapped, range.lowerBound), range.upperBound)
    }
}

struct ClimateControls: View {
    let entry: MenuEntry
    let state: HAEntityState
    @Environment(EntityStore.self) private var store

    @State private var pending: Double?
    @State private var commitTask: Task<Void, Never>?

    private var target: Double? { pending ?? state.attr("temperature")?.doubleValue }
    private var step: Double {
        if let s = state.attr("target_temp_step")?.doubleValue, s > 0 { return s }
        return (state.attr("temperature")?.doubleValue ?? 20) > 40 ? 1 : 0.5
    }

    var body: some View {
        HStack(spacing: 6) {
            if let t = target {
                Button { adjust(-step) } label: { Image(systemName: "minus") }
                Text("\(StateFormatter.number(t, maxFraction: 1))°")
                    .monospacedDigit()
                    .frame(minWidth: 40)
                Button { adjust(step) } label: { Image(systemName: "plus") }
            }
            Spacer()
            let modes = state.attr("hvac_modes")?.stringArray ?? []
            if !modes.isEmpty {
                Picker("", selection: Binding(
                    get: { state.state },
                    set: { store.call(entry, service: "set_hvac_mode", data: ["hvac_mode": .string($0)], optimisticState: $0) }
                )) {
                    ForEach(modes, id: \.self) { Text(StateFormatter.humanize($0)).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
        }
        .controlSize(.small)
        .onChange(of: state.attr("temperature")?.doubleValue) { _, _ in
            if commitTask == nil { pending = nil }
        }
    }

    private func adjust(_ delta: Double) {
        let minT = state.attr("min_temp")?.doubleValue ?? 5
        let maxT = state.attr("max_temp")?.doubleValue ?? 35
        let newValue = min(max((target ?? 20) + delta, minT), maxT)
        pending = newValue
        commitTask?.cancel()
        commitTask = Task {
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            store.call(entry, service: "set_temperature", data: ["temperature": .number(newValue)])
            commitTask = nil
            try? await Task.sleep(for: .seconds(3))
            if commitTask == nil { pending = nil }
        }
    }
}
