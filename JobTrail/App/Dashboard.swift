import AppKit
import SafariServices
import ServiceManagement
import WebKit

/// The window. It shows the same pages as the Safari extension and answers their requests (see `Host` in Web/ui.js).
@MainActor
final class Dashboard: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    static let web = Bundle.main.resourceURL!.appendingPathComponent("Web", isDirectory: true)
    static let extensionID = "com.raj.JobTrail.Extension"
    weak var watcher: Watcher?
    private let view: WKWebView
    private let window: NSWindow
    private lazy var searchService = Search.current?.rawValue // read once, because Keychain can ask you each time

    private lazy var groqKey = Keychain.read("groq") != nil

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

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame, view.url?.isFileURL == true, let body = message.body as? [String: Any] else { return (nil, "Not allowed") }
        do {
            switch body["type"] as? String {
            case "load": return (["state": Store.state(), "ops": Store.opsText()] as [String: Any], nil)
            case "status":
                let on = await extensionIsOn()
                return (["safari": on, "login": SMAppService.mainApp.status == .enabled, "clip": Option.clip.isOn, "downloads": Option.downloads.isOn,
                         "autofind": Option.autofind.isOn, "search": (searchService as Any?) ?? NSNull(),
                         "groqKey": groqKey, "groq": groqKey && Option.groq.isOn, "linklog": Shots.hasLinkLog] as [String: Any], nil)
            case "search": return (try await Search.run(body["queries"] as? [String] ?? []), nil)
            case "shot":
                guard let data = Data(base64Encoded: body["data"] as? String ?? "") else { throw CocoaError(.coderInvalidValue) }
                return (try await Shots.add(data), nil)
            case "pasteShot":
                guard let data = Shots.copied() else { return (NSNull(), nil) }
                return (try await Shots.add(data), nil)
            case "readShot": return (try await Shots.read(body["file"] as? String ?? ""), nil)
            case "picture": return ("data:image/jpeg;base64," + (try Shots.jpeg(body["file"] as? String ?? "", size: 1600)).base64EncodedString(), nil)
            case "groq": return (try await Shots.ask(body["request"] as? String ?? "", picture: body["file"] as? String), nil)
            case "linklog": return (try Shots.fromLinkLog(), nil)
            case "save": return (try await save(body["content"] as? String ?? "", as: body["name"] as? String ?? "job-trail"), nil)
            default: return (try answer(body), nil)
            }
        } catch { return (nil, error.localizedDescription) }
    }

    private func answer(_ body: [String: Any]) throws -> Bool {
        let on = body["on"] as? Bool == true
        switch body["type"] as? String {
        case "op": try Store.add(op: body["op"] as? String ?? "")
        case "option":
            guard let option = Option(rawValue: body["name"] as? String ?? "") else { throw CocoaError(.coderInvalidValue) }
            try watcher?.set(option, on: on)
        case "key":
            if body["name"] as? String == "groq" {
                try Keychain.write("groq", body["key"] as? String ?? "")
                groqKey = Keychain.read("groq") != nil
                return true
            }
            guard let service = Search.Service(rawValue: body["name"] as? String ?? "") else { throw CocoaError(.coderInvalidValue) }
            try Keychain.write(service.rawValue, body["key"] as? String ?? "")
            searchService = Search.current?.rawValue
        case "removePicture": try Shots.remove(body["file"] as? String ?? "")
        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(body["text"] as? String ?? "", forType: .string)
        case "login": if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        case "open": Self.openOutside(URL(string: body["url"] as? String ?? ""))
        case "safari":
            SFSafariApplication.showPreferencesForExtension(withIdentifier: Self.extensionID) { error in
                // Safari doesn't know the extension until unsigned extensions are allowed, so at least bring Safari up.
                if error != nil { Task { @MainActor in Self.openSafari() } }
            }
        default: throw CocoaError(.featureUnsupported)
        }
        return true
    }

    private func save(_ content: String, as name: String) async throws -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return false }
        try Data(content.utf8).write(to: url, options: .atomic)
        return true
    }

    private func extensionIsOn() async -> Bool {
        await withCheckedContinuation { continuation in
            let once = Once(continuation)
            SFSafariExtensionManager.getStateOfSafariExtension(withIdentifier: Self.extensionID) { state, _ in once.answer(state?.isEnabled == true) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { once.answer(false) } // Safari doesn't always reply
        }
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

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if let url = action.request.url, url.isFileURL, url.path.hasPrefix(Self.web.path) { return .allow }
        Self.openOutside(action.request.url)
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load() }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }
}

/// Uses whichever answer comes first.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
    func answer(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        continuation?.resume(returning: value)
        continuation = nil
    }
}
