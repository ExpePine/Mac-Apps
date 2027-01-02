import AppKit
import WebKit
// Browses ordinary websites with the built extension in WebKit's own web extension engine, and checks that it never asks for access to them.
@available(macOS 15.4, *)
final class Tab: NSObject, WKWebExtensionTab {
    var address: URL, title: String
    weak var home: Window?
    init(_ address: String, _ title: String) { self.address = URL(string: address)!; self.title = title }
    func url(for context: WKWebExtensionContext) -> URL? { address }
    func title(for context: WKWebExtensionContext) -> String? { title }
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { home }
    func isSelected(for context: WKWebExtensionContext) -> Bool { home?.active === self }
}
@available(macOS 15.4, *)
final class Window: NSObject, WKWebExtensionWindow {
    var all: [Tab], active: Tab
    init(_ all: [Tab]) { self.all = all; active = all[0]; super.init(); all.forEach { $0.home = self } }
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { all }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { active }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
}
@available(macOS 15.4, *)
final class Host: NSObject, WKWebExtensionControllerDelegate {
    let window: Window
    var asked: [String] = []
    init(_ window: Window) { self.window = window }
    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] { [window] }
    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { window }
    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>, in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        asked += urls.map { $0.host() ?? "?" }
        completionHandler([], nil)
    }
}
/// Visits two ordinary sites, then the LinkedIn feed, then an ordinary site again. Returns the sites asked about and the badge on the feed.
@available(macOS 15.4, *) @MainActor
func browse(_ folder: URL) async throws -> (asked: [String], badge: String, click: Bool) {
    let ext = try await WKWebExtension(resourceBaseURL: folder)
    let context = WKWebExtensionContext(for: ext), controller = WKWebExtensionController(configuration: .nonPersistent())
    for p in ext.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: p) }
    for p in ext.requestedPermissionMatchPatterns { context.setPermissionStatus(.grantedExplicitly, for: p) }
    let news = Tab("https://news.example.com/", "News"), feed = Tab("https://www.linkedin.com/feed/", "Feed | LinkedIn")
    let window = Window([news, feed]), host = Host(window)
    controller.delegate = host
    try controller.load(context)
    try await context.loadBackgroundContent()
    context.didFocusWindow(window)
    func show(_ tab: Tab, _ seconds: UInt64) async throws {
        let before = window.active
        window.active = tab
        context.didActivateTab(tab, previousActiveTab: before)
        context.didChangeTabProperties([.URL, .title, .loading], for: tab)
        try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
    }
    try await show(news, 3)
    news.address = URL(string: "https://shop.example.org/cart")!
    try await show(news, 3)
    try await show(feed, 4)
    let badge = context.action(for: nil)?.badgeText ?? ""
    try await show(news, 3)
    // Clicking the toolbar button shows Job Trail that one page, which is how Track jobs starts.
    let closed = !context.hasAccess(to: news.address, in: news)
    context.userGesturePerformed(in: news)
    return (host.asked, badge, closed && context.hasAccess(to: news.address, in: news))
}
guard #available(macOS 15.4, *) else { print("skipped: needs macOS 15.4"); exit(0) }
NSApplication.shared.setActivationPolicy(.accessory)
Task { @MainActor in
    do {
        // First a tiny extension that looks at tabs the way Job Trail 2.3.0 did, to show this check can see WebKit asking.
        let old = FileManager.default.temporaryDirectory.appending(path: "asks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try #"{"manifest_version":3,"name":"Old way","version":"1","description":"t","permissions":["tabs"],"background":{"scripts":["b.js"],"persistent":false}}"#.write(to: old.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
        try "browser.tabs.onActivated.addListener(({ tabId }) => browser.tabs.get(tabId));".write(to: old.appending(path: "b.js"), atomically: true, encoding: .utf8)
        let before = try await browse(old), now = try await browse(URL(fileURLWithPath: CommandLine.arguments[1]))
        print("the old way asked about:", before.asked, "| Job Trail asked about:", now.asked, "| badge on the feed:", now.badge, "| a click opens only that page:", now.click)
        exit(!before.asked.isEmpty && now.asked.isEmpty && now.badge.hasSuffix("m") && now.click ? 0 : 1)
    } catch { print("failed:", error); exit(1) }
}
NSApplication.shared.run()
