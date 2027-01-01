import Foundation
import SafariServices

/// Receives a capture from the popup and leaves it in the shared folder for the app.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]

        let reply: [String: Any]
        do {
            let id = try Inbox.shared().receive(message)
            reply = ["ok": true, "id": id.uuidString]
        } catch {
            reply = ["ok": false, "error": error.localizedDescription]
        }

        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: reply]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }
}
