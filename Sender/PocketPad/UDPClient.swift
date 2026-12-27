import Foundation
import Network

/// Sends touch packets to the Mac over UDP, pairs with the Mac using a 6-digit code,
/// mirrors the Mac's settings, measures RTT with ping/pong and reconnects automatically.
final class UDPClient {
    enum State: Equatable {
        case idle
        case connecting
        /// Waiting for the user to enter / confirm the pairing code. Optional text is the last error or hint.
        case pairing(String?)
        case ready
        case failed(String)
    }

    var onState: ((State) -> Void)?
    var onRTT: ((Double) -> Void)?
    /// Receiver -> sender config mirror: (key, on). 1 natural scroll, 2 momentum.
    var onConfig: ((Int, Bool) -> Void)?

    private let queue = DispatchQueue(label: "pocketpad.udp", qos: .userInteractive)
    private let port: UInt16
    private var connection: NWConnection?
    private var pingTimer: DispatchSourceTimer?
    private var authTimer: DispatchSourceTimer?
    private var reconnectWork: DispatchWorkItem?
    private var dataSeq: UInt32 = 0
    private var buttonsMask: UInt8 = 0

    private enum Target {
        case host(String)
        case endpoint(NWEndpoint)
    }

    private var target: Target?
    private var userDisconnected = false
    private var hasEverConnected = false
    private var ready = false
    private var pendingCode: Int?
    private var lastPongMicros: UInt64 = 0
    private var lastRTTUpdate: Double = 0

    private static let savedCodeKey = "pairCode"
    private static let pingInterval: TimeInterval = 1.0
    private static let pongTimeoutMicros: UInt64 = 3_500_000
    private static let authRetryInterval: TimeInterval = 0.8
    private static let authAttempts = 3

    init(port: UInt16) {
        self.port = port
    }

    // MARK: - Connection

    func connect(host: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.target = .host(host)
            self.beginConnect()
        }
    }

    func connect(endpoint: NWEndpoint) {
        queue.async { [weak self] in
            guard let self else { return }
            self.target = .endpoint(endpoint)
            self.beginConnect()
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            self.userDisconnected = true
            self.target = nil
            self.teardownConnection()
            self.ready = false
            self.onState?(.idle)
        }
    }

    /// Called on the main thread when the user enters the 6-digit pairing code.
    func submitPairingCode(_ code: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.connection != nil else {
                self.beginConnect()
                return
            }
            self.pendingCode = code
            self.beginAuth(code: code, message: nil, auto: false)
        }
    }

    /// Retries the current pairing / connection after a failure hint.
    func retryPairing() {
        queue.async { [weak self] in
            guard let self else { return }
            if self.connection == nil {
                self.beginConnect()
                return
            }
            let code = self.pendingCode ?? self.savedCode
            if let code {
                self.pendingCode = code
                self.beginAuth(code: code, message: nil, auto: false)
            } else {
                self.onState?(.pairing(nil))
            }
        }
    }

    private var savedCode: Int? {
        get {
            if let value = UserDefaults.standard.object(forKey: Self.savedCodeKey) as? Int, value > 0 { return value }
            return nil
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: Self.savedCodeKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.savedCodeKey)
            }
        }
    }

    private func beginConnect() {
        userDisconnected = false
        reconnectWork?.cancel()
        reconnectWork = nil
        teardownConnection()
        guard let target else { return }
        onState?(.connecting)

        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true
        let newConnection: NWConnection
        switch target {
        case .host(let host):
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
            newConnection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
        case .endpoint(let endpoint):
            newConnection = NWConnection(to: endpoint, using: parameters)
        }
        connection = newConnection
        ready = false
        pendingCode = nil

        newConnection.stateUpdateHandler = { [weak self, weak newConnection] state in
            guard let self, let newConnection, self.connection === newConnection else { return }
            switch state {
            case .ready:
                self.handleReady(on: newConnection)
            case .failed(let error):
                self.handleConnectionDown(message: error.localizedDescription)
            case .waiting(let error):
                self.handleConnectionDown(message: error.localizedDescription)
            default:
                break
            }
        }
        newConnection.start(queue: queue)
    }

    private func teardownConnection() {
        pingTimer?.cancel()
        pingTimer = nil
        authTimer?.cancel()
        authTimer = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
    }

    private func handleReady(on connection: NWConnection) {
        hasEverConnected = true
        receiveLoop(on: connection)
        startPingTimer()
        // Try a remembered pairing code silently; otherwise ask the user for the code.
        if let code = savedCode {
            pendingCode = code
            beginAuth(code: code, message: nil, auto: true)
        } else {
            onState?(.pairing(nil))
        }
    }

    private func handleConnectionDown(message: String) {
        guard !userDisconnected, target != nil else {
            teardownConnection()
            onState?(.failed(message))
            return
        }
        if hasEverConnected {
            // Mac restarted / Wi-Fi blip: reconnect silently and re-authenticate with the saved code.
            teardownConnection()
            ready = false
            onState?(.connecting)
            scheduleReconnect()
        } else {
            teardownConnection()
            onState?(.failed(message))
        }
    }

    private func scheduleReconnect() {
        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.userDisconnected, self.target != nil else { return }
            self.beginConnect()
        }
        reconnectWork = work
        queue.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    // MARK: - Pairing

    private func beginAuth(code: Int, message: String?, auto: Bool) {
        authTimer?.cancel()
        authTimer = nil
        // A remembered code authenticates silently (keep showing "连接中…");
        // manual submissions and errors show the pairing card.
        if !auto || message != nil {
            onState?(.pairing(message))
        }

        var attemptsLeft = Self.authAttempts
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: Self.authRetryInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard let connection = self.connection, self.ready == false else {
                self.authTimer?.cancel()
                self.authTimer = nil
                return
            }
            if attemptsLeft <= 0 {
                self.authTimer?.cancel()
                self.authTimer = nil
                self.ready = false
                self.onState?(.pairing("Mac 未响应，请确认 Mac 端已运行且在同一 Wi‑Fi，然后重试"))
                return
            }
            attemptsLeft -= 1
            var packet = Packet(type: .auth)
            self.dataSeq &+= 1
            packet.seq = self.dataSeq
            packet.a = Float(code)
            connection.send(content: packet.encoded(), completion: .idempotent)
        }
        authTimer = timer
        timer.resume()
    }

    // MARK: - Receiving

    private func receiveLoop(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, _, error in
            guard let self, let connection, self.connection === connection else { return }
            if let data = data, let packet = Packet(data: data) {
                self.handleReceived(packet)
            }
            if error == nil {
                self.receiveLoop(on: connection)
            }
        }
    }

    private func handleReceived(_ packet: Packet) {
        switch packet.type {
        case .pong:
            let now = DispatchTime.now().uptimeNanoseconds / 1000
            lastPongMicros = now
            let rtt = Double(now &- packet.t0) / 1000.0
            // Throttle UI updates to at most every 2 s so ContentView is not redrawn every ping.
            let nowSeconds = Double(now) / 1_000_000
            if lastRTTUpdate == 0 || nowSeconds - lastRTTUpdate >= 2.0 || rtt > 50 {
                lastRTTUpdate = nowSeconds
                onRTT?(rtt)
            }
        case .authAck:
            if packet.a >= 0.5 {
                authTimer?.cancel()
                authTimer = nil
                if let code = pendingCode { savedCode = code }
                ready = true
                lastPongMicros = DispatchTime.now().uptimeNanoseconds / 1000
                onState?(.ready)
            } else {
                authTimer?.cancel()
                authTimer = nil
                savedCode = nil
                pendingCode = nil
                ready = false
                onState?(.pairing("配对码不正确，请输入 Mac 端「口袋触控板」面板里显示的 6 位配对码"))
            }
        case .state:
            onConfig?(Int(packet.a.rounded()), packet.b != 0)
        default:
            break
        }
    }

    // MARK: - Ping / health

    private func startPingTimer() {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.3, repeating: Self.pingInterval, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self, let connection = self.connection else { return }
            let now = DispatchTime.now().uptimeNanoseconds / 1000
            if self.ready, now &- self.lastPongMicros > Self.pongTimeoutMicros {
                // Mac went away (quit / sleep / Wi-Fi change): reconnect automatically.
                self.teardownConnection()
                self.ready = false
                self.onState?(.connecting)
                self.scheduleReconnect()
                return
            }
            var packet = Packet(type: .ping)
            packet.t0 = now
            connection.send(content: packet.encoded(), completion: .idempotent)
        }
        pingTimer = timer
        timer.resume()
    }

    // MARK: - Sending (all state stays confined to `queue`, so sends hop onto it)

    private func nextSeqLocked() -> UInt32 {
        dataSeq &+= 1
        return dataSeq
    }

    private func sendLocked(_ packet: Packet) {
        connection?.send(content: packet.encoded(), completion: .idempotent)
    }

    func sendPointer(dx: Float, dy: Float) {
        queue.async { [weak self] in
            guard let self else { return }
            var packet = Packet(type: .pointer)
            packet.seq = self.nextSeqLocked()
            packet.fingers = 1
            packet.buttons = self.buttonsMask
            packet.a = dx
            packet.b = dy
            self.sendLocked(packet)
        }
    }

    func sendButton(button: Int, down: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            let bit: UInt8 = button == 1 ? Packet.buttonRight : Packet.buttonLeft
            if down {
                self.buttonsMask |= bit
            } else {
                self.buttonsMask &= ~bit
            }
            var packet = Packet(type: .button)
            packet.seq = self.nextSeqLocked()
            packet.buttons = self.buttonsMask
            packet.a = Float(button)
            packet.b = down ? 1 : 0
            self.sendLocked(packet)
        }
    }

    func sendClick(button: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            let bit: UInt8 = button == 1 ? Packet.buttonRight : Packet.buttonLeft
            var down = Packet(type: .button)
            down.seq = self.nextSeqLocked()
            self.buttonsMask |= bit
            down.buttons = self.buttonsMask
            down.a = Float(button)
            down.b = 1
            self.sendLocked(down)

            var up = Packet(type: .button)
            up.seq = self.nextSeqLocked()
            self.buttonsMask &= ~bit
            up.buttons = self.buttonsMask
            up.a = Float(button)
            up.b = 0
            self.sendLocked(up)
        }
    }

    func sendScroll(dx: Float, dy: Float, phase: UInt8) {
        queue.async { [weak self] in
            guard let self else { return }
            var packet = Packet(type: .scroll)
            packet.seq = self.nextSeqLocked()
            packet.fingers = 2
            packet.a = dx
            packet.b = dy
            packet.c = Float(phase)
            self.sendLocked(packet)
        }
    }

    /// code: 1 Mission Control, 2 App Exposé, 3 previous space, 4 next space,
    /// 5 Show Desktop, 6 Launchpad / Apps, 7 Look Up, 8 pinch zoom (value = log scale
    /// delta), 9 rotate (value = radians delta), 10 page back, 11 page forward,
    /// 12 Notification Center, 13 smart zoom, 14 previous app, 15 next app.
    /// phase: 1 began, 2 changed, 3 ended.
    func sendGesture(_ code: Int, fingers: Int, value: Float = 0, phase: UInt8 = 0) {
        queue.async { [weak self] in
            guard let self else { return }
            var packet = Packet(type: .gesture)
            packet.seq = self.nextSeqLocked()
            packet.fingers = UInt8(max(0, min(255, fingers)))
            packet.a = Float(code)
            packet.b = value
            packet.c = Float(phase)
            self.sendLocked(packet)
        }
    }

    /// Receiver-side setting: key 1 natural scroll, 2 momentum.
    func sendConfig(key: Int, value: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            var packet = Packet(type: .config)
            packet.seq = self.nextSeqLocked()
            packet.a = Float(key)
            packet.b = value ? 1 : 0
            self.sendLocked(packet)
        }
    }
}
