import SwiftUI
import WebKit

/// Airplane mode: the app runs on what it already has — no Google Sheet, Yahoo, NSE, news or AI downloads and no
/// TradingView pages. The table comes from the newest stored daily sheet; delivery charts draw from the NSE history
/// already on disk.
enum Airplane {
    static var on: Bool { UserDefaults.standard.bool(forKey: "airplane") }

    /// Stops every web request while on (any URLSession that lists it, and URLSession.shared once registered).
    final class Blocker: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool {
            Airplane.on && ["http", "https"].contains(request.url?.scheme ?? "")
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
        override func stopLoading() {}
    }

    static func install() { URLProtocol.registerClass(Blocker.self) }
    static func guarded(_ cfg: URLSessionConfiguration) -> URLSessionConfiguration {
        cfg.protocolClasses = [Blocker.self] + (cfg.protocolClasses ?? [])
        return cfg
    }

    static let offlinePage = """
    <html><body style="font:15px -apple-system;color:#999;background:transparent;display:flex;align-items:center;justify-content:center;height:90vh">
    ✈︎ Airplane mode — TradingView charts are off</body></html>
    """
}

extension WKWebView {
    /// load(), or a placeholder while Airplane mode is on.
    func airLoad(_ url: URL) {
        if Airplane.on { loadHTMLString(Airplane.offlinePage, baseURL: nil) } else { load(URLRequest(url: url)) }
    }
}

struct AirplaneToggle: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @AppStorage("airplane") private var on = false
    var body: some View {
        Toggle(isOn: $on) { Label("Airplane", systemImage: "airplane") }
            .help("Work offline: no downloads and no TradingView pages — the newest stored sheet and the NSE history on disk")
            .onChange(of: on) { _ in Task { await vm.refresh(force: true) } }
    }
}
