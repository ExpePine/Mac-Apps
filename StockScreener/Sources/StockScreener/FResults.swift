import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Your notes on Formula counts results: one per formula + day ("why did it work?") and one per stock on that day.
@MainActor final class FNotes: ObservableObject {
    static let shared = FNotes()
    @Published private(set) var notes: [String: String] = [:]
    private var saveWork: DispatchWorkItem?

    private static var url: URL { HistoryStore.folder.deletingLastPathComponent().appendingPathComponent("formula_notes.json") }
    init() {
        if let d = try? Data(contentsOf: Self.url), let m = try? JSONDecoder().decode([String: String].self, from: d) { notes = m }
    }
    static func key(_ f: String, _ day: String, _ sym: String?) -> String { f + "|" + day + "|" + (sym ?? "") }
    func note(_ f: String, _ day: String, _ sym: String?) -> String { notes[Self.key(f, day, sym)] ?? "" }
    func set(_ f: String, _ day: String, _ sym: String?, _ text: String) {
        let k = Self.key(f, day, sym)
        notes[k] = text.isEmpty ? nil : text
        saveWork?.cancel()
        let w = DispatchWorkItem { [notes] in
            if let d = try? JSONEncoder().encode(notes) { try? d.write(to: Self.url, options: .atomic) }
        }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }
    func binding(_ f: String, _ day: String, _ sym: String?) -> Binding<String> {
        Binding(get: { self.note(f, day, sym) }, set: { self.set(f, day, sym, $0) })
    }
}

/// Which formula the "All days" window shows.
@MainActor final class FResults: ObservableObject {
    static let shared = FResults()
    @Published var formulaKey = ""
    @Published var title = ""
    @Published var external: [String: [String]?]?          // a study's own days (Expe Pine) instead of Formula counts
    /// A study's days when the popup belongs to EXPE PINE (its key starts "expe|"); Formula counts' come from its own counts.
    func dayCounts(_ key: String) -> [String: [String]?]? {
        guard key.hasPrefix("expe|"), let id = UUID(uuidString: String(key.dropFirst(5))),
              let s = ExpeCenter.shared.studies.first(where: { $0.id == id }) else { return nil }
        return s.byDay.mapValues { Optional($0) }
    }
    @Published var version = 0                              // bumps on every open, so the window rebuilds even for the same formula
    func open(_ key: String, title: String, counts: [String: [String]?]? = nil) {
        formulaKey = key; self.title = title; external = counts; version += 1
    }
}

/// Every day's stocks for one formula in one sortable table — returns after 5 / 15 / 30 days, till date, best,
/// worst — with your notes, and an export for Excel.
struct FResultsView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var fr = FResults.shared
    @ObservedObject private var c = FormulaDaysCenter.shared
    @ObservedObject private var notes = FNotes.shared
    @State private var rows: [R] = []
    @State private var order = [KeyPathComparator(\R.day, order: .reverse)]
    @State private var search = ""
    @State private var only = "All"
    @State private var building = false
    @State private var buildTotal = 0

    struct R: Identifiable {
        let day: String, symbol: String
        let close: Double, r5: Double, r15: Double, r30: Double, now: Double, best: Double, worst: Double
        var id: String { day + "|" + symbol }
    }

    var body: some View {
        let shown = filtered
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(shown.count) signals · \(Set(shown.map(\.day)).count) days").font(.headline)
                    Text(fr.title).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                TextField("Search stock or note", text: $search).frame(width: 180)
                Picker("", selection: $only) {
                    Text("All").tag("All"); Text("With notes").tag("Notes"); Text("Worked (till date > 0)").tag("Up"); Text("Didn't work").tag("Down")
                }.fixedSize()
                Button { export(shown) } label: { Label("Export for Excel", systemImage: "square.and.arrow.up") }
            }
            summary(shown)
            Table(shown, sortOrder: $order) {
                TableColumn("Day", value: \.day) { r in Text(r.day).monospacedDigit() }.width(86)
                TableColumn("Stock", value: \.symbol) { r in
                    Button(r.symbol) { vm.openChart(r.symbol, queue: shown.map(\.symbol), goTo: r.day, openWindow: openWindow) }.buttonStyle(.link)
                }.width(110)
                TableColumn("5d", value: \.r5) { r in pctText(r.r5) }.width(60)
                TableColumn("15d", value: \.r15) { r in pctText(r.r15) }.width(60)
                TableColumn("30d", value: \.r30) { r in pctText(r.r30) }.width(60)
                TableColumn("Till date", value: \.now) { r in pctText(r.now) }.width(70)
                TableColumn("Best", value: \.best) { r in pctText(r.best) }.width(60)
                TableColumn("Worst", value: \.worst) { r in pctText(r.worst) }.width(60)
                TableColumn("Stock note") { r in
                    TextField("", text: notes.binding(fr.formulaKey, r.day, r.symbol)).textFieldStyle(.plain)
                }
                TableColumn("Day note") { r in
                    TextField("", text: notes.binding(fr.formulaKey, r.day, nil)).textFieldStyle(.plain).foregroundStyle(.secondary)
                }
            }
            Text("Click a column to sort. Returns are from that day's close (Yahoo closes, else NSE); blank = not that many days yet. Notes save as you type and are shared with the day popup.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(12)
        .task(id: fr.version) { await build() }
        .overlay { if building { ProgressView("Working out \(buildTotal) signals…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)) } }
    }

    private var filtered: [R] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return rows.filter { r in
            let sn = notes.note(fr.formulaKey, r.day, r.symbol), dn = notes.note(fr.formulaKey, r.day, nil)
            if !q.isEmpty, !r.symbol.lowercased().contains(q), !sn.lowercased().contains(q), !dn.lowercased().contains(q) { return false }
            switch only {
            case "Notes": return !sn.isEmpty || !dn.isEmpty
            case "Up": return !r.now.isNaN && r.now > 0
            case "Down": return !r.now.isNaN && r.now <= 0
            default: return true
            }
        }.sorted(using: order)
    }

    private func summary(_ rs: [R]) -> some View {
        func avg(_ v: [Double]) -> String {
            let x = v.filter { !$0.isNaN }
            guard !x.isEmpty else { return "—" }
            return String(format: "%+.1f%%", x.reduce(0, +) / Double(x.count) * 100) + " · \(x.filter { $0 > 0 }.count)/\(x.count) up"
        }
        return HStack(spacing: 16) {
            Text("5d \(avg(rs.map(\.r5)))"); Text("15d \(avg(rs.map(\.r15)))"); Text("30d \(avg(rs.map(\.r30)))")
            Text("Till date \(avg(rs.map(\.now)))"); Text("Best \(avg(rs.map(\.best)))"); Text("Worst \(avg(rs.map(\.worst)))")
        }
        .font(.caption.monospacedDigit())
    }

    private func num(_ v: Double) -> String { v.isNaN ? "—" : String(format: "%.2f", v) }
    private func pctText(_ v: Double) -> some View {
        Text(v.isNaN ? "—" : String(format: "%+.1f%%", v * 100)).monospacedDigit()
            .foregroundStyle(v.isNaN ? Color.secondary : (v > 0 ? Color.green : (v < 0 ? Color.red : Color.secondary)))
    }

    /// Worked out in small steps so the window opens straight away, even for thousands of signals.
    private func build() async {
        let byDay = fr.external ?? c.counts[fr.formulaKey] ?? [:]
        let last = fr.external == nil ? c.days.last : DeliveryCenter.shared.book.days.last
        buildTotal = byDay.values.reduce(0) { $0 + ($1?.count ?? 0) }
        building = true
        defer { building = false }
        var out: [R] = []
        var n = 0
        for (day, v) in byDay {
            guard let syms = v else { continue }
            for s in syms {
                n += 1
                if n % 150 == 0 { await Task.yield(); if Task.isCancelled { return } }
                let x = DayStocksView.compute(vm, s, day: day, isToday: day == last)
                func d(_ o: Double?) -> Double { o ?? .nan }
                out.append(R(day: day, symbol: s, close: d(x.price), r5: d(x.r5), r15: d(x.r15), r30: d(x.r30),
                             now: d(x.now), best: d(x.best), worst: d(x.worst)))
            }
        }
        rows = out
    }

    /// CSV (opens in Excel / Numbers): one row per stock per day, with both notes.
    private func export(_ rs: [R]) {
        func pc(_ v: Double) -> String { v.isNaN ? "" : String(format: "%.2f", v * 100) }
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var lines = ["Day,Stock,Close,5d %,15d %,30d %,Till date %,Best %,Worst %,Stock note,Day note"]
        for r in rs {
            lines.append([r.day, r.symbol, r.close.isNaN ? "" : String(format: "%.2f", r.close), pc(r.r5), pc(r.r15), pc(r.r30),
                          pc(r.now), pc(r.best), pc(r.worst), q(notes.note(fr.formulaKey, r.day, r.symbol)),
                          q(notes.note(fr.formulaKey, r.day, nil))].joined(separator: ","))
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Formula results \(c.days.last ?? "").csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        if panel.runModal() == .OK, let u = panel.url {
            try? lines.joined(separator: "\n").write(to: u, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(u)
        }
    }
}
