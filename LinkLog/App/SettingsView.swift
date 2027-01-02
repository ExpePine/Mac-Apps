import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @State private var key = ""
    @State private var searchKey = ""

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
            SecureField("Serper key, to find people", text: $searchKey, prompt: Text(store.hasSearchKey ? "Saved in your Keychain" : "Paste your key"))
            HStack {
                Button("Save key") {
                    store.saveSearchKey(searchKey)
                    searchKey = ""
                }
                .disabled(searchKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Remove key") { store.saveSearchKey("") }.disabled(!store.hasSearchKey)
                Link("Get a key", destination: URL(string: "https://serper.dev")!)
            }
            Toggle("Find HR and senior people for each saved job automatically", isOn: $store.autoSearch)
            TextField("Your name on LinkedIn", text: $store.myName, prompt: Text("So LinkLog knows which messages are yours"))
            TextField("Your aim, for message drafts", text: $store.goal, axis: .vertical).lineLimit(2...4)
            ForEach(Facet.allCases) { facet in
                TextField(facet == .industry ? "Industry and sector choices" : "\(facet.name) choices", text: Binding(
                    get: { store.optionText[facet] ?? "" }, set: { store.optionText[facet] = $0 }), axis: .vertical)
                    .lineLimit(2...4)
            }
            TextField("Model", text: $store.model)
            Text("Screenshots can include other people's details and private messages. Turn this off to read text on this Mac only.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 560)
    }
}
