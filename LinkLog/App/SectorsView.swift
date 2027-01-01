import SwiftUI

/// What people say is happening in each sector, with who said it and when.
struct SectorsView: View {
    @EnvironmentObject private var store: Store
    @State private var sector: String?
    @State private var title: String?
    @State private var isSummarizing = false
    @State private var exporting = false
    @State private var exportDocument = CSVDocument(text: "")

    private var insights: [Insight] { store.insights.filter { title == nil || $0.title == title } }

    var body: some View {
        let insights = insights
        let counts = Dictionary(grouping: insights, by: \.sector).mapValues(\.count)
        NavigationSplitView {
            VStack(spacing: 0) {
                Picker("Said by", selection: $title) {
                    Text("Anyone").tag(String?.none)
                    ForEach(Set(store.insights.map(\.title)).subtracting([""]).sorted(), id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .padding(10)
                List(counts.keys.sorted(), id: \.self, selection: $sector) { name in
                    Text("\(name) (\(counts[name] ?? 0))")
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 250)
        } detail: {
            if let sector {
                detail(sector, insights.filter { $0.sector == sector })
            } else {
                Text(store.insights.isEmpty
                     ? "Nothing yet. Capture posts and conversations, or add notes to people after you talk to them."
                     : "Choose a sector.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(40)
            }
        }
        .toolbar {
            Button("Export CSV") {
                exportDocument = CSVDocument(text: Insights.csv(insights))
                exporting = true
            }
            .disabled(insights.isEmpty)
        }
        .fileExporter(isPresented: $exporting, document: exportDocument,
                      contentType: .commaSeparatedText, defaultFilename: "LinkLog sectors") { result in
            if case .failure(let error) = result { store.problem = error.localizedDescription }
        }
    }

    private func detail(_ sector: String, _ items: [Insight]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(sector).font(.title2).fontWeight(.semibold)
                    Spacer()
                    Button(isSummarizing ? "Summarizing…" : "Summarize") {
                        isSummarizing = true
                        Task {
                            await store.summarize(sector, items)
                            isSummarizing = false
                        }
                    }
                    .disabled(isSummarizing || items.isEmpty || !store.canWrite)
                    .help("Groq summarizes the newest \(Insights.summaryLimit) points shown below.")
                }
                if let summary = store.summaries[sector] {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(summary.text).textSelection(.enabled)
                            Text("Written by Groq on \(summary.madeAt.formatted(date: .abbreviated, time: .shortened)) from \(summary.sources.count) points. Check it against them.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            DisclosureGroup("Numbered points it used") {
                                ForEach(Array(summary.sources.enumerated()), id: \.offset) { index, source in
                                    Text("[\(index + 1)] \(source)")
                                        .font(.caption)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                    }
                }
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.point).textSelection(.enabled)
                        Text([item.byline, item.title].filter { !$0.isEmpty }.joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
