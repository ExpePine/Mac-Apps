import SwiftUI

/// SLOPE_<COL>_<N>: linear-regression slope (best-fit line's rise per day, like TradingView's linreg slope) of a
/// delivery / app column over its last N days. Shown in the delivery chart's legend ("Slopes") and as Filter columns.
struct SlopeDef: Codable, Hashable, Identifiable {
    var column: String
    var n: Int
    var id: String { name }
    var name: String { "SLOPE_\(column)_\(n)" }

    static let key = "slopes.defs"
    static var all: [SlopeDef] {
        get { (UserDefaults.standard.data(forKey: key)).flatMap { try? JSONDecoder().decode([SlopeDef].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static func isSlope(_ name: String) -> Bool { name.hasPrefix("SLOPE_") && all.contains { $0.name == name } }

    /// Least-squares slope of y against 0, 1, … (nil if any value is missing).
    static func slope(_ y: ArraySlice<Double?>) -> Double? {
        let n = Double(y.count)
        guard y.count >= 2 else { return nil }
        var sx = 0.0, sy = 0.0, sxy = 0.0, sxx = 0.0
        for (i, v) in y.enumerated() {
            guard let v, v.isFinite else { return nil }
            let x = Double(i)
            sx += x; sy += v; sxy += x * v; sxx += x * x
        }
        let den = n * sxx - sx * sx
        return den == 0 ? nil : (n * sxy - sx * sy) / den
    }

    /// The columns slopes can use: daily OPEN / HIGH / LOW / CLOSE (Yahoo prices) and the delivery / app columns.
    static let priceCols = ["OPEN", "HIGH", "LOW", "CLOSE"]
    static var choices: [String] { priceCols + ScreenerViewModel.deliveryColumnNames.filter { $0 != "t3Color" && $0 != "STREAK" } }
    var isPrice: Bool { Self.priceCols.contains(column) }

    /// A price column's daily values (OPEN / HIGH / LOW fall back to CLOSE when Yahoo gave none).
    static func priceValues(_ p: PriceSeries, _ col: String) -> [Double] {
        switch col {
        case "OPEN": return p.opens ?? p.closes
        case "HIGH": return p.highs ?? p.closes
        case "LOW": return p.lows ?? p.closes
        default: return p.closes
        }
    }
    /// Price slope for one stock as of `day` (the n trading days up to it).
    func priceSlope(_ p: PriceSeries?, asOf day: String?) -> Double? {
        guard let p, !p.days.isEmpty else { return nil }
        let i = day.flatMap { p.index(onOrBefore: $0) } ?? (p.days.count - 1)
        guard i - n + 1 >= 0 else { return nil }
        let v = Self.priceValues(p, column)
        guard i < v.count else { return nil }
        return Self.slope(v[(i - n + 1)...i].map { Optional($0) }[...])
    }

    /// For one stock: legend text per day ("DELSMA 10: +0.42 · JMP 22: −1.10"), the last `window` days of its chart.
    static func legend(_ s: DeliverySeries, candles: [YahooClient.Candle] = [], window: Int = 400) -> [String: String] {
        let all0 = all
        var out: [String: String] = [:]
        // OHLC slopes: straight from the chart's daily candles
        let pdefs = all0.filter(\.isPrice)
        if !pdefs.isEmpty, !candles.isEmpty {
            let p = PriceSeries(days: candles.map(\.day), closes: candles.map(\.close), opens: candles.map(\.open),
                                highs: candles.map(\.high), lows: candles.map(\.low))
            for i in max(0, p.days.count - window)..<p.days.count {
                let parts = pdefs.compactMap { d in d.priceSlope(p, asOf: p.days[i]).map { String(format: "%@ %d: %+.3g", d.column, d.n, $0) } }
                if !parts.isEmpty { out[p.days[i]] = parts.joined(separator: " · ") }
            }
        }
        let defs = all0.filter { !$0.isPrice }
        guard !defs.isEmpty, !s.days.isEmpty else { return out }
        let cols = Array(Set(defs.map(\.column)))
        let maxN = defs.map(\.n).max() ?? 2
        let from = max(0, s.days.count - window - maxN)
        let idx = Array(from..<s.days.count)
        let vals = Par.map(idx.count) { j -> [Double?] in                          // each day's columns, 6 threads
            let c = DeliveryColumns.of(s, latestDay: s.days[idx[j]], extras: true)
            return cols.map { c.value($0) }
        }
        for j in idx.indices where j >= maxN - 1 {
            var parts: [String] = []
            for d in defs {
                guard let ci = cols.firstIndex(of: d.column), j - d.n + 1 >= 0 else { continue }
                let ys = (j - d.n + 1...j).map { vals[$0]?[ci] ?? nil }
                if let v = slope(ys[...]) { parts.append(String(format: "%@ %d: %+.3g", d.column, d.n, v)) }
            }
            if !parts.isEmpty {
                let k = s.days[idx[j]]
                out[k] = (out[k].map { $0 + " · " } ?? "") + parts.joined(separator: " · ")
            }
        }
        return out
    }
}

/// The values the SLOPE_ columns need: each day's base columns for every stock, worked out once per day and kept
/// (past days don't change until the NSE data is rebuilt). Today's table: in the background (2 cores);
/// Formula counts: as each day is counted.
@MainActor final class SlopeHistory: ObservableObject {
    static let shared = SlopeHistory()
    @Published private(set) var busy = false
    private var key = ""
    private var days: [String: [String: [Double?]]] = [:]       // day → symbol → values (in `cols` order)
    private var cols: [String] = []
    weak var vm: ScreenerViewModel?

    private func prepare(_ defs: [SlopeDef]) {
        let b = DeliveryCenter.shared.book
        let want = Array(Set(defs.map(\.column)).union(cols)).sorted()   // keep columns asked for before
        let k = "\(b.days.first ?? "")|\(DeliveryCenter.shared.revision)|" + want.joined(separator: ",")
        if k != key { key = k; cols = want; days = [:] }
    }

    private func slopes(_ defs: [SlopeDef], window: [String]) -> [String: [String: Double]] {
        var out: [String: [String: Double]] = [:]
        guard let lastDay = window.last, let syms = days[lastDay]?.keys else { return out }
        for sym in syms {
            for d in defs {
                guard let ci = cols.firstIndex(of: d.column), window.count >= d.n else { continue }
                let ys = window.suffix(d.n).map { days[$0]?[sym]?[ci] ?? nil }
                if let v = SlopeDef.slope(ys[...]) { out[sym, default: [:]][d.name] = v }
            }
        }
        return out
    }

    private func window(_ defs: [SlopeDef], endingAt d: String?) -> [String] {
        let b = DeliveryCenter.shared.book.days
        let maxN = defs.map(\.n).max() ?? 2
        guard let d else { return Array(b.suffix(maxN)) }
        guard let i = b.lastIndex(where: { $0 <= d }) else { return [] }
        return Array(b[max(0, i - maxN + 1)...i])
    }

    private func compute(_ d: String, background: Bool) async -> [String: [Double?]] {
        let b = DeliveryCenter.shared.book, cs = cols
        return await Task.detached(priority: background ? .utility : .userInitiated) { () -> [String: [Double?]] in
            DeliveryColumns.all(b, asOf: d, extras: true, who: "Slopes", background: background).mapValues { c in cs.map { c.value($0) } }
        }.value
    }

    /// OHLC slopes for every stock in the price book, as of a day (nil = latest).
    private func priceValues(_ defs: [SlopeDef], asOf d: String?) -> [String: [String: Double]] {
        let p = defs.filter(\.isPrice)
        guard !p.isEmpty, let book = vm?.priceBook else { return [:] }
        var out: [String: [String: Double]] = [:]
        for (sym, s) in book.series {
            for x in p { if let v = x.priceSlope(s, asOf: d) { out[sym.uppercased(), default: [:]][x.name] = v } }
        }
        return out
    }
    private func merge(_ a: [String: [String: Double]], _ b: [String: [String: Double]]) -> [String: [String: Double]] {
        a.merging(b) { x, y in x.merging(y) { u, _ in u } }
    }

    /// Today's slope values for every stock, or nil while they are being worked out (a rebuild follows).
    func values(_ defs0: [SlopeDef]) -> [String: [String: Double]]? {
        let pv = priceValues(defs0, asOf: nil)
        let defs = defs0.filter { !$0.isPrice }
        guard !defs.isEmpty, !DeliveryCenter.shared.book.days.isEmpty else { return pv }
        prepare(defs)
        let w = window(defs, endingAt: nil)
        let missing = w.filter { days[$0] == nil }
        if !missing.isEmpty {
            if !busy {
                busy = true
                let k = key
                Task {
                    for d in missing { let m = await compute(d, background: true); guard key == k else { break }; days[d] = m }
                    busy = false
                    MemoryRelief.giveBack()
                    if key == k { vm?.scheduleTableRebuild() }
                }
            }
            return pv.isEmpty ? nil : pv
        }
        return merge(slopes(defs, window: w), pv)
    }

    /// Slope values as of a past day (Formula counts).
    func values(_ defs0: [SlopeDef], asOf d: String) async -> [String: [String: Double]] {
        let pv = priceValues(defs0, asOf: d)
        let defs = defs0.filter { !$0.isPrice }
        guard !defs.isEmpty else { return pv }
        prepare(defs)
        let w = window(defs, endingAt: d)
        for x in w where days[x] == nil {
            let k = key
            let m = await compute(x, background: false)
            if key == k { days[x] = m }
        }
        if days.count > 400 { let keep = Set(w); days = days.filter { keep.contains($0.key) } }   // bounded
        return merge(slopes(defs, window: w), pv)
    }
}

/// Add / remove slopes (Tools ▸ Slopes, and the ⌇ button in the delivery chart's legend settings).
struct SlopesView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @State private var defs = SlopeDef.all
    @State private var col = "DELSMA"
    @State private var n = 10
    @ObservedObject private var hist = SlopeHistory.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Slopes").font(.title2.bold())
            Text("Linear-regression slope (best-fit line's rise per day) of OPEN / HIGH / LOW / CLOSE or a delivery / app column over its last N days. Each one becomes a Filter column SLOPE_<column>_<N> and a line in the delivery chart's legend (“Slopes”).")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Picker("Column", selection: $col) { ForEach(SlopeDef.choices, id: \.self) { Text($0).tag($0) } }.frame(width: 260)
                Stepper("N = \(n) days", value: $n, in: 3...100).frame(width: 150)
                Button("Add") {
                    let d = SlopeDef(column: col, n: n)
                    guard !defs.contains(d) else { return }
                    defs.append(d); save(added: d)
                }
            }
            List {
                ForEach(defs) { d in
                    HStack {
                        Text(d.name).font(.body.monospaced())
                        Spacer()
                        Button { defs.removeAll { $0 == d }; save(added: nil) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
                    }
                }
            }
            if hist.busy { HStack { ProgressView().controlSize(.small); Text("Working out the last days for the Filter columns…").font(.caption) } }
            Text("Past days in Formula counts: not counted yet for slopes (only today's value). The chart legend shows every day.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(16).frame(minWidth: 520, minHeight: 380)
    }

    private func save(added: SlopeDef?) {
        SlopeDef.all = defs
        if let a = added, !vm.settings.filterColumns.isEmpty, !vm.settings.filterColumns.contains(a.name) { vm.settings.filterColumns.append(a.name) }
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: "chart.styleRev") + 1, forKey: "chart.styleRev")   // charts redraw
        vm.scheduleTableRebuild()
    }
}

extension ScreenerViewModel {
    /// SLOPE_ columns (see SlopeDef). Empty while the background pass fills the last days.
    func withSlopeColumns(_ t: SheetTable) -> SheetTable {
        let defs = SlopeDef.all
        guard !defs.isEmpty, let label = t.index(of: settings.labelColumn) ?? (t.headers.isEmpty ? nil : 0) else { return t }
        SlopeHistory.shared.vm = self
        let v = SlopeHistory.shared.values(defs) ?? [:]
        let names = defs.map(\.name)
        _ = label
        let rows = t.rows.map { r -> SheetRow in
            let m = v[r.text(label).trimmingCharacters(in: .whitespaces).uppercased()]
            let xs = names.map { m?[$0] }
            return SheetRow(id: r.id, cells: r.cells + xs.map { $0.map { String(format: "%.4g", $0) } ?? "" }, numbers: r.numbers + xs)
        }
        return SheetTable(headers: t.headers + names, rows: rows, originalHeaders: t.originalHeaders + names)
    }
}

extension ScreenerViewModel {
    /// Puts slope values into existing SLOPE_ columns (Formula counts, past days).
    func setSlopeValues(_ t: SheetTable, defs: [SlopeDef], values v: [String: [String: Double]]) -> SheetTable {
        guard let label = t.index(of: settings.labelColumn) ?? (t.headers.isEmpty ? nil : 0) else { return t }
        let idx = defs.compactMap { d in t.index(of: d.name).map { (d.name, $0) } }
        guard !idx.isEmpty else { return t }
        let rows = t.rows.map { r -> SheetRow in
            var c = r.cells, n = r.numbers
            let m = v[r.text(label).trimmingCharacters(in: .whitespaces).uppercased()]
            for (name, i) in idx where i < c.count {
                let x = m?[name]
                c[i] = x.map { String(format: "%.4g", $0) } ?? ""; n[i] = x
            }
            return SheetRow(id: r.id, cells: c, numbers: n)
        }
        return SheetTable(headers: t.headers, rows: rows, originalHeaders: t.originalHeaders)
    }
}
