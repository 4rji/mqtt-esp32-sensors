import Foundation
import Testing
@testable import PresenceCore

@MainActor
private final class SessionTransport: MQTTTransport {
    var onStatus: ((String, Bool) -> Void)?
    var onMessage: ((String, Data, Bool) -> Void)?
    var starts = 0
    var stops = 0
    func start(settings: AppSettings) { starts += 1; onStatus?("Connected", true) }
    func stop() { stops += 1; onStatus?("Offline", false) }
    func detect(room: String = "office", retained: Bool = false) {
        onMessage?("espresense/devices/phone:test/\(room)", Data(#"{"rssi":-51,"distance":1.2}"#.utf8), retained)
    }
}

@MainActor
struct PresenceSessionTests {
    private func settings(autoConnect: Bool = true) -> AppSettings {
        var value = AppSettings()
        value.host = "localhost"
        value.password = "fixture-only"
        value.trackedDevice = "phone:test"
        value.autoConnect = autoConnect
        return value
    }
    private func store() -> SettingsStore {
        SettingsStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    @Test func backgroundClearsPresenceAndResumeRequiresFreshTelemetry() throws {
        let store = store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try store.save(settings())
        let transport = SessionTransport()
        var time = 10.0
        let session = PresenceSession(store: store, client: transport, clock: { time })
        #expect(transport.starts == 0)
        session.activate()
        session.activate() // Repeated active events must not duplicate the connection.
        #expect(transport.starts == 1)
        transport.detect()
        #expect(session.currentRoom == "office")
        session.suspend()
        #expect(transport.stops == 1)
        #expect(!session.connected && session.currentRoom == nil && session.wantsConnection)
        transport.detect(room: "garage") // A late callback cannot resurrect background presence.
        #expect(session.selected?.readings.isEmpty == true)
        time = 100
        session.activate()
        #expect(transport.starts == 2 && session.connected && session.currentRoom == nil)
        transport.detect(retained: true)
        #expect(session.currentRoom == nil)
        transport.detect(room: "garage")
        #expect(session.currentRoom == "garage")
        session.suspend()
    }

    @Test func manualDisconnectStaysDisconnectedOnResume() throws {
        let store = store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try store.save(settings())
        let transport = SessionTransport()
        let session = PresenceSession(store: store, client: transport)
        session.activate()
        session.disconnect()
        session.suspend()
        session.activate()
        #expect(transport.starts == 1 && !session.wantsConnection && !session.connected)
        session.connect()
        #expect(transport.starts == 2 && session.connected)
        session.suspend()
    }

    @Test func disabledAutoConnectAndMissingSettingsDoNotOpenSockets() throws {
        let store = store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let emptyTransport = SessionTransport()
        let empty = PresenceSession(store: store, client: emptyTransport)
        empty.activate()
        empty.connect()
        #expect(emptyTransport.starts == 0 && empty.error != nil)
        empty.suspend()
        try store.save(settings(autoConnect: false))
        let transport = SessionTransport()
        let session = PresenceSession(store: store, client: transport)
        session.activate()
        #expect(transport.starts == 0)
        session.connect()
        #expect(transport.starts == 1)
        session.suspend()
    }

    @Test func selectionsPersistWithoutRestartingMQTTAndInvalidSettingsAreRejected() throws {
        let store = store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try store.save(settings())
        let transport = SessionTransport()
        let session = PresenceSession(store: store, client: transport)
        session.activate()
        session.select("phone:second")
        #expect(try store.load().trackedDevice == "phone:second")
        #expect(transport.starts == 1)
        var invalid = session.settings
        invalid.host = "mqtts://broker.example.com"
        #expect(session.save(invalid) != nil)
        #expect(try store.load().host == "localhost")
        #expect(transport.starts == 1)
        session.suspend()
    }

    @Test func freshRoomExpiresAndUnknownReceiversRemainVisible() throws {
        let store = store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try store.save(settings())
        let transport = SessionTransport()
        var time = 1.0
        let session = PresenceSession(store: store, client: transport, clock: { time })
        session.activate()
        transport.detect(room: "hallway")
        #expect(session.currentRoom == "hallway")
        #expect(session.receivers.contains { $0.id == "hallway" })
        time = 32
        session.refresh()
        #expect(session.currentRoom == nil && session.readings.isEmpty)
        session.suspend()
    }

    @Test func saveInBackgroundWaitsForForegroundBeforeConnecting() throws {
        let store = store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let transport = SessionTransport()
        let session = PresenceSession(store: store, client: transport)
        #expect(session.save(settings()) == nil)
        #expect(transport.starts == 0)
        session.activate()
        #expect(transport.starts == 1)
        session.suspend()
    }

    @Test func remoteEndpointsSupportHostnamesIPv4AndIPv6WithoutURLCredentials() {
        var value = settings()
        for host in ["broker.example.com", "192.0.2.10", "2001:db8::1"] {
            value.host = host
            value.useTLS = true
            value.port = 8883
            #expect(value.validationError == nil)
        }
        value.host = "mqtts://user:password@broker.example.com"
        #expect(value.validationError != nil)
    }
}
