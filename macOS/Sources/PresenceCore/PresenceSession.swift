import Foundation
import Combine

/// Foreground-only session shared by the iPhone UI and its lifecycle tests.
/// Going into the background closes MQTT and clears presence; returning requires fresh data.
@MainActor
public final class PresenceSession: ObservableObject {
    @Published public private(set) var settings: AppSettings
    @Published public private(set) var status = "Offline"
    @Published public private(set) var connected = false
    @Published public private(set) var wantsConnection: Bool
    @Published public private(set) var revision = 0
    @Published public var error: String?
    public let engine: PresenceEngine
    public private(set) var isForeground = false
    public var now: TimeInterval { clock() }
    private let store: SettingsStore
    private let client: any MQTTTransport
    private let clock: () -> TimeInterval
    private var timer: Timer?

    public init(store: SettingsStore = SettingsStore(), client: (any MQTTTransport)? = nil,
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.store = store
        self.client = client ?? MQTTClient()
        self.clock = clock
        let loaded = try? store.load()
        let initial = loaded ?? AppSettings()
        settings = initial
        engine = PresenceEngine(options: initial.presence)
        wantsConnection = initial.autoConnect && initial.validationError == nil
        if loaded == nil { error = "Saved settings could not be read. Enter your connection settings again." }
        self.client.onStatus = { [weak self] status, connected in
            guard let self else { return }
            self.status = status
            self.connected = connected
            self.engine.setConnected(connected, now: self.now)
            self.refresh()
        }
        self.client.onMessage = { [weak self] topic, payload, retained in
            guard let self, self.isForeground else { return }
            self.engine.ingest(topic: topic, payload: payload, retained: retained, now: self.now)
        }
    }

    public var selected: Device? { engine.devices[DisplaySafety.identifier(settings.trackedDevice)] }
    public var selectedLabel: String {
        selected?.label ?? settings.presence.aliases[DisplaySafety.identifier(settings.trackedDevice)]
            .map { DisplaySafety.text($0, limit: 48) }
            ?? (settings.trackedDevice.isEmpty ? "Choose a device" : DisplaySafety.identifier(settings.trackedDevice))
    }
    public var currentRoom: String? {
        guard connected, let selected, let room = selected.room,
              engine.recent(selected, now: now)[room] != nil else { return nil }
        return room
    }
    public var devices: [Device] {
        engine.devices.values.sorted {
            if $0.id == $1.id { return false }
            if $0.id == settings.trackedDevice { return true }
            if $1.id == settings.trackedDevice { return false }
            return $0.seen == $1.seen ? $0.id < $1.id : $0.seen > $1.seen
        }
    }
    public var receivers: [Receiver] { engine.receivers.values.sorted { $0.id < $1.id } }
    public var readings: [(room: String, reading: Reading)] {
        guard let selected else { return [] }
        return engine.recent(selected, now: now).map { (room: $0.key, reading: $0.value) }
            .sorted { $0.reading.rssi > $1.reading.rssi }
    }
    public var lastSeen: String {
        guard let selected else { return "Waiting for a detection" }
        let seconds = max(0, Int(now - selected.seen))
        if seconds < 3 { return "Seen just now" }
        if seconds < 60 { return "Seen \(seconds)s ago" }
        return "Seen \(seconds / 60)m ago"
    }

    public func activate() {
        guard !isForeground else { return }
        isForeground = true
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        if wantsConnection { client.start(settings: settings) }
    }

    public func suspend() {
        guard isForeground else { return }
        isForeground = false
        timer?.invalidate(); timer = nil
        client.stop()
        status = "Paused"
    }

    public func connect() {
        guard settings.validationError == nil else { error = settings.validationError; return }
        error = nil
        wantsConnection = true
        if isForeground { client.start(settings: settings) }
    }

    public func disconnect() {
        wantsConnection = false
        client.stop()
    }

    @discardableResult
    public func save(_ value: AppSettings, reconnect: Bool = true) -> String? {
        if let issue = value.validationError { return issue }
        do { try store.save(value) }
        catch { return "Settings could not be saved in this app's local storage." }
        settings = value
        engine.options = value.presence
        if reconnect { connect() } else { refresh() }
        return nil
    }

    public func select(_ id: String) {
        var updated = settings
        updated.trackedDevice = DisplaySafety.identifier(id)
        if let issue = save(updated, reconnect: false) { error = issue }
    }

    public func refresh() {
        engine.tick(now: now)
        revision &+= 1
    }
}
