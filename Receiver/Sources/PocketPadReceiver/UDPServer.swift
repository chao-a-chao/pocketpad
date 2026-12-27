import Foundation
import Network

/// UDP listener that advertises itself over Bonjour as `_pocketpad._udp`,
/// answers ping packets with pong (echoing t0) so the phone can measure RTT,
/// and only forwards input from a paired (auth) sender.
///
/// All callbacks (onPacket / onAuthorized) fire on the server's serial queue,
/// not on the main thread, so high-rate input never waits behind UI work.
final class UDPServer {
    var onPacket: ((Packet, String) -> Void)?
    var onState: ((String) -> Void)?
    /// Fired on the server queue when a sender completes pairing.
    var onAuthorized: ((String) -> Void)?
    /// 6-digit code shown in the Mac status panel. 0 disables pairing (not used in release).
    var pairingCode: Int = 0

    private let port: UInt16
    private let serviceName: String
    private let queue: DispatchQueue
    private var listener: NWListener?
    private var authorizedRemote: String?
    private var authorizedConnection: NWConnection?

    init(port: UInt16, serviceName: String, queue: DispatchQueue = DispatchQueue(label: "pocketpad.server", qos: .userInteractive)) {
        self.port = port
        self.serviceName = serviceName
        self.queue = queue
    }

    func start() {
        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        do {
            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                onState?("invalid port \(port)")
                return
            }
            let newListener = try NWListener(using: params, on: nwPort)
            newListener.service = NWListener.Service(name: serviceName, type: "_pocketpad._udp")
            newListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.onState?("listening on udp/\(self?.port ?? 0), Bonjour _pocketpad._udp")
                case .failed(let error):
                    self?.onState?("listener failed: \(error.localizedDescription)")
                case .waiting(let error):
                    self?.onState?("listener waiting: \(error.localizedDescription)")
                default:
                    break
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                guard let self = self else { return }
                connection.start(queue: self.queue)
                self.receive(on: connection)
            }
            newListener.start(queue: queue)
            listener = newListener
        } catch {
            onState?("failed to start listener: \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        authorizedConnection?.cancel()
        authorizedConnection = nil
        authorizedRemote = nil
    }

    /// Sends a packet to the currently paired iPhone (used to mirror the Mac's settings).
    func sendToAuthorized(_ packet: Packet) {
        queue.async { [weak self] in
            guard let self = self, let connection = self.authorizedConnection else { return }
            connection.send(content: packet.encoded(), completion: .idempotent)
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, _, error in
            guard let self = self, let connection = connection else { return }
            if let data = data, let packet = Packet(data: data) {
                let remote = UDPServer.describe(connection.endpoint)
                switch packet.type {
                case .ping:
                    var pong = Packet(type: .pong)
                    pong.t0 = packet.t0
                    connection.send(content: pong.encoded(), completion: .idempotent)
                case .auth:
                    self.handleAuth(packet, remote: remote, connection: connection)
                default:
                    // Input from an unpaired device is dropped.
                    if remote == self.authorizedRemote {
                        self.onPacket?(packet, remote)
                    }
                }
            }
            if error == nil {
                self.receive(on: connection)
            } else {
                connection.cancel()
            }
        }
    }

    private func handleAuth(_ packet: Packet, remote: String, connection: NWConnection) {
        let code = Int(packet.a.rounded())
        var ack = Packet(type: .authAck)
        if pairingCode != 0 && code == pairingCode {
            ack.a = 1
            let changed = authorizedRemote != remote
            authorizedRemote = remote
            authorizedConnection = connection
            connection.send(content: ack.encoded(), completion: .idempotent)
            onState?("paired with \(remote)")
            if changed {
                onAuthorized?(remote)
            }
        } else {
            ack.a = 0
            connection.send(content: ack.encoded(), completion: .idempotent)
            onState?("rejected wrong pairing code from \(remote)")
        }
    }

    private static func describe(_ endpoint: NWEndpoint) -> String {
        if case let .hostPort(host, port) = endpoint {
            return "\(host):\(port)"
        }
        return "\(endpoint)"
    }
}
