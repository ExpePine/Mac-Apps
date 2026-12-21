import Foundation

/// NSE Clearing's daily VaR margin rates (C_VAR1_DDMMYYYY_N.DAT; N = snapshot, 6 = end of day) for each stock:
/// security VaR, VaR margin, extreme loss rate and the applicable margin rate, in %. Kept per day on disk
/// (StockScreener/VaR/<day>.json) and shown in the delivery chart legend. The download address is NSE's public
/// archive as far as we know — it isn't documented and can change.
enum VarStore {
    struct Rate: Codable { let secVar: Double?; let varMargin: Double; let elm: Double?; let applicable: Double? }

    private static let lock = NSLock()
    private static var byDay: [String: [String: Rate]] = [:]
    private static var loaded = false
    private(set) static var status = ""

    static var folder: URL { HistoryStore.folder.deletingLastPathComponent().appendingPathComponent("VaR", isDirectory: true) }

    /// The rate for a stock on a day ("2026-12-18"), if that day's file was downloaded.
    static func rate(_ sym: String, _ day: String) -> Rate? {
        loadOnce()
        lock.lock(); defer { lock.unlock() }
        return byDay[day]?[sym]
    }

    private static func loadOnce() {
        lock.lock(); let done = loaded; loaded = true; lock.unlock()
        guard !done else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var out: [String: [String: Rate]] = [:]
        for f in files where f.pathExtension == "json" {
            if let d = try? Data(contentsOf: f), let m = try? JSONDecoder().decode([String: Rate].self, from: d) {
                out[f.deletingPathExtension().lastPathComponent] = m
            }
        }
        lock.lock(); byDay.merge(out) { a, _ in a }; lock.unlock()
    }

    private static func has(_ d: String) -> Bool { lock.lock(); defer { lock.unlock() }; return byDay[d] != nil }
    private static func keep(_ d: String, _ r: [String: Rate]) { lock.lock(); byDay[d] = r; lock.unlock() }

    /// "20,TCS,EQ,INE467B01029,3.50,4.20,7.70,3.50,0.00,11.20" → TCS (EQ / BE / BZ / SM / ST rows).
    static func parse(_ data: Data) -> [String: Rate] {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return [:] }
        var out: [String: Rate] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let c = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard c.count >= 7, c[0] == "20", let vm = Double(c[6]) else { continue }
            let sym = c[1].uppercased(), series = c[2].uppercased()
            if out[sym] != nil && series != "EQ" { continue }      // one row per symbol, EQ first
            out[sym] = Rate(secVar: Double(c[4]), varMargin: vm, elm: c.count > 7 ? Double(c[7]) : nil,
                            applicable: c.count > 9 ? Double(c[9]) : nil)
        }
        return out
    }

    /// Download the newest days that aren't on disk yet (up to `backfill` trading days back).
    static func update(days: [String], backfill: Int = 60) async {
        loadOnce()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let want = days.suffix(backfill).reversed().filter { !has($0) }
        var got = 0, failed = 0
        for d in want {
            let p = d.split(separator: "-")
            guard p.count == 3 else { continue }
            let f = "\(p[2])\(p[1])\(p[0])"
            var rates: [String: Rate] = [:]
            for n in stride(from: 6, through: 1, by: -1) {
                guard let u = URL(string: "https://nsearchives.nseindia.com/archives/nsccl/var/C_VAR1_\(f)_\(n).DAT"),
                      let data = try? await NSEDealsClient.raw(u, referer: "https://www.nseindia.com/all-reports") else { continue }
                rates = parse(data)
                if rates.count > 100 { break }
            }
            if rates.count > 100 {
                if let j = try? JSONEncoder().encode(rates) { try? j.write(to: folder.appendingPathComponent(d + ".json"), options: .atomic) }
                keep(d, rates)
                got += 1
            } else {
                failed += 1
                if failed >= 5 && got == 0 { break }             // NSE refusing or the address moved: try again next time
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        status = want.isEmpty ? "" : "VaR: \(got) day(s) downloaded" + (failed > 0 ? ", \(failed) not available" : "")
    }

    static func legend(_ r: Rate) -> String {
        var s = String(format: "VaR %.2f%%", r.varMargin)
        if let e = r.elm { s += String(format: " · ELM %.2f%%", e) }
        if let a = r.applicable { s += String(format: " · margin %.2f%%", a) }
        return s
    }
}
