import Foundation

public enum MQTTError: Error { case malformed, oversized, invalidSettings }

public struct MQTTPacket {
    public let header: UInt8
    public let body: [UInt8]
}

public enum MQTTCodec {
    public static let topics: [(String, UInt8)] = [
        ("espresense/devices/+/+", 0), ("espresense/rooms/+/status", 1), ("espresense/rooms/+/telemetry", 0)
    ]
    public static let maxPacketSize = 8192

    public static func string(_ value: String) throws -> [UInt8] {
        let bytes = Array(value.utf8)
        guard bytes.count <= 65535, !value.contains("\0") else { throw MQTTError.invalidSettings }
        return [UInt8(bytes.count >> 8), UInt8(bytes.count & 255)] + bytes
    }

    public static func packet(_ header: UInt8, body: [UInt8]) -> Data {
        var length = body.count
        var bytes = [header]
        repeat {
            var digit = UInt8(length % 128)
            length /= 128
            if length > 0 { digit |= 128 }
            bytes.append(digit)
        } while length > 0
        return Data(bytes + body)
    }

    public static func connect(username: String, password: String, clientID: String) throws -> Data {
        guard !username.isEmpty, !password.isEmpty, username.utf8.count <= 256, password.utf8.count <= 1024 else {
            throw MQTTError.invalidSettings
        }
        let header: [UInt8] = [0, 4, 77, 81, 84, 84, 4, 0xC2, 0, 30]
        return try packet(0x10, body: header + string(clientID) + string(username) + string(password))
    }

    public static func subscribe() throws -> Data {
        var body: [UInt8] = [0, 1]
        for (topic, qos) in topics { body += try string(topic); body.append(qos) }
        return packet(0x82, body: body)
    }

    public static func extract(from buffer: inout Data) throws -> MQTTPacket? {
        guard buffer.count >= 2 else { return nil }
        let prefix = Array(buffer.prefix(5))
        var length = 0, multiplier = 1, offset = 1
        while true {
            guard offset < prefix.count else { return nil }
            let byte = prefix[offset]
            length += Int(byte & 127) * multiplier
            guard length <= maxPacketSize else { throw MQTTError.oversized }
            offset += 1
            if byte & 128 == 0 { break }
            guard offset <= 4 else { throw MQTTError.malformed }
            multiplier *= 128
        }
        guard buffer.count >= offset + length else { return nil }
        let packet = MQTTPacket(header: prefix[0], body: Array(buffer.dropFirst(offset).prefix(length)))
        buffer.removeFirst(offset + length)
        return packet
    }

    public static func publication(_ packet: MQTTPacket) throws -> (topic: String, payload: Data, retained: Bool, acknowledgement: Data?) {
        let body = packet.body
        let qos = (packet.header >> 1) & 3
        guard packet.header >> 4 == 3, qos <= 1, body.count >= 2 else { throw MQTTError.malformed }
        let length = Int(body[0]) * 256 + Int(body[1])
        var offset = 2 + length
        guard length > 0, offset <= body.count,
              let topic = String(bytes: body[2..<offset], encoding: .utf8),
              !topic.contains(where: { "+#\0".contains($0) }) else { throw MQTTError.malformed }
        var ack: Data?
        if qos == 1 {
            guard offset + 2 <= body.count, body[offset] != 0 || body[offset + 1] != 0 else { throw MQTTError.malformed }
            ack = packetDataAcknowledgement(body[offset], body[offset + 1])
            offset += 2
        }
        return (topic, Data(body[offset...]), packet.header & 1 != 0, ack)
    }

    private static func packetDataAcknowledgement(_ high: UInt8, _ low: UInt8) -> Data {
        Data([0x40, 2, high, low])
    }
}
