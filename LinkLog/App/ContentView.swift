import AppKit
import SwiftUI
import UniformTypeIdentifiers

let howTo = "1. In Safari, open a LinkedIn page or a Naukri job.\n2. Click the LinkLog button in the toolbar.\n3. It appears here."

/// Jobs and LinkedIn pages look different, so each has its own detail.
struct SavedDetail: View {
    let capture: Capture
    var body: some View {
        if let job = capture.job {
            JobDetail(capture: capture, job: job).id(capture.id)
        } else {
            CaptureDetail(capture: capture).id(capture.id)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @State private var filter: CaptureKind?
    @State private var selection: UUID?
    @State private var query = ""
    @State private var exporting = false
    @State private var exportDocument = CSVDocument(text: "")

    private var shown: [Capture] {
        store.captures.filter { (filter == nil || $0.kind == filter) && $0.matches(query) }
    }

    /// macOS may not offer the Safari extension when the app runs from its DMG or a temporary copy.
    private var isMisplaced: Bool {
        let path = Bundle.main.bundlePath
        return path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
    }

    private var notice: String? {
        if isMisplaced {
            return "LinkLog isn't running from Applications, so Safari may not find its extension. Quit, drag LinkLog into Applications, and open it from there."
        }
        if store.useGroq && !store.hasKey {
            return "Add your Groq API key in LinkLog > Settings. Until then, text is read on this Mac only."
        }
        return store.groqStatus
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                Picker("Type", selection: $filter) {
                    Text("All types").tag(CaptureKind?.none)
                    ForEach(CaptureKind.allCases) { Text($0.label).tag(CaptureKind?.some($0)) }
                }
                .padding(10)
                if let notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding([.horizontal, .bottom], 10)
                }
                List(shown, selection: $selection) { CaptureRow(capture: $0) }
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 300)
        } detail: {
            if let capture = store.captures.first(where: { $0.id == selection }) {
                SavedDetail(capture: capture)
            } else {
                Text(store.captures.isEmpty ? howTo : "Choose something on the left.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(40)
            }
        }
        .onAppear { selection = selection ?? store.captures.first?.id }
        .onChange(of: store.captures.first?.id) { selection = selection ?? $0 }
        .searchable(text: $query, prompt: "Search everything you saved")
        .toolbar {
            if store.isImporting { ProgressView().controlSize(.small) }
            Button("Export CSV") {
                exportDocument = CSVDocument(text: Library.csv(shown))
                exporting = true
            }
            .disabled(shown.isEmpty)
        }
        .fileExporter(isPresented: $exporting, document: exportDocument,
                      contentType: .commaSeparatedText, defaultFilename: "LinkLog") { result in
            if case .failure(let error) = result { store.problem = error.localizedDescription }
        }
    }
}

struct CaptureRow: View {
    let capture: Capture

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(capture.title).fontWeight(.medium).lineLimit(1)
            Text("\(capture.kind.label), \(capture.capturedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

private struct CaptureDetail: View {
    @EnvironmentObject private var store: Store
    @State private var draft: Capture
    @State private var confirmingDelete = false
    private let saved: Capture

    init(capture: Capture) {
        saved = capture
        _draft = State(initialValue: capture)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let problem = saved.problem { Text(problem).foregroundStyle(.red) }
                if let url = store.imageURL(saved), let image = NSImage(contentsOf: url) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 380)
                        .accessibilityLabel("Screenshot of \(saved.title)")
                        .onTapGesture { NSWorkspace.shared.open(url) }
                        .help("Click to open full size")
                }
                if PageParser.isLinkedIn(saved.url), let page = URL(string: saved.url) {
                    Link("Open on LinkedIn", destination: page)
                }
                Picker("Type", selection: $draft.kind) {
                    ForEach(CaptureKind.allCases) { Text($0.label).tag($0) }
                }
                .frame(maxWidth: 260)
                TextField("Note", text: $draft.note)
                if !saved.summary.isEmpty { Text(saved.summary).textSelection(.enabled) }
                if !saved.topics.isEmpty {
                    Text("Topics: " + saved.topics.joined(separator: ", ")).foregroundStyle(.secondary)
                }
                ForEach($draft.entries) { EntryEditor(entry: $0) }
                DisclosureGroup("All recognised text") {
                    Text(saved.recognisedText.isEmpty ? "No text found." : saved.recognisedText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(20)
        }
        .navigationTitle(saved.title)
        .onChange(of: saved) { draft = $0 } // after saving or reading again
        .toolbar {
            Button("Save changes") { store.save(draft) }
                .keyboardShortcut("s")
                .disabled(draft == saved)
            Button("Read again") { Task { await store.reprocess(draft) } }
                .help("Reads the screenshot again using the chosen type. This replaces the details below.")
            Button("Delete", role: .destructive) { confirmingDelete = true }
        }
        .confirmationDialog("Delete this capture and its screenshot?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { store.delete(saved.id) }
        }
    }
}

private struct EntryEditor: View {
    @Binding var entry: Entry

    private var facts: String {
        var parts = [entry.degree, entry.when].filter { !$0.isEmpty }
        if let n = entry.reactions { parts.append("\(n) reactions") }
        if let n = entry.comments { parts.append("\(n) comments") }
        if let n = entry.reposts { parts.append("\(n) reposts") }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Name", text: $entry.name).font(.headline)
                TextField("Headline", text: $entry.headline)
                if !facts.isEmpty { Text(facts).font(.caption).foregroundStyle(.secondary) }
                TextField("Details", text: $entry.detail, axis: .vertical).lineLimit(1...14)
            }
            .padding(6)
        }
    }
}

struct CSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    var text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        // The marker at the start makes Excel read accented names correctly.
        FileWrapper(regularFileWithContents: Data(("\u{FEFF}" + text).utf8))
    }
}
