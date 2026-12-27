import Foundation

/// Wire protocol shared with the Mac receiver. Keep in sync with
/// Receiver/Sources/PocketPadReceiver/Packet.swift (CI checks the shared part).
///
/// Every datagram is exactly 32 bytes, little-endian:
///   0..<4    magic "PPAD"
///   4        version (1)
///   5        type (PacketType)
///   6        fingers
///   7        buttons (bit0 left, bit1 right — current state on pointer packets)
///   8..<12   seq
///   12..<20  t0 (microseconds, sender clock)
///   20..<24  a (Float32)
///   24..<28  b (Float32)
///   28..<32  c (Float32)
///
/// Payload per type:
///   pointer: a = dx, b = dy (screen points, +x right, +y down), buttons = held buttons
///   button:  a = button id (0 left, 1 right), b = 1 down / 0 up, buttons = resulting state
///   scroll:  a = dx, b = dy (centroid movement in points), c = phase (1 began, 2 changed, 3 ended)
///   gesture: a = gesture code, b = value, c = phase
///            codes: 1 Mission Control, 2 App Exposé, 3 previous space, 4 next space,
///                   5 Show Desktop, 6 Launchpad / Apps, 7 Look Up,
///                   8 pinch zoom (b = log scale delta, c = phase 1/2/3),
///                   9 rotate (b = radians delta, c = phase 1/2/3),
///                   10 page back, 11 page forward, 13 smart zoom (12 reserved),
///                   14 previous app, 15 next app
///   config:  a = key (1 natural scroll, 2 momentum), b = 1 on / 0 off (sender -> receiver)
///   state:   a = key, b = 1 on / 0 off (receiver -> sender, mirrors the Mac's live settings)
///   auth:    a = 6-digit pairing code (sender -> receiver)
///   authAck: a = 1 accepted / 0 wrong code (receiver -> sender)
///   ping/pong: t0 only
enum PacketType: UInt8 {
    case pointer = 1
    case button = 2
    case scroll = 3
    case ping = 4
    case pong = 5
    case gesture = 6
    case config = 7
    /// sender -> receiver pairing handshake, a = 6-digit pairing code shown on the Mac.
    case auth = 8
    /// receiver -> sender handshake reply, a = 1 accepted / 0 wrong code.
    case authAck = 9
    /// receiver -> sender running config so the phone UI can mirror the Mac's settings.
    case state = 10
}

struct Packet {
    static let version: UInt8 = 1
    static let byteCount = 32
    static let buttonLeft: UInt8 = 1 << 0
    static let buttonRight: UInt8 = 1 << 1

    var type: PacketType
    var fingers: UInt8 = 0
    /// Current button state bitmask (buttonLeft / buttonRight) carried on pointer and button packets.
    var buttons: UInt8 = 0
    var seq: UInt32 = 0
    var t0: UInt64 = 0
    var a: Float32 = 0
    var b: Float32 = 0
    var c: Float32 = 0

    init(type: PacketType) {
        self.type = type
    }

    init?(data: Data) {
        guard data.count >= Packet.byteCount else { return nil }
        let parsed: Packet? = data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            guard base[0] == 0x50, base[1] == 0x50, base[2] == 0x41, base[3] == 0x44 else { return nil }
            guard base[4] == Packet.version, let type = PacketType(rawValue: base[5]) else { return nil }
            var packet = Packet(type: type)
            packet.fingers = base[6]
            packet.buttons = base[7]
            packet.seq = Packet.readU32(base, 8)
            packet.t0 = Packet.readU64(base, 12)
            packet.a = Float32(bitPattern: Packet.readU32(base, 20))
            packet.b = Float32(bitPattern: Packet.readU32(base, 24))
            packet.c = Float32(bitPattern: Packet.readU32(base, 28))
            return packet
        }
        guard let packet = parsed else { return nil }
        self = packet
    }

    func encoded() -> Data {
        var data = Data(count: Packet.byteCount)
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            base[0] = 0x50
            base[1] = 0x50
            base[2] = 0x41
            base[3] = 0x44
            base[4] = Packet.version
            base[5] = type.rawValue
            base[6] = fingers
            base[7] = buttons
            Packet.writeU32(base, 8, seq)
            Packet.writeU64(base, 12, t0)
            Packet.writeU32(base, 20, a.bitPattern)
            Packet.writeU32(base, 24, b.bitPattern)
            Packet.writeU32(base, 28, c.bitPattern)
        }
        return data
    }

    private static func readU32(_ base: UnsafePointer<UInt8>, _ o: Int) -> UInt32 {
        UInt32(base[o]) | (UInt32(base[o + 1]) << 8) | (UInt32(base[o + 2]) << 16) | (UInt32(base[o + 3]) << 24)
    }

    private static func readU64(_ base: UnsafePointer<UInt8>, _ o: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 {
            v |= UInt64(base[o + i]) << UInt64(i * 8)
        }
        return v
    }

    private static func writeU32(_ base: UnsafeMutablePointer<UInt8>, _ o: Int, _ v: UInt32) {
        base[o] = UInt8(v & 0xFF)
        base[o + 1] = UInt8((v >> 8) & 0xFF)
        base[o + 2] = UInt8((v >> 16) & 0xFF)
        base[o + 3] = UInt8((v >> 24) & 0xFF)
    }

    private static func writeU64(_ base: UnsafeMutablePointer<UInt8>, _ o: Int, _ v: UInt64) {
        for i in 0..<8 {
            base[o + i] = UInt8((v >> UInt64(i * 8)) & 0xFF)
        }
    }
}
