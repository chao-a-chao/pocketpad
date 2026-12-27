import CoreGraphics
import Darwin
import Foundation

/// Posts native Dock "dock-swipe" gesture events — the same fluid-touch gesture
/// events a trackpad produces when swiping between Spaces — so Spaces switch
/// through Dock's own gesture pipeline instead of a keyboard shortcut.
///
/// The event layout and the macOS 27+ IOHID payload augmentation follow
/// jurplel/InstantSpaceSwitcher (MIT). Verified on macOS 27.0.
enum DockSwipe {
    enum Direction {
        case previous
        case next
    }

    private typealias CreateDataFn = @convention(c) (CFAllocator?, CGEvent?) -> Unmanaged<CFData>?
    private typealias CreateFromDataFn = @convention(c) (CFAllocator?, CFData?) -> Unmanaged<CGEvent>?

    private static let functions: (createData: CreateDataFn, createFromData: CreateFromDataFn)? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let createDataSymbol = dlsym(handle, "CGEventCreateData"),
              let createFromDataSymbol = dlsym(handle, "CGEventCreateFromData") else { return nil }
        return (
            unsafeBitCast(createDataSymbol, to: CreateDataFn.self),
            unsafeBitCast(createFromDataSymbol, to: CreateFromDataFn.self)
        )
    }()

    private static func field(_ raw: UInt32) -> CGEventField {
        CGEventField(rawValue: raw)!
    }

    /// Sends Began -> Changed -> Ended dock swipe events on `queue` without blocking it,
    /// so touch packets keep flowing while the switch animates. Returns false if the
    /// private event APIs are unavailable, so the caller can fall back to keys.
    static func post(_ direction: Direction, on queue: DispatchQueue) -> Bool {
        guard functions != nil else { return false }
        // Empirically on macOS 27: a negative sign moves to the next (right) space,
        // a positive sign moves to the previous (left) space.
        let sign: Double = direction == .next ? -1.0 : 1.0
        for (index, phase) in [1, 2, 4].enumerated() {
            queue.asyncAfter(deadline: .now() + Double(index) * 0.015) {
                guard let functions = functions,
                      let event = makeEvent(phase: phase, sign: sign),
                      let augmented = augment(event, createData: functions.createData, createFromData: functions.createFromData) else {
                    return
                }
                let companion = CGEvent(source: nil)
                companion?.setIntegerValueField(field(55), value: 29) // kCGSEventGesture
                augmented.post(tap: .cgSessionEventTap)
                companion?.post(tap: .cgSessionEventTap)
            }
        }
        return true
    }

    private static func makeEvent(phase: Int, sign: Double) -> CGEvent? {
        guard let event = CGEvent(source: nil) else { return nil }
        event.setIntegerValueField(field(55), value: 30)   // kCGSEventDockControl
        event.setIntegerValueField(field(110), value: 23)  // kIOHIDEventTypeDockSwipe
        event.setIntegerValueField(field(132), value: Int64(phase))
        event.setIntegerValueField(field(123), value: 1)   // horizontal motion
        event.setDoubleValueField(field(124), value: sign * 0.000016) // minimal signed progress
        event.setIntegerValueField(field(134), value: Int64(phase))
        event.setDoubleValueField(field(138), value: 3.0)
        event.setDoubleValueField(field(169), value: Double(mach_absolute_time()))
        event.setDoubleValueField(field(125), value: 0.1)
        if phase == 4 {
            event.setDoubleValueField(field(129), value: sign * 9999.0) // fling velocity commits the switch
        }
        return event
    }

    // MARK: - macOS 27+ IOHID payload augmentation

    private static func fixed1616(_ value: Double) -> Int32 {
        let fixed = Int32(value * 65536.0)
        if fixed == 0 && value != 0 { return value > 0 ? 1 : -1 }
        return fixed
    }

    private static func appendU32(_ bytes: inout [UInt8], _ value: UInt32) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 24) & 0xFF))
    }

    private static func appendI32(_ bytes: inout [UInt8], _ value: Int32) {
        appendU32(&bytes, UInt32(bitPattern: value))
    }

    private static func appendU16(_ bytes: inout [UInt8], _ value: UInt16) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendU64(_ bytes: inout [UInt8], _ value: UInt64) {
        for index in 0..<8 {
            bytes.append(UInt8((value >> UInt64(index * 8)) & 0xFF))
        }
    }

    private static func buildPayload(event: CGEvent) -> [UInt8]? {
        let phase = event.getIntegerValueField(field(132))
        let motion = event.getIntegerValueField(field(123))
        let progress = event.getDoubleValueField(field(124))
        let posX = event.getDoubleValueField(field(125))
        let posY = event.getDoubleValueField(field(126))
        let velX = event.getDoubleValueField(field(129))
        let velY = event.getDoubleValueField(field(130))
        let swipeMask = event.getIntegerValueField(field(115))

        let includeVelocity = velX != 0.0 || velY != 0.0 || phase == 4
        let eventCount: UInt32 = includeVelocity ? 2 : 1

        var payload = [UInt8]()
        var timestamp = event.timestamp
        if timestamp == 0 { timestamp = mach_absolute_time() }

        // IOHIDSystemQueueElementHeader (28 bytes)
        appendU64(&payload, timestamp)
        appendU64(&payload, 0) // sender_id
        appendU32(&payload, 0) // options
        appendU32(&payload, 0) // attribute_length
        appendU32(&payload, eventCount)

        // IOHIDFluidTouchGestureData (40 bytes)
        appendU32(&payload, 40)
        appendU32(&payload, 23) // kIOHIDEventTypeFluidTouchGesture
        appendU32(&payload, UInt32(truncatingIfNeeded: (phase & 0xFF) << 24))
        payload.append(0) // depth
        payload.append(contentsOf: [0, 0, 0])
        appendI32(&payload, fixed1616(posX))
        appendI32(&payload, fixed1616(posY))
        appendI32(&payload, 0)
        appendU32(&payload, UInt32(truncatingIfNeeded: swipeMask))
        appendU16(&payload, UInt16(truncatingIfNeeded: motion))
        appendU16(&payload, 3) // flavor: dock primary
        appendI32(&payload, fixed1616(progress))

        if includeVelocity {
            // IOHIDVelocityEventData (28 bytes)
            appendU32(&payload, 28)
            appendU32(&payload, 9) // kIOHIDEventTypeVelocity
            appendU32(&payload, 0)
            payload.append(1) // depth
            payload.append(contentsOf: [0, 0, 0])
            appendI32(&payload, fixed1616(velX))
            appendI32(&payload, fixed1616(velY))
            appendI32(&payload, 0)
        }
        return payload
    }

    private static func augment(_ event: CGEvent, createData: CreateDataFn, createFromData: CreateFromDataFn) -> CGEvent? {
        guard let unmanaged = createData(nil, event) else { return nil }
        let data = unmanaged.takeRetainedValue() as Data
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0, bytes[1] == 0, bytes[2] == 0, bytes[3] == 2 else { return nil }
        guard let payload = buildPayload(event: event) else { return nil }

        var newBytes = bytes
        let length = payload.count
        newBytes.append(UInt8((length >> 8) & 0xFF))
        newBytes.append(UInt8(length & 0xFF))
        newBytes.append(UInt8((4205 >> 8) & 0xFF))
        newBytes.append(UInt8(4205 & 0xFF))
        newBytes.append(contentsOf: payload)

        let newData = Data(newBytes) as CFData
        return createFromData(nil, newData)?.takeRetainedValue()
    }
}
