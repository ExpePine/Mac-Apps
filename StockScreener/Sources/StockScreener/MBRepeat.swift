import SwiftUI
import AppKit
import Charts

/// Multibaggers → Repeat test: is one condition (e.g. LINE_GREEN = 1) true in the N trading days up to each
/// multibagger's chart-centre day? How many had it at least once, on how many of those days, and how that compares
/// with an ordinary stock-day.
struct MBRepeatResult: Codable, Identifiable {
    var id = UUID()
    let formula: String
    let days: Int            // 0 = the climb: Day at 0% → day it crossed the threshold
    let judged: Int          // multibaggers with data in the window
    let hadIt: Int           // true at least once
    let avgDays: Double      // average days true (of `days`)
    let mbShare: Double      // share of multibagger stock-days true
    let baseShare: Double?   // share of all stock-days true (sample of days)
    var hist: [Int] = []     // multibaggers by number of days true (index = days)
    var perEvent: [String: Int] = [:]  // "SYM|month" → days true
    var lift: Double? { baseShare.flatMap { $0 > 0 ? mbShare / $0 : nil } }
}

@MainActor final class MBRepeatCenter: ObservableObject {
    static let shared = MBRepeatCenter()
    @Published var results: [MBRepeatResult] = []
    @Published var running = false
    @Published var progress = 0.0
    @Published var message: String?
    private var task: Task<Void, Never>?

    init() {
        if let d = UserDefaults.standard.data(forKey: "mb.repeat.results"),
           let r = try? JSONDecoder().decode([MBRepeatResult].self, from: d) { results = r }
    }
    private func save() {
        if let d = try? JSONEncoder().encode(Array(results.prefix(40))) { UserDefaults.standard.set(d, forKey: "mb.repeat.results") }
    }
    func remove(_ ids: Set<MBRepeatResult.ID>) { results.removeAll { ids.contains($0.id) }; save() }
    func removeAll() { results = []; save() }

    func run(_ formula: String, n: Int, climb: Bool, events: [MBEvent], center: MBCenter, vm: ScreenerViewModel) {
        task?.cancel()
        message = nil
        guard let label = vm.labelIndex else { message = "No symbol column in the sheet."; return }
        guard !events.isEmpty else { message = "No multibaggers shown."; return }
        let current = vm.table
        do { _ = try Formula.compile(formula, table: vm.withDeliveryValues(SheetTable(headers: current.headers, rows: Array(current.rows.prefix(1)), originalHeaders: current.originalHeaders), asOf: HistoryStore.dayKey(vm.dataDay(of: current)))) }
        catch { message = "Can't read the condition: \(error)"; return }
        let cols = FormulaDaysCenter.columns(of: .formula(formula), headers: current.headers)
        let delCols = cols.filter { ScreenerViewModel.isDeliveryColumn($0) }
        let delOnly = cols.allSatisfy { ScreenerViewModel.isDeliveryColumn($0) }
        let stored = Set(HistoryStore.days())
        let axis = Array(stored.union(DeliveryCenter.shared.book.days)).sorted()
        let idx = Dictionary(axis.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        // each multibagger's window: its climb (Day at 0% → cross day), or the n trading days ending on its centre day
        var windows: [MBEvent.ID: [String]] = [:]
        var need: [String: Set<String>] = [:]          // day → symbols to check
        func at(_ d: String) -> Int? { idx[d] ?? axis.lastIndex(where: { $0 <= d }) }
        for e in events {
            let w: [String]
            if climb {
                guard let a = at(e.day(for: .zero)), let b = at(e.crossDay), a <= b else { continue }
                w = Array(axis[a...b])
            } else {
                guard let k = at(e.day(for: center)) else { continue }
                w = Array(axis[max(0, k - n + 1)...k])
            }
            windows[e.id] = w
            for day in w { need[day, default: []].insert(e.symbol) }
        }
        let days = need.keys.sorted()
        let step = max(1, days.count / 15)               // ~15 days for the ordinary-stock-day baseline
        running = true; progress = 0
        task = Task { @MainActor in
            var trueOn: [String: Set<String>] = [:]      // day → symbols true; missing day = no data
            var baseT = 0, baseN = 0
            for (k, d) in days.enumerated() {
                if Task.isCancelled { break }
                var t: SheetTable?
                if delOnly { t = current }
                else if stored.contains(d) {
                    t = await Task.detached(priority: .userInitiated) { HistoryStore.load(d).flatMap { ScreenerViewModel.align($0, to: current) } }.value
                }
                guard let full = t else { continue }
                let baseline = k % step == 0
                let syms = need[d] ?? []
                var sub = baseline ? full : SheetTable(headers: full.headers, rows: full.rows.filter {
                    syms.contains($0.text(label).trimmingCharacters(in: .whitespaces).uppercased()) }, originalHeaders: full.originalHeaders)
                if !delCols.isEmpty { sub = vm.withDeliveryValues(sub, asOf: d, only: delCols) }
                guard let p = try? Formula.compile(formula, table: sub).predicate else { continue }
                var on = Set<String>()
                for r in sub.rows where p(r) { on.insert(r.text(label).trimmingCharacters(in: .whitespaces).uppercased()) }
                if baseline { baseT += on.count; baseN += sub.rows.count }
                trueOn[d] = on.intersection(syms)
                progress = Double(k + 1) / Double(days.count)
                if k % 4 == 0 { await Task.yield() }
            }
            var judged = 0, had = 0, sumDays = 0, mbT = 0, mbN = 0
            let maxLen = windows.values.map(\.count).max() ?? n
            var hist = [Int](repeating: 0, count: maxLen + 1), per: [String: Int] = [:]
            if trueOn.isEmpty && !Task.isCancelled {
                message = delOnly ? "No NSE delivery data for those days." : "No saved sheet on those days — a condition with sheet columns needs one. Try NSE delivery columns only."
            }
            for e in events {
                guard let w = windows[e.id] else { continue }
                let known = w.filter { trueOn[$0] != nil }
                guard !known.isEmpty else { continue }
                let c = known.filter { trueOn[$0]?.contains(e.symbol) == true }.count
                judged += 1; sumDays += c; mbT += c; mbN += known.count
                if c > 0 { had += 1 }
                hist[min(c, maxLen)] += 1
                per[e.id] = c
            }
            if !Task.isCancelled {
                results.insert(MBRepeatResult(formula: formula, days: climb ? 0 : n, judged: judged, hadIt: had,
                                              avgDays: judged > 0 ? Double(sumDays) / Double(judged) : 0,
                                              mbShare: mbN > 0 ? Double(mbT) / Double(mbN) : 0,
                                              baseShare: baseN > 0 ? Double(baseT) / Double(baseN) : nil,
                                              hist: hist, perEvent: per), at: 0)
                save()
            }
            running = false
        }
    }
}

struct MBRepeatView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @ObservedObject private var c = MBRepeatCenter.shared
    let events: [MBEvent]
    let center: MBCenter
    @AppStorage("mb.repeat.formula") private var formula = "LINE_GREEN = 1"
    @AppStorage("mb.repeat.days") private var n = 22
    @AppStorage("mb.repeat.climb") private var climb = true
    @AppStorage("move.zeroTol") private var tol = 2.0
    @State private var picked = Set<MBRepeatResult.ID>()
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Repeat test · \(events.count) multibaggers shown").font(.headline)
            HStack {
                FormulaField(columns: vm.table.headers, placeholder: "LINE_GREEN = 1", text: $formula, onSubmit: run)
                    .frame(minWidth: 260)
                Picker("", selection: $climb) {
                    Text("during the climb: Day at 0% → 30% day").tag(true)
                    Text("in the N days up to the chart centre").tag(false)
                }.labelsHidden().fixedSize()
                if climb {
                    Text("0% = within")
                    TextField("", value: $tol, format: .number).frame(width: 34)
                    Text("% of the base")
                } else {
                    Picker("", selection: $n) { ForEach([5, 10, 22, 44, 66], id: \.self) { Text("\($0)").tag($0) } }.labelsHidden().fixedSize()
                    Stepper("", value: $n, in: 1...250).labelsHidden()
                }
                Button(c.running ? "Testing…" : "Test", action: run).keyboardShortcut(.defaultAction).disabled(c.running || events.isEmpty)
                if c.running { ProgressView(value: c.progress).frame(width: 80) }
            }
            .font(.caption)
            if let m = c.message { Text(m).font(.caption).foregroundStyle(.red) }
            Text("Had it = true on at least one of those days · Avg days = how many of them it was true · × usual = how much more often it's true on a multibagger's days than on an ordinary stock-day")
                .font(.caption2).foregroundStyle(.secondary)
            Table(c.results, selection: $picked) {
                TableColumn("Condition") { r in Text(r.formula).font(.caption.monospaced()) }
                TableColumn("Window") { r in Text(r.days == 0 ? "0→30%" : "\(r.days)d") }.width(50)
                TableColumn("Had it") { r in Text(r.judged > 0 ? "\(r.hadIt)/\(r.judged) · \(Int((Double(r.hadIt) / Double(r.judged) * 100).rounded()))%" : "—") }.width(110)
                TableColumn("Avg days") { r in Text(String(format: "%.1f", r.avgDays)) }.width(60)
                TableColumn("× usual") { r in
                    Text(r.lift.map { String(format: "%.1f×", $0) } ?? "—").foregroundStyle((r.lift ?? 0) >= 1.5 ? .green : .primary)
                }.width(60)
            }
            .frame(minHeight: 140)
            .onDeleteCommand { c.remove(picked); picked = [] }
            HStack {
                Text("Select rows (⌘/⇧-click for several) and press Delete, or right-click → Delete").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Delete selected") { c.remove(picked); picked = [] }.disabled(picked.isEmpty)
                Button("Clear all…") { confirmClear = true }.disabled(c.results.isEmpty)
            }
            .font(.caption)
            .confirmationDialog("Delete all \(c.results.count) saved tests?", isPresented: $confirmClear) {
                Button("Delete all", role: .destructive) { c.removeAll(); picked = [] }
            }
            .contextMenu(forSelectionType: MBRepeatResult.ID.self) { ids in
                Button("Delete") { c.remove(ids); picked.subtract(ids) }
                Button("Use this condition") { if let r = c.results.first(where: { ids.contains($0.id) }) { formula = r.formula; climb = r.days == 0; if r.days > 0 { n = r.days } } }
            }
            if let r = c.results.first(where: { picked.contains($0.id) }) ?? c.results.first, r.hist.count > 1 {
                Text("Multibaggers by days true · \(r.formula) in \(r.days == 0 ? "the climb" : "\(r.days) days")").font(.caption.bold())
                Chart {
                    ForEach(Array(r.hist.enumerated()), id: \.offset) { i, v in
                        BarMark(x: .value("Days true", i), y: .value("Multibaggers", v)).foregroundStyle(i == 0 ? Color.red.opacity(0.7) : Color.green.opacity(0.7))
                    }
                }
                .frame(height: 110)
                let missed = r.perEvent.filter { $0.value == 0 }.keys.sorted { $0.split(separator: "|").last ?? "" > $1.split(separator: "|").last ?? "" }
                HStack {
                    Text("Didn't work — never true (\(missed.count) of \(r.judged))").font(.caption.bold())
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(missed.map { $0.replacingOccurrences(of: "|", with: "\t") }.joined(separator: "\n"), forType: .string)
                    }.font(.caption).disabled(missed.isEmpty)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 2) {
                        ForEach(missed, id: \.self) { k in
                            let p = k.split(separator: "|")
                            Text("\(p.first ?? "")  \(p.count > 1 ? String(p[1]) : "")").font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                .frame(minHeight: 60, maxHeight: 140)
            }
        }
        .padding(12)
        .frame(minWidth: 720, minHeight: 380)
        .onChange(of: tol) { _ in MultibaggerCenter.shared.recompute() }
    }

    private func run() {
        let f = formula.trimmingCharacters(in: .whitespaces)
        guard !f.isEmpty else { return }
        c.run(f, n: n, climb: climb, events: events, center: center, vm: vm)
    }
}
