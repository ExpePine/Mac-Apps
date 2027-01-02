import SwiftUI

/// The user's own lists of companies and job roles.
struct ListsView: View {
    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            ForEach(NameList.allCases) { NameListView(list: $0) }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NameListView: View {
    @EnvironmentObject private var store: Store
    let list: NameList
    @State private var new = ""

    private var names: [String] { store.lists[list] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(list.label) (\(names.count))").font(.headline)
                Spacer()
                Button("Copy") { copyText(names.joined(separator: "\n")) }.disabled(names.isEmpty)
            }
            TextField("Type or paste, one per line", text: $new, axis: .vertical).lineLimit(2...6)
            Button("Add") {
                store.add(new, to: list)
                new = ""
            }
            .disabled(JDLines.split(new).isEmpty)
            List(names, id: \.self) { name in
                HStack {
                    Text(name).textSelection(.enabled)
                    Spacer()
                    Button { store.remove(name, from: list) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Remove \(name)")
                        .accessibilityLabel("Remove \(name)")
                }
            }
        }
    }
}
