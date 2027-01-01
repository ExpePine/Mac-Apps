import SwiftUI

@main
struct LinkLogApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        Window("LinkLog", id: "main") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 860, minHeight: 520)
        }
        Settings { SettingsView().environmentObject(store) }
    }
}
