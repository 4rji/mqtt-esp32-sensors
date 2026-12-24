import SwiftUI
import PresenceCore

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var settings: AppSettings
    @Published private(set) var status = "Offline"
    @Published private(set) var connected = false
    @Published private(set) var revision = 0
    @Published var message: String?
    @Published var search = ""
    @Published var floorOnly = false { didSet { onUpdate?() } }
    @Published var section: DashboardSection? = .home {
        didSet { floorOnly = false; onUpdate?() }
    }
    @Published private(set) var networkPermissionNeeded = false
    var onUpdate: (() -> Void)?
    let engine: PresenceEngine
    private let client = MQTTClient()
    private let store: SettingsStore
    private var timer: Timer?
    private(set) var connectedSince: TimeInterval?
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(store: SettingsStore = SettingsStore()) {
        self.store = store
        let loaded = try? store.load()
        let initial = loaded ?? AppSettings()
        settings = initial
        engine = PresenceEngine(options: initial.presence)
        if loaded == nil { message = "Saved settings could not be read. Please enter your connection settings again." }
        client.onStatus = { [weak self] status, connected in
            guard let self else { return }
            self.status = status
            self.connected = connected
            if status == "Local network access blocked" { self.networkPermissionNeeded = true }
            else if connected || status == "Offline" { self.networkPermissionNeeded = false }
            self.connectedSince = connected ? self.now : nil
            self.engine.setConnected(connected, now: self.now)
            self.refresh()
        }
        client.onMessage = { [weak self] topic, payload, retained in
            guard let self else { return }
            self.engine.ingest(topic: topic, payload: payload, retained: retained, now: self.now)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.engine.tick(now: self.now)
                self.refresh()
            }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
    }

    var selected: Device? { engine.devices[DisplaySafety.identifier(settings.trackedDevice)] }
    var selectedLabel: String {
        selected?.label ?? settings.presence.aliases[DisplaySafety.identifier(settings.trackedDevice)].map { DisplaySafety.text($0, limit: 48) }
            ?? (settings.trackedDevice.isEmpty ? "Choose a device" : DisplaySafety.identifier(settings.trackedDevice))
    }
    var currentRoom: String? {
        guard connected, let device = selected, let room = device.room,
              engine.recent(device, now: now)[room] != nil else { return nil }
        return room
    }
    var menuTitle: String {
        if !connected { return "Offline" }
        if settings.trackedDevice.isEmpty { return "Choose device" }
        return currentRoom?.capitalized ?? "Away"
    }
    var devices: [Device] {
        engine.devices.values.filter { device in
            search.isEmpty || device.id.localizedCaseInsensitiveContains(search) || device.name.localizedCaseInsensitiveContains(search)
        }.sorted { a, b in
            if a.id == b.id { return false }
            if a.id == settings.trackedDevice { return true }
            if b.id == settings.trackedDevice { return false }
            return a.seen > b.seen
        }
    }
    var receivers: [Receiver] { engine.receivers.values.sorted { $0.id < $1.id } }
    var readings: [(String, Reading)] {
        guard let selected else { return [] }
        return engine.recent(selected, now: now).sorted { $0.value.rssi > $1.value.rssi }
    }
    var uptime: String {
        guard let since = connectedSince else { return "—" }
        let seconds = max(0, Int(now - since))
        return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m"
    }
    func connect() { message = nil; client.start(settings: settings) }
    func disconnect() { client.stop() }
    func shutdown() { timer?.invalidate(); client.stop() }

    @discardableResult
    func save(_ value: AppSettings, reconnect: Bool = true) -> String? {
        if let error = value.validationError { return error }
        do { try store.save(value) }
        catch { return "Settings could not be saved in this app's local storage." }
        settings = value
        engine.options = value.presence
        if reconnect { connect() } else { refresh() }
        return nil
    }
    func select(_ id: String) {
        var updated = settings
        updated.trackedDevice = id
        if let error = save(updated, reconnect: false) { message = error }
    }
    private func refresh() { revision &+= 1; onUpdate?() }
}
