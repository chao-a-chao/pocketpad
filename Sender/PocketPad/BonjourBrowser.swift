import Foundation
import Network

/// Discovers Macs advertising `_pocketpad._udp` on the local network.
final class BonjourBrowser {
    private let queue = DispatchQueue(label: "pocketpad.browser")
    private var browser: NWBrowser?

    /// Called on the main queue with service endpoints only.
    var onResults: (([NWBrowser.Result]) -> Void)?

    func start() {
        stop()
        let parameters = NWParameters.udp
        let newBrowser = NWBrowser(for: .bonjour(type: "_pocketpad._udp", domain: nil), using: parameters)
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let services = results.filter { result in
                if case .service = result.endpoint { return true }
                return false
            }
            DispatchQueue.main.async {
                self?.onResults?(Array(services))
            }
        }
        newBrowser.start(queue: queue)
        browser = newBrowser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}
