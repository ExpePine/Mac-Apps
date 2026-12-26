import SwiftUI
import Charts

/// EXPE PINE: studies built from your own signal dates in a Google Sheet tab. Each row: column A = stock, B = a dummy
/// number, then the dates as day, month, year in threes (a date can repeat). Each date = your condition(s) came true
/// for that stock that day. A study = one tab link; Re-import picks up the dates you've added since.
/// The analysis is Formula counts' for those days: signals per day, how they did after, big-move lift, notes.
struct ExpeStudy: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var link: String
    var tab: String? = "Sheet20"                 // which tab, when the link doesn't point at one (no gid=)
    var byDay: [String: [String]] = [:]          // day → stocks
    var imported: Date?
    var signals: Int { byDay.values.reduce(0) { $0 + $1.count } }
}

@MainActor final class ExpeCenter: ObservableObject {
    static let shared = ExpeCenter()
    @Published var studies: [ExpeStudy] = [] { didSet { if studies != oldValue { save() } } }
    @Published var status = ""
    @Published var busy = false

    private static var url: URL { HistoryStore.folder.deletingLastPathComponent().appendingPathComponent("expe_pine.json") }
    init() {
        if let d = try? Data(contentsOf: Self.url), let s = try? JSONDecoder().decode([ExpeStudy].self, from: d) { studies = s }
    }
    private func save() { if let d = try? JSONEncoder().encode(studies) { try? d.write(to: Self.url, options: .atomic) } }

    /// One CSV line → cells (quotes respected: Google writes "2,026.00" with the comma inside quotes).
    static func cells(_ line: Substring) -> [String] {
        var out: [String] = [], cur = "", q = false
        var it = line.makeIterator()
        while let ch = it.next() {
            if ch == "\"" { q.toggle() } else if ch == "," && !q { out.append(cur); cur = "" } else { cur.append(ch) }
        }
        out.append(cur)
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }
    /// "2,026.00" → 2026; "∅" / blank → nil.
    static func int(_ s: String) -> Int? {
        Double(s.replacingOccurrences(of: ",", with: "")).flatMap { $0.isFinite ? Int($0.rounded()) : nil }
    }

    /// Row: A = stock, then (after any other columns, e.g. a scrape date) the dummy 1, then day, month, year in threes.
    /// "TCS, 12/25/2026, 1, 3, 8, 2026, OK, https…" → TCS on 2026-08-03. "∅" dates are skipped.
    static func parse(_ text: String) -> (byDay: [String: [String]], rows: Int, bad: Int) {
        var out: [String: Set<String>] = [:]
        var rows = 0, bad = 0
        for line in text.split(whereSeparator: \.isNewline) {
            let c = cells(line)
            guard c.count >= 5 else { continue }
            let sym = SymbolBook.clean(c[0])
            guard !sym.isEmpty, let j = (1..<c.count).first(where: { int(c[$0]) == 1 && !c[$0].contains("/") }) else { continue }
            rows += 1
            // every day, month, year three in the rest of the row (side by side, or further right past OK / links)
            var i = j + 1
            while i + 2 < c.count {
                guard let d = int(c[i]), let m = int(c[i + 1]), var y = int(c[i + 2]) else { i += 1; continue }
                if y < 100 { y += 2000 }
                if (1...31).contains(d), (1...12).contains(m), (1990...2100).contains(y) {
                    out[String(format: "%04d-%02d-%02d", y, m, d), default: []].insert(sym)
                    i += 3
                } else { bad += 1; i += 1 }
            }
        }
        return (out.mapValues { $0.sorted() }, rows, bad)
    }

    func importStudy(_ id: UUID) {
        guard let i = studies.firstIndex(where: { $0.id == id }), var u = SheetService.csvURL(from: studies[i].link) else {
            status = "⚠ That doesn't look like a Google Sheet link"; return
        }
        // a link without gid= opens the first tab: ask for the tab by name instead
        if let t = studies[i].tab?.trimmingCharacters(in: .whitespaces), !t.isEmpty, !studies[i].link.contains("gid="),
           var c = URLComponents(url: u, resolvingAgainstBaseURL: false) {
            c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: "sheet", value: t)]
            if let x = c.url { u = x }
        }
        busy = true; status = "Importing \(studies[i].name)…"
        Task {
            defer { busy = false }
            do {
                let r = try await SheetService.fetch(from: u)
                let text = String(data: r.raw, encoding: .utf8) ?? ""
                let p = Self.parse(text)
                guard let k = studies.firstIndex(where: { $0.id == id }) else { return }
                studies[k].byDay = p.byDay; studies[k].imported = Date()
                status = "\(studies[k].name): \(p.rows) stocks, \(studies[k].signals) signals on \(p.byDay.count) days"
                    + (p.bad > 0 ? " · \(p.bad) dates skipped (not a real date)" : "")
            } catch { status = "⚠ Import failed: \(error.localizedDescription) — is the sheet shared “anyone with the link”?" }
        }
    }
}

struct ExpePineView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var ec = ExpeCenter.shared
    @State private var selected: UUID?
    @State private var newName = ""
    @AppStorage("expe.link") private var newLink = ""          // the one sheet + tab you keep updating (kept on this Mac only)
    @AppStorage("expe.tab") private var newTab = "Sheet20"
    @State private var popDay: String?
    @State private var stats: Stats?
    @AppStorage("lead.gain") private var leadGain = 30.0
    @AppStorage("lead.within") private var leadWithin = 22
    @AppStorage("lead.lookback") private var leadLookback = 60

    struct Stats {
        var rows: [(String, Double?, Double?, Int, Int)] = []     // horizon, avg, median, up, n
        var lift: LeadMath.Result?
        var baseRate: Double?
    }

    private var study: ExpeStudy? { ec.studies.first { $0.id == selected } ?? ec.studies.first }

    var body: some View {
        HSplitView {
            sidebar.frame(minWidth: 230, idealWidth: 260, maxWidth: 340)
            detail.frame(minWidth: 640)
        }
        .onAppear { if selected == nil { selected = ec.studies.first?.id } }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("EXPE PINE studies").font(.headline)
            List(selection: $selected) {
                ForEach(ec.studies) { s in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.name).lineLimit(1)
                        Text("\(s.signals) signals · \(s.byDay.count) days").font(.caption2).foregroundStyle(.secondary)
                    }
                    .tag(s.id)
                    .contextMenu { Button("Delete study", role: .destructive) { ec.studies.removeAll { $0.id == s.id } } }
                }
            }
            Divider()
            Text("Your sheet (set once)").font(.caption.bold())
            TextField("Sheet link", text: $newLink).textFieldStyle(.roundedBorder)
            TextField("Tab name", text: $newTab).textFieldStyle(.roundedBorder)
            Divider()
            Text("New study = the dates in the sheet right now, saved under a name").font(.caption.bold())
            TextField("Name, e.g. LINE_STEPS test", text: $newName).textFieldStyle(.roundedBorder)
            Button("Import as a new study") {
                let s = ExpeStudy(name: newName.isEmpty ? "Study \(ec.studies.count + 1)" : newName, link: newLink, tab: newTab)
                ec.studies.append(s); selected = s.id; ec.importStudy(s.id); newName = ""; newLink = ""
            }
            .disabled(newLink.trimmingCharacters(in: .whitespaces).isEmpty)
            Text("Rows: A = stock, then the dummy 1 and day, month, year (more threes after it if a stock has several dates). Rows with ∅ have no date and are skipped.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
    }

    @ViewBuilder private var detail: some View {
        if let s = study {
            let perDay: [String: [String]?] = s.byDay.mapValues { Optional($0) }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(s.name).font(.title3.bold())
                    Spacer()
                    if ec.busy { ProgressView().controlSize(.small) }
                    Button("Update from sheet") { ec.importStudy(s.id) }.disabled(ec.busy)
                        .help("Replace this study's dates with what's in the sheet now (notes are kept). For a new experiment, use Import as a new study instead.")
                    Button { FResults.shared.open("expe|" + s.id.uuidString, title: s.name, counts: perDay); openWindow(id: "fresults") } label: {
                        Label("All days in a table", systemImage: "tablecells")
                    }.disabled(s.byDay.isEmpty)
                }
                if !ec.status.isEmpty { Text(ec.status).font(.caption).foregroundStyle(ec.status.hasPrefix("⚠") ? .red : .secondary) }
                let days = s.byDay.keys.sorted()
                Text(days.isEmpty ? "No dates yet — Re-import" : "\(s.signals) signals · \(Set(s.byDay.values.joined()).count) stocks · \(days.first!) → \(days.last!)" + (s.imported.map { " · imported \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
                Chart(days, id: \.self) { d in
                    BarMark(x: .value("Day", d), y: .value("Signals", s.byDay[d]?.count ?? 0)).foregroundStyle(Color.accentColor)
                }
                .chartXAxis(.hidden)
                .chartOverlay { proxy in
                    GeometryReader { g in
                        Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { loc in
                            if let d: String = proxy.value(atX: loc.x - g[proxy.plotAreaFrame].origin.x) { popDay = d }
                        }
                    }
                }
                .frame(height: 150)
                Text("Click a bar for that day's stocks, how they did after, and your notes.").font(.caption2).foregroundStyle(.secondary)
                statsView
                Spacer()
            }
            .padding(12)
            .task(id: "\(s.id)|\(s.signals)|\(leadGain)|\(leadWithin)") { stats = nil; stats = compute(s) }
            .sheet(item: Binding(get: { popDay.map { DayID(day: $0) } }, set: { popDay = $0?.day })) { p in
                DayStocksView(day: p.day, isToday: p.day == DeliveryCenter.shared.book.days.last, formulaKey: "expe|" + s.id.uuidString,
                              formula: s.name, symbols: s.byDay[p.day] ?? [], close: { popDay = nil })
                    .environmentObject(vm)
            }
        } else {
            Text("Add a study: give it a name and paste the sheet tab's link.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    struct DayID: Identifiable { let day: String; var id: String { day } }

    @ViewBuilder private var statsView: some View {
        if let st = stats {
            VStack(alignment: .leading, spacing: 6) {
                Text("Did they work?").font(.caption.bold())
                HStack(spacing: 18) {
                    ForEach(st.rows, id: \.0) { r in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.0).font(.caption2).foregroundStyle(.secondary)
                            Text(FSuccessMath.pct(r.1)).font(.callout.monospacedDigit().bold()).foregroundStyle(FSuccessMath.color(r.1))
                            Text("median \(FSuccessMath.pct(r.2))").font(.caption2).foregroundStyle(.secondary)
                            Text(r.4 == 0 ? "no data yet" : "\(r.3)/\(r.4) up · \(Int((Double(r.3) / Double(r.4) * 100).rounded()))%").font(.caption2)
                        }
                    }
                }
                if let l = st.lift {
                    Text("Big moves (≥\(Int(leadGain))% within \(leadWithin) days, same settings as Formula counts)").font(.caption.bold())
                    Text("Lift \(l.lift.map { String(format: "%.1f×", $0) } ?? "—") · precision \(l.precision.map { String(format: "%.1f%%", $0) } ?? "—") (chance \(st.baseRate.map { String(format: "%.1f%%", $0) } ?? "—")) · caught \(l.caught) of \(l.events) moves · median \(l.median.map { String(format: "%.0f", $0) } ?? "—") days before")
                        .font(.caption.monospacedDigit())
                    Text("Lift = how much more often a big move followed your dates than any random stock-day. Precision = share of your signals followed by a big move.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(8)
            .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
        } else if study?.byDay.isEmpty == false {
            HStack { ProgressView().controlSize(.small); Text("Working out results…").font(.caption) }
        }
    }

    private func compute(_ s: ExpeStudy) -> Stats {
        var st = Stats()
        let last = DeliveryCenter.shared.book.days.last
        var all: [DayStocksView.Row] = []
        for (d, syms) in s.byDay { for x in syms { all.append(DayStocksView.compute(vm, x, day: d, isToday: d == last)) } }
        func row(_ name: String, _ f: (DayStocksView.Row) -> Double?) -> (String, Double?, Double?, Int, Int) {
            let v = all.compactMap(f).sorted()
            guard !v.isEmpty else { return (name, nil, nil, 0, 0) }
            let med = v.count % 2 == 1 ? v[v.count / 2] : (v[v.count / 2 - 1] + v[v.count / 2]) / 2
            return (name, v.reduce(0, +) / Double(v.count), med, v.filter { $0 > 0 }.count, v.count)
        }
        st.rows = [row("5 days", \.r5), row("15 days", \.r15), row("30 days", \.r30), row("Till date", \.now), row("Best", \.best), row("Worst", \.worst)]
        let days = s.byDay.keys.sorted()
        if let a = days.first, let b = days.last {
            let axis = DeliveryCenter.shared.book.days.filter { $0 >= a && $0 <= b }
            let lm = LeadMath(vm: vm, days: axis.isEmpty ? days : axis, gain: leadGain, within: max(1, leadWithin))
            st.lift = lm.stats(s.byDay.mapValues { Optional($0) }, lookback: leadLookback)
            st.baseRate = lm.baseRate
        }
        return st
    }
}
