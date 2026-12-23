import AppKit

@main @MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let shared = AppDelegate()
    private let dashboard = Dashboard()
    private var watcher: Watcher?
    private var statusItem: NSStatusItem!
    private var summary: [String] = []

    static func main() {
        let app = NSApplication.shared
        app.delegate = shared
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? Store.prepare()
        NSApp.mainMenu = makeMainMenu()
        makeStatusItem()
        dashboard.load()
        let watcher = Watcher(dashboard: dashboard)
        watcher.onSaved = { [weak self] text in self?.flash(text) }
        watcher.onChange = { [weak self] in self?.refreshSummary() }
        dashboard.watcher = watcher
        watcher.start()
        self.watcher = watcher
        // Opened by macOS at login: stay in the menu bar.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        if !atLogin { dashboard.show() }
        refreshSummary()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { dashboard.show(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
    func applicationDidBecomeActive(_ notification: Notification) { dashboard.changed() }
    func application(_ application: NSApplication, open urls: [URL]) { dashboard.show() } // "Open Job Trail" in Safari

    // MARK: Menu bar

    private func makeStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let image = NSImage(contentsOf: Dashboard.web.appendingPathComponent("toolbar-48.png"))
        image?.size = NSSize(width: 18, height: 18)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.setAccessibilityLabel("Job Trail")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for line in summary { menu.addItem(withTitle: line, action: nil, keyEquivalent: "") }
        if !summary.isEmpty { menu.addItem(.separator()) }
        menu.addItem(item("Open Job Trail", #selector(openWindow), ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Job Trail", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        refreshSummary()
    }

    private func refreshSummary() { dashboard.call("return await jobTrailSummary()") { [weak self] in if let lines = $0 as? [String] { self?.summary = lines } } }

    /// A short confirmation beside the menu bar icon, because you're in Safari when this happens.
    private func flash(_ text: String) {
        statusItem.button?.title = " " + text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            self?.statusItem.button?.title = ""
        }
    }

    @objc private func openWindow() { dashboard.show() }

    // MARK: Main menu

    private func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title), holder = NSMenuItem()
            for item in items { menu.addItem(item) }
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func standard(_ title: String, _ action: String, _ key: String, _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: Selector(action), keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            return item
        }
        _ = add("Job Trail", [standard("About Job Trail", "orderFrontStandardAboutPanel:", ""), .separator(), standard("Hide Job Trail", "hide:", "h"), standard("Hide Others", "hideOtherApplications:", "h", [.command, .option]), standard("Show All", "unhideAllApplications:", ""), .separator(), standard("Quit Job Trail", "terminate:", "q")])
        _ = add("Edit", [standard("Undo", "undo:", "z"), standard("Redo", "redo:", "z", [.command, .shift]), .separator(), standard("Cut", "cut:", "x"), standard("Copy", "copy:", "c"), standard("Paste", "paste:", "v"), standard("Select All", "selectAll:", "a")])
        NSApp.windowsMenu = add("Window", [item("Job Trail", #selector(openWindow), "0"), .separator(), standard("Minimize", "performMiniaturize:", "m"), standard("Close", "performClose:", "w"), standard("Enter Full Screen", "toggleFullScreen:", "f", [.command, .control])])
        return main
    }
}
