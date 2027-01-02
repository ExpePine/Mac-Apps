import AppKit
import SwiftUI

func copyText(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// Every line pasted into the Safari button, by job.
struct LinesView: View {
    @EnvironmentObject private var store: Store
    @State private var query = ""

    private var groups: [JDLineGroup] { JDLines.groups(store.lines, matching: query) }

    var body: some View {
        ScrollView {
            if groups.isEmpty {
                Text(store.lines.isEmpty
                     ? "1. On a job page in Safari, copy the lines you like.\n2. Click the LinkLog button and paste them.\n3. They appear here, grouped by job."
                     : "No lines match.")
                    .foregroundStyle(.secondary)
                    .padding(40)
            }
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(groups) { LineGroupView(group: $0) }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .searchable(text: $query, prompt: "Search JD lines")
        .toolbar {
            Button("Copy all") { copyText(groups.map(\.copyText).joined(separator: "\n\n")) }
                .disabled(groups.isEmpty)
        }
    }
}

struct LineGroupView: View {
    @EnvironmentObject private var store: Store
    let group: JDLineGroup

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(group.title).font(.headline).textSelection(.enabled)
                    Spacer()
                    if let page = URL(string: group.url), ["http", "https"].contains(page.scheme) { Link("Open job", destination: page) }
                    Button("Copy") { copyText(group.copyText) }
                }
                ForEach(group.lines) { line in
                    HStack(alignment: .firstTextBaseline) {
                        Text("• " + line.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        Button { store.deleteLine(line.id) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .help("Remove this line")
                            .accessibilityLabel("Remove this line")
                    }
                }
            }
            .padding(6)
        }
    }
}
