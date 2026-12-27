import XCTest
@testable import PocketPadReceiver

final class PacketTests: XCTestCase {
    func testRoundTripPreservesAllFields() {
        var packet = Packet(type: .scroll)
        packet.fingers = 2
        packet.buttons = Packet.buttonLeft | Packet.buttonRight
        packet.seq = 42
        packet.t0 = 123_456_789
        packet.a = 12.5
        packet.b = -3.25
        packet.c = 2

        let data = packet.encoded()
        XCTAssertEqual(data.count, Packet.byteCount)

        let decoded = try? XCTUnwrap(Packet(data: data))
        XCTAssertEqual(decoded?.type, .scroll)
        XCTAssertEqual(decoded?.fingers, 2)
        XCTAssertEqual(decoded?.buttons, Packet.buttonLeft | Packet.buttonRight)
        XCTAssertEqual(decoded?.seq, 42)
        XCTAssertEqual(decoded?.t0, 123_456_789)
        XCTAssertEqual(decoded?.a, 12.5)
        XCTAssertEqual(decoded?.b, -3.25)
        XCTAssertEqual(decoded?.c, 2)
    }

    func testWireLayoutIsLittleEndian() {
        var packet = Packet(type: .auth)
        packet.seq = 0x01020304
        packet.a = Float(654321)
        let bytes = [UInt8](packet.encoded())
        XCTAssertEqual(Array(bytes[0..<4]), [0x50, 0x50, 0x41, 0x44]) // "PPAD"
        XCTAssertEqual(bytes[4], Packet.version)
        XCTAssertEqual(bytes[5], PacketType.auth.rawValue)
        XCTAssertEqual(Array(bytes[8..<12]), [0x04, 0x03, 0x02, 0x01])
    }

    func testDecoderRejectsGarbage() {
        XCTAssertNil(Packet(data: Data()))
        XCTAssertNil(Packet(data: Data(repeating: 0, count: 31)))
        var packet = Packet(type: .pointer)
        packet.seq = 7
        var bytes = [UInt8](packet.encoded())
        bytes[0] = 0x00 // bad magic
        XCTAssertNil(Packet(data: Data(bytes)))
        bytes = [UInt8](packet.encoded())
        bytes[4] = 99 // unknown version
        XCTAssertNil(Packet(data: Data(bytes)))
        bytes = [UInt8](packet.encoded())
        bytes[5] = 200 // unknown type
        XCTAssertNil(Packet(data: Data(bytes)))
    }

    func testDecoderAcceptsDataSliceWithOffset() {
        var packet = Packet(type: .pong)
        packet.t0 = 999
        let encoded = packet.encoded()
        let padded = Data([1, 2, 3]) + encoded
        let slice = padded.dropFirst(3)
        XCTAssertEqual(Packet(data: slice)?.t0, 999)
    }

    func testButtonMaskBits() {
        XCTAssertEqual(Packet.buttonLeft, 1)
        XCTAssertEqual(Packet.buttonRight, 2)
        var mask: UInt8 = 0
        mask |= Packet.buttonLeft
        mask &= ~Packet.buttonLeft
        XCTAssertEqual(mask, 0)
    }

    func testPairingAndStatePacketTypesAreStable() {
        XCTAssertEqual(PacketType.auth.rawValue, 8)
        XCTAssertEqual(PacketType.authAck.rawValue, 9)
        XCTAssertEqual(PacketType.state.rawValue, 10)
    }
}
