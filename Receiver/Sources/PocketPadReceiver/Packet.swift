import Foundation

/// Wire protocol shared by the iPhone sender and the Mac receiver.
///
/// Every datagram is exactly 32 bytes, little-endian:
///
///   0..<4    magic "PPAD"
///   4        version (1)
///   5        type (PacketType)
///   6        fingers
///   7        buttons (bit0 left, bit1 right)
///   8..<12   seq
///   12..<20  t0 (microseconds, sender clock; used by ping/pong for RTT)
///   20..<24  a (Float32)
///   24..<28  b (Float32)
///   28..<32  c (Float32)
///
/// Payload per type:
///   pointer: a = dx, b = dy (screen points, +x right, +y down)
///   button:  a = button id (0 left, 1 right), b = 1 down / 0 up
///   scroll:  a = dx, b = dy (centroid movement in points), c = phase (1 began, 2 changed, 3 ended)
///   gesture: a = gesture code, b = value, c = phase
///            codes: 1 Mission Control, 2 App Exposé, 3 previous space, 4 next space,
///                   5 Show Desktop, 6 Launchpad / Apps, 7 Look Up,
///                   8 pinch zoom (b = log scale delta, c = phase 1/2/3),
///                   9 rotate (b = radians delta, c = phase 1/2/3),
///                   10 page back, 11 page forward, 13 smart zoom (12 reserved)
///   config:  a = key (1 natural scroll, 2 momentum), b = 1 on / 0 off
///   ping/pong: t0 only
enum PacketType: UInt8 {
    case pointer = 1
    case button = 2
    case scroll = 3
    case ping = 4
    case pong = 5
    case gesture = 6
    case config = 7
}

struct Packet {
    static let version: UInt8 = 1
    static let byteCount = 32
    static let magicBytes: [UInt8] = [0x50, 0x50, 0x41, 0x44] // "PPAD"

    var type: PacketType
    var fingers: UInt8 = 0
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
        let d = [UInt8](data)
        guard Array(d[0..<4]) == Packet.magicBytes, d[4] == Packet.version else { return nil }
        guard let type = PacketType(rawValue: d[5]) else { return nil }
        self.type = type
        self.fingers = d[6]
        self.buttons = d[7]
        self.seq = Packet.readU32(d, 8)
        self.t0 = Packet.readU64(d, 12)
        self.a = Float32(bitPattern: Packet.readU32(d, 20))
        self.b = Float32(bitPattern: Packet.readU32(d, 24))
        self.c = Float32(bitPattern: Packet.readU32(d, 28))
    }

    func encoded() -> Data {
        var d = [UInt8]()
        d.reserveCapacity(Packet.byteCount)
        d.append(contentsOf: Packet.magicBytes)
        d.append(Packet.version)
        d.append(type.rawValue)
        d.append(fingers)
        d.append(buttons)
        Packet.write(&d, seq)
        Packet.write(&d, t0)
        Packet.write(&d, a.bitPattern)
        Packet.write(&d, b.bitPattern)
        Packet.write(&d, c.bitPattern)
        return Data(d)
    }

    private static func readU32(_ d: [UInt8], _ o: Int) -> UInt32 {
        UInt32(d[o]) | (UInt32(d[o + 1]) << 8) | (UInt32(d[o + 2]) << 16) | (UInt32(d[o + 3]) << 24)
    }

    private static func readU64(_ d: [UInt8], _ o: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 {
            v |= UInt64(d[o + i]) << UInt64(i * 8)
        }
        return v
    }

    private static func write(_ d: inout [UInt8], _ v: UInt32) {
        d.append(UInt8(v & 0xFF))
        d.append(UInt8((v >> 8) & 0xFF))
        d.append(UInt8((v >> 16) & 0xFF))
        d.append(UInt8((v >> 24) & 0xFF))
    }

    private static func write(_ d: inout [UInt8], _ v: UInt64) {
        for i in 0..<8 {
            d.append(UInt8((v >> UInt64(i * 8)) & 0xFF))
        }
    }
}
