import AppKit
import SwiftUI

/// Switches between the screens.
struct RootView: View {
    enum Section: String { case captures, jobs, lines, people, todo, sectors, lists }
    @EnvironmentObject private var store: Store
    @AppStorage("section") private var section = Section.captures

    var body: some View {
        Group {
            switch section {
            case .captures: ContentView()
            case .jobs: JobsView()
            case .lines: LinesView()
            case .people: PeopleView()
            case .todo: ToDoView()
            case .sectors: SectorsView()
            case .lists: ListsView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $section) {
                    Text("Saved").tag(Section.captures)
                    Text("Jobs").tag(Section.jobs)
                    Text("JD lines").tag(Section.lines)
                    Text("People").tag(Section.people)
                    Text("To do").tag(Section.todo)
                    Text("Sectors").tag(Section.sectors)
                    Text("Lists").tag(Section.lists)
                }
                .pickerStyle(.segmented)
            }
        }
        .alert("LinkLog", isPresented: Binding(get: { store.problem != nil },
                                               set: { if !$0 { store.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.problem ?? "")
        }
    }
}

struct PeopleView: View {
    /// Industry with titles sorted inside it is the default; every other way is one click away.
    enum Grouping: String, CaseIterable, Identifiable {
        case industryTitle, industry, title, reason, label, stage, status
        var id: String { rawValue }
        var name: String {
            switch self {
            case .industryTitle: return "Industry, then title"
            case .stage: return "Stage"
            case .status: return "Status"
            default: return Facet(rawValue: rawValue)?.name ?? ""
            }
        }
        func group(_ person: Person) -> String {
            switch self {
            case .industryTitle: return person.industry
            case .stage: return person.stage.label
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
                    TableColumn("Stage") { Text($0.stage.label) }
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
                PersonDetail(person: person).id(person.id).frame(height: 290)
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

struct PersonDetail: View {
    @EnvironmentObject private var store: Store
    let person: Person
    @State private var message = ""
    @State private var note = ""
    @State private var noteSector = ""
    @State private var draft = ""
    @State private var isDrafting = false

    /// A date that can be switched on and off.
    private func dateRow(_ title: String, _ date: Date?, _ set: @escaping (Date?) -> Void) -> some View {
        HStack {
            Toggle(title, isOn: Binding(get: { date != nil }, set: { set($0 ? Date().addingTimeInterval(86400) : nil) }))
            if let date {
                DatePicker(title, selection: Binding(get: { date }, set: { set($0) })).labelsHidden()
            }
        }
    }

    @ViewBuilder private var meeting: some View {
        if let step = person.nextStep { Text("Next: \(step.text)").fontWeight(.medium) }
        HStack(spacing: 20) {
            dateRow("Meeting", person.meetingAt) { new in store.edit(person) { $0.meetingAt = new } }
            Toggle("We met", isOn: Binding(get: { person.met }, set: { new in store.edit(person) { $0.met = new } }))
            dateRow("Remind me", person.followUpAt) { new in store.edit(person) { $0.followUpAt = new } }
        }
        Text("Notes on what they told you").font(.subheadline).fontWeight(.semibold)
        ForEach(Array(person.notes.enumerated()), id: \.offset) { index, saved in
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(saved.text).textSelection(.enabled)
                    Text("\(saved.sector.isEmpty ? "No sector" : saved.sector), \(saved.date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Remove") {
                    store.edit(person) { if $0.notes?.indices.contains(index) == true { $0.notes?.remove(at: index) } }
                }
            }
        }
        HStack {
            TextField("Add a note", text: $note, axis: .vertical)
            Picker("Sector", selection: $noteSector) {
                Text("No sector").tag("")
                ForEach(options(.industry), id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .frame(width: 180)
            Button("Add note") {
                let new = PersonNote(text: note, sector: noteSector)
                store.edit(person) { $0.notes = ($0.notes ?? []) + [new] }
                note = ""
            }
            .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onAppear { noteSector = person.industry }
    }

    /// LinkLog only drafts. The user copies, checks and sends the message on LinkedIn.
    @ViewBuilder private var drafting: some View {
        HStack {
            Button(isDrafting ? "Drafting…" : "Draft a message") {
                isDrafting = true
                Task {
                    if let text = await store.draft(for: person) { draft = text }
                    isDrafting = false
                }
            }
            .disabled(isDrafting || !store.canWrite)
            if !draft.isEmpty {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(draft, forType: .string)
                }
            }
            if !store.canWrite { Text("Needs your Groq key in Settings.").font(.caption).foregroundStyle(.secondary) }
        }
        if !draft.isEmpty { TextField("Draft", text: $draft, axis: .vertical).lineLimit(3...10) }
    }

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
                meeting
                drafting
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
                        store.edit(person) { 
                            $0.messages.append(text)
                            $0.messagedAt = Date()
                        }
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
