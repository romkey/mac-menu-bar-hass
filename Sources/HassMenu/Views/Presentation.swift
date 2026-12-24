import AppKit
import SwiftUI

/// Turns raw Home Assistant states into human-readable text.
enum StateFormatter {
    private static let numberFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 2
        f.minimumFractionDigits = 0
        return f
    }()

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    static func number(_ d: Double, maxFraction: Int = 2) -> String {
        numberFormatter.maximumFractionDigits = maxFraction
        return numberFormatter.string(from: NSNumber(value: d)) ?? String(d)
    }

    static func number(_ d: Double, unit: String?) -> String {
        guard let unit, !unit.isEmpty else { return number(d) }
        return unit == "%" ? "\(number(d))%" : "\(number(d)) \(unit)"
    }

    static func secondsPerUnit(_ unit: String?) -> Double {
        switch unit?.lowercased() {
        case "ms": return 0.001
        case "min", "mins", "minute", "minutes", "m": return 60
        case "h", "hr", "hrs", "hour", "hours": return 3600
        case "d", "day", "days": return 86400
        default: return 1
        }
    }

    /// hh:mm. Part minutes round up, so 00:00 only appears when no time is left.
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e12 else { return "Not running" }
        let minutes = Int((seconds / 60 - 1e-6).rounded(.up))
        return String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    static func display(_ s: HAEntityState, for entry: MenuEntry) -> String {
        guard entry.showAsDuration, s.domain == "sensor" else { return display(s) }
        guard let value = s.numericValue else { return "Not running" }
        return duration(value * secondsPerUnit(s.unit))
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func humanize(_ s: String) -> String {
        let spaced = s.replacingOccurrences(of: "_", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }

    static func display(_ s: HAEntityState) -> String {
        switch s.state {
        case "unavailable": return "Unavailable"
        case "unknown": return "Unknown"
        default: break
        }
        switch s.domain {
        case "binary_sensor":
            return binaryLabel(on: s.state == "on", deviceClass: s.deviceClass)
        case "sensor", "input_number", "number":
            if s.deviceClass == "timestamp", let date = parseDate(s.state) {
                return relativeFormatter.localizedString(for: date, relativeTo: Date())
            }
            if let d = s.numericValue { return number(d, unit: s.unit) }
            if let unit = s.unit, !unit.isEmpty { return "\(s.state) \(unit)" }
            return s.state
        case "climate":
            if let t = s.attr("current_temperature")?.doubleValue { return "\(number(t, maxFraction: 1))°" }
            return humanize(s.state)
        case "scene", "button", "input_button":
            return ""
        default:
            return humanize(s.state)
        }
    }

    static func binaryLabel(on: Bool, deviceClass: String?) -> String {
        switch deviceClass {
        case "door", "garage_door", "opening", "window": return on ? "Open" : "Closed"
        case "motion", "occupancy", "presence", "smoke", "gas", "carbon_monoxide", "sound", "vibration", "tamper":
            return on ? "Detected" : "Clear"
        case "moisture": return on ? "Wet" : "Dry"
        case "lock": return on ? "Unlocked" : "Locked"
        case "battery": return on ? "Low" : "Normal"
        case "connectivity": return on ? "Connected" : "Disconnected"
        case "problem": return on ? "Problem" : "OK"
        case "safety": return on ? "Unsafe" : "Safe"
        case "plug", "power", "running", "light", "heat", "cold":
            return on ? "On" : "Off"
        default: return on ? "On" : "Off"
        }
    }
}

/// Picks SF Symbols and colors for entities.
enum Icons {
    /// Returns `name` if it exists as an SF Symbol, otherwise a fallback.
    static func safe(_ name: String, fallback: String = "circle.dashed") -> String {
        NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil ? name : fallback
    }

    static func symbol(for entry: MenuEntry, state: HAEntityState?) -> String {
        if !entry.icon.isEmpty { return safe(entry.icon) }
        return safe(defaultSymbol(domain: entry.domain, state: state))
    }

    static func defaultSymbol(domain: String, state: HAEntityState?) -> String {
        let on = isActive(state)
        let dc = state?.deviceClass
        switch domain {
        case "light": return on ? "lightbulb.fill" : "lightbulb"
        case "switch":
            if dc == "outlet" { return on ? "poweroutlet.type.b.fill" : "poweroutlet.type.b" }
            return on ? "switch.2" : "power"
        case "input_boolean": return on ? "togglepower" : "power"
        case "fan": return on ? "fan.fill" : "fan"
        case "cover":
            if dc == "garage" { return on ? "door.garage.open" : "door.garage.closed" }
            if dc == "door" || dc == "gate" { return on ? "door.left.hand.open" : "door.left.hand.closed" }
            if dc == "window" { return on ? "window.vertical.open" : "window.vertical.closed" }
            return on ? "blinds.vertical.open" : "blinds.vertical.closed"
        case "lock": return state?.state == "locked" ? "lock.fill" : "lock.open.fill"
        case "climate", "water_heater": return "thermometer.medium"
        case "humidifier": return "humidifier"
        case "sensor":
            switch dc {
            case "temperature": return "thermometer.medium"
            case "humidity", "moisture": return "humidity"
            case "battery": return "battery.75percent"
            case "power", "energy", "voltage", "current", "apparent_power": return "bolt"
            case "illuminance": return "sun.max"
            case "pressure", "atmospheric_pressure": return "gauge.medium"
            case "timestamp", "date", "duration": return "clock"
            case "carbon_dioxide", "pm25", "pm10", "aqi", "volatile_organic_compounds": return "aqi.medium"
            case "signal_strength": return "wifi"
            default: return "gauge.medium"
            }
        case "binary_sensor":
            switch dc {
            case "door", "garage_door", "opening": return on ? "door.left.hand.open" : "door.left.hand.closed"
            case "window": return on ? "window.vertical.open" : "window.vertical.closed"
            case "motion", "occupancy", "presence": return on ? "figure.walk.motion" : "figure.stand"
            case "moisture": return on ? "drop.fill" : "drop"
            case "smoke", "gas", "carbon_monoxide": return on ? "smoke.fill" : "smoke"
            case "battery": return on ? "battery.25percent" : "battery.100percent"
            case "connectivity": return on ? "wifi" : "wifi.slash"
            case "lock": return on ? "lock.open.fill" : "lock.fill"
            case "problem": return on ? "exclamationmark.triangle.fill" : "checkmark.circle"
            default: return on ? "circle.fill" : "circle"
            }
        case "scene": return "theatermasks"
        case "script": return "scroll"
        case "automation": return "gearshape.2"
        case "button", "input_button": return "button.programmable"
        case "media_player": return state?.state == "playing" ? "hifispeaker.fill" : "hifispeaker"
        case "camera": return "video"
        case "person", "device_tracker": return state?.state == "home" ? "person.fill" : "person"
        case "sun": return state?.state == "below_horizon" ? "moon" : "sun.max"
        case "weather": return "cloud.sun"
        case "vacuum": return "sparkles"
        case "input_number", "number": return "slider.horizontal.3"
        case "input_select", "select": return "list.bullet"
        case "input_text", "text": return "character.cursor.ibeam"
        case "input_datetime": return "calendar"
        case "siren": return "light.beacon.max"
        case "update": return "arrow.down.circle"
        case "alarm_control_panel": return "shield.lefthalf.filled"
        case "zone": return "mappin.circle"
        default: return "circle.hexagongrid"
        }
    }

    private static let activeStates: Set<String> = [
        "on", "open", "opening", "unlocked", "unlocking", "playing", "home",
        "heat", "cool", "heat_cool", "auto", "dry", "fan_only", "cleaning", "triggered",
    ]

    static func isActive(_ state: HAEntityState?) -> Bool {
        guard let state else { return false }
        return activeStates.contains(state.state)
    }

    static func color(domain: String, state: HAEntityState?) -> Color {
        guard let state, !state.isUnavailable else { return .secondary }
        switch domain {
        case "sensor", "sun", "weather", "scene", "script", "button", "input_button":
            return .secondary
        case "lock":
            return state.state == "locked" ? .secondary : .orange
        default:
            guard isActive(state) else { return .secondary }
            switch domain {
            case "light":
                if let rgb = state.attr("rgb_color")?.arrayValue?.compactMap(\.doubleValue), rgb.count == 3 {
                    return Color(red: rgb[0] / 255, green: rgb[1] / 255, blue: rgb[2] / 255)
                }
                return .yellow
            case "climate", "water_heater": return .orange
            case "binary_sensor": return .orange
            default: return .accentColor
            }
        }
    }
}
