import SwiftUI

/// Your own markers on the delivery charts: a formula (Filter syntax, e.g. LINE_STEPS >= 15 and VDP > 90),
/// drawn on every day it's true for the stock on screen — as ▲ ▼ ● ■ with your text and colour, or shading the day.
struct CustomMark: Codable, Identifiable, Equatable {
    var id = UUID()
    var on = true
    var formula = ""
    var text = "M"
    var shape = "arrowUp"        // arrowUp · arrowDown · circle · square · shade
    var position = "belowBar"    // belowBar · aboveBar
    var color = "#00E5FF"
}

@MainActor final class CustomMarks: ObservableObject {
    static let shared = CustomMarks()
    @Published private(set) var revision = 0
    @Published private(set) var busy = ""
    @Published var list: [CustomMark] = [] { didSet { if list != oldValue { save(); listChanged() } } }
    /// Typing in a formula: wait until you pause (0.8 s) before charts work the marks out again.
    private var editWork: Task<Void, Never>?
    private func listChanged() {
        editWork?.cancel()
        editWork = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            if Task.isCancelled { return }
            task?.cancel(); busy = ""
            cache = [:]; revision += 1
        }
    }
    weak var vm: ScreenerViewModel?
    private var cache: [String: [String: Set<String>]] = [:]   // symbol → day → ids (as strings) true that day
    func freeMemory() { cache = [:] }
    private var errors: [UUID: String] = [:]
    private var task: Task<Void, Never>?
    private var cacheRev = -1

    init() {
        if let d = UserDefaults.standard.data(forKey: "cmarks.list"), let l = try? JSONDecoder().decode([CustomMark].self, from: d) { list = l }
    }
    private func save() { if let d = try? JSONEncoder().encode(list) { UserDefaults.standard.set(d, forKey: "cmarks.list") } }
    func error(_ m: CustomMark) -> String? { errors[m.id] }

    /// Markers for the chart (computed in the background the first time a stock is shown).
    func markers(_ symbol: String) -> [LWChartData.Marker] {
        guard let hits = hitsFor(symbol) else { return [] }
        var out: [LWChartData.Marker] = []
        for m in list where m.on && m.shape != "shade" {
            for (day, ids) in hits where ids.contains(m.id.uuidString) {
                out.append(LWChartData.Marker(time: day, text: m.text, position: m.position, color: m.color, shape: m.shape, info: m.formula))
            }
        }
        return out.sorted { $0.time < $1.time }
    }

    /// Shaded days, as one background plot per shading mark.
    func shades(_ symbol: String) -> [LWChartData.PineJS] {
        guard let hits = hitsFor(symbol) else { return [] }
        return list.filter { $0.on && $0.shape == "shade" }.map { m in
            let pts = hits.filter { $0.value.contains(m.id.uuidString) }.keys.sorted()
                .map { LWChartData.Point(time: $0, value: 1, color: m.color + "40") }
            return LWChartData.PineJS(key: "cm" + String(m.id.uuidString.prefix(8)), title: m.text, color: m.color, pane: "price",
                                      style: "bg", width: 1, legend: false, points: pts)
        }
    }

    /// "A crosses above B" (dir 1) · "A crosses below B" (−1) · "A crosses B" (either way, 0) → the condition "A > B".
    nonisolated static func cross(_ f: String) -> (cond: String, dir: Int)? {
        let re = try? NSRegularExpression(pattern: "^\\s*(.+?)\\s+crosses(?:\\s+(above|below|up|down|over|under))?\\s+(.+?)\\s*$", options: [.caseInsensitive])
        let ns = f as NSString
        guard let m = re?.firstMatch(in: f, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let a = ns.substring(with: m.range(at: 1)), b = ns.substring(with: m.range(at: 3))
        let w = m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2)).lowercased()
        let dir = ["above", "up", "over"].contains(w) ? 1 : ["below", "down", "under"].contains(w) ? -1 : 0
        return ("\(a) > \(b)", dir)
    }

    private func hitsFor(_ symbol: String) -> [String: Set<String>]? {
        let sym = symbol.uppercased()
        guard !sym.isEmpty, list.contains(where: { $0.on && !$0.formula.isEmpty }) else { return nil }
        if cacheRev != DeliveryCenter.shared.revision { cache = [:]; cacheRev = DeliveryCenter.shared.revision }
        if let h = cache[sym] { return h }
        compute(sym)
        return nil
    }

    /// Every day of the stock's NSE history: its row (today's sheet; a formula using sheet columns needs that day's
    /// saved sheet) with the delivery columns as of that day, then each mark's formula.
    private func compute(_ sym: String) {
        guard let vm, let label = vm.labelIndex, busy != sym, let s = DeliveryCenter.shared.book.series[sym] else { return }
        task?.cancel()
        let marks = list.filter { $0.on && !$0.formula.isEmpty }
        let current = vm.table
        let headers = current.headers
        let stored = Set(HistoryStore.days())
        func one(_ t: SheetTable) -> SheetTable {
            SheetTable(headers: t.headers, rows: t.rows.filter { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() == sym },
                       originalHeaders: t.originalHeaders)
        }
        let today = one(current)
        busy = sym
        task = Task { @MainActor in
            let plan = marks.map { m -> (CustomMark, [String], Bool) in
                let cols = FormulaDaysCenter.columns(of: .formula(CustomMarks.cross(m.formula)?.cond ?? m.formula), headers: headers)
                return (m, cols.filter { ScreenerViewModel.isDeliveryColumn($0) }, cols.allSatisfy { ScreenerViewModel.isDeliveryColumn($0) })
            }
            // everything below runs off the main thread: the window stays responsive while a stock is worked out
            let (out, errs) = await Task.detached(priority: .userInitiated) { () -> ([String: Set<String>], [UUID: String]) in
                let anyDel = plan.contains { !$0.1.isEmpty }
                let extras = plan.contains { $0.1.contains { ["STEEP_Z", "Z_PRANK", "Z_PRANK_DAYS", "DEAL_PRANK"].contains($0) } }
                let days = s.days
                let perDay: [DeliveryColumns?] = anyDel ? Par.map(days.count) { DeliveryColumns.of(s, latestDay: days[$0], extras: extras) } : []
                var out: [String: Set<String>] = [:], errs: [UUID: String] = [:]
                var prev: [UUID: Bool] = [:]      // "A crosses B": was A > B on the previous day checked
                var sheets: [String: SheetTable?] = [:]
                for (k, d) in days.enumerated() {
                    if Task.isCancelled { break }
                    for (m, delCols, delOnly) in plan {
                        var base = today
                        if !delOnly {
                            guard stored.contains(d) else { continue }
                            if sheets[d] == nil { sheets[d] = HistoryStore.load(d).flatMap { ScreenerViewModel.align($0, to: current) }.map(one) }
                            guard let t = sheets[d] ?? nil else { continue }
                            base = t
                        }
                        guard var r = base.rows.first else { continue }
                        // that day's delivery values into the row
                        if !delCols.isEmpty, k < perDay.count, let c = perDay[k] {
                            var cells = r.cells, nums = r.numbers
                            for n in delCols {
                                guard let i = base.index(of: n), i < cells.count else { continue }
                                let v = c.value(n)
                                cells[i] = v.map { String(format: "%g", $0) } ?? ""; nums[i] = v
                            }
                            r = SheetRow(id: r.id, cells: cells, numbers: nums)
                        }
                        let t = SheetTable(headers: base.headers, rows: [r], originalHeaders: base.originalHeaders)
                        do {
                            var hit: Bool
                            if let x = CustomMarks.cross(m.formula) {
                                let now = try Formula.compile(x.cond, table: t).predicate(r)
                                if let was = prev[m.id] { hit = x.dir > 0 ? (now && !was) : x.dir < 0 ? (!now && was) : now != was } else { hit = false }
                                prev[m.id] = now
                            } else {
                                hit = try Formula.compile(m.formula, table: t).predicate(r)
                            }
                            if hit { out[d, default: []].insert(m.id.uuidString) }
                            errs[m.id] = nil
                        } catch { errs[m.id] = "\(error)" }
                    }
                }
                return (out, errs)
            }.value
            if Task.isCancelled { busy = ""; return }
            for (k, v) in errs { errors[k] = v }
            for m in marks where errs[m.id] == nil { errors[m.id] = nil }
            cache[sym] = out
            if cache.count > 40 { cache = [sym: out] }
            busy = ""
            MemoryRelief.giveBack()
            revision += 1
        }
    }
}

/// "✚ Marks" in the delivery chart's header: your formulas → markers / shading.
struct CustomMarksButton: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @ObservedObject private var cm = CustomMarks.shared
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Label(cm.busy.isEmpty ? "Marks" : "Marks…", systemImage: "mappin.and.ellipse")
        }
        .help("Your own markers: pick a formula, a symbol (▲ ▼ ● ■ or shading), text and colour")
        .onAppear { cm.vm = vm }
        .popover(isPresented: $open) { CustomMarksEditor().environmentObject(vm) }
    }
}

struct CustomMarksEditor: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @ObservedObject private var cm = CustomMarks.shared
    static let shapes: [(String, String)] = [("arrowUp", "▲"), ("arrowDown", "▼"), ("circle", "●"), ("square", "■"), ("shade", "Shade")]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Chart marks — your formulas on the delivery charts").font(.headline)
            ForEach($cm.list) { $m in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Toggle("", isOn: $m.on).labelsHidden()
                        FormulaField(columns: vm.table.headers, placeholder: "LINE_STEPS >= 15 and VDP > 90", text: $m.formula)
                            .frame(minWidth: 280)
                        Picker("", selection: $m.shape) { ForEach(Self.shapes, id: \.0) { Text($0.1).tag($0.0) } }
                            .labelsHidden().fixedSize()
                        if m.shape != "shade" {
                            Picker("", selection: $m.position) { Text("below").tag("belowBar"); Text("above").tag("aboveBar") }
                                .labelsHidden().fixedSize()
                            TextField("text", text: $m.text).frame(width: 50)
                        }
                        ColorPicker("", selection: Binding(get: { Color(hexString: m.color) }, set: { m.color = $0.hexString }))
                            .labelsHidden()
                        Button(role: .destructive) { cm.list.removeAll { $0.id == m.id } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                    if let e = cm.error(m) { Text(e).font(.caption2).foregroundStyle(.red) }
                }
            }
            HStack {
                Button { cm.list.append(CustomMark(text: "M\(cm.list.count + 1)")) } label: { Label("Add a mark", systemImage: "plus") }
                Spacer()
                if !cm.busy.isEmpty { ProgressView().controlSize(.small); Text("working out \(cm.busy)…").font(.caption).foregroundStyle(.secondary) }
            }
            Text("Cross-overs: A crosses above B · A crosses below B · A crosses B (either way) — e.g. LINE_STEPS crosses above HI_STEPS, VDP crosses below 50. Checked on every day of the stock's NSE history. NSE delivery columns work on every day; a formula using sheet columns only on days with a saved sheet. Hover a mark on the chart to see its formula.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 640)
    }
}
