import Foundation
import Network

@MainActor
public protocol MQTTTransport: AnyObject {
    var onStatus: ((String, Bool) -> Void)? { get set }
    var onMessage: ((String, Data, Bool) -> Void)? { get set }
    func start(settings: AppSettings)
    func stop()
}

/// A bounded, read-only MQTT 3.1.1 subscriber using Apple's TCP/TLS stack.
/// All state is main-actor isolated. No topics, payloads or credentials are logged.
@MainActor
public final class MQTTClient: MQTTTransport {
    public var onStatus: ((String, Bool) -> Void)?
    public var onMessage: ((String, Data, Bool) -> Void)?
    private var connection: NWConnection?
    private var timer: Timer?
    private var retry: DispatchWorkItem?
    private var buffer = Data()
    private var generation = UUID()
    private var settings: AppSettings?
    private var desired = false
    private var phase = "stopped"
    private var deadline = 0.0
    private var nextPing = 0.0
    private var pingSent: TimeInterval?
    private var retryDelay = 1.0
    public init() {}
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    public func start(settings: AppSettings) {
        stop()
        guard settings.validationError == nil else { onStatus?("Check connection settings", false); return }
        self.settings = settings
        desired = true
        retryDelay = 1
        begin()
    }

    public func stop() {
        desired = false
        retry?.cancel(); retry = nil
        generation = UUID()
        timer?.invalidate(); timer = nil
        if phase == "online" { connection?.send(content: Data([0xE0, 0]), completion: .idempotent) }
        connection?.cancel(); connection = nil
        buffer.removeAll(keepingCapacity: false)
        settings = nil
        phase = "stopped"
        onStatus?("Offline", false)
    }

    private func begin() {
        guard desired, let settings, let port = NWEndpoint.Port(rawValue: UInt16(settings.port)) else { return }
        generation = UUID()
        let token = generation
        phase = "connecting"
        buffer.removeAll(keepingCapacity: false)
        pingSent = nil
        deadline = now + 10
        onStatus?(retryDelay > 1 ? "Reconnecting…" : "Connecting…", false)
        let parameters: NWParameters = settings.useTLS ? .tls : .tcp
        let stream = NWConnection(host: NWEndpoint.Host(settings.host), port: port, using: parameters)
        connection = stream
        stream.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.desired else { return }
                switch state {
                case .ready:
                    do {
                        self.phase = "connack"
                        self.deadline = self.now + 10
                        self.send(try MQTTCodec.connect(username: settings.username, password: settings.password,
                                                       clientID: "espdash-" + UUID().uuidString.prefix(12)))
                        self.receive(token: token)
                    } catch { self.fail("Check connection settings", retry: false) }
                case .failed, .waiting:
                    let blocked = self.connection?.currentPath?.unsatisfiedReason == .localNetworkDenied
                    self.fail(blocked ? "Local network access blocked" : "Connection unavailable", retry: true)
                default: break
                }
            }
        }
        stream.start(queue: .main)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.heartbeat() }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
    }

    private func receive(token: UUID) {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, ended, error in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.desired else { return }
                if let data, !data.isEmpty {
                    self.buffer.append(data)
                    do {
                        while let packet = try MQTTCodec.extract(from: &self.buffer) {
                            try self.handle(packet)
                            if self.generation != token { return }
                        }
                        guard self.buffer.count <= MQTTCodec.maxPacketSize + 5 else { throw MQTTError.oversized }
                    } catch { self.fail("Invalid broker response", retry: true); return }
                }
                if ended || error != nil { self.fail("Connection lost", retry: true); return }
                self.receive(token: token)
            }
        }
    }

    private func handle(_ packet: MQTTPacket) throws {
        switch packet.header {
        case 0x20:
            guard phase == "connack", packet.body.count == 2, packet.body[0] == 0 else { throw MQTTError.malformed }
            guard packet.body[1] == 0 else {
                let authentication = [UInt8(4), UInt8(5)].contains(packet.body[1])
                fail(authentication ? "Authentication failed" : "Broker rejected connection", retry: !authentication)
                return
            }
            phase = "suback"
            deadline = now + 10
            send(try MQTTCodec.subscribe())
        case 0x90:
            guard phase == "suback", packet.body.count == 5, packet.body[0] == 0, packet.body[1] == 1 else {
                throw MQTTError.malformed
            }
            guard zip(packet.body.dropFirst(2), MQTTCodec.topics).allSatisfy({ $0.0 <= $0.1.1 }) else {
                fail("Subscription denied", retry: false); return
            }
            phase = "online"
            retryDelay = 1
            nextPing = now + 15
            onStatus?("Connected", true)
        case 0xD0:
            guard phase == "online", packet.body.isEmpty else { throw MQTTError.malformed }
            pingSent = nil
        default:
            guard packet.header >> 4 == 3, phase == "online" || phase == "suback" else { throw MQTTError.malformed }
            let message = try MQTTCodec.publication(packet)
            if let acknowledgement = message.acknowledgement { send(acknowledgement) }
            onMessage?(message.topic, message.payload, message.retained)
        }
    }

    private func send(_ data: Data) {
        let token = generation
        connection?.send(content: data, completion: .contentProcessed { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.fail("Connection lost", retry: true)
            }
        })
    }

    private func heartbeat() {
        guard desired else { return }
        if phase != "online" {
            if now > deadline { fail("Connection timed out", retry: true) }
            return
        }
        if let pingSent, now - pingSent > 15 { fail("Broker stopped responding", retry: true); return }
        if pingSent == nil && now >= nextPing {
            pingSent = now
            nextPing = now + 15
            send(Data([0xC0, 0]))
        }
    }

    private func fail(_ message: String, retry shouldRetry: Bool) {
        generation = UUID()
        connection?.cancel(); connection = nil
        timer?.invalidate(); timer = nil
        buffer.removeAll(keepingCapacity: false)
        phase = "stopped"
        onStatus?(message, false)
        guard desired, shouldRetry else { desired = false; return }
        retry?.cancel()
        let retryGeneration = generation
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == retryGeneration else { return }
                self.begin()
            }
        }
        retry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: item)
        retryDelay = min(30, retryDelay * 2)
    }
}
