import SwiftUI
import AppKit
import Charts

// Your Pine Script indicators inside the app: kept here, run by PineEngine on each stock, shown on the delivery chart
// (drawn, or as a legend number), as marks on candles, and as Filter columns usable in formulas.

struct PineOut: Codable, Equatable {
    /// plots: "legend" (number only) · "price" (on the candles) · "deliv" (delivery pane) · "own" (own scale over the
    /// delivery pane) · "off". Shapes / alerts: "marks" or "off".
    var show = "legend"
    var legend = true                       // also show the number in the legend when drawn
    var filter = false                      // also a Filter column (last value; 1 / 0 for shapes)
    var column = ""                         // Filter column name (blank = automatic)
    var color: String? = nil                // your colour instead of the script's
}

struct PineScript: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = "New indicator"
    var source = ""
    var enabled = true
    var outputs: [String: PineOut] = [:]    // by plot title
}

/// Filter-column values by stock and day, readable from anywhere (the table and Formula counts' past days).
final class PineColumns: @unchecked Sendable {
    static let shared = PineColumns()
    private let lock = NSLock()
    private var axis: [String] = []
    private var index: [String: Int] = [:]
    private var values: [String: [String: [Float]]] = [:]       // column → stock → value per axis day
    private var nameSet = Set<String>()
    private var ordered: [String] = []

    var names: [String] { lock.lock(); defer { lock.unlock() }; return ordered }
    func has(_ name: String) -> Bool { lock.lock(); defer { lock.unlock() }; return nameSet.contains(name) }

    func replace(axis a: [String], columns: [String], values v: [String: [String: [Float]]]) {
        lock.lock(); defer { lock.unlock() }
        axis = a
        index = Dictionary(a.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { x, _ in x })
        values = v; ordered = columns; nameSet = Set(columns)
    }

    /// The value on `day` (or the last trading day before it).
    func value(_ column: String, _ symbol: String, _ day: String) -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard let col = values[column], let arr = col[symbol], !axis.isEmpty else { return nil }
        var k = index[day] ?? -1
        if k < 0 {
            var lo = 0, hi = axis.count
            while lo < hi { let m = (lo + hi) / 2; if axis[m] <= day { lo = m + 1 } else { hi = m } }
            k = lo - 1
        }
        guard k >= 0, k < arr.count else { return nil }
        let f = arr[k]
        return f.isNaN ? nil : Double(f)
    }
}

@MainActor final class PineCenter: ObservableObject {
    static let shared = PineCenter()

    @Published var scripts: [PineScript] = [] { didSet { if scripts != oldValue { save(); changed() } } }
    @Published private(set) var revision = 0
    @Published private(set) var columnsRunning = false
    @Published private(set) var columnsProgress = 0.0
    @Published private(set) var columnsStatus = ""
    weak var vm: ScreenerViewModel?
    var autoStarted = false

    private var programs: [String: PineProgram] = [:]
    private var chartCache: [String: ChartOut] = [:]
    /// Rough MB held by Pine's caches (app columns for all stocks, sheet columns, per-chart results).
    var memoryMB: Double {
        let app = appCache.days.values.reduce(0) { a, d in a + d.count * (d.first?.value.count ?? 0) * 8 + d.count * 80 }
        let sheet = sheetCache.values.reduce(0) { a, c in a + c.values.reduce(0) { $0 + $1.count * 56 } }
        return Double(app + sheet) / 1_048_576 + Double(chartCache.count) * 0.5
    }
    /// Drops the in-memory copies (the app-column days stay on disk and come back when needed).
    func freeMemory() { appCache = ("", [:]); sheetCache = [:]; chartCache = [:]; chartOrder = [] }
    private var chartOrder: [String] = []
    private var computing = Set<String>()
    private var columnsTask: Task<Void, Never>?
    private var sheetCache: [String: [String: [String: Double]]] = [:]     // column → day → stock → value

    struct ChartOut { var plots: [LWChartData.PineJS] = []; var marks: [LWChartData.Marker] = [] }

    static let storeKey = "pine.scripts"
    var filterBars: Int { let v = UserDefaults.standard.integer(forKey: "pine.filterBars"); return v > 0 ? v : 600 }

    private init() {
        if let d = UserDefaults.standard.data(forKey: Self.storeKey), let s = try? JSONDecoder().decode([PineScript].self, from: d) { scripts = s }
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(scripts), forKey: Self.storeKey) }

    private func changed() {
        chartCache = [:]; chartOrder = []
        revision += 1
    }

    func program(_ s: PineScript) -> PineProgram {
        if let p = programs[s.source] { return p }
        var p = PineParser.parse(s.source)
        // app columns written as names (LINE_STEPS) or col("…"); sheet columns the same way
        let words = Set(Self.identifiers(s.source))
        let quoted = Self.colArgs(s.source)
        let heads = Set(vm?.table.headers ?? [])
        p.appColumns = DeliveryColumns.plainNames.filter { words.contains($0) || quoted.contains($0) }.sorted()
        for h in heads where !DeliveryColumns.plainNames.contains(h) && (words.contains(h) || quoted.contains(h)) && !p.sheetColumns.contains(h) {
            if h.first?.isUppercase == true || quoted.contains(h) { p.sheetColumns.append(h) }
        }
        if programs.count > 40 { programs = [:] }
        programs[s.source] = p
        return p
    }

    // MARK: inputs

    static func identifiers(_ src: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"\b[A-Za-z_][A-Za-z0-9_]*\b"#) else { return [] }
        let ns = src as NSString
        return re.matches(in: src, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }
    static func colArgs(_ src: String) -> Set<String> {
        guard let re = try? NSRegularExpression(pattern: #"(?:col|sheet)\(\s*"([^"]+)"\s*\)"#) else { return [] }
        let ns = src as NSString
        return Set(re.matches(in: src, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) })
    }

    /// The app's columns for one stock, day by day (last `bars` days; earlier days na) — worked out off the main thread.
    nonisolated static func appSeries(_ s: DeliverySeries, days: [String], cols: [String], bars: Int) async -> [String: [Double]] {
        guard !cols.isEmpty else { return [:] }
        return await Task.detached(priority: .userInitiated) { () -> [String: [Double]] in
            var out: [String: [Double]] = Dictionary(uniqueKeysWithValues: cols.map { ($0, [Double](repeating: .nan, count: days.count)) })
            let from = max(0, days.count - bars)
            let cs = Par.map(days.count - from) { DeliveryColumns.of(s, latestDay: days[from + $0], extras: true) }   // 3 cores
            for (j, c) in cs.enumerated() {
                guard let c else { continue }
                for n in cols { if let v = c.value(n) { out[n]![from + j] = v } }
            }
            return out
        }.value
    }

    /// App columns for every stock on the last `bars` days (one pass over all stocks per day) — for Filter columns.
    private var appCache: (key: String, days: [String: [String: [Double]]]) = ("", [:])
    struct AppCacheDisk: Codable { let key: String; let days: [String: [String: [Double]]] }
    nonisolated static var appCacheURL: URL { HistoryStore.folder.deletingLastPathComponent().appendingPathComponent("pine-app-columns.json") }
    nonisolated static func loadAppCache() -> AppCacheDisk? {
        guard let d = try? Data(contentsOf: appCacheURL) else { return nil }
        let dec = JSONDecoder(); dec.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return try? dec.decode(AppCacheDisk.self, from: d)
    }
    nonisolated static func saveAppCache(_ c: AppCacheDisk) {
        let enc = JSONEncoder(); enc.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        try? FileManager.default.createDirectory(at: appCacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? enc.encode(c) { try? d.write(to: appCacheURL, options: .atomic) }
    }
    private func appSeriesAll(_ cols: [String], days: [String], bars: Int) async -> [String: [String: [Double]]] {
        guard !cols.isEmpty else { return [:] }
        let b = DeliveryCenter.shared.book
        var out: [String: [String: [Double]]] = [:]          // stock → column → values by day
        let from = max(0, days.count - bars)
        // a day's values depend only on the NSE days up to it (from the window's first day), so they are kept —
        // in memory and on disk — and re-runs or the next launch skip them
        let key = (b.days.first ?? "") + "|" + cols.joined(separator: ",")
        if appCache.key != key {
            let disk = await Task.detached(priority: .utility) { Self.loadAppCache() }.value
            appCache = disk?.key == key ? (key, disk!.days) : (key, [:])
        }
        var added = false
        for k in from..<days.count {
            if Task.isCancelled { break }
            let d = days[k]
            var perSym = appCache.days[d]
            if perSym == nil {
                let all = await Task.detached(priority: .utility) { DeliveryColumns.all(b, asOf: d, extras: true, who: "Pine", background: true) }.value
                var m: [String: [Double]] = [:]
                for (sym, c) in all { m[sym] = cols.map { c.value($0) ?? .nan } }
                perSym = m
                if appCache.key == key, k < days.count - 1 { appCache.days[d] = m; added = true }   // not the latest day: it can still change
            }
            for (sym, vs) in perSym! {
                for (j, n) in cols.enumerated() where !vs[j].isNaN {
                    if out[sym]?[n] == nil { out[sym, default: [:]][n] = [Double](repeating: .nan, count: days.count) }
                    out[sym]![n]![k] = vs[j]
                }
            }
            columnsStatus = "App columns for scripts: day \(k - from + 1)/\(days.count - from)"
        }
        MemoryRelief.giveBack()                         // the all-stocks passes allocate and free a lot
        if added {
            let keep = Set(days.suffix(bars)); appCache.days = appCache.days.filter { keep.contains($0.key) }
            let snap = AppCacheDisk(key: key, days: appCache.days)
            Task.detached(priority: .utility) { Self.saveAppCache(snap) }
        }
        return out
    }

    /// One stock's daily data for a script: the NSE delivery days are the bars.
    func input(_ symbol: String, bars: Int? = nil, sheetColumns: [String] = []) -> PineInput? {
        let sym = symbol.uppercased()
        let dc = DeliveryCenter.shared
        guard let s = dc.book.series[sym], !s.days.isEmpty else { return nil }
        let n = s.days.count
        let from = bars.map { max(0, n - $0) } ?? 0
        let days = Array(s.days[from...])
        var inp = PineInput()
        inp.symbol = sym; inp.days = days
        // candles: Yahoo when the chart has fetched them, else the app's daily prices, else NSE closes
        let cs: [YahooClient.Candle] = CandleCache.shared.peek(sym)
            ?? DeliveryMiniChart.candles(vm?.priceBook.series(for: sym), nse: s)
        var byDay: [String: YahooClient.Candle] = [:]
        for c in cs { byDay[c.day] = c }
        var o: [Double] = [], h: [Double] = [], l: [Double] = [], c: [Double] = [], v: [Double] = []
        o.reserveCapacity(days.count); h.reserveCapacity(days.count); l.reserveCapacity(days.count); c.reserveCapacity(days.count); v.reserveCapacity(days.count)
        for (k, d) in days.enumerated() {
            let i = from + k
            if let x = byDay[d] {
                o.append(x.open); h.append(x.high); l.append(x.low); c.append(x.close); v.append(x.volume > 0 ? x.volume : .nan)
            } else {
                let cl = i < s.close.count ? s.close[i] : .nan
                o.append(cl); h.append(cl); l.append(cl); c.append(cl); v.append(.nan)
            }
        }
        inp.series["open"] = o; inp.series["high"] = h; inp.series["low"] = l; inp.series["close"] = c; inp.series["volume"] = v
        func slice(_ a: [Double]) -> [Double] { (from..<n).map { $0 < a.count ? a[$0] : .nan } }
        inp.series["deliv_qty"] = slice(s.qty)
        inp.series["deliv_pct"] = slice(s.per)
        inp.series["nse_close"] = slice(s.close)
        inp.series["deliv_value"] = slice(zip(s.qty, s.close).map { $0 * $1 })
        let ds = DeliveryColumns.delSmaCSeries(s)
        inp.series["delsmac"] = (from..<n).map { $0 < ds.count ? (ds[$0] ?? .nan) : .nan }
        let dl = DealsCenter.shared
        if !dl.deals.isEmpty {
            let size = dl.sizeByDay(sym), buy = dl.buyByDay(sym)
            inp.series["dealsize"] = days.map { size[$0] ?? 0 }
            inp.series["dealbuy"] = days.map { buy[$0] ?? 0 }
            inp.series["dealsell"] = days.map { max(0, (size[$0] ?? 0) - (buy[$0] ?? 0)) }
        }
        for col in sheetColumns {
            let m = sheetCache[col] ?? [:]
            inp.sheet[col] = days.map { m[$0]?[sym] ?? .nan }
        }
        return inp
    }

    /// sheet("COL"): that column on every day the app stored your sheet (and today's sheet), for all stocks.
    func loadSheetColumns(_ cols: [String]) async {
        guard let vm, let label = vm.labelIndex else { return }
        let need = cols.filter { sheetCache[$0] == nil }
        guard !need.isEmpty else { return }
        let current = vm.table
        let liveDay = HistoryStore.dayKey(vm.dataDay(of: current))
        var out: [String: [String: [String: Double]]] = [:]
        for d in HistoryStore.days() where d < liveDay {
            let t: SheetTable? = await Task.detached(priority: .utility) {
                HistoryStore.load(d).flatMap { ScreenerViewModel.align($0, to: current) }
            }.value
            guard let t else { continue }
            for col in need {
                guard let j = t.index(of: col) else { continue }
                var m: [String: Double] = [:]
                for r in t.rows { if let v = r.number(j) { m[r.text(label).trimmingCharacters(in: .whitespaces).uppercased()] = v } }
                out[col, default: [:]][d] = m
            }
        }
        for col in need {
            guard let j = current.index(of: col) else { continue }
            var m: [String: Double] = [:]
            for r in current.rows { if let v = r.number(j) { m[r.text(label).trimmingCharacters(in: .whitespaces).uppercased()] = v } }
            out[col, default: [:]][liveDay] = m
        }
        for col in need { sheetCache[col] = out[col] ?? [:] }
    }

    /// Other stocks a script reads with request.security("NSE:XYZ", …).
    func others(_ p: PineProgram, except symbol: String) -> [String: PineInput] {
        var o: [String: PineInput] = [:]
        for sym in p.securitySymbols where sym != symbol.uppercased() {
            if let i = input(sym, sheetColumns: p.sheetColumns) { o[sym] = i }
        }
        return o
    }

    /// Runs one script on one stock (the editor's Check button).
    func runOne(_ s: PineScript, symbol: String) async -> (PineProgram, PineResult?, PineInput?) {
        let p = program(s)
        await loadSheetColumns(p.sheetColumns)
        guard var inp = input(symbol, sheetColumns: p.sheetColumns) else { return (p, nil, nil) }
        inp.others = others(p, except: symbol)
        if !p.appColumns.isEmpty, let s = DeliveryCenter.shared.book.series[symbol.uppercased()] {
            // days already worked out for every stock (Filter columns pass) are taken from there; only the rest computed
            let sym = symbol.uppercased()
            let cachedCols = appCache.key.split(separator: "|", maxSplits: 1).last.map { $0.split(separator: ",").map(String.init) } ?? []
            let cached: [String: [Double]] = p.appColumns.allSatisfy(cachedCols.contains) ? appCache.days.compactMapValues { $0[sym] } : [:]
            let firstMissing = inp.days.indices.suffix(Self.appBars).first { cached[inp.days[$0]] == nil }
            var a: [String: [Double]] = [:]
            if cached.isEmpty { a = await Self.appSeries(s, days: inp.days, cols: p.appColumns, bars: Self.appBars) }
            else if let fm = firstMissing { a = await Self.appSeries(s, days: inp.days, cols: p.appColumns, bars: inp.days.count - fm) }
            if !cached.isEmpty {
                for n in p.appColumns {
                    var v = a[n] ?? [Double](repeating: .nan, count: inp.days.count)
                    for (i, d) in inp.days.enumerated() { if let c = cached[d], let j = cachedCols.firstIndex(of: n), j < c.count, v[i].isNaN { v[i] = c[j] } }
                    a[n] = v
                }
            }
            for (k, v) in a { inp.series[k] = v }
        }
        let r = await Task.detached(priority: .userInitiated) { PineRun(p, inp).run() }.value
        return (p, r, inp)
    }

    // MARK: chart

    /// What the delivery chart draws for a stock (computed in the background the first time; the chart then redraws).
    func chartOutputs(_ symbol: String) -> ChartOut {
        let sym = symbol.uppercased()
        guard scripts.contains(where: { $0.enabled }) else { return ChartOut() }
        if let c = chartCache[sym] { return c }
        if !computing.contains(sym) {
            computing.insert(sym)
            Task { @MainActor in
                let out = await computeChart(sym)
                computing.remove(sym)
                chartCache[sym] = out; chartOrder.append(sym)
                while chartOrder.count > 30 { chartCache[chartOrder.removeFirst()] = nil }
                revision += 1
            }
        }
        return ChartOut()
    }

    private func computeChart(_ sym: String) async -> ChartOut {
        var out = ChartOut()
        for s in scripts where s.enabled {
            let (p, r, inp) = await runOne(s, symbol: sym)
            guard let r, let inp else { continue }
            _ = p
            for (k, pl) in r.plots.enumerated() {
                let o = s.outputs[pl.title] ?? Self.defaultOut(pl)
                let color = o.color ?? Self.solid(pl.color)
                let key = "\(s.id.uuidString.prefix(6))_\(k)"
                if pl.kind == "bg" || pl.kind == "barcolor" {
                    guard o.show != "off" else { continue }
                    var pts: [LWChartData.Point] = []
                    for (i, c) in pl.colors.enumerated() where i < inp.days.count {
                        if let c { pts.append(LWChartData.Point(time: inp.days[i], value: 1, color: c)) }
                    }
                    out.plots.append(LWChartData.PineJS(key: key, title: pl.title, color: color, pane: pl.kind, style: pl.kind,
                                                        width: 1, legend: false, points: pts))
                    continue
                }
                if pl.kind == "shape" || pl.kind == "alert" || pl.kind == "label" {
                    guard o.show != "off" else { continue }
                    for (i, v) in pl.values.enumerated() where !v.isNaN && i < inp.days.count {
                        let lt = i < pl.texts.count ? (pl.texts[i] ?? "") : ""
                        let text = !lt.isEmpty ? lt : (pl.text.isEmpty ? String(pl.title.prefix(4)) : pl.text)
                        let below = pl.location.contains("below") || pl.location.contains("bottom")
                        out.marks.append(LWChartData.Marker(time: inp.days[i], text: text, position: below ? "belowBar" : "aboveBar",
                                                            color: pl.colors[i].map(Self.solid) ?? color,
                                                            shape: Self.markerShape(pl.shape, below: below),
                                                            info: "Pine · \(s.name) · \(pl.title)"))
                    }
                    continue
                }
                guard o.show != "off" else { continue }
                var pts: [LWChartData.Point] = []
                pts.reserveCapacity(inp.days.count)
                let varied = Set(pl.colors.compactMap { $0 }).count > 1
                for (i, v) in pl.values.enumerated() where i < inp.days.count {
                    pts.append(LWChartData.Point(time: inp.days[i], value: v.isNaN || v.isInfinite ? nil : v,
                                                 color: pl.kind == "hist" || varied ? pl.colors[i].map(Self.solid) : nil))
                }
                let pane = o.show == "legend" ? "none" : o.show
                let style = pl.kind == "hline" ? "line" : pl.kind
                out.plots.append(LWChartData.PineJS(key: key, title: pl.title, color: color, pane: pane, style: style,
                                                    width: pl.width, legend: o.show == "legend" || o.legend, points: pts))
            }
        }
        return out
    }

    /// How many recent days the app's own columns are filled in for scripts (older days are na).
    static var appBars: Int { UserDefaults.standard.object(forKey: "pine.appBars") as? Int ?? 120 }

    static func defaultOut(_ p: PinePlot) -> PineOut {
        var o = PineOut()
        o.filter = p.kind != "hline" && p.kind != "bg" && p.kind != "barcolor"   // every result is a Filter column unless you turn it off
        if p.kind == "shape" || p.kind == "alert" || p.kind == "label" { o.show = "marks" }
        if p.kind == "bg" || p.kind == "barcolor" { o.show = "chart"; o.legend = false }
        return o
    }

    /// The chart needs solid colours for lines; Pine's transparency becomes a lighter rgba.
    static func solid(_ c: String) -> String { c.isEmpty ? "#2962FF" : c }

    static func markerShape(_ s: String, below: Bool) -> String {
        if s.contains("triangleup") || s.contains("arrowup") || s.contains("labelup") { return "arrowUp" }
        if s.contains("triangledown") || s.contains("arrowdown") || s.contains("labeldown") { return "arrowDown" }
        if s.contains("square") || s.contains("diamond") { return "square" }
        if s.contains("circle") || s.contains("xcross") || s.contains("cross") || s.contains("flag") { return "circle" }
        return below ? "arrowUp" : "arrowDown"
    }

    // MARK: Filter columns

    static func columnName(_ s: PineScript, _ title: String, _ o: PineOut) -> String {
        if !o.column.trimmingCharacters(in: .whitespaces).isEmpty { return o.column.trimmingCharacters(in: .whitespaces) }
        func clean(_ x: String) -> String {
            String(x.uppercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }).replacingOccurrences(of: "__", with: "_")
                .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        }
        return "P_" + String(clean(s.name).prefix(10)) + "_" + String(clean(title).prefix(10))
    }

    /// Runs every script with Filter outputs on every stock in your sheet (last `filterBars` days), then the table refreshes.
    func computeColumns() {
        guard let vm, let label = vm.labelIndex else { return }
        columnsTask?.cancel()
        let jobs: [(PineScript, PineProgram)] = scripts.filter { s in s.enabled && s.outputs.values.contains { $0.filter } }.map { ($0, program($0)) }
        guard !jobs.isEmpty else {
            if !PineColumns.shared.names.isEmpty { PineColumns.shared.replace(axis: [], columns: [], values: [:]); vm.setTableKeepingRaw() }
            columnsStatus = ""
            return
        }
        let syms = Array(Set(vm.table.rows.map { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() })).sorted()
        let bars = filterBars
        let axis = Array(DeliveryCenter.shared.book.days.suffix(bars))
        columnsRunning = true; columnsProgress = 0
        columnsTask = Task { @MainActor in
            var vals: [String: [String: [Float]]] = [:]
            var names: [String] = []
            for (s, p) in jobs {
                for (t, o) in s.outputs where o.filter { let nm = Self.columnName(s, t, o); if !names.contains(nm) { names.append(nm) } }
                await loadSheetColumns(p.sheetColumns)
            }
            let needApp = Array(Set(jobs.flatMap { $0.1.appColumns })).sorted()
            let appAll = await appSeriesAll(needApp, days: axis, bars: min(bars, Self.appBars))
            let total = Double(max(1, syms.count * jobs.count))
            var done = 0.0
            for (s, p) in jobs {
                var k = 0
                while k < syms.count {
                    if Task.isCancelled { columnsRunning = false; return }
                    let chunk = Array(syms[k..<min(syms.count, k + 40)])
                    k += 40
                    let shared = others(p, except: "")
                    let inputs: [PineInput] = chunk.compactMap { sym -> PineInput? in
                        guard var i = input(sym, bars: bars, sheetColumns: p.sheetColumns) else { return nil }
                        i.others = shared
                        if let m = appAll[sym] {                // align the app columns to this stock's days
                            let pos = Dictionary(axis.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
                            for n in p.appColumns { if let a = m[n] { i.series[n] = i.days.map { d in pos[d].map { a[$0] } ?? .nan } } }
                        }
                        return i
                    }
                    let results: [(String, [String], PineResult)] = await Task.detached(priority: .utility) {
                        inputs.map { ($0.symbol, $0.days, PineRun(p, $0).run()) }
                    }.value
                    for (sym, days, r) in results {
                        let pos = Dictionary(days.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
                        for pl in r.plots {
                            guard let o = s.outputs[pl.title], o.filter else { continue }
                            let nm = Self.columnName(s, pl.title, o)
                            var arr = [Float](repeating: .nan, count: axis.count)
                            for (j, d) in axis.enumerated() {
                                guard let i = pos[d], i < pl.values.count else { continue }
                                let v = pl.values[i]
                                if pl.kind == "shape" || pl.kind == "alert" { arr[j] = v.isNaN ? 0 : 1 } else if !v.isNaN { arr[j] = Float(v) }
                            }
                            vals[nm, default: [:]][sym] = arr
                        }
                    }
                    done += Double(chunk.count)
                    columnsProgress = done / total
                    columnsStatus = "Filter columns \(Int(columnsProgress * 100))%"
                }
            }
            PineColumns.shared.replace(axis: axis, columns: names, values: vals)
            columnsRunning = false
            columnsStatus = names.isEmpty ? "" : "\(names.count) Filter column\(names.count == 1 ? "" : "s") ready (\(syms.count) stocks, last \(bars) days)"
            vm.setTableKeepingRaw()
            MemoryRelief.giveBack()
        }
    }

    // MARK: Groq

    static let groqSystem = """
    You rewrite TradingView Pine Script so that a small interpreter can run it. Keep the indicator's logic and outputs.
    The interpreter supports: variables (x = …, var x = …, x := …, +=, -=), if / else if / else blocks, for i = a to b \
    [by s] loops, single-line and indented functions f(a, b) => …, ternary ?:, and / or / not, history x[n], tuple \
    results [a, b, c] = ta.macd(…), input.*(defval, …), color.* constants, color.new, color.rgb, na, nz, fixnan, \
    the series open high low close volume hl2 hlc3 ohlc4 bar_index, and these extra daily series: deliv_qty, deliv_pct, \
    deliv_value, nse_close, delsmac, dealsize, dealbuy, dealsell, and sheet("COLUMN") for a column of the user's sheet. \
    Functions: ta.sma ema rma wma vwma stdev variance dev median linreg highest lowest highestbars lowestbars change mom \
    roc rsi crossover crossunder cross percentrank barssince valuewhen cum tr atr macd bb rising falling cci mfi swma; \
    math.abs max min avg round floor ceil sqrt log log10 exp pow sign sum; str.tostring. Outputs: plot, plotshape, \
    plotchar, hline, alertcondition (title = … named argument).
    Also supported: switch (statement and value), x = if …, while, break, continue, arrays (array.new_*, push, pop, get, \
    set, size, sum, avg, max, min, sort …, and a.push(x) method calls), bgcolor, barcolor, label.new(x, y, text), \
    request.security(symbol, timeframe, expr) for NSE stocks with timeframes D, W, M, 3M, 12M.
    NOT supported (rewrite them away): intraday timeframes, other request.* calls, matrices, maps, lines, boxes, \
    tables, strategy.*, user-defined types and methods, imports, libraries, fill. The data is daily NSE.
    Reply with ONLY the complete rewritten script — no explanations, no markdown fences.
    """

    func groqRewrite(_ source: String, issues: [String]) async throws -> String {
        let model = vm?.settings.groqModel ?? ""
        guard !model.isEmpty else { throw GroqClient.Failure(message: "Pick a Groq model in Settings first") }
        let user = "Problems the interpreter found:\n" + issues.map { "- " + $0 }.joined(separator: "\n") + "\n\nScript:\n" + source
        var text = try await GroqClient.chat(model: model, system: Self.groqSystem, user: user, json: false, maxTokens: 4000)
        if let a = text.range(of: "```") {
            text = String(text[a.upperBound...])
            if let nl = text.firstIndex(of: "\n") { text = String(text[text.index(after: nl)...]) }
            if let b = text.range(of: "```", options: .backwards) { text = String(text[..<b.lowerBound]) }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - The Pine window

struct PineView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @ObservedObject private var pc = PineCenter.shared
    @ObservedObject private var fm = FormulaMarks.shared
    @AppStorage("pine.filterBars") private var filterBars = 600
    @State private var selected: UUID?
    @State private var draft = PineScript()
    @State private var symbol = ""
    @State private var checking = false
    @State private var program: PineProgram?
    @State private var result: PineResult?
    @State private var lastDay = ""
    @State private var groqBusy = false
    @State private var groqText: String?
    @State private var groqError: String?
    @State private var showHelp = false
    @State private var previewWork: DispatchWorkItem?

    var body: some View {
        HSplitView {
            sidebar.frame(minWidth: 200, idealWidth: 230, maxWidth: 320)
            editor.frame(minWidth: 620)
        }
        .onAppear {
            pc.vm = vm
            if symbol.isEmpty { symbol = fm.chartSymbol }
            if selected == nil, let f = pc.scripts.first { select(f) }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Pine scripts").font(.headline)
                Spacer()
                Button { newScriptPlain() } label: { Image(systemName: "plus") }.help("New script (paste a Pine indicator)")
            }
            List(selection: $selected) {
                ForEach(pc.scripts) { s in
                    HStack {
                        Toggle("", isOn: Binding(get: { s.enabled }, set: { v in update(s.id) { $0.enabled = v } })).labelsHidden().toggleStyle(.checkbox)
                        Text(s.name).lineLimit(1)
                    }
                    .tag(s.id)
                }
            }
            .onChange(of: selected) { id in if let id, let s = pc.scripts.first(where: { $0.id == id }) { select(s) } }
            Divider()
            Stepper("Filter columns: last \(filterBars) days", value: $filterBars, in: 300...1500, step: 100).font(.caption)
            HStack {
                if pc.columnsRunning { ProgressView(value: pc.columnsProgress).frame(width: 80) }
                Text(pc.columnsStatus).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            Button("Recompute Filter columns") { pc.computeColumns() }.disabled(pc.columnsRunning).controlSize(.small)
        }
        .padding(8)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Name", text: $draft.name).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                Spacer()
                TextField("Stock", text: $symbol).textFieldStyle(.roundedBorder).frame(width: 110)
                    .help("The stock to check the script on (follows the delivery chart)")
                Button { Task { await check() } } label: { Label("Check", systemImage: "play.fill") }.disabled(checking || draft.source.isEmpty)
                Button { Task { await fixWithGroq() } } label: { Label("Fix with Groq", systemImage: "wand.and.stars") }
                    .disabled(groqBusy || draft.source.isEmpty)
                    .help("Groq rewrites the parts the app can't run (request.security, arrays, labels …) — you review it before it's used")
                Menu { ForEach(PineTemplates.all, id: \.0) { t in Button(t.0) { useTemplate(t) } } } label: { Label("Templates", systemImage: "doc.on.doc") }
                    .fixedSize().help("Ready-made scripts using the app's columns — pick one, then change it")
                Button("Save & install") { Task { await install() } }.keyboardShortcut("s", modifiers: .command).disabled(draft.source.isEmpty)
                Button { showHelp.toggle() } label: { Image(systemName: "questionmark.circle") }
                    .popover(isPresented: $showHelp) { help }
            }
            TextEditor(text: $draft.source)
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 220)
                .border(Color.secondary.opacity(0.3))
                .onChange(of: draft.source) { _ in schedulePreview() }          // live preview while you type
            Text("Use the app's columns by name — LINE_STEPS, JMP, VDP, DELSMA … — or col(\"HI/T3\") for names with symbols. Each result becomes a Filter column (P_…) after Save & install.")
                .font(.caption2).foregroundStyle(.secondary)
            if let g = groqText { groqPanel(g) }
            if let e = groqError { Text(e).font(.caption).foregroundStyle(.red) }
            status
            outputs
            HStack {
                Spacer()
                if selected != nil { Button("Delete script", role: .destructive) { deleteSelected() } }
            }
        }
        .padding(10)
    }

    @ViewBuilder private var status: some View {
        if checking { HStack { ProgressView().controlSize(.small); Text("Running on \(symbol.uppercased())…").font(.caption) } }
        if let p = program, !p.issues.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("Can't run yet (\(p.issues.count)):").font(.caption.bold()).foregroundStyle(.orange)
                ForEach(p.issues.prefix(8), id: \.self) { Text("• " + $0).font(.caption2.monospaced()) }
            }
        }
        if let r = result, !r.errors.isEmpty {
            ForEach(r.errors.prefix(5), id: \.self) { Text($0).font(.caption2).foregroundStyle(.red) }
        }
    }

    @ViewBuilder private var outputs: some View {
        if let r = result {
            VStack(alignment: .leading, spacing: 4) {
                Text("Outputs on \(symbol.uppercased()) · last day \(lastDay)").font(.caption.bold())
                if r.plots.isEmpty { Text("No plot / plotshape / alertcondition found").font(.caption).foregroundStyle(.secondary) }
                ForEach(Array(r.plots.enumerated()), id: \.offset) { _, pl in outputRow(pl) }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
        }
    }

    private func outputRow(_ pl: PinePlot) -> some View {
        let isShape = pl.kind == "shape" || pl.kind == "alert" || pl.kind == "label"
        let isColour = pl.kind == "bg" || pl.kind == "barcolor"
        let o = draft.outputs[pl.title] ?? PineCenter.defaultOut(pl)
        let lastV = pl.values.last(where: { !$0.isNaN })
        let hits = pl.values.filter { !$0.isNaN }.count
        let recent = Array(pl.values.suffix(120).enumerated())
        let allNa = !isShape && !isColour && lastV == nil
        return HStack(spacing: 8) {
            Circle().fill(Color(pine: o.color ?? pl.color) ?? .blue).frame(width: 9, height: 9)
            if !isShape && !isColour && !allNa {
                Chart(recent.filter { !$0.element.isNaN }, id: \.offset) { p in
                    LineMark(x: .value("i", p.offset), y: .value("v", p.element)).foregroundStyle(Color(pine: o.color ?? pl.color) ?? .blue)
                }
                .chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 90, height: 22)
            }
            if allNa { Text("always na — \(unknownNames())").font(.caption2).foregroundStyle(.orange).lineLimit(2).frame(width: 220, alignment: .leading) }
            Text(pl.title).font(.caption.monospaced()).frame(width: 160, alignment: .leading).lineLimit(1)
            Text(isShape || isColour ? "\(hits) days" : (lastV.map { String(format: abs($0) >= 1000 ? "%.0f" : "%.3f", $0) } ?? "na"))
                .font(.caption.monospacedDigit()).frame(width: 70, alignment: .trailing)
            Picker("", selection: binding(pl.title, pl, \.show)) {
                if isShape {
                    Text("Marks on candles").tag("marks"); Text("Off").tag("off")
                } else if isColour {
                    Text(pl.kind == "bg" ? "Shade the chart" : "Colour the candles").tag("chart"); Text("Off").tag("off")
                } else {
                    Text("Legend number only").tag("legend")
                    Text("Price pane").tag("price")
                    Text("Delivery pane").tag("deliv")
                    Text("Own scale (delivery pane)").tag("own")
                    Text("Off").tag("off")
                }
            }
            .labelsHidden().frame(width: 190)
            if !isShape && !isColour && o.show != "legend" && o.show != "off" {
                Toggle("legend", isOn: binding(pl.title, pl, \.legend)).toggleStyle(.checkbox).font(.caption)
            }
            Toggle("Filter column", isOn: binding(pl.title, pl, \.filter)).toggleStyle(.checkbox).font(.caption)
            if o.filter {
                TextField(PineCenter.columnName(draft, pl.title, PineOut()), text: binding(pl.title, pl, \.column))
                    .textFieldStyle(.roundedBorder).font(.caption.monospaced()).frame(width: 150)
            }
            Spacer()
        }
    }

    private func binding<T>(_ title: String, _ pl: PinePlot, _ kp: WritableKeyPath<PineOut, T>) -> Binding<T> {
        Binding(get: { (draft.outputs[title] ?? PineCenter.defaultOut(pl))[keyPath: kp] },
                set: { v in var o = draft.outputs[title] ?? PineCenter.defaultOut(pl); o[keyPath: kp] = v; draft.outputs[title] = o })
    }

    private func groqPanel(_ g: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Groq's rewrite — review before using it").font(.caption.bold())
                Spacer()
                Button("Use it") { draft.source = g; groqText = nil; Task { await check() } }
                Button("Discard") { groqText = nil }
            }
            ScrollView { Text(g).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(height: 160)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.purple.opacity(0.08)))
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What scripts can use").font(.headline)
            Text("The app's columns are series too: write LINE_STEPS, JMP, VDP, DELSMA, HI_STEPS … (or col(\"HI/T3\") for names with symbols), with history [1] and ta.* like any series — filled in for the last \(PineCenter.appBars) days. Your sheet's columns the same way (on days the app stored the sheet).")
            Text("Bars are NSE trading days (daily). Series: open high low close volume hl2 hlc3 ohlc4 bar_index · deliv_qty deliv_pct deliv_value nse_close · delsmac (DELSMAC) · dealsize dealbuy dealsell (₹ Cr) · sheet(\"COLUMN\") = a column of your sheet on days the app stored it.")
            Text("Runs: variables, var, :=, if / else, for, functions (=>), ternary, x[n], ta.* (sma ema rma wma vwma stdev highest lowest change roc rsi crossover crossunder percentrank barssince valuewhen atr macd bb cci mfi …), math.*, input.*, plot, plotshape, plotchar, hline, alertcondition.")
            Text("Also: if / switch as values (x = if …), switch, while, break / continue, arrays (array.* and a.push(…)), bgcolor (shades the chart), barcolor (colours candles), label.new (marks), request.security — other NSE stocks (\"NSE:XYZ\") and W / M / 3M / 12M bars built from the daily ones.")
            Text("Not run: intraday timeframes, other exchanges / indices not in NSE delivery data, lines / boxes / tables (skipped), strategy.*, matrices, maps. Fix with Groq can rewrite those.")
            Text("Each output: legend number, drawn on the price or delivery pane, marks on candles, and/or a Filter column (usable in formulas and Formula counts).")
        }
        .font(.caption)
        .padding(12)
        .frame(width: 440)
    }

    // MARK: actions

    private func select(_ s: PineScript) {
        selected = s.id; draft = s; program = nil; result = nil; groqText = nil; groqError = nil
    }

    private func newScriptPlain() {
        var s = PineScript()
        s.name = "Indicator \(pc.scripts.count + 1)"
        s.source = "//@version=5\nindicator(\"My indicator\")\nplot(ta.sma(close, 20), title = \"SMA 20\")\n"
        pc.scripts.append(s)
        select(s)
    }

    private func update(_ id: UUID, _ f: (inout PineScript) -> Void) {
        guard let i = pc.scripts.firstIndex(where: { $0.id == id }) else { return }
        var s = pc.scripts[i]; f(&s); pc.scripts[i] = s
        if draft.id == id { draft.enabled = s.enabled }
    }

    private func schedulePreview() {
        previewWork?.cancel()
        let w = DispatchWorkItem { Task { @MainActor in await check() } }
        previewWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: w)
    }

    private func useTemplate(_ t: (String, String)) {
        var s = PineScript()
        s.name = t.0; s.source = t.1
        pc.scripts.append(s)
        select(s)
        Task { await check() }
    }

    /// Capitalised names in the script that aren't app columns, sheet columns or the script's own variables.
    private func unknownNames() -> String {
        let words = Set(PineCenter.identifiers(draft.source))
        let heads = Set(vm.table.headers)
        let declared = Set(draft.source.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let t = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "var ", with: "")
            guard let eq = t.firstIndex(of: "=") else { return nil }
            return t[..<eq].trimmingCharacters(in: CharacterSet(charactersIn: " :+-*/")).split(separator: " ").last.map(String.init)
        })
        let odd = words.filter { w in w.first?.isUppercase == true && w.count > 1 && !DeliveryColumns.plainNames.contains(w) && !heads.contains(w) && !declared.contains(w) }
        return odd.isEmpty ? "the values it needs may be missing on this stock" : "not known: " + odd.sorted().prefix(4).joined(separator: ", ")
    }

    private func install() async {
        if result == nil { await check() }
        for pl in result?.plots ?? [] where draft.outputs[pl.title] == nil { draft.outputs[pl.title] = PineCenter.defaultOut(pl) }
        if let i = pc.scripts.firstIndex(where: { $0.id == draft.id }) { pc.scripts[i] = draft } else { pc.scripts.append(draft) }
        selected = draft.id
        if draft.outputs.values.contains(where: { $0.filter }) || !PineColumns.shared.names.isEmpty { pc.computeColumns() }
    }

    private func deleteSelected() {
        guard let id = selected else { return }
        pc.scripts.removeAll { $0.id == id }
        selected = nil; draft = PineScript(); result = nil; program = nil
        pc.computeColumns()
    }

    private func check() async {
        let sym = symbol.isEmpty ? (vm.labelIndex.flatMap { l in vm.table.rows.first?.text(l) } ?? "") : symbol
        symbol = sym.uppercased()
        checking = true
        let (p, r, inp) = await pc.runOne(draft, symbol: symbol)
        program = p; result = r; lastDay = inp?.days.last ?? ""
        checking = false
        if inp == nil { groqError = "No NSE delivery data for \(symbol) — pick another stock" } else { groqError = nil }
    }

    private func fixWithGroq() async {
        groqBusy = true; groqError = nil
        let p = PineParser.parse(draft.source)
        do { groqText = try await pc.groqRewrite(draft.source, issues: p.issues.isEmpty ? ["(none found — check the logic still matches TradingView)"] : p.issues) }
        catch { groqError = error.localizedDescription }
        groqBusy = false
    }
}

extension Color {
    /// #RRGGBB / rgba(r,g,b,a) → Color.
    init?(pine: String) {
        let hex = pine
        if hex.hasPrefix("rgba(") {
            let p = hex.dropFirst(5).dropLast().split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard p.count >= 3 else { return nil }
            self = Color(.sRGB, red: p[0] / 255, green: p[1] / 255, blue: p[2] / 255, opacity: p.count > 3 ? p[3] : 1)
            return
        }
        var h = hex
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count >= 6, let v = UInt32(h.prefix(6), radix: 16) else { return nil }
        self = Color(.sRGB, red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255, opacity: 1)
    }
}

/// Opens the Pine scripts window from a chart header.
struct PineButton: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var pc = PineCenter.shared
    var body: some View {
        Button { openWindow(id: "pine") } label: {
            HStack(spacing: 2) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                Text("Pine").font(.caption2)
                if pc.scripts.contains(where: { $0.enabled }) { Text("\(pc.scripts.filter { $0.enabled }.count)").font(.caption2.bold()) }
            }
        }
        .buttonStyle(.borderless).fixedSize()
        .help("Your Pine Script indicators: paste one, check it, choose where each output shows (legend, chart, marks, Filter column)")
    }
}


/// Ready-made scripts that use the app's columns.
enum PineTemplates {
    static let all: [(String, String)] = [
        ("Crossover: LINE_STEPS above HI_STEPS", """
        //@version=5
        indicator("LINE over HI steps")
        up = ta.crossover(LINE_STEPS, HI_STEPS)
        plotshape(up, title = "Crossed up", style = shape.triangleup, location = location.belowbar, color = color.green)
        plot(LINE_STEPS - HI_STEPS, title = "Gap")
        """),
        ("Percent rank of any column (JP)", """
        //@version=5
        indicator("Rank of JP")
        len = input.int(300, "Days")
        plot(ta.percentrank(JP, len), title = "JP rank")
        """),
        ("Streak: days in a row VDP > 80", """
        //@version=5
        indicator("VDP streak")
        var streak = 0
        streak := VDP > 80 ? streak + 1 : 0
        plot(streak, title = "Streak")
        """),
        ("Divergence: price down, delivery up (22 d)", """
        //@version=5
        indicator("Price down, delivery up")
        n = input.int(22, "Days")
        priceDown = close < close[n]
        delivUp = DELIV_LINE > DELIV_LINE[n]
        plotshape(priceDown and delivUp, title = "Divergence", style = shape.circle, location = location.belowbar, color = color.orange)
        plot((DELIV_LINE / DELIV_LINE[n] - 1) * 100 - (close / close[n] - 1) * 100, title = "Gap %")
        """),
        ("Z-score of a column (VD, 66 d)", """
        //@version=5
        indicator("VD z-score")
        n = input.int(66, "Days")
        z = (VD - ta.sma(VD, n)) / ta.stdev(VD, n)
        plot(z, title = "VD z")
        """),
        ("New 100-day high in the delivery line", """
        //@version=5
        indicator("Delivery line new high")
        hi = ta.highest(DELIV_LINE, 100)
        plotshape(DELIV_LINE >= hi and DELIV_LINE[1] < hi[1], title = "New high", style = shape.triangleup, location = location.belowbar, color = color.lime)
        """),
        ("JP spike with price flat", """
        //@version=5
        indicator("Delivery jump, price flat")
        spike = JP > 1.5 and math.abs(CP - 1) < 0.02
        plotshape(spike, title = "Quiet jump", style = shape.diamond, location = location.belowbar, color = color.aqua)
        """),
    ]
}
