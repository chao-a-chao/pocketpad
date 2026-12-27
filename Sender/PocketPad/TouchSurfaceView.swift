import UIKit

/// Full-screen touch surface that turns raw touches into semantic packets, mirroring
/// the gestures of a MacBook trackpad. Behaviour is driven by `TrackpadSettings`.
///
///   one finger swipe / tap / hold-drag   -> pointer move / left click / press and drag
///   one finger tap in bottom-right       -> right click (when 辅助点按 = 右下角点按)
///   two finger scroll                    -> scroll (centroid delta)
///   two finger pinch / spread            -> zoom (code 8, continuous)
///   two finger rotate                    -> rotate (code 9, continuous)
///   two finger horizontal flick          -> page back / forward (codes 10 / 11)
///   two finger tap                       -> right click (when 辅助点按 = 双指轻点)
///   two finger double tap                -> smart zoom (code 13)
///   three / four finger swipe            -> Mission Control / App Exposé (1-2) / switch space (3-4)
///   three / four finger horizontal swipe -> switch app, like Alt-Tab (14-15) when 切换应用 is set to that finger count
///   four finger pinch / spread           -> Launchpad (6) / Show Desktop (5)
///   three finger tap                     -> Look Up (7)
///
/// When scrolling and one finger lifts, the remaining finger seamlessly continues
/// as the pointer without producing a click.
final class TouchSurfaceView: UIView {
    var client: UDPClient?
    var haptics: Haptics?
    var settings: TrackpadSettings?

    private struct TouchState {
        var location: CGPoint
    }

    private enum Mode {
        case idle
        case pointer
        case drag
        case two
        case multi
    }

    // Thresholds
    private static let tapSlop: CGFloat = 12
    private static let holdDelay: TimeInterval = 0.32
    private static let tapTimeout: TimeInterval = 0.35
    private static let swipeThreshold: CGFloat = 44
    private static let pinchThreshold: CGFloat = 0.72
    private static let spreadThreshold: CGFloat = 1.32
    private static let pageSwipeDistance: CGFloat = 64
    private static let pageSwipeTime: TimeInterval = 0.5
    private static let twoFingerTapSlop: CGFloat = 16
    private static let doubleTapInterval: TimeInterval = 0.45
    private static let rightClickDelay: TimeInterval = 0.26
    // Two-finger discrimination: zoom / rotate only lock in after a deliberate amount
    // of change, and never once the gesture is clearly a scroll. Without this, tiny
    // finger-distance jitter during a normal two-finger scroll produced magnify events
    // that Chrome turned into page zoom.
    private static let zoomEnterThreshold: Double = 0.16   // |ln(distance / startDistance)|
    private static let rotateEnterThreshold: Double = 0.25 // radians
    private static let rotateMaxMove: CGFloat = 40         // centroid travel allowed for rotate

    private enum TwoLock {
        case none
        case zoom
        case rotate
    }

    private var active: [ObjectIdentifier: TouchState] = [:]
    private var mode: Mode = .idle

    // One finger
    private var pointerLast: CGPoint = .zero
    private var pointerStartPoint: CGPoint = .zero
    private var pointerTotal: CGFloat = 0
    private var pointerStart: TimeInterval = 0
    private var holdWork: DispatchWorkItem?
    private var dragKeepaliveTimer: Timer?
    private var backgroundObserver: NSObjectProtocol?

    // Two fingers
    private var twoStart: CGPoint = .zero
    private var twoStartTime: TimeInterval = 0
    private var twoLast: CGPoint = .zero
    private var twoMoved: CGFloat = 0
    private var twoLastDistance: CGFloat = 0
    private var twoLastAngle: CGFloat = 0
    private var twoStartDistance: CGFloat = 0
    private var twoScaleAccum: Double = 0
    private var twoAngleAccum: Double = 0
    private var twoLock: TwoLock = .none
    private var twoZoomStarted = false
    private var twoRotateStarted = false
    private var twoScrollStarted = false
    private var twoFired = false
    private var twoTransformed = false
    private var twoTapWork: DispatchWorkItem?
    private var lastTwoFingerTapTime: TimeInterval = -10
    private var lastTwoFingerTapPoint: CGPoint = .zero

    // Three / four fingers
    private var multiStart: CGPoint = .zero
    private var multiStartSpread: CGFloat = 0
    private var multiStartTime: TimeInterval = 0
    private var multiMaxCount = 0
    private var multiDrift: CGFloat = 0
    private var multiFired = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        // Leaving the app mid-gesture (lock screen, Control Center, app switch) must
        // not leave a button held or a gesture stream open on the Mac.
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.interruptGesture()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let observer = backgroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        dragKeepaliveTimer?.invalidate()
    }

    // MARK: - Geometry helpers

    private func eventTime(_ touches: Set<UITouch>) -> TimeInterval {
        touches.first?.timestamp ?? ProcessInfo.processInfo.systemUptime
    }

    private func centroid() -> CGPoint {
        guard !active.isEmpty else { return .zero }
        var x: CGFloat = 0
        var y: CGFloat = 0
        for state in active.values {
            x += state.location.x
            y += state.location.y
        }
        let count = CGFloat(active.count)
        return CGPoint(x: x / count, y: y / count)
    }

    /// Mean distance of all active fingers from their centroid, used to detect
    /// multi-finger pinch (value shrinks) and spread (value grows).
    private func spread() -> CGFloat {
        guard active.count >= 2 else { return 0 }
        let center = centroid()
        var total: CGFloat = 0
        for state in active.values {
            let dx = state.location.x - center.x
            let dy = state.location.y - center.y
            total += (dx * dx + dy * dy).squareRoot()
        }
        return total / CGFloat(active.count)
    }

    /// Distance and angle between the two active fingers (valid when active.count == 2).
    private func twoFingerGeometry() -> (distance: CGFloat, angle: CGFloat)? {
        guard active.count == 2 else { return nil }
        // Sort by identity so the angle sign stays stable across events.
        let points = active.sorted { $0.key.hashValue < $1.key.hashValue }.map { $0.value.location }
        let dx = points[1].x - points[0].x
        let dy = points[1].y - points[0].y
        return ((dx * dx + dy * dy).squareRoot(), atan2(dy, dx))
    }

    private func cancelHold() {
        holdWork?.cancel()
        holdWork = nil
    }

    private func scheduleHold() {
        cancelHold()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            guard self.mode == .pointer, self.active.count == 1, self.pointerTotal < Self.tapSlop else { return }
            self.mode = .drag
            self.client?.sendButton(button: 0, down: true)
            self.haptics?.playClick(intensity: 1.0)
            self.startDragKeepalive()
        }
        holdWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDelay, execute: work)
    }

    /// While a drag is held still the finger does not emit touchesMoved, so send a
    /// tiny keepalive pointer packet that carries the held-button mask; this keeps
    /// the Mac receiver's stuck-input timeout from releasing the drag.
    private func startDragKeepalive() {
        stopDragKeepalive()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self, self.mode == .drag, !self.active.isEmpty else { return }
            self.client?.sendPointer(dx: 0, dy: 0)
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        dragKeepaliveTimer = timer
    }

    private func stopDragKeepalive() {
        dragKeepaliveTimer?.invalidate()
        dragKeepaliveTimer = nil
    }

    /// Ends any in-flight gesture and releases buttons without waiting for touchesEnded.
    private func interruptGesture() {
        cancelHold()
        twoTapWork?.cancel()
        twoTapWork = nil
        stopDragKeepalive()
        switch mode {
        case .drag:
            client?.sendButton(button: 0, down: false)
        case .two:
            endTwoStreams()
        default:
            break
        }
        active.removeAll()
        mode = .idle
    }

    // MARK: - Two finger lifecycle

    private func beginTwo(at time: TimeInterval) {
        mode = .two
        twoStart = centroid()
        twoLast = twoStart
        twoStartTime = time
        twoMoved = 0
        if let geometry = twoFingerGeometry() {
            twoLastDistance = geometry.distance
            twoLastAngle = geometry.angle
            twoStartDistance = geometry.distance
        } else {
            twoLastDistance = 0
            twoLastAngle = 0
            twoStartDistance = 0
        }
        twoScaleAccum = 0
        twoAngleAccum = 0
        twoLock = .none
        twoZoomStarted = false
        twoRotateStarted = false
        twoFired = false
        twoTransformed = false
        twoScrollStarted = true
        client?.sendScroll(dx: 0, dy: 0, phase: 1)
    }

    /// Ends any continuous zoom / rotate / scroll stream started by the two-finger mode.
    private func endTwoStreams() {
        if twoZoomStarted {
            client?.sendGesture(8, fingers: 2, value: 0, phase: 3)
            twoZoomStarted = false
        }
        if twoRotateStarted {
            client?.sendGesture(9, fingers: 2, value: 0, phase: 3)
            twoRotateStarted = false
        }
        if twoScrollStarted && !twoFired {
            client?.sendScroll(dx: 0, dy: 0, phase: 3)
        }
        twoScrollStarted = false
    }

    private func fireTwo(_ code: Int) {
        client?.sendGesture(code, fingers: 2)
        haptics?.playClick(intensity: 0.5)
        twoFired = true
        if twoScrollStarted {
            client?.sendScroll(dx: 0, dy: 0, phase: 3)
            twoScrollStarted = false
        }
    }

    private func handleTwoMove(at time: TimeInterval) {
        guard active.count == 2, let geometry = twoFingerGeometry() else { return }
        let center = centroid()
        let dx = center.x - twoLast.x
        let dy = center.y - twoLast.y
        twoLast = center
        twoMoved += (dx * dx + dy * dy).squareRoot()

        let totalX = center.x - twoStart.x
        let totalY = center.y - twoStart.y

        // 1. Two-finger horizontal flick -> page back / forward.
        if !twoFired, !twoTransformed, settings?.pageSwipeEnabled ?? true,
           abs(totalX) >= Self.pageSwipeDistance, abs(totalX) > abs(totalY) * 2.0,
           time - twoStartTime <= Self.pageSwipeTime {
            fireTwo(totalX > 0 ? 10 : 11)
            return
        }
        if twoFired { return }

        // 2. Decide once per gesture whether this is zoom, rotate or plain scroll.
        //    Zoom / rotate must accumulate a deliberate change first; a normal
        //    two-finger scroll only jitters the finger distance a few percent, which
        //    must never produce magnify events (Chrome zooms the page on any of them).
        let ratio = (twoLastDistance > 20 && geometry.distance > 20) ? geometry.distance / twoLastDistance : 1
        let zoomStep = ratio > 0 ? log(Double(ratio)) : 0
        var angleStep = Double(geometry.angle - twoLastAngle)
        while angleStep > .pi { angleStep -= 2 * .pi }
        while angleStep < -.pi { angleStep += 2 * .pi }
        twoLastDistance = geometry.distance
        twoLastAngle = geometry.angle

        var justLocked = false
        if twoLock == .none {
            twoScaleAccum += zoomStep
            twoAngleAccum += angleStep

            let zoomWanted = settings?.zoomEnabled ?? true
            let rotateWanted = settings?.rotateEnabled ?? true
            let spreadPixels = abs(twoScaleAccum) * Double(twoStartDistance)
            let arcPixels = abs(twoAngleAccum) * Double(twoStartDistance)

            if zoomWanted, abs(twoScaleAccum) >= Self.zoomEnterThreshold, spreadPixels >= 16,
               spreadPixels > Double(twoMoved) * 1.2 {
                // Relative finger spread dominates centroid travel, so an asymmetric
                // scroll (one finger leading) cannot pass as a pinch.
                twoLock = .zoom
                twoZoomStarted = true
                twoTransformed = true
                justLocked = true
                client?.sendGesture(8, fingers: 2, value: Float(twoScaleAccum), phase: 1)
                haptics?.playClick(intensity: 0.3)
            } else if rotateWanted, abs(twoAngleAccum) >= Self.rotateEnterThreshold, arcPixels >= 24,
                      twoMoved <= Self.rotateMaxMove {
                twoLock = .rotate
                twoRotateStarted = true
                twoTransformed = true
                justLocked = true
                client?.sendGesture(9, fingers: 2, value: Float(twoAngleAccum), phase: 1)
                haptics?.playClick(intensity: 0.3)
            }
        }

        // 3. Continue the locked continuous gesture, or scroll.
        if twoLock == .zoom {
            if !justLocked, zoomStep != 0 {
                client?.sendGesture(8, fingers: 2, value: Float(zoomStep), phase: 2)
            }
            return
        }
        if twoLock == .rotate {
            if !justLocked, abs(angleStep) > 0.0005 {
                client?.sendGesture(9, fingers: 2, value: Float(angleStep), phase: 2)
            }
            return
        }

        // 4. Scroll.
        if dx != 0 || dy != 0 {
            client?.sendScroll(dx: Float(dx), dy: Float(dy), phase: 2)
        }
    }

    private func handleTwoEnd(at time: TimeInterval) {
        let wasFired = twoFired
        let wasTransformed = twoTransformed
        let moved = twoMoved
        let start = twoStart
        let duration = time - twoStartTime
        endTwoStreams()
        mode = .idle
        guard !wasFired, !wasTransformed, moved < Self.twoFingerTapSlop * 1.5, duration < Self.tapTimeout else { return }
        handleTwoFingerTap(at: start, time: time)
    }

    private func handleTwoFingerTap(at point: CGPoint, time: TimeInterval) {
        let smart = settings?.smartZoomEnabled ?? false
        let secondary = settings?.secondaryClick ?? .twoFinger

        // Second two-finger tap in quick succession -> smart zoom, cancelling the
        // right click that the first tap scheduled.
        if smart, time - lastTwoFingerTapTime < Self.doubleTapInterval,
           hypot(point.x - lastTwoFingerTapPoint.x, point.y - lastTwoFingerTapPoint.y) < 80 {
            twoTapWork?.cancel()
            twoTapWork = nil
            lastTwoFingerTapTime = -10
            client?.sendGesture(13, fingers: 2)
            haptics?.playClick(intensity: 0.8)
            return
        }

        lastTwoFingerTapTime = time
        lastTwoFingerTapPoint = point

        guard secondary == .twoFinger else { return }
        if smart {
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.client?.sendClick(button: 1)
                self.haptics?.playClick(intensity: 0.6)
            }
            twoTapWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.rightClickDelay, execute: work)
        } else {
            client?.sendClick(button: 1)
            haptics?.playClick(intensity: 0.6)
        }
    }

    // MARK: - Multi finger lifecycle

    private func beginMulti(at time: TimeInterval) {
        mode = .multi
        multiFired = false
        multiStart = centroid()
        multiStartSpread = spread()
        multiStartTime = time
        multiMaxCount = active.count
        multiDrift = 0
    }

    private func rebaseMulti(at time: TimeInterval) {
        multiStart = centroid()
        multiStartSpread = spread()
        multiStartTime = time
        multiMaxCount = max(multiMaxCount, active.count)
        multiDrift = 0
    }

    private func fireMulti(_ code: Int) {
        client?.sendGesture(code, fingers: active.count)
        haptics?.playClick(intensity: 0.5)
        multiFired = true
    }

    private func handleMultiMove() {
        guard !multiFired else { return }
        let center = centroid()
        let dx = center.x - multiStart.x
        let dy = center.y - multiStart.y
        let distance = (dx * dx + dy * dy).squareRoot()
        multiDrift = max(multiDrift, distance)

        if distance >= Self.swipeThreshold {
            let count = multiMaxCount
            let s = settings
            var code: Int?
            if abs(dx) > abs(dy) {
                if s?.appSwipeFingers == count {
                    // Swipe left -> next app, swipe right -> previous app (Cmd-Tab / Cmd-Shift-Tab).
                    code = dx < 0 ? 15 : 14
                } else if s?.spaceSwipeFingers == count {
                    code = dx < 0 ? 3 : 4
                }
            } else if dy < 0 {
                if s?.missionControlFingers == count { code = 1 }
            } else {
                if s?.appExposeFingers == count { code = 2 }
            }
            if let code = code {
                fireMulti(code)
            } else {
                multiFired = true
            }
            return
        }

        if multiMaxCount >= 4, multiStartSpread > 0 {
            let ratio = spread() / multiStartSpread
            if ratio <= Self.pinchThreshold, settings?.launchpadEnabled ?? true {
                fireMulti(6) // Launchpad / Apps
            } else if ratio >= Self.spreadThreshold, settings?.showDesktopEnabled ?? true {
                fireMulti(5) // Show Desktop
            }
        }
    }

    private func handleMultiEnd(at time: TimeInterval) {
        mode = .idle
        guard !multiFired, multiMaxCount == 3, multiDrift < Self.tapSlop, time - multiStartTime < Self.tapTimeout else { return }
        guard settings?.lookUpEnabled ?? true else { return }
        client?.sendGesture(7, fingers: 3)
        haptics?.playClick(intensity: 0.6)
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let time = eventTime(touches)
        for touch in touches {
            active[ObjectIdentifier(touch)] = TouchState(location: touch.location(in: self))
        }

        switch mode {
        case .idle:
            if active.count == 1, let first = active.values.first {
                mode = .pointer
                pointerLast = first.location
                pointerStartPoint = first.location
                pointerTotal = 0
                pointerStart = time
                scheduleHold()
            } else if active.count == 2 {
                beginTwo(at: time)
            } else if active.count >= 3 {
                beginMulti(at: time)
            }
        case .pointer:
            if active.count == 2 {
                cancelHold()
                beginTwo(at: time)
            } else if active.count >= 3 {
                cancelHold()
                beginMulti(at: time)
            }
        case .drag:
            if active.count >= 3 {
                stopDragKeepalive()
                client?.sendButton(button: 0, down: false)
                beginMulti(at: time)
            } else if active.count == 2 {
                stopDragKeepalive()
                client?.sendButton(button: 0, down: false)
                beginTwo(at: time)
            }
        case .two:
            // A third finger joined: close zoom / rotate / scroll and treat as multi.
            endTwoStreams()
            beginMulti(at: time)
        case .multi:
            // A finger joined mid-gesture: rebase so the centroid / spread jump is not read as movement.
            rebaseMulti(at: time)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let time = eventTime(touches)
        for touch in touches {
            let id = ObjectIdentifier(touch)
            active[id]?.location = touch.location(in: self)
        }

        switch mode {
        case .pointer, .drag:
            guard active.count == 1, let current = active.values.first?.location else { return }
            let dx = current.x - pointerLast.x
            let dy = current.y - pointerLast.y
            pointerLast = current
            pointerTotal += (dx * dx + dy * dy).squareRoot()
            if mode == .pointer, pointerTotal > Self.tapSlop {
                cancelHold()
            }
            if dx != 0 || dy != 0 {
                let speed = CGFloat(settings?.pointerSpeed ?? 1.0)
                client?.sendPointer(dx: Float(dx * speed), dy: Float(dy * speed))
            }
        case .two:
            handleTwoMove(at: time)
        case .multi:
            handleMultiMove()
        case .idle:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let time = eventTime(touches)
        for touch in touches {
            active.removeValue(forKey: ObjectIdentifier(touch))
        }

        switch mode {
        case .pointer:
            guard active.isEmpty else { return }
            cancelHold()
            let duration = time - pointerStart
            if pointerTotal < Self.tapSlop, duration < Self.tapTimeout {
                let secondary = settings?.secondaryClick ?? .twoFinger
                let inCorner = pointerStartPoint.x > bounds.width * 0.8 && pointerStartPoint.y > bounds.height * 0.8
                if secondary == .bottomRight, inCorner {
                    client?.sendClick(button: 1)
                    haptics?.playClick(intensity: 0.8)
                } else if settings?.tapToClick ?? true {
                    client?.sendClick(button: 0)
                    haptics?.playClick(intensity: 0.8)
                }
            }
            mode = .idle
        case .drag:
            guard active.isEmpty else { return }
            stopDragKeepalive()
            client?.sendButton(button: 0, down: false)
            mode = .idle
        case .two:
            if active.isEmpty {
                handleTwoEnd(at: time)
            } else if active.count == 1, let remaining = active.values.first {
                endTwoStreams()
                mode = .pointer
                pointerLast = remaining.location
                pointerStartPoint = remaining.location
                pointerTotal = Self.tapSlop + 1
                pointerStart = time
                cancelHold()
            }
        case .multi:
            if active.isEmpty {
                handleMultiEnd(at: time)
            } else if active.count == 1, let remaining = active.values.first {
                mode = .pointer
                pointerLast = remaining.location
                pointerStartPoint = remaining.location
                pointerTotal = Self.tapSlop + 1
                pointerStart = time
                cancelHold()
            } else {
                // Fingers lifted unevenly: rebase and stop treating the leftover as a gesture.
                rebaseMulti(at: time)
                if active.count == 2 {
                    multiFired = true
                }
            }
        case .idle:
            break
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        interruptGesture()
    }
}
