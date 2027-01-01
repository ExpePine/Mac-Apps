import AppKit
import SwiftUI

/// Switches between the two screens.
struct RootView: View {
    enum Section: String { case captures, people }
    @AppStorage("section") private var section = Section.captures

    var body: some View {
        Group {
            switch section {
            case .captures: ContentView()
            case .people: PeopleView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $section) {
                    Text("Captures").tag(Section.captures)
                    Text("People").tag(Section.people)
                }
                .pickerStyle(.segmented)
            }
        }
    }
}

struct PeopleView: View {
    /// Industry with titles sorted inside it is the default; every other way is one click away.
    enum Grouping: String, CaseIterable, Identifiable {
        case industryTitle, industry, title, reason, label, status
        var id: String { rawValue }
        var name: String {
            switch self {
            case .industryTitle: return "Industry, then title"
            case .status: return "Status"
            default: return Facet(rawValue: rawValue)?.name ?? ""
            }
        }
        func group(_ person: Person) -> String {
            switch self {
            case .industryTitle: return person.industry
            case .status: return person.relation.label
            default: return Facet(rawValue: rawValue).map { person[$0] } ?? ""
            }
        }
    }

    private struct PeopleGroup: Identifiable {
        let id: String
        let people: [Person]
    }

    @EnvironmentObject private var store: Store
    @AppStorage("grouping") private var grouping = Grouping.industryTitle
    @State private var query = ""
    @State private var relation: Relation?
    @State private var selection: String?
    @State private var exporting = false
    @State private var exportDocument = CSVDocument(text: "")

    private var groups: [PeopleGroup] {
        let shown = store.people.filter { (relation == nil || $0.relation == relation) && $0.matches(query) }
        return Dictionary(grouping: shown, by: grouping.group)
            .sorted { ($0.key.isEmpty ? 1 : 0, $0.key) < ($1.key.isEmpty ? 1 : 0, $1.key) } // not grouped comes last
            .map { key, people in
                PeopleGroup(id: key, people: people.sorted {
                    grouping == .industryTitle ? ($0.title, $0.name) < ($1.title, $1.name) : $0.name < $1.name
                })
            }
    }

    var body: some View {
        let groups = groups
        let shown = groups.flatMap(\.people)
        VStack(spacing: 0) {
            HStack {
                Picker("Group by", selection: $grouping) {
                    ForEach(Grouping.allCases) { Text($0.name).tag($0) }
                }
                Picker("Status", selection: $relation) {
                    Text("All").tag(Relation?.none)
                    ForEach(Relation.allCases) { Text($0.label).tag(Relation?.some($0)) }
                }
                Spacer()
                Text("\(shown.count) people").foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)

            if store.people.isEmpty {
                Text("No people yet. Capture your sent invitations, connections, a profile or a conversation.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(of: Person.self, selection: $selection) {
                    TableColumn("Name") { person in
                        VStack(alignment: .leading) {
                            Text(person.name).fontWeight(.medium)
                            Text(person.headline).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    TableColumn("Industry") { Text($0.industry) }
                    TableColumn("Title") { Text($0.title) }
                    TableColumn("Why connected") { Text($0.reason) }
                    TableColumn("My label") { Text($0.label) }
                    TableColumn("Status") { Text($0.statusLabel) }
                    TableColumn("What I wrote") { person in
                        Text(person.wrote).lineLimit(2).help(person.wrote)
                    }
                } rows: {
                    ForEach(groups) { group in
                        Section("\(group.id.isEmpty ? "Not grouped" : group.id) (\(group.people.count))") {
                            ForEach(group.people) { TableRow($0) }
                        }
                    }
                }
            }
            if let person = store.people.first(where: { $0.id == selection }) {
                Divider()
                PersonDetail(person: person).id(person.id).frame(height: 230)
            }
        }
        .searchable(text: $query, prompt: "Search people and messages")
        .toolbar {
            Button("Export CSV") {
                exportDocument = CSVDocument(text: People.csv(shown))
                exporting = true
            }
            .disabled(shown.isEmpty)
        }
        .fileExporter(isPresented: $exporting, document: exportDocument,
                      contentType: .commaSeparatedText, defaultFilename: "LinkLog people") { result in
            if case .failure(let error) = result { store.problem = error.localizedDescription }
        }
    }
}

private struct PersonDetail: View {
    @EnvironmentObject private var store: Store
    let person: Person
    @State private var message = ""

    /// Includes the current value, even if it was since removed in Settings.
    private func options(_ facet: Facet) -> [String] {
        let options = store.options(facet)
        return person[facet].isEmpty || options.contains(person[facet]) ? options : options + [person[facet]]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(person.name).font(.headline)
                    if let profile = person.profile, let url = URL(string: "https://www.linkedin.com" + profile) {
                        Link("Open profile", destination: url)
                    }
                }
                HStack {
                    ForEach(Facet.allCases) { facet in
                        Picker(facet.name, selection: Binding(
                            get: { person[facet] },
                            set: { new in store.edit(person) { $0.groups[facet.rawValue] = new } })) {
                            Text("None").tag("")
                            ForEach(options(facet), id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
                HStack {
                    Picker("Status", selection: Binding(
                        get: { person.relation },
                        set: { new in
                            store.edit(person) {
                                $0.relation = new
                                $0.relationSetAt = Date()
                            }
                        })) {
                        ForEach(Relation.allCases) { Text($0.label).tag($0) }
                    }
                }
                Text("What I wrote").font(.subheadline).fontWeight(.semibold)
                if person.messages.isEmpty { Text("Nothing captured yet.").foregroundStyle(.secondary) }
                ForEach(Array(person.messages.enumerated()), id: \.offset) { _, sent in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sent.text).textSelection(.enabled)
                        Text(sent.capturedAt.map { "Captured \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Added by hand")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    TextField("Add something you wrote", text: $message, axis: .vertical)
                    Button("Add") {
                        let text = message
                        store.edit(person) { $0.messages.append(text) }
                        message = ""
                    }
                    .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
