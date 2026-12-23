import AppKit
import SafariServices
import ServiceManagement
import WebKit

/// The window. It shows the same pages as the Safari extension and answers their requests (see `Host` in Web/ui.js).
final class Dashboard: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    static let web = Bundle.main.resourceURL!.appendingPathComponent("Web", isDirectory: true)
    static let extensionID = "com.raj.JobTrail.Extension"
    weak var watcher: Watcher?
    private let view: WKWebView
    private let window: NSWindow

    override init() {
        view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        view.configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "host")
        view.navigationDelegate = self
        view.uiDelegate = self
        window.title = "Job Trail"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 720, height: 480)
        window.contentView = view
        window.center()
        window.setFrameAutosaveName("Dashboard")
    }

    func load() { view.loadFileURL(Self.web.appendingPathComponent("dashboard.html"), allowingReadAccessTo: Self.web) }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func changed() { call("jobTrailChanged()") }

    func call(_ script: String, _ arguments: [String: Any] = [:], done: ((Any?) -> Void)? = nil) {
        view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result in done?(try? result.get()) }
    }

    // MARK: Requests from the page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true, let body = message.body as? [String: Any] else { return replyHandler(nil, "Not allowed") }
        do {
            switch body["type"] as? String {
            case "load": replyHandler(["state": Store.state(), "ops": Store.opsText()], nil)
            case "op":
                try Store.add(op: body["op"] as? String ?? "")
                replyHandler(true, nil)
            case "status":
                extensionIsOn { on in
                    replyHandler(["safari": on, "login": SMAppService.mainApp.status == .enabled, "clip": Option.clip.isOn, "downloads": Option.downloads.isOn], nil)
                }
            case "option":
                guard let option = Option(rawValue: body["name"] as? String ?? "") else { throw CocoaError(.coderInvalidValue) }
                try watcher?.set(option, on: body["on"] as? Bool == true)
                replyHandler(true, nil)
            case "login":
                if body["on"] as? Bool == true { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                replyHandler(true, nil)
            case "open":
                Self.openOutside(URL(string: body["url"] as? String ?? ""))
                replyHandler(true, nil)
            case "safari":
                SFSafariApplication.showPreferencesForExtension(withIdentifier: Self.extensionID) { error in
                    // Safari doesn't know the extension until unsigned extensions are allowed, so at least bring Safari up.
                    if error != nil { DispatchQueue.main.async { Self.openSafari() } }
                }
                replyHandler(true, nil)
            case "save":
                let panel = NSSavePanel()
                panel.nameFieldStringValue = body["name"] as? String ?? "job-trail"
                let content = body["content"] as? String ?? ""
                panel.beginSheetModal(for: window) { answer in
                    guard answer == .OK, let url = panel.url else { return replyHandler(false, nil) }
                    do { try Data(content.utf8).write(to: url, options: .atomic); replyHandler(true, nil) } catch { replyHandler(nil, error.localizedDescription) }
                }
            default: replyHandler(nil, "Unknown request")
            }
        } catch { replyHandler(nil, error.localizedDescription) }
    }

    private func extensionIsOn(_ done: @escaping (Bool) -> Void) {
        var answered = false
        let answer = { (on: Bool) in DispatchQueue.main.async { if !answered { answered = true; done(on) } } }
        SFSafariExtensionManager.getStateOfSafariExtension(withIdentifier: Self.extensionID) { state, _ in answer(state?.isEnabled == true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { answer(false) } // Safari doesn't always reply
    }

    private static func openSafari() {
        guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else { return }
        NSWorkspace.shared.openApplication(at: safari, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Job Trail only works in Safari, so links open there even if another browser is the default.
    private static func openOutside(_ url: URL?) {
        guard let url, ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return }
        guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else { NSWorkspace.shared.open(url); return }
        NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Web view

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, url.isFileURL, url.path.hasPrefix(Self.web.path) { return decisionHandler(.allow) }
        Self.openOutside(action.request.url)
        decisionHandler(.cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load() }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.beginSheetModal(for: window) { completionHandler($0 == .OK ? panel.urls : nil) }
    }
}
