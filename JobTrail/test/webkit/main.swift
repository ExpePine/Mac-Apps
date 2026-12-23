import AppKit
import WebKit
// Loads the built extension into WebKit's own web extension engine, with the app's folder on the other end, and checks a full round trip.
@available(macOS 15.4, *)
final class Host: NSObject, WKWebExtensionControllerDelegate {
    var seen: [String] = []
    func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any, toApplicationWithIdentifier applicationIdentifier: String?, for extensionContext: WKWebExtensionContext, replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        let m = message as? [String: Any] ?? [:]
        seen.append(m["type"] as? String ?? "?")
        var reply: [String: Any] = ["ok": true]
        if m["type"] as? String == "pull" { reply["ops"] = Store.opsText(); if m["all"] as? Bool == true { reply["state"] = Store.state() } }
        if m["type"] as? String == "push" { do { try Store.save(m["state"] as? [String: String] ?? [:]) } catch { reply = ["ok": false] } }
        replyHandler(reply, nil)
    }
}
guard #available(macOS 15.4, *) else { print("skipped: needs macOS 15.4"); exit(0) }
NSApplication.shared.setActivationPolicy(.accessory)
let host = Host()
Task { @MainActor in
    do {
        let ext = try await WKWebExtension(resourceBaseURL: URL(fileURLWithPath: CommandLine.arguments[1]))
        print("manifest problems:", ext.errors)
        let context = WKWebExtensionContext(for: ext), controller = WKWebExtensionController(configuration: .nonPersistent())
        for p in ext.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: p) }
        for p in ext.requestedPermissionMatchPatterns { context.setPermissionStatus(.grantedExplicitly, for: p) }
        controller.delegate = host
        let waiting = Store.ops().count
        try controller.load(context)
        try await context.loadBackgroundContent()
        for _ in 0..<30 where !(Store.ops().isEmpty && host.seen.contains("push")) { try await Task.sleep(nanoseconds: 1_000_000_000) }
        print("messages:", host.seen, "| changes waiting before:", waiting, "after:", Store.ops().count, "| problems:", context.errors)
        let s = Store.state()
        let good = waiting > 0 && Store.ops().isEmpty && s["jobs"]?.contains("Program Manager") == true && s["posts"]?.contains("a-sample-post") == true && s["invites"]?.contains("ravi-p") == true
        print("in Safari's copy now:", s.keys.sorted())
        exit(good && ext.errors.isEmpty ? 0 : 1)
    } catch { print("failed:", error); exit(1) }
}
NSApplication.shared.run()
