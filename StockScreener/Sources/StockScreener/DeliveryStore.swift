import Foundation
import SwiftUI

// MARK: - NSE delivery data (sec_bhavdata_full_DDMMYYYY.csv)
//
// One file per trading day from nsearchives.nseindia.com, kept on disk compressed (LZFSE) as
// "SYMBOL,SERIES,CLOSE,TTL_TRD_QNTY,DELIV_QTY,DELIV_PER" lines — the original download is never needed again.
// Days that NSE has no file for (weekends are never asked; holidays return nothing) are remembered so they
// aren't requested again. New days are added every day; old days are kept.

struct DeliveryRow {
    var symbol: String
    let series: String
    let close: Double
    let tradedQty: Double
    let delivQty: Double
    let delivPer: Double
    /// BE / BZ (trade-for-trade) rows where NSE prints "-" for DELIV_QTY: every trade is delivered, so
    /// DELIV_QTY = TTL_TRD_QNTY and DELIV_PER = 100 — filled by the app, shown grey on the charts.
    var filled = false
}

enum DeliveryFiles {
    static var folder: URL { AppFolders.folder("Delivery") }
    private static var missingURL: URL { folder.appendingPathComponent("no_file_days.json") }

    static func url(_ day: String) -> URL { folder.appendingPathComponent("\(day).csv.lzfse") }

    /// Stored trading days, oldest first.
    static func days() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".csv.lzfse") }.map { String($0.dropLast(".csv.lzfse".count)) }.sorted()
    }

    static func save(_ rows: [DeliveryRow], day: String) throws {
        var s = "SYMBOL,SERIES,CLOSE,TTL_TRD_QNTY,DELIV_QTY,DELIV_PER,FILLED\n"
        s.reserveCapacity(rows.count * 50)
        for r in rows {
            s += "\(r.symbol),\(r.series),\(r.close),\(Int(r.tradedQty)),\(Int(r.delivQty)),\(r.delivPer)\(r.filled ? ",1" : "")\n"
        }
        let data = try (Data(s.utf8) as NSData).compressed(using: .lzfse) as Data
        try data.write(to: url(day), options: .atomic)
    }

    static func load(_ day: String) -> [DeliveryRow] {
        guard let d = try? Data(contentsOf: url(day)),
              let raw = try? (d as NSData).decompressed(using: .lzfse) as Data,
              let text = String(data: raw, encoding: .utf8) else { return [] }
        var out: [DeliveryRow] = []
        for line in text.split(separator: "\n").dropFirst() {
            let f = line.split(separator: ",", omittingEmptySubsequences: false)
            guard f.count >= 6 else { continue }
            out.append(DeliveryRow(symbol: String(f[0]), series: String(f[1]), close: Double(f[2]) ?? 0,
                                   tradedQty: Double(f[3]) ?? 0, delivQty: Double(f[4]) ?? 0, delivPer: Double(f[5]) ?? 0,
                                   filled: f.count > 6 && f[6] == "1"))
        }
        return out
    }

    static func missing() -> Set<String> {
        guard let d = try? Data(contentsOf: missingURL), let a = try? JSONDecoder().decode([String].self, from: d) else { return [] }
        return Set(a)
    }
    static func saveMissing(_ s: Set<String>) {
        if let d = try? JSONEncoder().encode(s.sorted()) { try? d.write(to: missingURL, options: .atomic) }
    }

    static func totalBytes() -> Int {
        days().reduce(0) { $0 + (((try? FileManager.default.attributesOfItem(atPath: url($1).path))?[.size] as? Int) ?? 0) }
    }
}

enum NSEDeliveryClient {
    enum Result { case rows([DeliveryRow]), noFile, blocked(String) }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 90
        cfg.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: Airplane.guarded(cfg))
    }()

    static func fileName(_ day: String) -> String {
        // "2026-10-19" → "19102026"
        let p = day.split(separator: "-")
        return p.count == 3 ? "\(p[2])\(p[1])\(p[0])" : day
    }

    static func url(_ day: String) -> URL? {
        URL(string: "https://nsearchives.nseindia.com/products/content/sec_bhavdata_full_\(fileName(day)).csv")
    }

    static func fetch(_ day: String) async -> Result {
        guard let u = url(day) else { return .noFile }
        var req = URLRequest(url: u)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("text/csv,*/*", forHTTPHeaderField: "Accept")
        req.setValue("https://www.nseindia.com/", forHTTPHeaderField: "Referer")
        for attempt in 0..<3 {
            do {
                let (data, resp) = try await session.data(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if status == 404 { return .noFile }
                if status == 403 || status == 429 || status >= 500 {
                    try? await Task.sleep(nanoseconds: UInt64(2 + attempt * 3) * 1_000_000_000)
                    if attempt == 2 { return .blocked("NSE answered HTTP \(status)") }
                    continue
                }
                guard status == 200 else { return .blocked("NSE answered HTTP \(status)") }
                let rows = parse(data)
                return rows.isEmpty ? .blocked("NSE sent an empty or unreadable file") : .rows(rows)
            } catch {
                if attempt == 2 { return .blocked(error.localizedDescription) }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        return .noFile
    }

    /// Reads NSE's CSV by header names (values carry leading spaces; DELIV_QTY is "-" when not available).
    static func parse(_ data: Data) -> [DeliveryRow] {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return [] }
        var lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" })[...]
        guard let header = lines.popFirst() else { return [] }
        let h = header.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        func col(_ names: String...) -> Int? { names.lazy.compactMap { n in h.firstIndex(of: n) }.first }
        guard let sym = col("SYMBOL"), let dq = col("DELIV_QTY") else { return [] }
        let ser = col("SERIES"), cl = col("CLOSE_PRICE", "CLOSE"), tq = col("TTL_TRD_QNTY"), dp = col("DELIV_PER")
        var out: [DeliveryRow] = []
        out.reserveCapacity(lines.count)
        for line in lines {
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard f.count > max(sym, dq) else { continue }
            func num(_ i: Int?) -> Double { i.flatMap { $0 < f.count ? Double(f[$0]) : nil } ?? 0 }
            let series = ser.map { $0 < f.count ? f[$0].uppercased() : "" } ?? ""
            if let q = Double(f[dq]) {
                out.append(DeliveryRow(symbol: f[sym].uppercased(), series: series, close: num(cl), tradedQty: num(tq), delivQty: q, delivPer: num(dp)))
            } else if series == "BE" || series == "BZ", num(tq) > 0 {
                // trade-for-trade: NSE prints "-" but every share traded is delivered
                out.append(DeliveryRow(symbol: f[sym].uppercased(), series: series, close: num(cl), tradedQty: num(tq), delivQty: num(tq), delivPer: 100, filled: true))
            }
        }
        return out
    }
}

// MARK: - Per-symbol series and the "new highest delivery" signal

struct DeliverySeries {
    var symbol = ""
    var days: [String] = []
    var qty: [Double] = []
    var per: [Double] = []
    var close: [Double] = []
    /// Days whose delivery was filled by the app (BE / BZ "-" rows: DELIV_QTY = traded qty).
    var filled: [Bool] = []
    /// NSE SERIES of each day's row (EQ, BE, BZ, SM …) — 1 byte a day instead of a 16-byte String.
    var seriesCode = SeriesCodes()

    /// What the signal is computed on: DELIV_QTY × CLOSE_PRICE (delivered value, ₹) or DELIV_QTY alone.
    func metric(value: Bool) -> [Double] {
        value ? zip(qty, close).map { $0 * $1 } : qty
    }

    func metric(_ k: DeliveryMetric) -> [Double] {
        switch k {
        case .value: return metric(value: true)
        case .qty: return qty
        case .sma22, .sma66, .sma100, .sma300, .ema22, .ema66, .ema100, .ema300:
            return DeliverySignal.avg(metric(value: true), k.smaLength ?? 22, ema: k.isEMA)
        }
    }
}

/// NSE SERIES codes stored compactly: the book only keeps equity series, so a 1-byte index into a fixed list.
struct SeriesCodes {
    static let names = ["EQ", "BE", "BZ", "SM", "ST", "IV", "RR"]
    private var raw: [UInt8] = []
    var count: Int { raw.count }
    subscript(i: Int) -> String { let k = Int(raw[i]); return k < Self.names.count ? Self.names[k] : "" }
    mutating func append(_ s: String) { raw.append(UInt8(Self.names.firstIndex(of: s) ?? 255)) }
}

struct DeliveryBook {
    /// Shares, SME shares, trade-for-trade, InvITs and REITs — not bonds, G-secs or gold bonds (memory).
    static let equitySeries: Set<String> = ["EQ", "BE", "BZ", "SM", "ST", "IV", "RR"]
    /// Days kept in memory: every indicator needs ≤ ~900 (EMA 300 + 300 + 300); older files stay on disk.
    static var memoryDays: Int { max(900, UserDefaults.standard.integer(forKey: "deliv.target") + 150) }
    var days: [String] = []
    var series: [String: DeliverySeries] = [:]

    /// Builds per-symbol series from stored days (EQ preferred when a symbol trades in several series).
    static func build(days: [String], load: (String) -> [DeliveryRow]) -> DeliveryBook {
        Profiler.shared.measure("NSE history · build from files") { buildUntimed(days: days, load: load) }
    }
    private static func buildUntimed(days: [String], load: (String) -> [DeliveryRow]) -> DeliveryBook {
        var book = DeliveryBook(days: days)
        let renamed = !SymbolRenames.shared.isEmpty
        // reading + unpacking + parsing the day files is most of the time: do it on all cores, then merge in order
        var perDay = [[String: DeliveryRow]](repeating: [:], count: days.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: days.count) { k in
            var best: [String: DeliveryRow] = [:]
            for r0 in load(days[k]) where equitySeries.contains(r0.series) {
                // a renamed stock: its days under the old NSE symbol join the new one's history
                var r = r0
                if renamed { r.symbol = SymbolRenames.shared.current(r0.symbol) }
                if let e = best[r.symbol], e.series == "EQ" || (r.series != "EQ" && e.delivQty >= r.delivQty) { continue }
                best[r.symbol] = r
            }
            lock.lock(); perDay[k] = best; lock.unlock()
        }
        for (k, d) in days.enumerated() {
            let best = perDay[k]
            for (s, r) in best {
                book.series[s, default: DeliverySeries(symbol: s)].days.append(d)
                book.series[s]!.qty.append(r.delivQty)
                book.series[s]!.per.append(r.delivPer)
                book.series[s]!.close.append(r.close)
                book.series[s]!.filled.append(r.filled)
                book.series[s]!.seriesCode.append(r.series)
            }
        }
        // …and the old symbol finds the same history (a sheet that still uses it)
        for (old, new) in SymbolRenames.shared.aliases where book.series[old] == nil { book.series[old] = book.series[new] }
        return book
    }
}

/// What ta.highest(…, 300) and the charts are computed on.
/// What the delivery charts draw — chosen on the chart, separately from the Delivery Analysis signal:
/// "raw" = DELIV_QTY*CLOSE_PRICE itself (its ta.highest and ta.percentrank, no SMA), "sma" = its 22/66-day SMA,
/// "" = follow the Delivery Analysis signal.
enum DeliveryChartBasis {
    static let key = "deliv.chartBasis"
    static func metric(signal: DeliveryMetric, basis: String) -> DeliveryMetric {
        switch basis {
        case "raw": return signal == .qty ? .qty : .value
        case "sma": return signal.smaLength == nil ? .sma22 : signal
        default: return signal
        }
    }
    static func shown(signal: DeliveryMetric, basis: String) -> String {
        basis.isEmpty ? (signal.smaLength != nil ? "sma" : "raw") : basis
    }
}

enum DeliveryMetric: String, CaseIterable, Identifiable {
    case value, qty, sma22, sma66, sma100, sma300, ema22, ema66, ema100, ema300
    var id: String { rawValue }
    /// The moving-average length (SMA or EMA), or nil for the raw value / quantity.
    var smaLength: Int? {
        switch self {
        case .sma22, .ema22: return 22
        case .sma66, .ema66: return 66
        case .sma100, .ema100: return 100
        case .sma300, .ema300: return 300
        default: return nil
        }
    }
    var isEMA: Bool { [.ema22, .ema66, .ema100, .ema300].contains(self) }
    /// "ta.sma" or "ta.ema"
    var avgFn: String { isEMA ? "ta.ema" : "ta.sma" }
    /// "SMA 22", "EMA 100" …
    var avgName: String { "\(isEMA ? "EMA" : "SMA") \(smaLength ?? 22)" }
    var pine: String {
        switch self {
        case .value: return "DELIV_QTY*CLOSE_PRICE"
        case .qty: return "DELIV_QTY"
        default: return "\(avgFn)(DELIV_QTY*CLOSE_PRICE, \(smaLength ?? 22))"
        }
    }
    var short: String {
        switch self {
        case .value: return "Deliv value ₹"
        case .qty: return "DELIV_QTY"
        default: return "\(isEMA ? "EMA" : "SMA")\(smaLength ?? 22) value ₹"
        }
    }
    /// The Delivery Analysis signal's average type: EMA when an EMA is picked (STREAK, DELSMA, HI follow it).
    static var signalIsEMA: Bool { current.isEMA }
    static var current: DeliveryMetric { DeliveryMetric(rawValue: UserDefaults.standard.string(forKey: "deliv.metric") ?? "") ?? .value }
}

enum DeliverySignal {
    /// ta.sma or ta.ema, by the flag.
    static func avg(_ x: [Double], _ n: Int, ema: Bool) -> [Double] { ema ? self.ema(x, n) : sma(x, n) }

    /// Pine's ta.ema(x, n): seeded with the SMA of the first n bars, then α = 2 / (n + 1); the first n − 1 bars
    /// (na in Pine) are 0, like sma(), so they can never be a high.
    static func ema(_ x: [Double], _ n: Int) -> [Double] {
        guard n > 1 else { return x }
        var out = [Double](repeating: 0, count: x.count)
        guard x.count >= n else { return out }
        let a = 2.0 / Double(n + 1)
        var e = x[0..<n].reduce(0, +) / Double(n)
        out[n - 1] = e
        for i in n..<x.count { e = a * x[i] + (1 - a) * e; out[i] = e }
        return out
    }

    /// Pine's ta.sma(x, n); the first n − 1 bars (na in Pine) are 0 so they can never be a high.
    static func sma(_ x: [Double], _ n: Int) -> [Double] {
        guard n > 1 else { return x }
        var out = [Double](repeating: 0, count: x.count)
        var sum = 0.0
        for i in x.indices {
            sum += x[i]
            if i >= n { sum -= x[i - n] }
            if i >= n - 1 { out[i] = sum / Double(n) }
        }
        return out
    }

    /// JUMP on bar i of `m` (DELIV_QTY × CLOSE):
    ///  mode 0 — ta.percentrank(m, 300) now ÷ the percent rank's previous peak (its last local high before today)
    ///  mode 1 — m now ÷ the previous different value of ta.highest(m, 300) (how big the new high is vs the old one)
    static func jump(_ m: [Double], at i: Int, mode: Int, length: Int = 300) -> Double? {
        guard i > 0, i < m.count else { return nil }
        if mode == 1 {
            let h = highest(m, length: length, full: true)
            guard let cur = h[i] else { return nil }
            var k = i - 1
            while k >= 0, let v = h[k], v == cur { k -= 1 }
            guard k >= 0, let prev = h[k], prev > 0 else { return nil }
            return m[i] / prev
        }
        var cache: [Int: Double?] = [:]
        func pr(_ j: Int) -> Double? {
            if let c = cache[j] { return c }
            let v = DeliveryColumns.percentRank(m, length: length, at: j)
            cache[j] = v
            return v
        }
        guard let now = pr(i) else { return nil }
        var j = i - 1
        while j >= max(1, i - 2 * length) {           // the previous peak, up to two windows back
            if let v = pr(j), let a = pr(j - 1), let b = pr(j + 1), v >= a, v > b, v > 0 { return now / v }
            j -= 1
        }
        return nil
    }

    /// Rolling highest of `x` over the last `length` bars (like Pine's ta.highest). nil until `length` bars
    /// exist when `full` is on (Pine returns na then); otherwise uses what's there.
    static func highest(_ x: [Double], length: Int, full: Bool) -> [Double?] {
        var out = [Double?](repeating: nil, count: x.count)
        var dq: [Int] = []          // indices, values decreasing
        var head = 0
        for i in x.indices {
            while dq.count > head, x[dq[dq.count - 1]] <= x[i] { dq.removeLast() }
            dq.append(i)
            while dq[head] <= i - length { head += 1 }
            if !full || i >= length - 1 { out[i] = x[dq[head]] }
            if head > 4096 { dq.removeFirst(head); head = 0 }
        }
        return out
    }

    /// Bars where ta.highest(DELIV_QTY, length) updates. `onlyRises`: only when it goes UP (a new high);
    /// off = any change, including when an old high leaves the window (exactly `ta.change(...) != 0`).
    static func signals(_ x: [Double], length: Int, full: Bool, onlyRises: Bool) -> [Int] {
        let h = highest(x, length: length, full: full)
        var out: [Int] = []
        for i in 1..<max(1, x.count) {
            guard let a = h[i], let b = h[i - 1] else { continue }
            if onlyRises ? a > b : a != b { out.append(i) }
        }
        return out
    }
}

// MARK: - T3 (Tilson) on delivery

/// Pine:  gd(src, length) => ta.ema(src, length) * (1 + factor) - ta.ema(ta.ema(src, length), length) * factor
///        t3 = gd(gd(gd(src, length), length), length);  t3Color = t3 > t3[1] ? green : red
struct T3Def: Equatable {
    var length = 22
    var factor = 1.0
    var useQty = false           // source: DELIV_QTY*CLOSE_PRICE (default) or DELIV_QTY

    var sourceName: String { useQty ? "DELIV_QTY" : "DELIV_QTY*CLOSE_PRICE" }
    var pine: String { "t3(\(sourceName), \(length), factor \(CombiEngine.fmt(factor)))" }

    static var current: T3Def {
        let d = UserDefaults.standard
        var t = T3Def()
        let l = d.integer(forKey: "t3.length"); if l >= 1 { t.length = l }
        if d.object(forKey: "t3.factor") != nil { t.factor = d.double(forKey: "t3.factor") }
        t.useQty = d.bool(forKey: "t3.useQty")
        return t
    }

    func source(_ s: DeliverySeries, upTo i: Int? = nil) -> [Double] {
        let x = useQty ? s.qty : s.metric(value: true)
        guard let i, i < x.count else { return x }
        return Array(x[...i])
    }

    /// Pine's ta.ema: na until `n` values are available, seeded with their SMA, then alpha = 2 / (n + 1).
    /// na inputs (nil) before the first full window are skipped, like nested Pine EMAs.
    static func ema(_ x: [Double?], _ n: Int) -> [Double?] {
        var out = [Double?](repeating: nil, count: x.count)
        guard n >= 1 else { return x }
        let a = 2.0 / Double(n + 1)
        var prev: Double?
        var run: [Double] = []
        for i in x.indices {
            guard let v = x[i] else { if prev == nil { run.removeAll() }; out[i] = prev == nil ? nil : prev; continue }
            if let p = prev {
                prev = a * v + (1 - a) * p
            } else {
                run.append(v)
                if run.count > n { run.removeFirst() }
                if run.count == n { prev = run.reduce(0, +) / Double(n) }
            }
            out[i] = prev
        }
        return out
    }

    func gd(_ x: [Double?]) -> [Double?] {
        let e1 = Self.ema(x, length), e2 = Self.ema(e1, length)
        return zip(e1, e2).map { a, b in (a != nil && b != nil) ? a! * (1 + factor) - b! * factor : nil }
    }

    func t3(_ x: [Double]) -> [Double?] { gd(gd(gd(x.map { Optional($0) }))) }

    /// 1 = t3 > t3[1] (green), 0 = otherwise (red), nil = t3 or t3[1] is na. On the last bar of `x`.
    func color(_ x: [Double]) -> Int? {
        let t = t3(x)
        guard t.count >= 2, let a = t[t.count - 1], let b = t[t.count - 2] else { return nil }
        return a > b ? 1 : 0
    }
}

// MARK: - T3 FAST / SLOW on daily prices (Yahoo OHLC)

struct PriceT3: Codable, Equatable {
    var length: Int
    var factor: Double
    var source: String          // close open high low hl2 hlc3 ohlc4

    static let sources = ["close", "open", "high", "low", "hl2", "hlc3", "ohlc4"]
    static var fast: PriceT3 { load("t3fast", PriceT3(length: 8, factor: 0.7, source: "close")) }
    static var slow: PriceT3 { load("t3slow", PriceT3(length: 21, factor: 0.7, source: "close")) }
    /// The same on monthly bars (T3_FAST_M / T3_SLOW_M, T3FM / T3SM). Short lengths: a few years of prices = few months.
    static var fastM: PriceT3 { load("t3fastM", PriceT3(length: 3, factor: 0.7, source: "close")) }
    static var slowM: PriceT3 { load("t3slowM", PriceT3(length: 6, factor: 0.7, source: "close")) }
    private static func load(_ k: String, _ d: PriceT3) -> PriceT3 {
        UserDefaults.standard.data(forKey: k).flatMap { try? JSONDecoder().decode(PriceT3.self, from: $0) } ?? d
    }
    func save(_ k: String) { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: k) }

    /// The chosen source; without Yahoo open / high / low it falls back to the close.
    func series(_ s: PriceSeries) -> [Double] {
        let c = s.closes
        let o = s.opens ?? c, h = s.highs ?? c, l = s.lows ?? c
        guard o.count == c.count, h.count == c.count, l.count == c.count else { return c }
        switch source {
        case "open": return o
        case "high": return h
        case "low": return l
        case "hl2": return c.indices.map { (h[$0] + l[$0]) / 2 }
        case "hlc3": return c.indices.map { (h[$0] + l[$0] + c[$0]) / 3 }
        case "ohlc4": return c.indices.map { (o[$0] + h[$0] + l[$0] + c[$0]) / 4 }
        default: return c
        }
    }

    /// T3 on the day `day` (or the last bar before it).
    func value(_ s: PriceSeries, on day: String) -> Double? { valueAndRising(s, on: day).value }

    /// T3 and whether it rose: 1 when T3 > T3[1], else 0 (nil while T3 or T3[1] is na).
    func valueAndRising(_ s: PriceSeries, on day: String) -> (value: Double?, rising: Int?) {
        guard let i = s.index(onOrBefore: day) else { return (nil, nil) }
        let t = T3Def(length: max(1, length), factor: factor, useQty: false).t3(Array(series(s)[...i]))
        guard let now = t.last ?? nil else { return (nil, nil) }
        guard t.count >= 2, let prev = t[t.count - 2] else { return (now, nil) }
        return (now, now > prev ? 1 : 0)
    }

    var pine: String { "T3(\(source), \(length), \(CombiEngine.fmt(factor)))" }
}

// MARK: - DAYS_DELSMA: ta.barssince(DELSMA > threshold)

struct DelsmaDaysDef: Equatable {
    var op = ">"
    var value = 70.0
    var length = 300

    static var current: DelsmaDaysDef {
        let d = UserDefaults.standard
        var x = DelsmaDaysDef()
        if let o = d.string(forKey: "delsmaDays.op"), !o.isEmpty { x.op = o }
        if d.object(forKey: "delsmaDays.value") != nil { x.value = d.double(forKey: "delsmaDays.value") }
        return x
    }

    var pine: String { "ta.barssince(DELSMA \(op) \(CombiEngine.fmt(value)))" }

    func passes(_ v: Double) -> Bool {
        switch op {
        case "≥", ">=": return v >= value
        case "<": return v < value
        case "≤", "<=": return v <= value
        default: return v > value
        }
    }

    /// Bars since DELSMA (= ta.percentrank(ta.sma(x, n), 300)) last passed, on bar i: 0 = passes on bar i; nil = it never
    /// did within the stored history (Pine's na), or bar i has no DELSMA yet.
    func days(_ x: [Double], at i: Int, smaLength n: Int) -> Int? {
        guard i < x.count, i >= n - 1 + length else { return nil }
        let sm = DeliverySignal.avg(Array(x[...i]), n, ema: DeliveryMetric.signalIsEMA)
        let valid = Array(sm[(n - 1)...])
        var k = valid.count - 1
        while k >= length {
            guard let pr = DeliveryColumns.percentRank(valid, length: length, at: k) else { return nil }
            if passes(pr) { return valid.count - 1 - k }
            k -= 1
        }
        return nil
    }
}

// MARK: - STREAK: consecutive days a condition on ta.percentrank(ta.sma(DELIV_QTY*close, n), length) holds

struct StreakDef: Equatable {
    var sma: Int = 22            // 22 or 66 (0 = follow the Delivery Analysis signal: its SMA, else 22)
    var length: Int = 300
    var op: String = ">"         // > ≥ < ≤
    var value: Double = 99

    /// The SMA actually used (resolves "follow the signal").
    var smaUsed: Int {
        if sma > 1 { return sma }
        return DeliveryMetric(rawValue: UserDefaults.standard.string(forKey: "deliv.metric") ?? "")?.smaLength ?? 22
    }

    var pine: String { "ta.percentrank(\(DeliveryMetric.signalIsEMA ? "ta.ema" : "ta.sma")(DELIV_QTY*CLOSE_PRICE, \(smaUsed)), \(length)) \(op) \(CombiEngine.fmt(value))" }

    static var current: StreakDef {
        let d = UserDefaults.standard
        var s = StreakDef()
        if d.object(forKey: "streak.sma") != nil { s.sma = d.integer(forKey: "streak.sma") } else { s.sma = 0 }
        let l = d.integer(forKey: "streak.length"); if l >= 2 { s.length = l }
        if let o = d.string(forKey: "streak.op"), [">", "≥", "<", "≤"].contains(o) { s.op = o }
        if d.object(forKey: "streak.value") != nil { s.value = d.double(forKey: "streak.value") }
        return s
    }

    func passes(_ v: Double) -> Bool {
        switch op {
        case "≥": return v >= value
        case "<": return v < value
        case "≤": return v <= value
        default: return v > value
        }
    }

    /// Consecutive bars ending at bar i (the data day) where the condition holds; 0 if it fails at i,
    /// nil when there isn't enough history to compute the percent rank at i (Pine: na).
    func streak(_ x: [Double], at i: Int) -> Int? {
        let n = smaUsed
        guard i < x.count, i >= n - 1 + length else { return nil }
        let sm = DeliverySignal.avg(Array(x[...i]), n, ema: DeliveryMetric.signalIsEMA)
        let valid = Array(sm[(n - 1)...])
        var k = valid.count - 1, count = 0
        while k >= length, let pr = DeliveryColumns.percentRank(valid, length: length, at: k), passes(pr) {
            count += 1; k -= 1
        }
        return count
    }
}

// MARK: - DLVR and Safety (Filter-table columns)

struct DeliveryColumns {
    let dlvr: Double?        // ₹ Cr of DELIV_QTY×CLOSE on the latest NSE day, only when the 300-day highest updated that day
    let safety: Double?      // ta.sma(DELIV_QTY, 100) × 0.05 (shares)
    var pctRank: Double? = nil   // ta.percentrank(DELIV_QTY, 300) on the latest day (0–100)
    var jump: Double? = nil      // JUMP (see DeliverySignal.jump)
    var delSma: Double? = nil    // DELSMA = ta.percentrank(ta.sma(DELIV_QTY*close, 22 | 66 — as the Delivery signal), 300) (0–100)
    var streak: Int? = nil       // STREAK = consecutive days passing StreakDef (0 = not passing today)
    var t3Color: Int? = nil      // 1 = T3 rising (green), 0 = not rising (red), nil = not enough data
    var hiT3: Double? = nil      // HI/T3 = ta.highest(ta.sma(DELIV_QTY*close, 22|66), 300) / T3
    var delSmaC: Double? = nil   // DELSMAC = ta.percentrank((S / S[1] − 1) × 100, 300), S = the selected Delivery signal
    var del2: Double? = nil      // DEL2 = DELI × 100 / ta.highest(DELI, 100 or 300), DELI = DELIV_QTY × CLOSE
    var del2c: Double? = nil     // DEL2C = ta.valuewhen(DEL2 == 100, close, 0)
    // the delivery chart's own lines on that day (₹ Cr or crore shares, like the legend)
    var dLine: Double? = nil     // DELIV_LINE  (orange: smooth QTY …)
    var dHigh: Double? = nil     // DELIV_HIGH  (blue highest)
    var dSma22: Double? = nil    // DELIV_SMA22
    var dSma66: Double? = nil    // DELIV_SMA66
    var dPrank: Double? = nil    // DELIV_PRANK (percentrank of the orange line, Length)
    var delivPct: Double? = nil  // DELIV_PCT   (deliv %)
    var volSma: Double? = nil  // VOLSMA = DELSMA on traded volume: ta.percentrank(ta.sma(volume (×close when DELSMA uses value), 22 | 66), 300)
    var capC: Double? = nil  // CAP_C = ta.highest(volume × close, 12) on monthly bars (₹ Cr)
    var capM: Double? = nil  // CAPM = ta.valuewhen(CAP_C != CAP_C[1], close, 0): the month-close when that high last changed
    var jpd: Double? = nil  // JPD = delivered qty / delivered qty[1] — the raw NSE numbers, no SMA/EMA
    var cp: Double? = nil   // CP = close / close[1] (NSE close) — next to JP
    var jp: Double? = nil   // JP = smoothQTY / smoothQTY[1] — the orange line's one-day jump
    var jmp: Double? = nil  // JMP = ta.percentrank(smoothQTY / smoothQTY[1], 300) — the orange line's one-day jump, ranked
    var vdp: Double? = nil  // VDP = ta.percentrank(VD, 300)
    var vd: Double? { delivPct.flatMap { $0 > 0 ? 100 / $0 : nil } }  // VD = traded volume ÷ delivered qty
    var dealBuy: Double? = nil   // DEAL_BUY ₹ Cr that day
    var dealSell: Double? = nil  // DEAL_SELL ₹ Cr that day
    var lineGrows: [Int: Double] = [:]   // LINE_GROW_5 … LINE_GROW_100 (fixed look-backs, for formulas)
    static let lineGrowNs = [5, 10, 20, 30, 44, 66, 100]
    var hiSteps: Double? = nil   // HI_STEPS = times the blue highest stepped up in the last N days (Del2.hiStepsN)
    var hiClimb: Double? = nil   // HI_CLIMB = % the blue highest changed over those N days
    var lineSteps: Double? = nil // LINE_STEPS = days the orange line (smooth QTY …) rose in those N days
    var lineClimb: Double? = nil // LINE_CLIMB = % the orange line changed over those N days
    var lineClimbPR: Double? = nil  // LINE_CLIMB_PRANK = ta.percentrank(LINE_CLIMB, 300)
    var priceChgPR: Double? = nil   // PRICE_CHANGE_PRANK = ta.percentrank(PRICE_CHANGE, 300)
    var priceLinePR: Double? = nil // PRICE_LINE_PR = ta.percentrank(PRICE_CHANGE,300) / ta.percentrank(LINE_CHANGE,300), both % over N
    var lineStepsPR: Double? = nil // LINE_STEPS_PRANK = ta.percentrank(LINE_STEPS, 300)
    var pressure: Double? = nil  // PRESSURE = correlation (−1…+1) of the orange line with the close over those N days; 0 when the close moved sideways
    var lineGrow: Double? = nil  // LINE_GROW = smooth line ÷ smooth line[N] (N = setting: 10, 20, 30 … trading days)
    /// HI_RATIO = blue highest ÷ orange line (e.g. smooth QTY): 1.00 = the line is at its highest, 2.00 = half of it
    var hiRatio: Double? { guard let h = dHigh, let l = dLine, l > 0 else { return nil }; return h / l }
    var steepZ: Double? = nil    // STEEP_Z
    var zPRank: Double? = nil    // Z_PRANK
    var zDays: Int? = nil        // Z_PRANK_DAYS
    var dealPR: Double? = nil    // DEAL_PRANK
    var seriesCode = ""          // NSE_SERIES
    var hiChgDays: Int? = nil    // HI_CHG_DAYS = days since HI_CHG stepped up by more than the setting (Del2.hiChgMin)
    var hiChg: Double? = nil     // HI_CHG = % the delivery chart's blue highest (ta.highest(metric, Length)) rose at its last step up
    var delsmaDays: Int? = nil   // DAYS_DELSMA = ta.barssince(DELSMA > threshold) (0 = true today, nil = never / not enough data)
    let day: String          // the stock's latest NSE day

    static var length: Int { let v = UserDefaults.standard.integer(forKey: "deliv.length"); return v < 2 ? 300 : v }
    static var onlyRises: Bool { UserDefaults.standard.object(forKey: "deliv.onlyRises") as? Bool ?? true }
    static var full: Bool { UserDefaults.standard.object(forKey: "deliv.full") as? Bool ?? true }

    /// Values on the NSE day `latestDay` (normally the Filter's data day) — Pine rules: ta.highest(DELIV_QTY*close, 300)
    /// (na until 300 bars), ta.sma(DELIV_QTY, 100) (na until 100 bars), ta.percentrank(DELIV_QTY, 300).
    /// If the stock has no NSE row on that day, everything is unknown (nil).
    static func of(_ s: DeliverySeries, latestDay: String, extras: Bool = true) -> DeliveryColumns {
        guard let i = index(of: latestDay, in: s.days) else {
            return DeliveryColumns(dlvr: nil, safety: nil, pctRank: nil, day: latestDay)
        }
        let m = Array(s.metric(value: true)[...i])
        let sig = DeliverySignal.signals(m, length: length, full: full, onlyRises: onlyRises)
        let dlvr: Double? = sig.last == i ? m[i] / 1e7 : nil
        let safety: Double? = i >= 99 ? s.qty[(i - 99)...i].reduce(0, +) / 100 * 0.05 : nil
        let mode = UserDefaults.standard.integer(forKey: "deliv.jumpMode")
        let d2 = Del2.series(s, upTo: i)
        let cl = Del2.chartLine(s)
        let line = Array(cl.line.prefix(i + 1))
        func smaAt(_ n: Int) -> Double? {
            guard i >= n - 1, i < cl.base.count else { return nil }
            return cl.base[(i - n + 1)...i].reduce(0, +) / Double(n) / 1e7
        }
        let hiArr: [Double?] = line.isEmpty ? [] : DeliverySignal.highest(line, length: length, full: full)
        let hiNow: Double? = hiArr.last ?? nil
        let gN = Del2.lineGrowN
        let dv = Del2.dealValue[s.symbol.uppercased()]?[s.days[i]]
        var c = DeliveryColumns(dlvr: dlvr, safety: safety, pctRank: percentRank(s.qty, length: 300, at: i),
                               jump: DeliverySignal.jump(m, at: i, mode: mode), delSma: delSma(m, at: i, smaLength: hiSma),
                               streak: StreakDef.current.streak(m, at: i),
                               t3Color: T3Def.current.color(T3Def.current.source(s, upTo: i)),
                               hiT3: hiOverT3(m, t3Source: T3Def.current.source(s, upTo: i)),
                               delSmaC: delSmaC(s, at: i),
                               del2: d2.del2.last ?? nil,
                               del2c: d2.del2c.last ?? nil,
                               hiChgDays: nil,
                               hiChg: nil,
                               delsmaDays: DelsmaDaysDef.current.days(m, at: i, smaLength: hiSma), day: latestDay)
        c.dLine = i < cl.line.count ? cl.line[i] / 1e7 : nil
        c.dHigh = hiNow.map { $0 / 1e7 }
        if i >= gN, i < cl.line.count, cl.line[i - gN] > 0 { c.lineGrow = cl.line[i] / cl.line[i - gN] }
        for n in DeliveryColumns.lineGrowNs where i >= n && i < cl.line.count && cl.line[i - n] > 0 { c.lineGrows[n] = cl.line[i] / cl.line[i - n] }
        c.dSma22 = smaAt(22); c.dSma66 = smaAt(66)
        c.dPrank = percentRank(cl.line, length: length, at: i)
        c.delivPct = i < s.per.count ? s.per[i] : nil
        c.dealBuy = dv?.0 ?? 0; c.dealSell = dv?.1 ?? 0
        // HI_CHG / HI_CHG_DAYS from the same highest (no second pass over the series)
        let minPct = Del2.hiChgMin
        var lastBig: Int? = nil
        for j in stride(from: hiArr.count - 1, through: 1, by: -1) {
            guard let now = hiArr[j], let before = hiArr[j - 1], before > 0, now > before else { continue }
            let pct = (now / before - 1) * 100
            if c.hiChg == nil { c.hiChg = pct }
            if pct > minPct { lastBig = j; break }
        }
        c.hiChgDays = lastBig.map { hiArr.count - 1 - $0 }
        let sN = Del2.hiStepsN, e = hiArr.count - 1
        if e - sN >= 0, let a = hiArr[e - sN], a > 0, let b = hiArr[e] {
            c.hiSteps = Double(((e - sN + 1)...e).filter { (hiArr[$0] ?? 0) > (hiArr[$0 - 1] ?? .infinity) }.count)
            c.hiClimb = (b / a - 1) * 100
        }
        if e - sN >= 0, line[e - sN] > 0 {
            c.lineSteps = Double(((e - sN + 1)...e).filter { line[$0] > line[$0 - 1] }.count)
            c.lineClimb = (line[e] / line[e - sN] - 1) * 100
        }
        c.pressure = Del2.pressure(line: line, close: s.close, end: e, n: sN)
        // traded volume in DELSMA's units: delivered metric × 100 / DELIV_PER
        let vol = (0...i).map { j in j < s.per.count && s.per[j] > 0 ? m[j] * 100 / s.per[j] : m[j] }
        c.volSma = delSma(vol, at: i, smaLength: hiSma)
        c.jmp = DeliveryColumns.percentRank(Del2.jumpSeries(line), length: 300)
        if e > 0, line[e - 1] > 0 { c.jp = line[e] / line[e - 1] }
        if e > 0, e < s.close.count, s.close[e - 1] > 0 { c.cp = s.close[e] / s.close[e - 1] }
        if e > 0, e < s.qty.count, s.qty[e - 1] > 0 { c.jpd = s.qty[e] / s.qty[e - 1] }
        if let m = Del2.capMonthly(s, upTo: e) { c.capC = m.c; c.capM = m.capM }
        c.vdp = DeliveryColumns.percentRank(s.per.prefix(e + 1).map { $0 > 0 ? 100 / $0 : 0 }, length: 300)
        c.lineStepsPR = DeliveryColumns.percentRank(Del2.lineStepsSeries(line, n: sN), length: 300)
        c.priceChgPR = DeliveryColumns.percentRank(Del2.changeSeries(Array(s.close.prefix(e + 1)), n: sN), length: 300)
        c.lineClimbPR = DeliveryColumns.percentRank(Del2.changeSeries(line, n: sN), length: 300)
        if let p = c.priceChgPR, let l = c.lineClimbPR, l > 0, e < s.close.count { c.priceLinePR = p / l }
        guard extras else { c.seriesCode = i < s.seriesCode.count ? s.seriesCode[i] : ""; return c }
        let zr = Steep.zAndPRank(s, at: i)
        c.steepZ = zr.z.map { ($0 * 100).rounded() / 100 }; c.zPRank = zr.pr; c.zDays = zr.days
        if let sizes = Del2.dealValue[s.symbol.uppercased()], !sizes.isEmpty {
            var sz: [String: Double] = [:]
            for (d, v) in sizes { sz[d] = v.0 + v.1 }
            c.dealPR = DealsCenter.dealPRank(sz, axis: Array(s.days[...i])).last ?? nil
        }
        c.seriesCode = i < s.seriesCode.count ? s.seriesCode[i] : ""
        return c
    }

    /// SMA length for HI/T3: follows Delivery Analysis' Signal (66 when ta.sma(…, 66) is picked, else 22).
    /// HI/T3 for every bar (same rule as the HI/T3 column at each day).
    static func hiT3Series(_ s: DeliverySeries, length: Int = 300) -> [Double?] {
        let m = s.metric(value: true), n = hiSma
        guard m.count >= n - 1 + length else { return Array(repeating: nil, count: m.count) }
        let sm = DeliverySignal.avg(m, n, ema: DeliveryMetric.signalIsEMA)
        let hi = DeliverySignal.highest(sm, length: length, full: false)
        let t = T3Def.current.t3(T3Def.current.source(s))
        return m.indices.map { i in
            guard i >= n + length - 2, i < hi.count, let h = hi[i], i < t.count, let tv = t[i], tv > 0 else { return nil }
            return h / tv
        }
    }

    static var hiSma: Int { DeliveryMetric(rawValue: UserDefaults.standard.string(forKey: "deliv.metric") ?? "")?.smaLength ?? 22 }

    /// ta.highest(ta.sma(x, n), 300) / t3 on the last bar of x (nil until both exist: n − 1 + 300 bars for the
    /// highest, ~6 × T3 length for T3, like Pine's na; nil when T3 ≤ 0).
    static func hiOverT3(_ x: [Double], t3Source: [Double], sma n: Int = hiSma, length: Int = 300) -> Double? {
        guard x.count >= n - 1 + length else { return nil }
        let sm = DeliverySignal.avg(x, n, ema: DeliveryMetric.signalIsEMA)
        guard let hi = sm.suffix(length).max(), let t = T3Def.current.t3(t3Source).last ?? nil, t > 0 else { return nil }
        return hi / t
    }

    /// ta.percentrank(ta.sma(x, 22), 300) at bar i — Pine rules: the SMA is na for the first 21 bars, and the
    /// percent rank needs 300 earlier SMA values, so it's nil until bar 21 + 300.
    static func delSma(_ x: [Double], at i: Int, smaLength: Int = 22, length: Int = 300) -> Double? {
        guard i < x.count, i >= smaLength - 1 + length else { return nil }
        let sm = DeliverySignal.avg(Array(x[...i]), smaLength, ema: DeliveryMetric.signalIsEMA)
        let valid = Array(sm[(smaLength - 1)...])
        return percentRank(valid, length: length, at: valid.count - 1)
    }

    /// DELSMAC on bar i — the selected Delivery signal series S (Delivery Analysis: DELIV_QTY×CLOSE, DELIV_QTY,
    /// or its SMA / EMA 22…300):
    ///   chg     = (S / S[1] − 1) × 100          (today's % change)
    ///   DELSMAC = ta.percentrank(chg, 300)      (0–100: % of the previous 300 changes that were ≤ today's)
    /// With "full history" on, na until 300 earlier changes exist; otherwise ranks over the changes available.
    /// Days whose previous S is 0 have no % change and are skipped.
    static func delSmaC(_ s: DeliverySeries, at i: Int, metric k: DeliveryMetric = .current, length: Int = 300) -> Double? {
        guard i < s.qty.count, i > 0 else { return nil }
        let raw: [Double] = k == .qty ? Array(s.qty[...i]) : Array(s.metric(value: true)[...i])
        var x = raw, start = 0
        if let m = k.smaLength {
            guard raw.count >= m + 1 else { return nil }
            x = DeliverySignal.avg(raw, m, ema: k.isEMA); start = m - 1
        }
        guard i >= start + 1, x[i - 1] > 0 else { return nil }
        let now = (x[i] / x[i - 1] - 1) * 100
        let from = max(start + 1, i - length)
        if full && i - from < length { return nil }
        var c = 0, t = 0
        if from < i { for j in from..<i where x[j - 1] > 0 { t += 1; if (x[j] / x[j - 1] - 1) * 100 <= now { c += 1 } } }
        return t > 0 ? Double(c) / Double(t) * 100 : nil
    }

    /// DELSMAC for every bar at once.
    static func delSmaCSeries(_ s: DeliverySeries, metric k: DeliveryMetric = .current, length L: Int = 300) -> [Double?] {
        let raw: [Double] = k == .qty ? s.qty : s.metric(value: true)
        let n = raw.count
        var out = [Double?](repeating: nil, count: n)
        var x = raw, start = 0
        if let m = k.smaLength {
            guard n >= m + 1 else { return out }
            x = DeliverySignal.avg(raw, m, ema: k.isEMA); start = m - 1
        }
        guard start + 1 < n else { return out }
        var chg = [Double?](repeating: nil, count: n)
        for j in (start + 1)..<n where x[j - 1] > 0 { chg[j] = (x[j] / x[j - 1] - 1) * 100 }
        let isFull = full
        for i in (start + 1)..<n {
            guard let now = chg[i] else { continue }
            let from = max(start + 1, i - L)
            if isFull && i - from < L { continue }
            var c = 0, t = 0
            for j in from..<i { if let v = chg[j] { t += 1; if v <= now { c += 1 } } }
            if t > 0 { out[i] = Double(c) / Double(t) * 100 }
        }
        return out
    }

    /// Binary search in sorted day keys.
    static func index(of day: String, in days: [String]) -> Int? {
        var lo = 0, hi = days.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if days[mid] == day { return mid }
            if days[mid] < day { lo = mid + 1 } else { hi = mid - 1 }
        }
        return nil
    }

    /// Pine's ta.percentrank(src, length) on the last bar: % of the previous `length` values that are ≤ the current one
    /// (na until length + 1 bars exist).
    /// A plain delivery column's value by name (the ones DeliveryColumns holds; nil for others).
    func value(_ n: String) -> Double? {
        switch n {
        case "DLVR": return dlvr ?? 0
        case "Safety": return safety
        case "DQ_PRANK": return pctRank
        case "JUMP": return jump
        case "DELSMA": return delSma
        case "STREAK": return streak.map(Double.init)
        case "HI/T3": return hiT3
        case "DAYS_DELSMA": return delsmaDays.map(Double.init)
        case "DELSMAC": return delSmaC
        case "DEL2": return del2
        case "DEL2C": return del2c
        case "HI_CHG": return hiChg
        case "HI_CHG_DAYS": return hiChgDays.map(Double.init)
        case "DELIV_LINE": return dLine
        case "DELIV_HIGH": return dHigh
        case "DELIV_SMA22": return dSma22
        case "DELIV_SMA66": return dSma66
        case "DELIV_PRANK": return dPrank
        case "DELIV_PCT": return delivPct
        case "VD": return vd
        case "VDP": return vdp
        case "JMP": return jmp
        case "JP": return jp
        case "CP": return cp
        case "JPD": return jpd
        case "CAP_C": return capC
        case "CAPM": return capM
        case "VOLSMA": return volSma
        case "DEAL_BUY": return dealBuy
        case "DEAL_SELL": return dealSell
        case "DEAL_NET": return (dealBuy ?? 0) - (dealSell ?? 0)
        case "DEALSIZE": return (dealBuy ?? 0) + (dealSell ?? 0)
        case "HI_RATIO": return hiRatio
        case "LINE_GROW": return lineGrow
        case "HI_STEPS": return hiSteps
        case "HI_CLIMB": return hiClimb
        case "LINE_STEPS": return lineSteps
        case "LINE_CLIMB": return lineClimb
        case "PRESSURE": return pressure
        case "LINE_STEPS_PRANK": return lineStepsPR
        case "PRICE_LINE_PR": return priceLinePR
        case "LINE_CLIMB_PRANK": return lineClimbPR
        case "PRICE_CHANGE_PRANK": return priceChgPR
        case let x where x.hasPrefix("LINE_GROW_"): return Int(x.dropFirst(10)).flatMap { lineGrows[$0] }
        case "STEEP_Z": return steepZ
        case "Z_PRANK": return zPRank
        case "Z_PRANK_DAYS": return zDays.map(Double.init)
        case "DEAL_PRANK": return dealPR
        default: return nil
        }
    }
    static let plainNames: Set<String> = ["DLVR", "Safety", "DQ_PRANK", "JUMP", "DELSMA", "STREAK", "HI/T3", "DAYS_DELSMA",
        "DELSMAC", "DEL2", "DEL2C", "HI_CHG", "HI_CHG_DAYS", "DELIV_LINE", "DELIV_HIGH", "DELIV_SMA22", "DELIV_SMA66",
        "DELIV_PRANK", "DELIV_PCT", "DEAL_BUY", "DEAL_SELL", "DEAL_NET", "DEALSIZE", "HI_RATIO", "LINE_GROW",
        "LINE_GROW_5", "LINE_GROW_10", "LINE_GROW_20", "LINE_GROW_30", "LINE_GROW_44", "LINE_GROW_66", "LINE_GROW_100", "STEEP_Z", "Z_PRANK", "Z_PRANK_DAYS", "DEAL_PRANK", "HI_STEPS", "HI_CLIMB", "LINE_STEPS", "LINE_CLIMB", "PRESSURE", "LINE_STEPS_PRANK", "PRICE_LINE_PR", "LINE_CLIMB_PRANK", "PRICE_CHANGE_PRANK", "VD", "VDP", "VOLSMA", "JMP", "JP", "CP", "JPD", "CAP_C", "CAPM"]

    static func percentRank(_ x: [Double], length: Int, at i: Int? = nil) -> Double? {
        let i = i ?? x.count - 1
        guard length > 0, i >= length, i < x.count else { return nil }
        var c = 0
        for k in (i - length)..<i where x[k] <= x[i] { c += 1 }
        return Double(c) / Double(length) * 100
    }

    /// Every stock's values on the stored NSE day closest to (not after) `asOf`.
    /// `extras`: also STEEP_Z / Z_PRANK / DEAL_PRANK (the costly ones) — skipped when no formula needs them.
    /// `who` names the caller in the Profiler; `background` uses 2 cores instead of all of them (quiet fan).
    static func all(_ b: DeliveryBook, asOf: String? = nil, extras: Bool = true, who: String = "", background: Bool = false) -> [String: DeliveryColumns] {
        let name = (extras ? "Delivery columns · all stocks" : "Delivery columns · all stocks (light)") + (who.isEmpty ? "" : " · " + who)
        return Profiler.shared.measure(name) { allUntimed(b, asOf: asOf, extras: extras, background: background) }
    }
    private static func allUntimed(_ b: DeliveryBook, asOf: String?, extras: Bool, background: Bool) -> [String: DeliveryColumns] {
        let day = asOf.flatMap { a in b.days.last(where: { $0 <= a }) } ?? b.days.last ?? ""
        // every stock on its own core (each stock's columns only read its own series)
        let items = Array(b.series)
        var res = [DeliveryColumns?](repeating: nil, count: items.count)
        let lock = NSLock()
        let chunk = background ? (items.count + 1) / 2 : 64
        DispatchQueue.concurrentPerform(iterations: max(1, (items.count + chunk - 1) / max(1, chunk))) { k in
            var part: [(Int, DeliveryColumns)] = []
            for j in (k * chunk)..<min(items.count, (k + 1) * chunk) { part.append((j, of(items[j].value, latestDay: day, extras: extras))) }
            lock.lock(); for (j, c) in part { res[j] = c }; lock.unlock()
        }
        var out: [String: DeliveryColumns] = [:]
        out.reserveCapacity(items.count)
        for (j, it) in items.enumerated() { if let c = res[j] { out[it.key] = c } }
        return out
    }
}

// MARK: - Shared state (download, daily update, the book)

@MainActor final class DeliveryCenter: ObservableObject {
    static let shared = DeliveryCenter()

    @Published private(set) var book = DeliveryBook()
    @Published private(set) var storedDays: [String] = []
    @Published private(set) var isFetching = false
    @Published private(set) var isLoading = false
    @Published var status: String?
    @Published private(set) var progress: (done: Int, total: Int) = (0, 0)
    @Published private(set) var revision = 0
    /// Per symbol, for the Filter / Data tables: DLVR (₹ Cr when ta.highest(DELIV_QTY×CLOSE, 300) updated on the
    /// latest NSE day, else nil) and Safety (= ta.sma(DELIV_QTY, 100) × 0.05).
    @Published private(set) var columns: [String: DeliveryColumns] = [:]
    var onReload: (() -> Void)?
    /// NSE trading days (from Yahoo's NIFTY 50 history) — the reference to find gaps in the stored files.
    @Published private(set) var calendar: [String] = []
    private var colCache: (rev: Int, day: String, cols: [String: DeliveryColumns])?
    private var calendarCheckedAt = Date.distantPast

    private static var calendarURL: URL { DeliveryFiles.folder.appendingPathComponent("nse_trading_days.json") }

    /// Trading days with no stored file, between the first stored day and the last trading day.
    var gaps: [String] {
        guard let first = storedDays.first else { return [] }
        let have = Set(storedDays)
        return calendar.filter { $0 >= first && !have.contains($0) }
    }

    /// Recompute the Filter columns (e.g. after changing how JUMP is calculated).
    func refreshColumns() { Del2.syncDeals(); colCache = nil; computingKey = nil; onReload?() }

    /// The stored NSE day the Filter columns use for a data day (the same day, or the last one before it).
    func nseDay(asOf: String) -> String? { book.days.last(where: { $0 <= asOf }) }

    /// DLVR / Safety / DQ_PRANK for every stock on the NSE day matching `asOf` (cached per data revision and day).
    /// Worked out in the background (it's heavy: DELSMA, DELSMAC, T3… for every stock); until it's ready the Filter
    /// keeps the previous values for that day (or shows the columns blank), then refreshes once.
    func columns(asOf: String) -> [String: DeliveryColumns] {
        let day = nseDay(asOf: asOf) ?? ""
        if let c = colCache, c.rev == revision, c.day == day { return c.cols }
        let key = "\(revision)|\(day)"
        if computingKey != key {
            computingKey = key
            let b = book, rev = revision
            Task {
                let cols = await Task.detached(priority: .userInitiated) { DeliveryColumns.all(b, asOf: asOf) }.value
                guard self.revision == rev, self.computingKey == key else { return }
                self.colCache = (rev, day, cols)
                MemoryRelief.giveBack()
                self.computingKey = nil
                self.onReload?()
            }
        }
        if let c = colCache, c.day == day { return c.cols }       // older data for the same day, meanwhile
        return [:]
    }
    private var computingKey: String?

    /// Fetches NSE's trading calendar (Yahoo ^NSEI daily bars, 5 years) and keeps it on disk.
    func refreshCalendar(force: Bool = false) async {
        if calendar.isEmpty, let d = try? Data(contentsOf: Self.calendarURL), let c = try? JSONDecoder().decode([String].self, from: d) { calendar = c }
        guard force || Date().timeIntervalSince(calendarCheckedAt) > 6 * 3600 else { return }
        calendarCheckedAt = Date()
        guard let s = try? await YahooClient.daily("^NSEI", range: "5y") else { return }
        let merged = Array(Set(calendar).union(s.days)).sorted()
        calendar = merged
        if let d = try? JSONEncoder().encode(merged) { try? d.write(to: Self.calendarURL, options: .atomic) }
    }

    /// Checks the stored days against the trading calendar and downloads any that are missing.
    func repairGaps() {
        Task {
            await refreshCalendar()
            let g = gaps
            guard !g.isEmpty else { status = "Checked against NSE's trading calendar: no missing days (\(storedDays.count) stored)."; return }
            status = "\(g.count) trading day\(g.count == 1 ? "" : "s") missing (e.g. \(g.prefix(3).joined(separator: ", "))) — downloading…"
            download(target: max(600, storedDays.count), extra: g)
        }
    }

    private var task: Task<Void, Never>?
    private var lastAutoCheck = Date.distantPast
    private var loaded = false

    static let istCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata") ?? .current
        return c
    }()
    static func key(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = istCalendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    func loadIfNeeded() {
        guard !loaded, !isLoading else { return }
        loaded = true
        reload()
    }

    private var reloadAgain = false

    func reload() {
        // one build at a time; asks during a build are merged into one more build afterwards
        if isLoading { reloadAgain = true; return }
        if SymbolRenames.shared.isEmpty { _ = SymbolBook.load() }          // NSE renames, before the history is built
        isLoading = true
        Task {
            let days = DeliveryFiles.days()
            let recent = Array(days.suffix(DeliveryBook.memoryDays))
            // same files (names, sizes, times) and same renames as the last build → nothing to rebuild
            let sig = await Task.detached(priority: .userInitiated) { () -> String in
                let fm = FileManager.default
                var h = Hasher()
                for d in recent {
                    let a = try? fm.attributesOfItem(atPath: DeliveryFiles.url(d).path)
                    h.combine(d); h.combine((a?[.size] as? NSNumber)?.intValue ?? 0)
                    h.combine((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
                }
                h.combine(SymbolRenames.shared.aliases.sorted { $0.key < $1.key }.map { $0.key + ">" + $0.value })
                return "\(recent.count)|\(h.finalize())"
            }.value
            if sig == self.builtSig, !self.book.days.isEmpty {
                self.isLoading = false
                if self.reloadAgain { self.reloadAgain = false; self.reload() }
                return
            }
            let b = await Task.detached(priority: .userInitiated) { DeliveryBook.build(days: recent, load: DeliveryFiles.load) }.value
            let cols = await Task.detached(priority: .userInitiated) { DeliveryColumns.all(b) }.value
            self.book = b
            self.builtSig = sig
            self.storedDays = days
            self.columns = cols
            self.isLoading = false
            self.revision += 1
            // the latest day was just worked out in the background — keep it, so the Filter doesn't redo it on the main thread
            self.colCache = (self.revision, b.days.last ?? "", cols)
            self.onReload?()
            if self.reloadAgain { self.reloadAgain = false; self.reload(); return }
            // VaR removed (was memory and downloads); its old files are cleared once
            if !UserDefaults.standard.bool(forKey: "var.removed") {
                UserDefaults.standard.set(true, forKey: "var.removed")
                let f = HistoryStore.folder.deletingLastPathComponent().appendingPathComponent("VaR", isDirectory: true)
                Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: f) }
            }
            // once per session: find days missing against the trading calendar and fetch them
            if !self.repairedThisSession, !days.isEmpty, !DemoShots.active {
                self.repairedThisSession = true
                await self.refreshCalendar()
                if !self.gaps.isEmpty && !self.isFetching { self.repairGaps() }
            }
        }
    }
    private var repairedThisSession = false
    private var builtSig = ""

    /// Weekdays from today back until `target` trading days are covered (holidays allowed for), newest first.
    private func wantedDays(target: Int) -> [String] {
        let have = Set(DeliveryFiles.days()), none = DeliveryFiles.missing()
        var out: [String] = []
        var d = Date()
        var weekdays = 0
        let limit = target + target / 12 + 25                  // ~15 NSE holidays a year
        while weekdays < limit {
            let wd = Self.istCalendar.component(.weekday, from: d)   // 1 = Sunday, 7 = Saturday
            if wd != 1 && wd != 7 {
                weekdays += 1
                let k = Self.key(d)
                if !have.contains(k) && !none.contains(k) { out.append(k) }
            }
            d = Self.istCalendar.date(byAdding: .day, value: -1, to: d) ?? d.addingTimeInterval(-86_400)
        }
        return out
    }

    /// Downloads every missing trading day back to `target` days (first run ≈ 600 files; later runs only new days).
    func download(target: Int = 600, extra: [String] = []) {
        guard !isFetching else { return }
        // Trading days (per the calendar) are never "holidays": forget any that were wrongly marked
        let cal = Set(calendar)
        var none = DeliveryFiles.missing()
        if !cal.isEmpty { let before = none.count; none.subtract(cal); if none.count != before { DeliveryFiles.saveMissing(none) } }
        var todo = wantedDays(target: target)
        let have = Set(DeliveryFiles.days())
        for d in extra + gaps where !have.contains(d) && !todo.contains(d) { todo.append(d) }
        todo.sort(by: >)
        guard !todo.isEmpty else { status = "Up to date — \(storedDays.count) days stored."; return }
        isFetching = true
        progress = (0, todo.count)
        status = "Downloading \(todo.count) day\(todo.count == 1 ? "" : "s") from NSE…"
        let today = Self.key(Date())
        task = Task {
            var missing = DeliveryFiles.missing()
            var got = 0, blockedRun = 0
            var notYet: [String] = []
            var blockedMsg: String?
            let width = 4
            var i = 0
            while i < todo.count && !Task.isCancelled {
                let batch = Array(todo[i..<min(i + width, todo.count)])
                i += batch.count
                let results = await withTaskGroup(of: (String, NSEDeliveryClient.Result).self) { g in
                    for d in batch { g.addTask { (d, await NSEDeliveryClient.fetch(d)) } }
                    var r: [(String, NSEDeliveryClient.Result)] = []
                    for await x in g { r.append(x) }
                    return r
                }
                for (d, r) in results {
                    switch r {
                    case .rows(let rows):
                        try? DeliveryFiles.save(rows, day: d)
                        got += 1; blockedRun = 0
                    case .noFile:
                        // a holiday — unless NSE's calendar says it was a trading day (then try again next time)
                        if d < today && !cal.contains(d) { missing.insert(d) } else { notYet.append(d) }
                        blockedRun = 0
                    case .blocked(let m):
                        blockedRun += 1; blockedMsg = m
                    }
                }
                self.progress = (i, todo.count)
                self.status = "Downloading from NSE… \(i)/\(todo.count) (\(got) trading days saved)"
                if blockedRun >= 8 { break }
                try? await Task.sleep(nanoseconds: 250_000_000)     // be gentle with NSE
            }
            DeliveryFiles.saveMissing(missing)
            self.isFetching = false
            if blockedRun >= 8 {
                self.status = "NSE stopped answering (\(blockedMsg ?? "blocked")) after \(got) days — try again later; what was saved is kept."
            } else {
                self.status = Task.isCancelled ? "Stopped — \(got) new days saved." : "Done — \(got) new trading day\(got == 1 ? "" : "s") saved."
                    + (notYet.filter { $0 < today }.isEmpty ? "" : " NSE has no file yet for \(notYet.filter { $0 < today }.sorted().prefix(4).joined(separator: ", ")) — will retry.")
            }
            self.reload()
        }
    }

    func cancel() { task?.cancel() }

    // MARK: Per-stock recheck (fills gaps on one stock's chart)

    /// Result of the last recheck per symbol, shown on its delivery chart.
    @Published var recheckNote: [String: String] = [:]
    @Published private(set) var rechecking: String?

    /// NSE trading days between the stock's first stored day and the latest calendar day that have no row for it.
    func stockGaps(_ symbol: String) -> [String] {
        guard let s = book.series[symbol], let first = s.days.first else { return [] }
        let have = Set(s.days)
        let last = calendar.last ?? book.days.last ?? first
        let ref = calendar.isEmpty ? book.days : calendar
        return ref.filter { $0 >= first && $0 <= last && !have.contains($0) }
    }

    /// Re-downloads the NSE files for the days this stock is missing (day files that are missing, and day files
    /// that exist but have no row for it), then rebuilds. Days NSE itself has no row for = not traded / suspended.
    func recheck(_ symbol: String) {
        guard rechecking == nil, !isFetching else { return }
        rechecking = symbol
        recheckNote[symbol] = "Rechecking…"
        Task {
            await refreshCalendar()
            let gaps = stockGaps(symbol).sorted(by: >)
            guard !gaps.isEmpty else {
                rechecking = nil
                recheckNote[symbol] = "No gaps: a row on every NSE trading day since \(book.series[symbol]?.days.first ?? "—")."
                return
            }
            let todo = Array(gaps.prefix(150))
            var fixed = 0, noRow: [String] = [], failed = 0, i = 0
            while i < todo.count {
                let batch = Array(todo[i..<min(i + 4, todo.count)]); i += batch.count
                let results = await withTaskGroup(of: (String, NSEDeliveryClient.Result).self) { g in
                    for d in batch { g.addTask { (d, await NSEDeliveryClient.fetch(d)) } }
                    var r: [(String, NSEDeliveryClient.Result)] = []
                    for await x in g { r.append(x) }
                    return r
                }
                for (d, r) in results {
                    switch r {
                    case .rows(let rows):
                        try? DeliveryFiles.save(rows, day: d)
                        if rows.contains(where: { $0.symbol == symbol }) { fixed += 1 } else { noRow.append(d) }
                    case .noFile, .blocked: failed += 1
                    }
                }
                recheckNote[symbol] = "Rechecking \(i)/\(todo.count) days…"
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            rechecking = nil
            var note = fixed > 0 ? "Filled \(fixed) day\(fixed == 1 ? "" : "s")." : "Nothing new from NSE."
            if !noRow.isEmpty {
                let r = noRow.sorted()
                note += " NSE has no row for \(symbol) on \(r.count) trading day\(r.count == 1 ? "" : "s") (\(r.first!) … \(r.last!)) — not traded / suspended then, so those stay empty."
            }
            if failed > 0 { note += " \(failed) day\(failed == 1 ? "" : "s") couldn't be fetched (NSE busy) — try again later." }
            if gaps.count > todo.count { note += " Checked the latest \(todo.count) of \(gaps.count) gap days; press again for older ones." }
            recheckNote[symbol] = note
            if fixed > 0 { reload() }
        }
    }

    /// Called from the app's refresh loop: picks up new days once an hour (only after history exists).
    func autoUpdateIfDue() {
        guard !DemoShots.active, !isFetching, Date().timeIntervalSince(lastAutoCheck) > 3600, !DeliveryFiles.days().isEmpty else { return }
        lastAutoCheck = Date()
        download(target: max(600, DeliveryFiles.days().count))
    }
}


// MARK: - DEL2 / DEL2C (Chart 3 and the Filter's C/DL2C)
//
//   DELI  = DELIV_QTY × CLOSE
//   DEL2  = DELI × 100 / ta.highest(DELI, L)        L = 100 or 300 (Settings / Chart 3)
//   DEL2C = ta.valuewhen(DEL2 == 100, close, 0)     close on the latest day DELI made its L-day high
// "== 100" is tested as DELI ≥ the L-day highest (the same days, without floating-point rounding).
// Pine rules: with "full history" on, nothing until L bars exist.
enum Del2 {
    static var length: Int { UserDefaults.standard.integer(forKey: "del2.len") == 300 ? 300 : 100 }

    /// Rolling ta.highest over `n` bars (O(count) with a monotonic queue).
    static func highest(_ x: [Double], _ n: Int, full: Bool) -> [Double?] {
        var out = [Double?](repeating: nil, count: x.count)
        var q: [Int] = [], head = 0
        for i in x.indices {
            while q.count > head, x[q[q.count - 1]] <= x[i] { q.removeLast() }
            q.append(i)
            if q[head] <= i - n { head += 1 }
            if !full || i >= n - 1 { out[i] = x[q[head]] }
            if head > 512 { q.removeFirst(head); head = 0 }
        }
        return out
    }

    /// HI_CHG: how much the delivery chart's blue "highest" (ta.highest(Delivery metric, Length)) rose, in %, the
    /// last time it stepped up (on or before `end`). Drops when an old high leaves the window are not steps up.
    static func hiChange(_ s: DeliverySeries, upTo end: Int, length L: Int = DeliveryColumns.length, full: Bool = DeliveryColumns.full) -> Double? {
        let r = hiChangeSeries(s, upTo: end, length: L, full: full)
        return r.chg.last ?? nil
    }

    /// The delivery chart's orange line (its Delivery metric, Raw / Smooth, deal shares added when "+ to delivery"
    /// is on) and the raw series its sma22 / sma66 lines are taken from (shares for a QTY metric, else ₹ value).
    static func chartLine(_ s: DeliverySeries) -> (line: [Double], base: [Double]) {
        let shown = DeliveryChartBasis.metric(signal: .current, basis: UserDefaults.standard.string(forKey: DeliveryChartBasis.key) ?? "")
        var src = s
        if let add = dealQty[s.symbol.uppercased()], !add.isEmpty {
            for (i, d) in s.days.enumerated() where i < src.qty.count { if let q = add[d] { src.qty[i] += q } }
        }
        return (src.metric(shown), shown == .qty ? src.qty : src.metric(value: true))
    }

    /// Deal ₹ Cr by symbol → day: (buy, sell). Always kept (DEAL_BUY / DEAL_SELL / DEAL_NET / DEALSIZE columns).
    static var dealValue: [String: [String: (Double, Double)]] = [:]

    /// Deal shares by symbol → day, set (on the main thread) while the chart's "+ to delivery" is on; empty otherwise.
    static var dealQty: [String: [String: Double]] = [:]

    @MainActor static func syncDeals() {
        var dv: [String: [String: (Double, Double)]] = [:]
        for (sym, list) in DealsCenter.shared.bySymbol {
            var m: [String: (Double, Double)] = [:]
            for d in list {
                var e = m[d.day] ?? (0, 0)
                if d.isBuy { e.0 += d.valueCr } else { e.1 += d.valueCr }
                m[d.day] = e
            }
            dv[sym.uppercased()] = m
        }
        dealValue = dv
        guard DeliverySeries.addDeals else { dealQty = [:]; return }
        var m: [String: [String: Double]] = [:]
        for sym in DealsCenter.shared.bySymbol.keys { m[sym.uppercased()] = DealsCenter.shared.dealQtyByDay(sym) }
        dealQty = m
    }

    /// LINE_GROW's N: compare the orange line (smooth QTY …) with its value this many trading days earlier.
    /// HI_STEPS / HI_CLIMB look-back (trading days).
    static var hiStepsN: Int { max(1, UserDefaults.standard.object(forKey: "hi.stepsN") as? Int ?? 22) }
    /// Monthly bars over the last 900 trading days up to day e (the month in progress counts as a bar): volume = traded qty, close = last close.
    /// C = ta.highest(volume × close, 12) in ₹ Cr; CapM = ta.valuewhen(C != C[1], close, 0).
    static func capMonthly(_ s: DeliverySeries, upTo e: Int) -> (c: Double, capM: Double)? {
        guard e >= 0, e < s.days.count, e < s.close.count else { return nil }
        var vc: [Double] = [], cl: [Double] = []
        var month = "", v = 0.0
        for k in max(0, e - 899)...e {                       // the last 900 trading days
            let m = String(s.days[k].prefix(7))
            if m != month {
                if !month.isEmpty { vc.append(v * cl[cl.count - 1] / 1e7) }
                month = m; v = 0; cl.append(s.close[k])
            }
            let traded = k < s.per.count && s.per[k] > 0 && k < s.qty.count ? s.qty[k] * 100 / s.per[k] : 0
            v += traded
            cl[cl.count - 1] = s.close[k]
        }
        vc.append(v * (cl.last ?? 0) / 1e7)
        guard vc.count >= 12 else { return nil }
        var hi: [Double] = []
        for i in 11..<vc.count { hi.append(vc[(i - 11)...i].max() ?? 0) }
        var capM: Double?
        for j in stride(from: hi.count - 1, through: 1, by: -1) where hi[j] != hi[j - 1] { capM = cl[j + 11]; break }
        guard let cm = capM, let c = hi.last else { return nil }
        return (c, cm)
    }

    /// line / line[1] on every bar (0 where it can't be worked out) — what JMP ranks.
    static func jumpSeries(_ line: [Double]) -> [Double] {
        line.indices.map { k in k > 0 && line[k - 1] > 0 ? line[k] / line[k - 1] : 0 }
    }

    /// LINE_STEPS on every bar (days the line rose in the n bars up to it); 0 before there are n bars.
    static func lineStepsSeries(_ line: [Double], n: Int) -> [Double] {
        var out = [Double](repeating: 0, count: line.count), run = 0
        for k in line.indices {
            if k >= 1 && line[k] > line[k - 1] { run += 1 }
            if k - n >= 1 && line[k - n] > line[k - n - 1] { run -= 1 }
            out[k] = Double(run)
        }
        return out
    }

    /// % change over n bars on every bar (0 where it can't be worked out).
    static func changeSeries(_ x: [Double], n: Int) -> [Double] {
        x.indices.map { k in k >= n && x[k - n] > 0 ? (x[k] / x[k - n] - 1) * 100 : 0 }
    }

    /// PRESSURE's sideways band: the close moving less than this % over N days counts as sideways (PRESSURE 0).
    static var pressureBand: Double { UserDefaults.standard.object(forKey: "pressure.band") as? Double ?? 2 }

    /// PRESSURE on bar `e`: Pearson correlation of the orange line with the close over the last n + 1 bars
    /// (+1 = both rising together, −1 = line up while the close falls); 0 when the close moved less than the band.
    static func pressure(line: [Double], close: [Double], end e: Int, n: Int, band: Double = Del2.pressureBand) -> Double? {
        guard e - n >= 0, e < line.count, e < close.count, close[e - n] > 0 else { return nil }
        if abs(close[e] / close[e - n] - 1) * 100 < band { return 0 }
        let xs = Array(line[(e - n)...e]), ys = Array(close[(e - n)...e])
        let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for k in xs.indices {
            let dx = xs[k] - mx, dy = ys[k] - my
            sxy += dx * dy; sxx += dx * dx; syy += dy * dy
        }
        guard sxx > 0, syy > 0 else { return 0 }
        return sxy / (sxx * syy).squareRoot()
    }

    static var lineGrowN: Int { max(1, UserDefaults.standard.object(forKey: "line.growN") as? Int ?? 10) }
    /// The legend's LINE_GROW look-backs: the column's N plus up to two more (0 = off).
    static var lineGrowLegendNs: [Int] {
        var out = [lineGrowN]
        for k in ["line.growN2", "line.growN3"] { let n = UserDefaults.standard.integer(forKey: k); if n > 0, !out.contains(n) { out.append(n) } }
        return out
    }

    /// HI_CHG_DAYS threshold: days since HI_CHG last stepped up by more than this many % (setting, default 20).
    static var hiChgMin: Double { UserDefaults.standard.object(forKey: "hichg.min") as? Double ?? 20 }

    /// Per day: HI_CHG (the last step up's %, carried forward) and HI_CHG_DAYS (trading days since a step up of
    /// more than `minPct` %; 0 = today).
    static func hiChangeSeries(_ s: DeliverySeries, upTo end: Int? = nil, length L: Int = DeliveryColumns.length, full: Bool = DeliveryColumns.full,
                               minPct: Double = Del2.hiChgMin) -> (chg: [Double?], days: [Int?], step: [Bool]) {
        // the delivery chart's blue "highest": ta.highest(<the chart's Delivery metric, e.g. smooth QTY>, Length)
        let x = chartLine(s).line
        let n = min(x.count, (end ?? Int.max - 1) + 1)
        guard n > 0 else { return ([], [], []) }
        let hi = DeliverySignal.highest(Array(x.prefix(n)), length: L, full: full)
        var chg = [Double?](repeating: nil, count: n), days = [Int?](repeating: nil, count: n)
        var cur: Double? = nil, lastBig: Int? = nil
        var step = [Bool](repeating: false, count: n)
        for i in 0..<n {
            if i > 0, let now = hi[i], let before = hi[i - 1], before > 0, now > before {
                let pct = (now / before - 1) * 100
                cur = pct; step[i] = true
                if pct > minPct { lastBig = i }
            }
            chg[i] = cur
            days[i] = lastBig.map { i - $0 }
        }
        return (chg, days, step)
    }

    static func series(_ s: DeliverySeries, upTo end: Int? = nil, length L: Int = Del2.length, full: Bool = DeliveryColumns.full)
        -> (del2: [Double?], del2c: [Double?]) {
        let n = min(s.qty.count, s.close.count, (end ?? Int.max - 1) + 1)
        guard n > 0 else { return ([], []) }
        let deli = (0..<n).map { s.qty[$0] * s.close[$0] }
        let hi = highest(deli, L, full: full)
        var d2 = [Double?](repeating: nil, count: n), dc = [Double?](repeating: nil, count: n)
        // DEL2C in today's share terms: NSE's closes are raw, so a split / bonus (e.g. BLSE 1:2 split, Oct 2026)
        // would leave the pre-split close (twice the price) as DEL2C. Charts use Yahoo's split-adjusted candles.
        let f = splitFactors(Array(s.close.prefix(n)))
        var lastC: Double?
        for i in 0..<n {
            if let h = hi[i], h > 0 {
                d2[i] = deli[i] >= h ? 100 : deli[i] * 100 / h
                if deli[i] >= h { lastC = s.close[i] * f[i] }
            }
            dc[i] = lastC
        }
        return (d2, dc)
    }

    /// Price ratios of splits / bonuses: a one-day close-to-close jump beyond NSE's 20% band that matches a usual
    /// ratio (1:2 split → ½, 1:1 bonus → ½, 1:2 bonus → ⅔, 1:10 split → ⅒ …; reverse for consolidations).
    static let actionRatios: [Double] = [1.0 / 2, 1.0 / 3, 1.0 / 4, 1.0 / 5, 1.0 / 10, 2.0 / 3, 3.0 / 4, 4.0 / 5, 2.0 / 5, 3.0 / 5, 5.0 / 6, 1.0 / 20, 2, 3, 4, 5, 10]

    /// Multiplier per day that puts NSE's raw close in today's share terms (1 after the last split / bonus).
    static func splitFactors(_ c: [Double]) -> [Double] {
        var f = [Double](repeating: 1, count: c.count)
        guard c.count > 1 else { return f }
        var acc = 1.0
        for i in stride(from: c.count - 1, through: 1, by: -1) {
            f[i] = acc
            guard c[i - 1] > 0, c[i] > 0 else { continue }
            let r = c[i] / c[i - 1]
            if r < 0.78 || r > 1.28, let k = actionRatios.min(by: { abs($0 - r) / $0 < abs($1 - r) / $1 }), abs(k - r) / k < 0.08 {
                acc *= k
            }
        }
        f[0] = acc
        return f
    }
}
