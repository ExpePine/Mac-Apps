import Foundation
// Runs on a throwaway Mac with a made-up LinkLog library. Built with the app's own Shots.swift.
enum Option { case groq; var isOn: Bool { false } }
MainActor.assumeIsolated {
do {
    guard Shots.hasLinkLog else { print("LinkLog's library isn't found"); exit(1) }
    let got = try Shots.fromLinkLog()
    guard (got["library"] as? String)?.contains("Ana") == true, got["people"] is NSNull, JSONSerialization.isValidJSONObject(got) else { print("unexpected:", got); exit(1) }
    guard try Shots.jpeg("LL1.png", size: 400).count > 1000 else { print("no picture"); exit(1) }
    if (try? Shots.url("../ops.json")) != nil { print("accepted a bad name"); exit(1) }
    try Shots.remove("LL1.png")
} catch { print("failed:", error); exit(1) }
}
