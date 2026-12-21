import Foundation
import Network

/// UDP listener that advertises itself over Bonjour as `_pocketpad._udp`
/// and answers ping packets with pong (echoing t0) so the phone can measure RTT.
final class UDPServer {
    var onPacket: ((Packet, String) -> Void)?
    var onState: ((String) -> Void)?

    private let port: UInt16
    private let serviceName: String
    private let queue = DispatchQueue(label: "pocketpad.server")
    private var listener: NWListener?

    init(port: UInt16, serviceName: String) {
        self.port = port
        self.serviceName = serviceName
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
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, _, error in
            guard let self = self, let connection = connection else { return }
            if let data = data, let packet = Packet(data: data) {
                let remote = UDPServer.describe(connection.endpoint)
                if packet.type == .ping {
                    var pong = Packet(type: .pong)
                    pong.t0 = packet.t0
                    connection.send(content: pong.encoded(), completion: .idempotent)
                } else {
                    self.onPacket?(packet, remote)
                }
            }
            if error == nil {
                self.receive(on: connection)
            } else {
                connection.cancel()
            }
        }
    }

    private static func describe(_ endpoint: NWEndpoint) -> String {
        if case let .hostPort(host, port) = endpoint {
            return "\(host):\(port)"
        }
        return "\(endpoint)"
    }
}
