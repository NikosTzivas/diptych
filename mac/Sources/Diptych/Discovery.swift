import Foundation
import Network

/// Finds the tablet on the local network, so no IP address has to be typed.
final class Discovery {
    private var browser: NWBrowser?
    private(set) var endpoint: NWEndpoint?
    var onFound: (() -> Void)?

    func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: "_diptych._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            self.endpoint = results.first?.endpoint
            if self.endpoint != nil { self.onFound?() }
        }
        b.start(queue: .main)
        browser = b
    }
}
