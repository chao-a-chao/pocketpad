import Foundation
import Network

/// Sends touch packets to the Mac over UDP and measures round-trip time with ping/pong.
final class UDPClient {
    enum State: Equatable {
        case idle
        case connecting
        case ready
        case failed(String)
    }

    var onState: ((State) -> Void)?
    var onRTT: ((Double) -> Void)?

    private let queue = DispatchQueue(label: "pocketpad.udp")
    private let port: UInt16
    private var connection: NWConnection?
    private var pingTimer: DispatchSourceTimer?
    private var dataSeq: UInt32 = 0

    init(port: UInt16) {
        self.port = port
    }

    // MARK: - Connection

    func connect(host: String) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
        start(connection)
    }

    func connect(endpoint: NWEndpoint) {
        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true
        let connection = NWConnection(to: endpoint, using: parameters)
        start(connection)
    }

    func disconnect() {
        pingTimer?.cancel()
        pingTimer = nil
        connection?.cancel()
        connection = nil
        onState?(.idle)
    }

    private func start(_ newConnection: NWConnection) {
        pingTimer?.cancel()
        pingTimer = nil
        connection?.cancel()
        connection = newConnection
        onState?(.connecting)

        newConnection.stateUpdateHandler = { [weak self, weak newConnection] state in
            guard let self = self, let newConnection = newConnection else { return }
            switch state {
            case .ready:
                self.onState?(.ready)
                self.startPingTimer()
                self.receiveLoop(on: newConnection)
            case .failed(let error):
                self.onState?(.failed(error.localizedDescription))
            case .waiting(let error):
                self.onState?(.failed(error.localizedDescription))
            default:
                break
            }
        }
        newConnection.start(queue: queue)
    }

    // MARK: - Receiving (pong only)

    private func receiveLoop(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, _, error in
            guard let self = self, let connection = connection else { return }
            if let data = data, let packet = Packet(data: data), packet.type == .pong {
                let now = DispatchTime.now().uptimeNanoseconds / 1000
                let rtt = Double(now &- packet.t0) / 1000.0
                self.onRTT?(rtt)
            }
            if error == nil {
                self.receiveLoop(on: connection)
            }
        }
    }

    // MARK: - Ping

    private func startPingTimer() {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.3, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            guard let self = self, let connection = self.connection else { return }
            var packet = Packet(type: .ping)
            packet.t0 = DispatchTime.now().uptimeNanoseconds / 1000
            connection.send(content: packet.encoded(), completion: .idempotent)
        }
        pingTimer = timer
        timer.resume()
    }

    // MARK: - Sending

    private func nextSeq() -> UInt32 {
        dataSeq &+= 1
        return dataSeq
    }

    private func send(_ packet: Packet) {
        guard let connection = connection else { return }
        connection.send(content: packet.encoded(), completion: .idempotent)
    }

    func sendPointer(dx: Float, dy: Float) {
        var packet = Packet(type: .pointer)
        packet.seq = nextSeq()
        packet.fingers = 1
        packet.a = dx
        packet.b = dy
        send(packet)
    }

    func sendButton(button: Int, down: Bool) {
        var packet = Packet(type: .button)
        packet.seq = nextSeq()
        packet.a = Float(button)
        packet.b = down ? 1 : 0
        send(packet)
    }

    func sendClick(button: Int) {
        sendButton(button: button, down: true)
        sendButton(button: button, down: false)
    }

    func sendScroll(dx: Float, dy: Float, phase: UInt8) {
        var packet = Packet(type: .scroll)
        packet.seq = nextSeq()
        packet.fingers = 2
        packet.a = dx
        packet.b = dy
        packet.c = Float(phase)
        send(packet)
    }

    /// code: 1 Mission Control, 2 App Exposé, 3 previous space, 4 next space,
    /// 5 Show Desktop, 6 Launchpad / Apps, 7 Look Up, 8 pinch zoom (value = log scale
    /// delta), 9 rotate (value = radians delta), 10 page back, 11 page forward,
    /// 12 Notification Center, 13 smart zoom. phase: 1 began, 2 changed, 3 ended.
    func sendGesture(_ code: Int, fingers: Int, value: Float = 0, phase: UInt8 = 0) {
        var packet = Packet(type: .gesture)
        packet.seq = nextSeq()
        packet.fingers = UInt8(max(0, min(255, fingers)))
        packet.a = Float(code)
        packet.b = value
        packet.c = Float(phase)
        send(packet)
    }

    /// Receiver-side setting: key 1 natural scroll, 2 momentum.
    func sendConfig(key: Int, value: Bool) {
        var packet = Packet(type: .config)
        packet.seq = nextSeq()
        packet.a = Float(key)
        packet.b = value ? 1 : 0
        send(packet)
    }
}
