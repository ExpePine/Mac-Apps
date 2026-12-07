import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Saved copies of the Formula counts table — the numbers as they were on the day you saved them, with the
/// settings behind them — so you can look back at how your formulas did, or paste them elsewhere.
struct FCountsSnapshot: Codable, Identifiable {
    struct Row: Codable {
        var formula: String              // "3F · M_DELSMA>90+DELSMA>99"
        var source: String
        var signals: Int, full: Int
        var avg: Double?, median: Double?, win: Double?, best: Double?, worst: Double?
        var leadMedian: Double?, caught: Int, events: Int, precision: Double?, lift: Double?
        var counts: [String: Int]        // day → stocks (missing = "—")
    }
    var id = UUID()
    var savedAt = Date()
    var note = ""
    var days: [String]
    var lookBack: Int, horizon: Int
    var forward: Bool
    var also: String
    var leadGain: Double, leadWithin: Int
    var rows: [Row]

    var title: String {
        let f = DateFormatter(); f.dateFormat = "d MMM yyyy, HH:mm"
        return f.string(from: savedAt) + (note.isEmpty ? "" : " — " + note)
    }
    var settingsLine: String {
        "\(forward ? "Forward from" : "Look back") \(lookBack) days · success after \(horizon) days · moves ≥\(Int(leadGain))% in \(leadWithin) days"
            + (also.isEmpty ? "" : " · also require: \(also)")
    }

    /// Tab-separated, ready to paste into Numbers / Excel / Google Sheets.
    func tsv(withDays: Bool = true) -> String {
        func p(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "" }
        var head = ["Formula", "Source", "Signals", "Full", "Avg %", "Median %", "Up %", "Best %", "Worst %",
                    "Lead d", "Caught", "Moves", "Precision %", "Lift"]
        if withDays { head += days }
        var out = ["Formula counts · \(title)", settingsLine, "", head.joined(separator: "\t")]
        for r in rows {
            var c = [r.formula, r.source, "\(r.signals)", "\(r.full)", p(r.avg.map { $0 * 100 }), p(r.median.map { $0 * 100 }),
                     p(r.win.map { $0 * 100 }), p(r.best.map { $0 * 100 }), p(r.worst.map { $0 * 100 }),
                     p(r.leadMedian), "\(r.caught)", "\(r.events)", p(r.precision), p(r.lift)]
            if withDays { c += days.map { d in r.counts[d].map(String.init) ?? "" } }
            out.append(c.joined(separator: "\t"))
        }
        return out.joined(separator: "\n")
    }
}

@MainActor final class FCountsSnapshots: ObservableObject {
    static let shared = FCountsSnapshots()
    @Published private(set) var list: [FCountsSnapshot] = []
    private static var url: URL { AppFolders.base.appendingPathComponent("fcounts_snapshots.json") }

    init() {
        if let d = try? Data(contentsOf: Self.url), let l = try? JSONDecoder().decode([FCountsSnapshot].self, from: d) { list = l }
    }
    func add(_ s: FCountsSnapshot) { list.insert(s, at: 0); save() }
    func remove(_ id: UUID) { list.removeAll { $0.id == id }; save() }
    func rename(_ id: UUID, _ note: String) { if let i = list.firstIndex(where: { $0.id == id }) { list[i].note = note; save() } }
    private func save() {
        try? FileManager.default.createDirectory(at: AppFolders.base, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: Self.url, options: .atomic) }
    }

    static func copy(_ s: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
    }

    static func export(_ s: FCountsSnapshot) {
        let p = NSSavePanel()
        p.allowedContentTypes = [.commaSeparatedText]
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmm"
        p.nameFieldStringValue = "formula_counts_\(f.string(from: s.savedAt)).csv"
        guard p.runModal() == .OK, let url = p.url else { return }
        // CSV: tabs → commas, quoting fields that contain commas
        let csv = s.tsv().split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.split(separator: "\t", omittingEmptySubsequences: false).map { f -> String in
                let v = String(f)
                return v.contains(",") || v.contains("\"") ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v
            }.joined(separator: ",")
        }.joined(separator: "\n")
        try? csv.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// The saved copies: list on the left, the chosen one's table on the right.
struct FCountsSnapshotsView: View {
    @ObservedObject private var store = FCountsSnapshots.shared
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: UUID?
    @State private var confirmDelete: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Saved Formula counts").font(.title3.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if store.list.isEmpty {
                Text("Nothing saved yet — press \u{201C}Save results\u{201D} in Formula counts.").foregroundStyle(.secondary)
                Spacer()
            } else {
                HSplitView {
                    List(store.list, selection: $chosen) { s in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title).font(.callout)
                            Text("\(s.rows.count) formulas · \(s.days.first.map { String($0.suffix(5)) } ?? "")–\(s.days.last.map { String($0.suffix(5)) } ?? "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(s.id)
                    }
                    .frame(minWidth: 220, maxWidth: 300)
                    detail.frame(minWidth: 520)
                }
            }
        }
        .padding(14)
        .frame(minWidth: 860, minHeight: 520)
        .onAppear { if chosen == nil { chosen = store.list.first?.id } }
        .confirmationDialog("Delete this saved copy?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) { if let id = confirmDelete { store.remove(id); chosen = store.list.first?.id }; confirmDelete = nil }
        }
    }

    @ViewBuilder private var detail: some View {
        if let s = store.list.first(where: { $0.id == chosen }) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Note (what you were testing)", text: Binding(get: { s.note }, set: { store.rename(s.id, $0) }))
                    .textFieldStyle(.roundedBorder)
                Text(s.settingsLine).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Copy table") { FCountsSnapshots.copy(s.tsv(withDays: false)) }
                        .help("Formula, signals, avg, median, up, best, worst, lead, caught, precision, lift — tab-separated for a spreadsheet")
                    Button("Copy with daily counts") { FCountsSnapshots.copy(s.tsv()) }
                    Button("Export CSV…") { FCountsSnapshots.export(s) }
                    Spacer()
                    Button(role: .destructive) { confirmDelete = s.id } label: { Label("Delete", systemImage: "trash") }
                }
                ScrollView([.vertical, .horizontal]) {
                    Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 3) {
                        GridRow {
                            ForEach(["Formula", "Signals", "Avg", "Median", "Up", "Best", "Worst", "Lead d", "Caught", "Precision", "Lift"], id: \.self) {
                                Text($0).font(.caption.bold()).foregroundStyle(.secondary)
                            }
                        }
                        ForEach(Array(s.rows.enumerated()), id: \.offset) { _, r in
                            GridRow {
                                Text(r.formula).font(.caption.monospaced()).lineLimit(1).frame(maxWidth: 300, alignment: .leading)
                                Text("\(r.signals)")
                                Text(FSuccessMath.pct(r.avg)).foregroundStyle(FSuccessMath.color(r.avg))
                                Text(FSuccessMath.pct(r.median)).foregroundStyle(FSuccessMath.color(r.median))
                                Text(r.win.map { String(format: "%.0f%%", $0 * 100) } ?? "—")
                                Text(FSuccessMath.pct(r.best)).foregroundStyle(.green)
                                Text(FSuccessMath.pct(r.worst)).foregroundStyle(.red)
                                Text(r.leadMedian.map { String(format: "%.0f", $0) } ?? "—")
                                Text(r.events > 0 ? "\(r.caught)/\(r.events)" : "—")
                                Text(r.precision.map { String(format: "%.1f%%", $0) } ?? "—")
                                Text(r.lift.map { String(format: "%.2f×", $0) } ?? "—")
                                    .foregroundStyle((r.lift ?? 1) >= 1.5 ? Color.green : ((r.lift ?? 1) < 1 ? Color.red : Color.primary))
                            }
                            .font(.caption.monospacedDigit())
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } else {
            Text("Choose a saved copy").foregroundStyle(.secondary)
        }
    }
}
