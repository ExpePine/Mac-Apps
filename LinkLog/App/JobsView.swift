import AppKit
import SwiftUI

struct JobsView: View {
    @EnvironmentObject private var store: Store
    @State private var status: JobStatus?
    @State private var selection: UUID?
    @State private var query = ""
    @State private var exporting = false
    @State private var exportDocument = CSVDocument(text: "")

    private var shown: [Capture] {
        store.captures.filter { $0.kind == .job && (status == nil || ($0.jobStatus ?? .saved) == status) && $0.matches(query) }
            .sorted { $0.capturedAt > $1.capturedAt }
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                Picker("Status", selection: $status) {
                    Text("All").tag(JobStatus?.none)
                    ForEach(JobStatus.allCases) { Text($0.label).tag(JobStatus?.some($0)) }
                }
                .padding(10)
                List(shown, selection: $selection) { capture in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(capture.title).fontWeight(.medium).lineLimit(1)
                        Text([capture.job?.company ?? "", (capture.jobStatus ?? .saved).label].filter { !$0.isEmpty }.joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                }
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 300)
        } detail: {
            if let capture = store.captures.first(where: { $0.id == selection }) {
                SavedDetail(capture: capture)
            } else {
                Text(shown.isEmpty ? howTo : "Choose a job on the left.").foregroundStyle(.secondary).padding(40)
            }
        }
        .searchable(text: $query, prompt: "Search jobs and skills")
        .toolbar {
            Button("Export CSV") {
                exportDocument = CSVDocument(text: Library.jobsCSV(shown))
                exporting = true
            }
            .disabled(shown.isEmpty)
        }
        .fileExporter(isPresented: $exporting, document: exportDocument,
                      contentType: .commaSeparatedText, defaultFilename: "LinkLog jobs") { result in
            if case .failure(let error) = result { store.problem = error.localizedDescription }
        }
    }
}

struct JobDetail: View {
    @EnvironmentObject private var store: Store
    let capture: Capture
    let job: Job
    @State private var note = ""
    @State private var confirmingDelete = false

    /// People from LinkedIn captures whose headline names this company.
    private var contacts: [Person] {
        let company = job.company.lowercased()
        return company.count < 3 ? [] : store.people.filter { $0.headline.lowercased().contains(company) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(job.title).font(.title2).fontWeight(.semibold).textSelection(.enabled)
                Text(job.facts).foregroundStyle(.secondary)
                HStack {
                    Picker("Status", selection: Binding(get: { capture.jobStatus ?? .saved }, set: { new in
                        var changed = capture
                        changed.jobStatus = new
                        store.save(changed)
                    })) {
                        ForEach(JobStatus.allCases) { Text($0.label).tag($0) }
                    }
                    .frame(maxWidth: 220)
                    if PageParser.isNaukri(capture.url), let page = URL(string: capture.url) { Link("Open on Naukri", destination: page) }
                    Button("Copy description") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("\(job.title)\n\(job.facts)\n\n\(job.description)", forType: .string)
                    }
                }
                if !contacts.isEmpty {
                    Text("People you saved at \(job.company)").fontWeight(.semibold)
                    ForEach(contacts) { Text("\($0.name), \($0.stage.label.lowercased())") }
                }
                if !job.skills.isEmpty { Text("Skills: " + job.skills.joined(separator: ", ")).textSelection(.enabled) }
                HStack {
                    TextField("Note", text: $note, axis: .vertical)
                    Button("Save note") {
                        var changed = capture
                        changed.note = note
                        store.save(changed)
                    }
                    .disabled(note == capture.note)
                }
                Text(job.description).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(20)
        }
        .onAppear { note = capture.note }
        .toolbar { Button("Delete", role: .destructive) { confirmingDelete = true } }
        .confirmationDialog("Delete this job?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { store.delete(capture.id) }
        }
    }
}
