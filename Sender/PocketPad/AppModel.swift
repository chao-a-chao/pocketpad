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
    @Published var pairingCodeInput: String = ""
    @Published var discovered: [DiscoveredService] = []
    @Published var isDiscovering = false

    let client: UDPClient
    let haptics = Haptics()
    let settings = TrackpadSettings()

    private let browser = BonjourBrowser()
    private var discoveryWork: DispatchWorkItem?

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
                    self?.stopDiscovery()
                }
            }
        }
        client.onRTT = { [weak self] milliseconds in
            DispatchQueue.main.async {
                self?.rttMs = milliseconds
            }
        }
        // The Mac is the source of truth for natural scroll / momentum: mirror its
        // live values into the phone's settings sheet without echoing them back.
        client.onConfig = { [weak self] key, value in
            DispatchQueue.main.async {
                self?.settings.applyRemote(key: key, value: value)
            }
        }
        browser.onResults = { [weak self] results in
            let services: [DiscoveredService] = results.compactMap { result in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                return DiscoveredService(name: name, endpoint: result.endpoint)
            }
            DispatchQueue.main.async {
                self?.discovered = services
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

    /// Submits the 6-digit code shown in the Mac status panel.
    func submitPairingCode() {
        let text = pairingCodeInput.filter(\.isNumber)
        guard text.count == 6, let code = Int(text) else { return }
        pairingCodeInput = text
        client.submitPairingCode(code)
    }

    func retryPairing() {
        client.retryPairing()
    }

    func startDiscovery() {
        isDiscovering = true
        discovered = []
        browser.start()
        discoveryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.stopDiscovery()
        }
        discoveryWork = work
        // Stop the Bonjour browser after the search window so it does not keep draining battery.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    private func stopDiscovery() {
        discoveryWork?.cancel()
        discoveryWork = nil
        browser.stop()
        if isDiscovering { isDiscovering = false }
    }

    func disconnect() {
        stopDiscovery()
        client.disconnect()
    }

    /// Applies the saved 屏幕方向 setting once the scene is on screen.
    func applyOrientation() {
        OrientationController.apply(mode: settings.orientationMode)
    }
}
