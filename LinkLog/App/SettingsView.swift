import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @State private var key = ""

    var body: some View {
        Form {
            Toggle("Send screenshots to Groq to read and analyze", isOn: $store.useGroq)
            SecureField("Groq API key", text: $key, prompt: Text(store.hasKey ? "Saved in your Keychain" : "Paste your key"))
            HStack {
                Button("Save key") {
                    store.saveKey(key)
                    key = ""
                }
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Remove key") { store.saveKey("") }.disabled(!store.hasKey)
                Link("Get a key", destination: URL(string: "https://console.groq.com/keys")!)
            }
            TextField("Model", text: $store.model)
            Text("Screenshots can include other people's details and private messages. Turn this off to read text on this Mac only.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 460)
    }
}
