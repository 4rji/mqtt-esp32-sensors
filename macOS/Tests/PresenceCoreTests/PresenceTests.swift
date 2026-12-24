import Foundation
import Testing
@testable import PresenceCore

struct PresenceTests {
    private func engine() -> PresenceEngine {
        let engine = PresenceEngine()
        engine.setConnected(true, now: 0)
        return engine
    }
    @discardableResult
    private func detect(_ engine: PresenceEngine, id: String = "phone:test", room: String = "office", rssi: Double = -55, now: Double = 1) -> Bool {
        engine.ingest(topic: "espresense/devices/\(id)/\(room)", payload: Data("{\"rssi\":\(rssi),\"distance\":1.2,\"name\":\"Test phone\"}".utf8), now: now)
    }
    @Test func testActualPayloadAndTopicIdentity() {
        let engine = engine()
        #expect(engine.ingest(topic: "espresense/devices/phone:test/garage", payload: Data(#"{"id":"incorrect","rssi":-55.5,"distance":1.2,"rssi@1m":-59,"int":980}"#.utf8), now: 1))
        #expect(engine.devices["phone:test"]?.room == "garage")
        #expect(engine.devices["phone:test"]?.readings["garage"]?.distance == 1.2)
    }
    @Test func testMalformedPayloadsDoNotBecomeDetections() {
        let engine = engine()
        for value in ["not json", "[]", "{}", #"{"rssi":true}"#, #"{"rssi":-999}"#, #"{"rssi":-55,"distance":"bad"}"#, #"{"rssi":-55,"distance":-1}"#] {
            #expect(!(engine.ingest(topic: "espresense/devices/test/office", payload: Data(value.utf8), now: 1)))
        }
        #expect(engine.invalid == 7)
        #expect(engine.devices.isEmpty)
        #expect(detect(engine))
    }
    @Test func testBoundsAndUnknownTopics() {
        let engine = engine()
        #expect(!(engine.ingest(topic: "espresense/devices/test/office", payload: Data(repeating: 0, count: 4097), now: 1)))
        #expect(!(engine.ingest(topic: "espresense/settings/test/config", payload: Data("{}".utf8), now: 1)))
        for index in 0..<300 { detect(engine, id: "test:\(index)", now: Double(index)) }
        #expect(engine.devices.count == 256)
        for index in 0..<40 { detect(engine, room: "room\(index)", now: 301) }
        #expect(engine.receivers.count == 32)
        #expect(engine.events.count <= 80)
    }
    @Test func testRetainedDetectionIsNotCurrentPresence() {
        let engine = engine()
        #expect(!(engine.ingest(topic: "espresense/devices/test/office", payload: Data(#"{"rssi":-50}"#.utf8), retained: true, now: 1)))
        #expect(engine.devices.isEmpty)
        #expect(engine.ingest(topic: "espresense/rooms/office/status", payload: Data("online".utf8), retained: true, now: 1))
        #expect(engine.receivers["office"]?.lastActivity == nil)
    }
    @Test func testSmoothingAndHistoryAreBounded() {
        let engine = engine()
        detect(engine, rssi: -80, now: 1)
        detect(engine, rssi: -60, now: 2)
        #expect(abs(engine.devices["phone:test"]!.readings["office"]!.rssi - (-73)) <= 0.001)
        for index in 3..<90 { detect(engine, now: Double(index)) }
        #expect(engine.devices["phone:test"]?.readings["office"]?.history.count == 32)
    }
    @Test func testHysteresisRequiresMarginAndFreshDwellSample() {
        let engine = engine()
        engine.options.alpha = 1
        detect(engine, rssi: -60, now: 0)
        detect(engine, room: "kitchen", rssi: -50, now: 1)
        #expect(engine.devices["phone:test"]?.room == "office")
        engine.tick(now: 10)
        #expect(engine.devices["phone:test"]?.room == "office")
        detect(engine, room: "kitchen", rssi: -50, now: 10)
        #expect(engine.devices["phone:test"]?.room == "kitchen")
    }
    @Test func testCandidateLosingMarginResetsDwell() {
        let engine = engine()
        engine.options.alpha = 1
        detect(engine, rssi: -60, now: 0)
        detect(engine, room: "kitchen", rssi: -50, now: 1)
        detect(engine, room: "kitchen", rssi: -59, now: 5)
        detect(engine, room: "kitchen", rssi: -50, now: 10)
        #expect(engine.devices["phone:test"]?.room == "office")
        detect(engine, room: "kitchen", rssi: -50, now: 18)
        #expect(engine.devices["phone:test"]?.room == "kitchen")
    }
    @Test func testExpirationAndDisconnectClearRoom() {
        let engine = engine()
        detect(engine)
        engine.tick(now: 32)
        #expect(engine.devices["phone:test"]?.room == nil)
        detect(engine, now: 40)
        engine.setConnected(false, now: 41)
        #expect(engine.devices["phone:test"]?.room == nil)
        engine.setConnected(true, now: 42)
        #expect(engine.devices["phone:test"]?.room == nil)
        engine.tick(now: 650)
        #expect(engine.devices.isEmpty)
    }
    @Test func testOfflineReceiverAndDiscovery() {
        let engine = engine()
        detect(engine, room: "hallway")
        #expect(engine.receivers["hallway"] != nil)
        engine.ingest(topic: "espresense/rooms/hallway/status", payload: Data("offline".utf8), now: 2)
        #expect(engine.devices["phone:test"]?.room == nil)
        #expect(engine.receiverLabel(engine.receivers["hallway"]!, now: 2) == "OFFLINE")
    }
    @Test func testAllowlistAliasesAndPrivacy() {
        let engine = engine()
        engine.options.allowlist = ["phone:*"]
        engine.options.aliases = ["phone:test": "My phone"]
        #expect(!(detect(engine, id: "other:test")))
        #expect(detect(engine))
        #expect(engine.devices["phone:test"]?.name == "My phone")
        let privateID = "irk:" + String(repeating: "a1", count: 16)
        let publicID = DisplaySafety.identifier(privateID)
        #expect(publicID.hasPrefix("private:"))
        #expect(!(publicID.contains("a1a1")))
        #expect(DisplaySafety.text("password=hidden-value") == "[redacted]")
        #expect(!(DisplaySafety.text("hello\u{1B}[31m").contains("\u{1B}")))
    }
    @Test func testPrivateSettingsRoundTripAndPermissions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(directory: directory)
        var settings = AppSettings()
        settings.host = "localhost"
        settings.password = "test-only-password"
        #expect(settings.validationError == nil)
        try store.save(settings)
        #expect(try store.load() == settings)
        let mode = try FileManager.default.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? NSNumber
        let directoryMode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        #expect(directoryMode?.intValue == 0o700)
        settings.port = 0
        #expect(settings.validationError != nil)
        settings.port = 1883
        settings.host = "mqtt://user:secret@broker"
        #expect(settings.validationError != nil)
    }
    @Test func testChangingAllowlistRemovesExistingExcludedDevices() {
        let engine = engine()
        detect(engine, id: "phone:test")
        detect(engine, id: "beacon:test")
        #expect(engine.devices.count == 2)
        engine.options.allowlist = ["phone:*"]
        #expect(engine.devices.count == 1)
        #expect(engine.devices["phone:test"] != nil)
    }
}

struct MQTTCodecTests {
    @Test func testConnectFlagsAndCredentialsEncoding() throws {
        var data = try MQTTCodec.connect(username: "dashboard", password: "test-only", clientID: "unit-test")
        let packet = try #require(try MQTTCodec.extract(from: &data))
        #expect(packet.header == 0x10)
        #expect(Array(packet.body.prefix(10)) == [0,4,77,81,84,84,4,0xC2,0,30])
        #expect(data.isEmpty)
    }
    @Test func testPacketFragmentationAtEveryByteBoundary() throws {
        let encoded = MQTTCodec.packet(0x30, body: try MQTTCodec.string("espresense/devices/test/office") + Array(repeating: 65, count: 200))
        for offset in 0..<encoded.count {
            var partial = Data(encoded.prefix(offset))
            #expect(try MQTTCodec.extract(from: &partial) == nil)
            partial.append(encoded.dropFirst(offset))
            #expect(try MQTTCodec.extract(from: &partial) != nil)
            #expect(partial.isEmpty)
        }
    }
    @Test func testCoalescedFramesAndPublishAcknowledgement() throws {
        let topic = "espresense/devices/test/office"
        let first = MQTTCodec.packet(0x33, body: try MQTTCodec.string(topic) + [0, 9] + Array("{}".utf8))
        var bytes = first + Data([0xD0, 0])
        let publication = try MQTTCodec.publication(#require(try MQTTCodec.extract(from: &bytes)))
        #expect(publication.topic == topic)
        #expect(publication.retained)
        #expect(publication.acknowledgement == Data([0x40,2,0,9]))
        #expect(try MQTTCodec.extract(from: &bytes)?.header == 0xD0)
    }
    @Test func testOversizedAndMalformedRemainingLength() {
        var oversized = Data([0x30, 0xFF, 0x7F])
        #expect(throws: (any Error).self) { try MQTTCodec.extract(from: &oversized) }
        var malformed = Data([0x30, 0x80, 0x80, 0x80, 0x80])
        #expect(throws: (any Error).self) { try MQTTCodec.extract(from: &malformed) }
    }
    @Test func testInvalidPublicationAndCredentials() throws {
        #expect(throws: (any Error).self) { try MQTTCodec.publication(MQTTPacket(header: 0x36, body: [0, 1, 65])) }
        #expect(throws: (any Error).self) { try MQTTCodec.publication(MQTTPacket(header: 0x32, body: [0, 1, 65, 0, 0])) }
        #expect(throws: (any Error).self) { try MQTTCodec.publication(MQTTPacket(header: 0x30, body: [0, 2, 65])) }
        #expect(throws: (any Error).self) { try MQTTCodec.connect(username: "", password: "test", clientID: "unit-test") }
        #expect(throws: (any Error).self) { try MQTTCodec.string("bad\0topic") }
    }
    @Test func testOnlyExpectedSubscriptions() throws {
        var bytes = try MQTTCodec.subscribe()
        let packet = try #require(try MQTTCodec.extract(from: &bytes))
        #expect(packet.header == 0x82)
        #expect(Array(packet.body.prefix(2)) == [0, 1])
        let text = String(decoding: packet.body, as: UTF8.self)
        #expect(text.contains("espresense/devices/+/+"))
        #expect(text.contains("espresense/rooms/+/status"))
        #expect(text.contains("espresense/rooms/+/telemetry"))
        #expect(!(text.contains("settings")))
    }
}
