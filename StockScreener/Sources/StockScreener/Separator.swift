import SwiftUI

/// Separator: paste a list of stocks (and, if you like, a list to compare against). For each stock the Timeback
/// machine finds when your events began; then the sequences (single events, pairs A → B, triples A → B → C, each
/// step within the gap) that the most stocks share — or that separate your list from the other one.
struct SeparatorView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("sep.group") private var groupRaw = ""
    @AppStorage("sep.against") private var againstRaw = ""
    @AppStorage("tb.conds") private var condsRaw = "LINE_STEPS = 4\nDELSMA > 60"
    @AppStorage("sep.lookback") private var lookback = 132
    @AppStorage("sep.gap") private var gap = 22
    @AppStorage("sep.endOnHigh") private var endOnHigh = true
    @State private var end = Date()
    @State private var busy: String?
    @State private var rows: [Pattern] = []
    @State private var note: String?
    @State private var task: Task<Void, Never>?

    struct Pattern: Identifiable {
        let steps: [Int]                  // event indexes in order
        let inGroup: [String], inOther: [String]
        let nGroup: Int, nOther: Int
        var id: String { steps.map(String.init).joined(separator: ">") }
        var pg: Double { nGroup == 0 ? 0 : Double(inGroup.count) / Double(nGroup) * 100 }
        var po: Double? { nOther == 0 ? nil : Double(inOther.count) / Double(nOther) * 100 }
        var score: Double { po.map { pg - $0 } ?? pg }
    }

    static func symbols(_ raw: String) -> [String] {
        var seen = Set<String>()
        return raw.components(separatedBy: CharacterSet(charactersIn: ",;\n\t "))
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).uppercased() }
            .filter { !$0.isEmpty && $0 != "SYMBOL" && seen.insert($0).inserted }
    }
    private var events: [String] { TimeBack.events(condsRaw) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("⟂ Separator").font(.title2.bold())
            Text("Paste stocks (CSV, one per line or comma-separated — the Copy CSV buttons in Formula counts and Pure counts give you this). The Timeback machine runs on each; the table shows the sequences most of them share, or — with a second list — the ones that separate the two.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top) {
                box("Your stocks (\(Self.symbols(groupRaw).count))", $groupRaw)
                box("Compare against — optional (\(Self.symbols(againstRaw).count))", $againstRaw)
                box("Events (\(events.count)) — shared with the Timeback machine", $condsRaw)
            }
            HStack {
                DatePicker("End date", selection: $end, displayedComponents: .date).frame(width: 220)
                Toggle("each stock ends on its high", isOn: $endOnHigh).toggleStyle(.checkbox)
                Picker("Look back", selection: $lookback) { ForEach([44, 66, 132, 250], id: \.self) { Text("\($0) days").tag($0) } }.frame(width: 180)
                Stepper("steps within \(gap) days", value: $gap, in: 1...120).fixedSize()
                Button(busy == nil ? "Find separator" : "Stop") {
                    if busy != nil { task?.cancel(); busy = nil } else { task = Task { await run() } }
                }.keyboardShortcut(.defaultAction).disabled(Self.symbols(groupRaw).isEmpty || events.isEmpty)
            }
            if let busy { HStack { ProgressView().controlSize(.small); Text(busy).font(.caption) } }
            if let note { Text(note).font(.caption).foregroundStyle(.orange) }
            table
        }
        .padding(16).frame(minWidth: 940, minHeight: 640)
    }

    private func box(_ title: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.bold())
            TextEditor(text: text).font(.caption.monospaced()).frame(height: 110)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
        }
    }

    private var table: some View {
        let hasOther = rows.first?.nOther ?? 0 > 0
        return List {
            HStack {
                Text("Sequence").frame(maxWidth: .infinity, alignment: .leading)
                Text("your stocks").frame(width: 110, alignment: .trailing)
                if hasOther { Text("other list").frame(width: 100, alignment: .trailing); Text("separates by").frame(width: 100, alignment: .trailing) }
                Text("").frame(width: 250)
            }.font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(rows) { p in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.steps.map { TimeBackView.letter($0) }.joined(separator: " → ")).font(.body.monospaced().bold())
                        Text(p.steps.map { events.indices.contains($0) ? events[$0] : "?" }.joined(separator: "  →  ")).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(String(format: "%.0f%% · %d", p.pg, p.inGroup.count)).monospacedDigit().frame(width: 110, alignment: .trailing)
                    if hasOther {
                        Text(p.po.map { String(format: "%.0f%% · %d", $0, p.inOther.count) } ?? "—").monospacedDigit().frame(width: 100, alignment: .trailing)
                        Text(String(format: "%+.0f pts", p.score)).monospacedDigit().foregroundStyle(p.score > 0 ? .green : .red).frame(width: 100, alignment: .trailing)
                    }
                    HStack(spacing: 6) {
                        Button("PRO") { send(p, pro: true) }.disabled(p.steps.count < 2)
                        Button("Formula counts") { send(p, pro: false) }
                        Button("Copy CSV") { copy(p.inGroup) }.help("These stocks: " + p.inGroup.joined(separator: ", "))
                    }.controlSize(.small).frame(width: 250, alignment: .trailing)
                }
            }
        }
    }

    private func copy(_ syms: [String]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(syms.joined(separator: ","), forType: .string)
    }

    private func send(_ p: Pattern, pro: Bool) {
        let steps = p.steps.map { events[$0] }
        let wrap = { (s: String) in QuickF.parts(s).count > 1 ? "(\(s))" : s }
        let text = pro ? steps.map(wrap).joined(separator: " THEN ") : steps.joined(separator: " + ")
        if pro { FProSettings.gap = gap }
        FormulaDaysCenter.shared.mine.insert(.init(name: "⟂ " + p.steps.map { TimeBackView.letter($0) }.joined(separator: "→"), quick: text), at: 0)
        let ld = UserDefaults.standard.integer(forKey: "fdays.last")
        FormulaDaysCenter.shared.run(vm, lastDays: ld == 0 ? 60 : ld)
        openWindow(id: "fdays")
        note = "Added to My formulas: \(text)" + (pro ? " (PRO gap \(gap) days)" : "")
    }

    // MARK: work

    private func run() async {
        note = nil; rows = []
        let group = Self.symbols(groupRaw), other = Self.symbols(againstRaw)
        let evs = events
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        let endKey = f.string(from: end)
        let all = group + other.filter { !group.contains($0) }
        // each stock's end day and window (for loading the saved sheets once, not once per stock)
        var ends: [String: String] = [:]
        var needDays = Set<String>()
        for sym in all {
            let e = endOnHigh ? (TimeBack.highDay(sym, upTo: endKey) ?? endKey) : endKey
            ends[sym] = e
            if let s = DeliveryCenter.shared.book.series[sym], let ei = s.days.lastIndex(where: { $0 <= e }) {
                for i in max(0, ei - lookback + 1)...ei { needDays.insert(s.days[i]) }
            }
        }
        let headers = vm.table.headers
        let readsSheet = evs.contains { q in
            FormulaDaysCenter.group(q, vm: vm).map { g in FormulaDaysCenter.columns(of: g, headers: headers).contains {
                !ScreenerViewModel.isDeliveryColumn($0) && !ScreenerViewModel.priceT3Names.contains($0) && !SlopeDef.isSlope($0) } } ?? false
        }
        var pre: [String: [String: SheetTable]] = [:]
        if readsSheet, let label = vm.labelIndex {
            let stored = Array(Set(HistoryStore.days()).intersection(needDays)).sorted()
            busy = "Reading \(stored.count) saved sheets once…"
            let current = vm.table, want = Set(all)
            let loaded = await Task.detached(priority: .userInitiated) { () -> [[String: SheetTable]?] in
                Par.map(stored.count, workers: 3) { i -> [String: SheetTable] in
                    guard let t = HistoryStore.load(stored[i]).flatMap({ ScreenerViewModel.align($0, to: current) }) else { return [:] }
                    var m: [String: SheetTable] = [:]
                    for r in t.rows {
                        let sym = r.text(label).trimmingCharacters(in: .whitespaces).uppercased()
                        if want.contains(sym) { m[sym] = SheetTable(headers: t.headers, rows: [r], originalHeaders: t.originalHeaders) }
                    }
                    return m
                }
            }.value
            for (i, d) in stored.enumerated() { pre[d] = loaded[i] ?? [:] }
        }
        // each stock through the Timeback machine: its event starts
        var starts: [String: [(cond: Int, day: Int)]] = [:]
        var skipped: [String] = []
        for (i, sym) in all.enumerated() {
            if Task.isCancelled { busy = nil; return }
            busy = "Timeback \(i + 1) of \(all.count): \(sym)"
            switch await TimeBack.run(vm, symbol: sym, end: ends[sym] ?? endKey, lookback: lookback, conds: evs, pre: readsSheet ? pre : [:]) {
            case .success(let r): starts[sym] = r.onsets
            case .failure: skipped.append(sym)
            }
        }
        busy = "Finding the shared sequences…"
        let g = gap, n = evs.count
        let (pats, gN, oN) = await Task.detached(priority: .userInitiated) { () -> ([[Int]: (Set<String>, Set<String>)], Int, Int) in
            var m: [[Int]: (Set<String>, Set<String>)] = [:]
            let gs = Set(group)
            for (sym, ons) in starts {
                var found = Set<[Int]>()
                for a in ons {
                    found.insert([a.cond])
                    for b in ons where b.cond != a.cond && b.day >= a.day && b.day - a.day <= g {
                        found.insert([a.cond, b.cond])
                        for c in ons where c.cond != a.cond && c.cond != b.cond && c.day >= b.day && c.day - b.day <= g {
                            found.insert([a.cond, b.cond, c.cond])
                        }
                    }
                }
                for p in found {
                    var v = m[p] ?? ([], [])
                    if gs.contains(sym) { v.0.insert(sym) } else { v.1.insert(sym) }
                    m[p] = v
                }
            }
            return (m, starts.keys.filter { gs.contains($0) }.count, starts.keys.filter { !gs.contains($0) }.count)
        }.value
        _ = n
        rows = pats.map { Pattern(steps: $0.key, inGroup: $0.value.0.sorted(), inOther: $0.value.1.sorted(), nGroup: gN, nOther: oN) }
            .filter { $0.inGroup.count >= 2 || gN < 4 }
            .sorted { ($0.score, $0.steps.count, $0.inGroup.count) > ($1.score, $1.steps.count, $1.inGroup.count) }
        if rows.count > 200 { rows = Array(rows.prefix(200)) }
        busy = nil
        if !skipped.isEmpty { note = "Skipped (no NSE history or not in the sheet): " + skipped.joined(separator: ", ") }
        MemoryRelief.giveBack()
    }
}
