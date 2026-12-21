import Foundation
import Network

struct DiscoveredService: Identifiable {
    let id = UUID()
    let name: String
    let endpoint: NWEndpoint
}

final class AppModel: ObservableObject {
    @Published var state: UDPClient.State = .idle
    @Published var rttMs: Double?
    @Published var hostInput: String
    @Published var discovered: [DiscoveredService] = []
    @Published var isDiscovering = false

    let client: UDPClient
    let haptics = Haptics()
    let settings = TrackpadSettings()

    private let browser = BonjourBrowser()

    init() {
        hostInput = UserDefaults.standard.string(forKey: "host") ?? ""
        client = UDPClient(port: 49200)

        settings.onConfigChange = { [weak self] key, value in
            self?.client.sendConfig(key: key, value: value)
        }
        settings.onOrientationChange = { mode in
            DispatchQueue.main.async {
                OrientationController.apply(mode: mode)
            }
        }
        client.onState = { [weak self] state in
            DispatchQueue.main.async {
                self?.state = state
                if state == .ready {
                    self?.pushConfig()
                }
            }
        }
        client.onRTT = { [weak self] milliseconds in
            DispatchQueue.main.async {
                self?.rttMs = milliseconds
            }
        }
        browser.onResults = { [weak self] results in
            let services: [DiscoveredService] = results.compactMap { result in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                return DiscoveredService(name: name, endpoint: result.endpoint)
            }
            DispatchQueue.main.async {
                self?.discovered = services
                self?.isDiscovering = false
            }
        }
    }

    func connectToTypedHost() {
        let host = hostInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        UserDefaults.standard.set(host, forKey: "host")
        client.connect(host: host)
    }

    func connect(to service: DiscoveredService) {
        client.connect(endpoint: service.endpoint)
    }

    func startDiscovery() {
        isDiscovering = true
        discovered = []
        browser.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            self?.isDiscovering = false
        }
    }

    func disconnect() {
        client.disconnect()
    }

    /// Applies the saved 屏幕方向 setting once the scene is on screen.
    func applyOrientation() {
        OrientationController.apply(mode: settings.orientationMode)
    }

    /// Pushes receiver-side trackpad settings whenever a connection becomes ready.
    private func pushConfig() {
        client.sendConfig(key: 1, value: settings.naturalScroll)
        client.sendConfig(key: 2, value: settings.momentum)
    }
}
