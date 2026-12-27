import AppKit
import CoreGraphics
import Darwin
import Foundation
import QuartzCore

/// Turns semantic packets from the phone into real macOS input events.
final class EventSynthesizer {
    private typealias CoreDockSendNotificationFunc = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Void

    /// Private but long-stable ApplicationServices entry point that Dock listens on.
    /// Used for Mission Control / App Exposé so the gestures work even when the user
    /// has disabled or remapped the Mission Control keyboard shortcuts.
    private static let coreDockSendNotification: CoreDockSendNotificationFunc? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW),
              let symbol = dlsym(handle, "CoreDockSendNotification") else { return nil }
        return unsafeBitCast(symbol, to: CoreDockSendNotificationFunc.self)
    }()

    /// All mutable state below is confined to `workQueue` (the UDP server queue).
    var enabled = true
    var sensitivity: Double = 2.4
    var naturalScroll = true
    var momentumEnabled = true
    var reverseSpaceDirection = false

    private var hiddenForShowDesktop: [NSRunningApplication] = []

    private let workQueue: DispatchQueue
    private let source = CGEventSource(stateID: .hidSystemState)
    private var leftDown = false
    private var rightDown = false

    init(workQueue: DispatchQueue) {
        self.workQueue = workQueue
    }

    // Fractional scroll remainders so slow scrolling does not get rounded away.
    private var remX = 0.0
    private var remY = 0.0

    // Fractional zoom remainder (kept for future use).
    private var zoomRemY = 0.0
    // Accumulated rotation (radians) until a whole rotate step is reached.
    private var rotateAccum = 0.0
    private var smartZoomed = false

    // Momentum state.
    private var momentumTimer: DispatchSourceTimer?
    private var velocityX = 0.0
    private var velocityY = 0.0
    private var lastScrollTime: CFTimeInterval = 0
    private var zoomActive = false
    private var rotateActive = false

    /// Called from the pointer packet's button bitmask so a lost button-up packet
    /// can never leave a mouse button stuck down.
    func syncButtons(_ mask: UInt8) {
        guard enabled else { return }
        if leftDown, mask & Packet.buttonLeft == 0 { button(0, down: false) }
        if rightDown, mask & Packet.buttonRight == 0 { button(1, down: false) }
    }

    // MARK: - Pointer

    private func currentLocation() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    func move(dx: Double, dy: Double) {
        guard enabled else { return }
        let current = currentLocation()
        let point = CGPoint(x: current.x + dx * sensitivity, y: current.y + dy * sensitivity)
        let type: CGEventType
        let button: CGMouseButton
        if leftDown {
            type = .leftMouseDragged
            button = .left
        } else if rightDown {
            type = .rightMouseDragged
            button = .right
        } else {
            type = .mouseMoved
            button = .left
        }
        if let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) {
            event.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Buttons

    func button(_ id: Int, down: Bool) {
        guard enabled else { return }
        let location = currentLocation()
        if id == 0 {
            if down && !leftDown {
                leftDown = true
                postMouse(.leftMouseDown, at: location, button: .left)
            } else if !down && leftDown {
                leftDown = false
                postMouse(.leftMouseUp, at: location, button: .left)
            }
        } else {
            if down && !rightDown {
                rightDown = true
                postMouse(.rightMouseDown, at: location, button: .right)
            } else if !down && rightDown {
                rightDown = false
                postMouse(.rightMouseUp, at: location, button: .right)
            }
        }
    }

    private func postMouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton) {
        if let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Scroll

    func scroll(dx: Double, dy: Double, phase: UInt8) {
        guard enabled else { return }
        switch phase {
        case 1:
            stopMomentum()
            velocityX = 0
            velocityY = 0
            lastScrollTime = CACurrentMediaTime()
        case 2, 3:
            let sx = naturalScroll ? dx : -dx
            let sy = naturalScroll ? dy : -dy
            if dx != 0 || dy != 0 {
                let now = CACurrentMediaTime()
                let dt = max(now - lastScrollTime, 1.0 / 240.0)
                lastScrollTime = now
                velocityX = velocityX * 0.55 + (sx / dt) * 0.45
                velocityY = velocityY * 0.55 + (sy / dt) * 0.45
                postScroll(x: sx, y: sy)
            }
            if phase == 3 {
                startMomentumIfNeeded()
            }
        default:
            break
        }
    }

    private func postScroll(x: Double, y: Double) {
        remX += x
        remY += y
        let wx = Int32(remX.rounded(.towardZero))
        let wy = Int32(remY.rounded(.towardZero))
        guard wx != 0 || wy != 0 else { return }
        remX -= Double(wx)
        remY -= Double(wy)
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: wy, wheel2: wx, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.post(tap: .cghidEventTap)
    }

    private func startMomentumIfNeeded() {
        stopMomentum()
        guard momentumEnabled else { return }
        let speed = hypot(velocityX, velocityY)
        guard speed > 160 else { return }
        var vx = velocityX
        var vy = velocityY
        var last = CACurrentMediaTime()
        let timer = DispatchSource.makeTimerSource(queue: workQueue)
        timer.schedule(deadline: .now() + 1.0 / 60.0, repeating: 1.0 / 60.0, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            let now = CACurrentMediaTime()
            let dt = min(max(now - last, 0), 0.05)
            last = now
            let decay = pow(0.93, dt * 60.0)
            vx *= decay
            vy *= decay
            if hypot(vx, vy) < 25 {
                self.stopMomentum()
                return
            }
            self.postScroll(x: vx * dt, y: vy * dt)
        }
        momentumTimer = timer
        timer.resume()
    }

    private func stopMomentum() {
        momentumTimer?.cancel()
        momentumTimer = nil
    }

    // MARK: - System gestures

    /// Gesture codes sent by the phone (PacketType.gesture, payload a = code, b = value, c = phase):
    ///   1 Mission Control        (Dock notification, fallback Ctrl-Up)
    ///   2 App Exposé             (Dock notification, fallback Ctrl-Down)
    ///   3 previous space         (native Dock swipe gesture, fallback Ctrl-Left)
    ///   4 next space             (native Dock swipe gesture, fallback Ctrl-Right)
    ///   5 Show Desktop           (Dock notification on macOS < 26, hide-others toggle on 26+)
    ///   6 Launchpad / Apps       (Dock launchpad notification, fallback F4)
    ///   7 Look Up                (Ctrl-Cmd-D)
    ///   8 pinch zoom             (native magnify gesture event, b = log scale delta)
    ///   9 rotate                 (step rotation, b = radians delta)
    ///   10 page back             (Cmd-[)
    ///   11 page forward          (Cmd-])
    ///   12 reserved
    ///   13 smart zoom            (Cmd-= / Cmd-0 toggle)
    ///   14 previous app          (Cmd-Shift-Tab, reverse of Alt-Tab / app switcher)
    ///   15 next app              (Cmd-Tab, the macOS Alt-Tab app switcher)
    func gesture(_ code: Float, value: Float = 0, phase: UInt8 = 0) {
        guard enabled else { return }
        switch Int(code.rounded()) {
        case 1:
            missionControl()
        case 2:
            appExpose()
        case 3:
            switchSpace(.previous)
        case 4:
            switchSpace(.next)
        case 5:
            toggleShowDesktop()
        case 6:
            openApps()
        case 7:
            postKey(2, flags: [.maskControl, .maskCommand])
        case 8:
            magnify(delta: Double(value), phase: phase)
        case 9:
            rotate(delta: Double(value), phase: phase)
        case 10:
            postKey(33, flags: .maskCommand) // Cmd-[
        case 11:
            postKey(30, flags: .maskCommand) // Cmd-]
        case 13:
            smartZoom()
        case 14:
            postKey(48, flags: [.maskCommand, .maskShift]) // Cmd-Shift-Tab
        case 15:
            postKey(48, flags: .maskCommand) // Cmd-Tab
        default:
            break
        }
    }

    // MARK: - Pinch zoom (native magnify gesture events)

    /// Posts the same kCGSEventGesture / kIOHIDEventTypeZoom event stream a trackpad
    /// produces while pinching, so Safari, Preview, Maps, Photos etc. zoom natively.
    /// Verified on macOS 27.0 with Safari. `delta` is the log scale change
    /// (positive = fingers spreading = zoom in).
    private func magnify(delta: Double, phase: UInt8) {
        zoomActive = phase != 3
        let field55 = CGEventField(rawValue: 55)!   // kCGSEventType
        let field110 = CGEventField(rawValue: 110)! // kCGEventGestureHIDType
        let field113 = CGEventField(rawValue: 113)! // zoom amount
        let field132 = CGEventField(rawValue: 132)! // phase
        let eventPhase: Int64
        switch phase {
        case 1: eventPhase = 1 // began
        case 3: eventPhase = 4 // ended
        default: eventPhase = 2 // changed
        }
        guard let event = CGEvent(source: nil) else { return }
        event.type = CGEventType(rawValue: 29)!
        event.setIntegerValueField(field55, value: 29)
        event.setIntegerValueField(field110, value: 8) // kIOHIDEventTypeZoom
        event.setDoubleValueField(field113, value: delta)
        event.setIntegerValueField(field132, value: eventPhase)
        event.post(tap: .cghidEventTap)
    }

    // MARK: - Rotate (step based)

    /// Native rotate gesture events could not be synthesized reliably, so rotation
    /// accumulates the finger angle and posts the host app's rotate shortcut once
    /// per ~28 degrees: Preview uses Cmd-R / Cmd-L, Photos uses Cmd-R / Opt-Cmd-R.
    private func rotate(delta: Double, phase: UInt8) {
        rotateActive = phase != 3
        if phase == 1 { rotateAccum = 0 }
        if phase == 3 {
            rotateAccum = 0
            return
        }
        rotateAccum += delta
        let step = 0.5 // radians
        while rotateAccum >= step {
            rotateAccum -= step
            rotateStep(clockwise: true)
        }
        while rotateAccum <= -step {
            rotateAccum += step
            rotateStep(clockwise: false)
        }
    }

    private func rotateStep(clockwise: Bool) {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if front == "com.apple.Photos" {
            postKey(15, flags: clockwise ? .maskCommand : [.maskCommand, .maskAlternate])
        } else {
            postKey(clockwise ? 15 : 37, flags: .maskCommand) // Cmd-R / Cmd-L
        }
    }

    // MARK: - Smart zoom

    /// No native smart-magnify event is reachable from a synthetic CGEvent, so this
    /// approximates the double-tap-two-fingers toggle: zoom in three steps, then reset.
    private func smartZoom() {
        if smartZoomed {
            postKey(29, flags: .maskCommand) // Cmd-0
        } else {
            // Stagger the three zoom steps without blocking the input queue.
            for step in 0..<3 {
                workQueue.asyncAfter(deadline: .now() + Double(step) * 0.03) { [weak self] in
                    self?.postKey(24, flags: .maskCommand) // Cmd-=
                }
            }
        }
        smartZoomed.toggle()
    }

    // MARK: - Mission Control / App Exposé / Spaces

    private func missionControl() {
        if let notify = EventSynthesizer.coreDockSendNotification {
            notify("com.apple.expose.awake" as CFString, nil)
        } else {
            postKey(126, flags: .maskControl)
        }
    }

    private func appExpose() {
        if let notify = EventSynthesizer.coreDockSendNotification {
            notify("com.apple.expose.front.awake" as CFString, nil)
        } else {
            postKey(125, flags: .maskControl)
        }
    }

    private func switchSpace(_ direction: DockSwipe.Direction) {
        var target = direction
        if reverseSpaceDirection {
            target = (direction == .next) ? .previous : .next
        }
        if !DockSwipe.post(target, on: workQueue) {
            postKey(target == .next ? 124 : 123, flags: .maskControl)
        }
    }

    private func openApps() {
        if let notify = EventSynthesizer.coreDockSendNotification {
            notify("com.apple.launchpad.toggle" as CFString, nil)
        } else {
            postKey(118, flags: [])
        }
    }

    private func toggleShowDesktop() {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26,
           let notify = EventSynthesizer.coreDockSendNotification {
            notify("com.apple.showdesktop.awake" as CFString, nil)
            return
        }
        // macOS 26+ no longer reacts to the showdesktop Dock notification, so hide
        // every other regular app instead and toggle them back on the next spread.
        if !hiddenForShowDesktop.isEmpty {
            for app in hiddenForShowDesktop where !app.isTerminated {
                _ = app.unhide()
            }
            hiddenForShowDesktop.removeAll()
            return
        }
        let candidates = NSWorkspace.shared.runningApplications.filter { app in
            app.activationPolicy == .regular
                && app.bundleIdentifier != "com.apple.finder"
                && !app.isHidden
                && !app.isTerminated
        }
        for app in candidates {
            // hide()/unhide() report false on some macOS versions even though the
            // request is queued, so track the candidates ourselves.
            _ = app.hide()
            hiddenForShowDesktop.append(app)
        }
    }

    private func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        if let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) {
            down.flags = flags
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
            up.flags = flags
            up.post(tap: .cghidEventTap)
        }
    }

    /// Called after a packet gap: releases held buttons and closes unfinished
    /// zoom / rotate streams, without cutting short a running momentum scroll.
    func releaseStuckInput() {
        if leftDown { button(0, down: false) }
        if rightDown { button(1, down: false) }
        rotateAccum = 0
        if zoomActive {
            zoomActive = false
            magnify(delta: 0, phase: 3)
        }
        rotateActive = false
    }

    /// Releases everything that could stay stuck if the phone stops sending mid-gesture.
    func reset() {
        if leftDown { button(0, down: false) }
        if rightDown { button(1, down: false) }
        stopMomentum()
        rotateAccum = 0
        if zoomActive {
            zoomActive = false
            magnify(delta: 0, phase: 3)
        }
        rotateActive = false
    }
}
