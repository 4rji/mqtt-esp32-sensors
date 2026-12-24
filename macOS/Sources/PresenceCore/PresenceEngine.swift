import Foundation
import CryptoKit
import CoreFoundation

public struct PresenceOptions: Codable, Equatable {
    public var alpha = 0.35
    public var staleSeconds = 30.0
    public var nodeTimeout = 120.0
    public var hysteresisDB = 6.0
    public var holdSeconds = 8.0
    public var allowlist: [String] = []
    public var aliases: [String: String] = [:]
    public init() {}
}

public struct Reading: Equatable {
    public var rssi: Double
    public var distance: Double?
    public var seen: TimeInterval
    public var history: [Double]
}

public struct Device: Identifiable, Equatable {
    public let id: String
    public var name: String
    public var seen: TimeInterval
    public var readings: [String: Reading] = [:]
    public var room: String?
    var candidate: String?
    var candidateSince = 0.0
    public var label: String { name.isEmpty ? id : name }
}

public struct Receiver: Identifiable, Equatable {
    public var id: String
    public var status = "unknown"
    public var healthTime: TimeInterval?
    public var lastActivity: TimeInterval?
    public var detections = 0
}

public struct PresenceEvent: Identifiable {
    public let id = UUID()
    public let time: Date
    public let text: String
}

public enum DisplaySafety {
    public static func text(_ input: String, limit: Int = 96) -> String {
        var text = input
        for pattern in [
            "(?i)irk:[^\\s/]+", "(?i)(?:[0-9a-f]{2}[:-]){15}[0-9a-f]{2}|[0-9a-f]{32,}",
            "(?i)(password|passwd|credential|token|secret|known_irks|enrollment.key)\\s*[:=].*",
            "(?i)mqtts?://[^\\s/]*@"
        ] {
            text = text.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression)
        }
        return String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(String.init).joined().prefix(limit))
    }

    public static func identifier(_ input: String) -> String {
        if input.range(of: "(?i)irk:|[0-9a-f]{32,}", options: .regularExpression) != nil {
            let digest = SHA256.hash(data: Data(input.utf8))
            return "private:" + digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        }
        return text(input)
    }
}

public final class PresenceEngine {
    public var options: PresenceOptions {
        didSet {
            devices = devices.filter { id, _ in
                options.allowlist.isEmpty || options.allowlist.contains { Self.matches(id, pattern: $0) }
            }
            for id in Array(devices.keys) {
                if let alias = options.aliases[id] { devices[id]?.name = DisplaySafety.text(alias, limit: 48) }
            }
        }
    }
    public private(set) var devices: [String: Device] = [:]
    public private(set) var receivers: [String: Receiver] = [:]
    public private(set) var events: [PresenceEvent] = []
    public private(set) var connected = false
    public private(set) var messages = 0
    public private(set) var invalid = 0
    public private(set) var ignored = 0
    public private(set) var dropped = 0
    public let maxDevices = 256
    public let maxReceivers = 32

    public init(options: PresenceOptions = PresenceOptions()) {
        self.options = options
        for room in ["office", "bedroom", "kitchen", "garage"] {
            receivers[room] = Receiver(id: room)
        }
    }

    public func setConnected(_ value: Bool, now: TimeInterval) {
        guard value != connected else { return }
        connected = value
        event(value ? "MQTT connected" : "MQTT disconnected")
        if !value {
            // A reconnect must not turn an old observation into a new room fix.
            for id in Array(devices.keys) {
                devices[id]?.readings.removeAll()
                devices[id]?.room = nil
                devices[id]?.candidate = nil
            }
        }
        tick(now: now)
    }

    public func active(_ receiver: Receiver, now: TimeInterval) -> Bool {
        guard connected, receiver.status != "offline", let health = receiver.healthTime else { return false }
        return now - health <= options.nodeTimeout
    }

    public func recent(_ device: Device, now: TimeInterval) -> [String: Reading] {
        device.readings.filter { room, reading in
            guard let receiver = receivers[room] else { return false }
            return now - reading.seen <= options.staleSeconds && active(receiver, now: now)
        }
    }

    public func receiverLabel(_ receiver: Receiver, now: TimeInterval) -> String {
        if !connected { return "UNKNOWN" }
        if active(receiver, now: now) { return "ONLINE" }
        return receiver.healthTime == nil && receiver.status != "offline" ? "NO DATA" : "OFFLINE"
    }

    @discardableResult
    public func ingest(topic: String, payload: Data, retained: Bool = false, now: TimeInterval) -> Bool {
        guard topic.utf8.count <= 512, payload.count <= 4096 else { invalid += 1; return false }
        let parts = topic.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == "espresense" else { ignored += 1; return false }
        let family = parts[1], identifier = parts[2], room = parts[3]
        if family == "rooms" {
            guard ["status", "telemetry"].contains(room) else { ignored += 1; return false }
            guard Self.roomValid(identifier) else { invalid += 1; return false }
            let status: String
            if room == "status" {
                guard let raw = String(data: payload, encoding: .utf8) else { invalid += 1; return false }
                status = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"")).lowercased()
                guard ["online", "offline"].contains(status) else { invalid += 1; return false }
            } else {
                guard (try? JSONSerialization.jsonObject(with: payload)) is [String: Any] else { invalid += 1; return false }
                status = "online"
            }
            guard ensureReceiver(identifier) else { return false }
            if receivers[identifier]?.status != status { event("\(identifier.capitalized): \(status)") }
            receivers[identifier]?.status = status
            receivers[identifier]?.healthTime = now
            if !retained { receivers[identifier]?.lastActivity = now }
            messages += 1
            if status == "offline" { tick(now: now) }
            return true
        }
        guard family == "devices" else { ignored += 1; return false }
        guard !identifier.isEmpty, identifier.utf8.count <= 192,
              !identifier.contains(where: { "+#\0".contains($0) }), Self.roomValid(room) else {
            invalid += 1; return false
        }
        guard !retained else { ignored += 1; return false }
        guard let data = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
              let rssi = Self.number(data["rssi"]), (-127...0).contains(rssi) else { invalid += 1; return false }
        var distance: Double?
        if let value = data["distance"], !(value is NSNull) {
            guard let parsed = Self.number(value), (0...10000).contains(parsed) else { invalid += 1; return false }
            distance = parsed
        }
        guard ensureReceiver(room) else { return false }
        receivers[room]?.status = "online"
        receivers[room]?.lastActivity = now
        receivers[room]?.healthTime = now
        receivers[room]?.detections += 1
        messages += 1
        let id = DisplaySafety.identifier(identifier)
        guard options.allowlist.isEmpty || options.allowlist.contains(where: { Self.matches(id, pattern: $0) }) else {
            ignored += 1; return false
        }
        let name = DisplaySafety.text(options.aliases[id] ?? (data["name"] as? String ?? ""), limit: 48)
        if devices[id] == nil {
            if devices.count >= maxDevices, let oldest = devices.values.min(by: { $0.seen < $1.seen }) {
                devices.removeValue(forKey: oldest.id); dropped += 1
            }
            devices[id] = Device(id: id, name: name, seen: now)
            event("Detected \(name.isEmpty ? id : name) in \(room)")
        }
        guard var device = devices[id] else { return false }
        device.seen = now
        if !name.isEmpty { device.name = name }
        var reading = device.readings[room] ?? Reading(rssi: rssi, distance: distance, seen: now, history: [])
        if now - reading.seen > options.staleSeconds {
            reading = Reading(rssi: rssi, distance: distance, seen: now, history: [])
        } else {
            reading.rssi += options.alpha * (rssi - reading.rssi)
        }
        reading.distance = distance
        reading.seen = now
        reading.history.append(reading.rssi)
        reading.history = Array(reading.history.suffix(32))
        device.readings[room] = reading
        estimate(&device, now: now, newSample: true)
        devices[id] = device
        return true
    }

    public func tick(now: TimeInterval) {
        for id in Array(devices.keys) {
            guard var device = devices[id] else { continue }
            if now - device.seen > 600 { devices.removeValue(forKey: id); continue }
            estimate(&device, now: now, newSample: false)
            devices[id] = device
        }
    }

    private func estimate(_ device: inout Device, now: TimeInterval, newSample: Bool) {
        let readings = recent(device, now: now)
        let best = readings.max(by: { $0.value.rssi < $1.value.rssi })?.key
        let previous = device.room
        if device.room == nil || readings[device.room ?? ""] == nil {
            device.room = best; device.candidate = nil
        } else if best == device.room {
            device.candidate = nil
        } else if let best, let current = device.room,
                  let challenger = readings[best], let currentReading = readings[current],
                  challenger.rssi - currentReading.rssi >= options.hysteresisDB {
            if device.candidate != best { device.candidate = best; device.candidateSince = now }
            if newSample && challenger.seen - device.candidateSince >= options.holdSeconds {
                device.room = best; device.candidate = nil
            }
        } else { device.candidate = nil }
        if previous != device.room {
            event("\(device.label): \(previous ?? "away") → \(device.room ?? "away")")
        }
    }

    private func ensureReceiver(_ room: String) -> Bool {
        if receivers[room] != nil { return true }
        guard receivers.count < maxReceivers else { dropped += 1; return false }
        receivers[room] = Receiver(id: room)
        event("Receiver discovered: \(room)")
        return true
    }

    private func event(_ text: String) {
        events.insert(PresenceEvent(time: Date(), text: DisplaySafety.text(text, limit: 180)), at: 0)
        if events.count > 80 { events.removeLast(events.count - 80) }
    }

    public static func roomValid(_ room: String) -> Bool {
        room.range(of: "^[a-z0-9][a-z0-9_-]{0,47}$", options: .regularExpression) != nil
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    private static func matches(_ id: String, pattern: String) -> Bool {
        guard pattern.count <= 256 else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*", with: ".*").replacingOccurrences(of: "\\?", with: ".")
        return id.range(of: "^" + escaped + "$", options: .regularExpression) != nil
    }
}
