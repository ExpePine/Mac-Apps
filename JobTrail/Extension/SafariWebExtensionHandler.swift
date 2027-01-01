import AppKit
import SafariServices

/// Answers background.js, which copies its data into the folder it shares with the app and picks up changes made there.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let message = (context.inputItems.first as? NSExtensionItem)?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]
        var reply: [String: Any] = ["ok": true]
        do {
            switch message["type"] as? String {
            case "pull":
                reply["ops"] = Store.opsText()
                if message["all"] as? Bool == true { reply["state"] = Store.state() }
            case "push":
                guard let state = message["state"] as? [String: String] else { throw CocoaError(.coderInvalidValue) }
                try Store.save(state)
            case "capture": try Store.receive(message)
            case "open":
                let opened = NSWorkspace.shared.open(URL(string: "jobtrail://open")!)
                reply["ok"] = opened
            default:
                reply = ["ok": false, "error": "Unknown message"]
            }
        } catch {
            reply = ["ok": false, "error": error.localizedDescription]
        }
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: reply]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }
}
