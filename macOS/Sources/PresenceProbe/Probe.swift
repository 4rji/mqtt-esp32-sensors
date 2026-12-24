import Foundation
import PresenceCore
import Darwin

/// Integration-only command: credentials enter on stdin, never as arguments.
@main
struct Probe {
    @MainActor static func main() async {
        let arguments = CommandLine.arguments
        guard arguments.count >= 3, let port = Int(arguments[2]), (1...65535).contains(port) else {
            print("Usage: PresenceProbe HOST PORT [--reconnect]; provide a private username/password JSON object on stdin.")
            exit(2)
        }
        var settings = AppSettings()
        do {
            let bytes = FileHandle.standardInput.readDataToEndOfFile()
            guard bytes.count < 8192, let object = try JSONSerialization.jsonObject(with: bytes) as? [String: String],
                  let username = object["username"], let password = object["password"] else { throw MQTTError.invalidSettings }
            settings.username = username
            settings.password = password
        } catch { print("Private test credentials are unavailable."); exit(2) }
        settings.host = arguments[1]
        settings.port = port
        settings.useTLS = arguments.contains("--tls")
        let reconnect = arguments.contains("--reconnect")
        let client = MQTTClient()
        let engine = PresenceEngine()
        var connects = 0
        var failedAuthentication = false
        var validAfterReconnect = false
        client.onStatus = { status, connected in
            engine.setConnected(connected, now: ProcessInfo.processInfo.systemUptime)
            if connected { connects += 1; print("MQTT authenticated and subscribed (connection \(connects)).") }
            if status == "Authentication failed" || status == "Subscription denied" { failedAuthentication = true }
        }
        client.onMessage = { topic, payload, retained in
            let valid = engine.ingest(topic: topic, payload: payload, retained: retained, now: ProcessInfo.processInfo.systemUptime)
            if valid && connects >= 2 && topic.hasPrefix("espresense/devices/") { validAfterReconnect = true }
        }
        client.start(settings: settings)
        let deadline = Date().addingTimeInterval(35)
        while Date() < deadline && !failedAuthentication {
            if !engine.devices.isEmpty && (!reconnect || validAfterReconnect) { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let success = !engine.devices.isEmpty && (!reconnect || validAfterReconnect) && !failedAuthentication
        client.stop()
        print(success ? "PASS: MQTT telemetry, parsing and receiver discovery\(reconnect ? ", reconnect and resubscribe" : "")." : "FAIL: expected authenticated telemetry was not received.")
        print("Counters: \(engine.messages) accepted, \(engine.invalid) malformed, \(engine.devices.count) devices, \(engine.receivers.count) receivers.")
        exit(success ? 0 : 1)
    }
}
