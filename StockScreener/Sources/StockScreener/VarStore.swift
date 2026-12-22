import Foundation

/// NSE Clearing's daily VaR margin rates (C_VAR1_DDMMYYYY_N.DAT; N = snapshot, 6 = end of day) for each stock:
/// security VaR, VaR margin, extreme loss rate and the applicable margin rate, in %. Kept per day on disk
/// (StockScreener/VaR/<day>.json) and shown in the delivery chart legend. The download address is NSE's public
/// archive as far as we know — it isn't documented and can change.
enum VarStore {
    struct Rate: Codable { let secVar: Double?; let varMargin: Double; let elm: Double?; let applicable: Double? }

    /// In memory, kept small: per stock, one 16-byte entry per day (sorted by day).
    private struct Packed { let day: Int32; let v: Float; let e: Float; let a: Float }
    private static let lock = NSLock()
    private static var bySym: [String: [Packed]] = [:]
    private static var haveDays = Set<String>()
    private static var loaded = false
    private static func dayInt(_ d: String) -> Int32 { Int32(d.replacingOccurrences(of: "-", with: "")) ?? 0 }
    private(set) static var status = ""

    static var folder: URL { HistoryStore.folder.deletingLastPathComponent().appendingPathComponent("VaR", isDirectory: true) }

    /// The rate for a stock on a day ("2026-12-18"), if that day's file was downloaded.
    /// Reads only what's in memory (the files are loaded in the background by `update`), so a chart never waits.
    static func rate(_ sym: String, _ day: String) -> Rate? {
        let k = dayInt(day)
        lock.lock(); defer { lock.unlock() }
        guard let a = bySym[sym] else { return nil }
        var lo = 0, hi = a.count - 1
        while lo <= hi {
            let m = (lo + hi) / 2
            if a[m].day == k {
                let p = a[m]
                return Rate(secVar: nil, varMargin: Double(p.v), elm: p.e.isNaN ? nil : Double(p.e), applicable: p.a.isNaN ? nil : Double(p.a))
            }
            if a[m].day < k { lo = m + 1 } else { hi = m - 1 }
        }
        return nil
    }

    private static func loadOnce() {
        lock.lock(); let done = loaded; loaded = true; lock.unlock()
        guard !done else { return }
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for f in files {
            autoreleasepool {
                if let d = try? Data(contentsOf: f), let m = try? JSONDecoder().decode([String: Rate].self, from: d) {
                    keep(f.deletingPathExtension().lastPathComponent, m)
                }
            }
        }
    }

    private static func has(_ d: String) -> Bool { lock.lock(); defer { lock.unlock() }; return haveDays.contains(d) }
    private static func keep(_ d: String, _ r: [String: Rate]) {
        let k = dayInt(d)
        lock.lock(); defer { lock.unlock() }
        guard haveDays.insert(d).inserted else { return }
        for (sym, x) in r {
            let p = Packed(day: k, v: Float(x.varMargin), e: Float(x.elm ?? .nan), a: Float(x.applicable ?? .nan))
            var a = bySym[sym] ?? []
            if let last = a.last, last.day > k {                   // an older day: insert in order
                let i = a.firstIndex { $0.day > k } ?? a.count
                a.insert(p, at: i)
            } else { a.append(p) }
            bySym[sym] = a
        }
    }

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

    /// How many trading days back to fetch (Settings: "var.backfill", default 500).
    static var backfill: Int { UserDefaults.standard.object(forKey: "var.backfill") as? Int ?? 500 }

    /// Days NSE didn't have (kept so they aren't asked for again; the newest 10 days are always retried).
    private static var missingURL: URL { folder.appendingPathComponent("missing.txt") }
    private static func missing() -> Set<String> {
        Set(((try? String(contentsOf: missingURL, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))
    }

    /// Download the newest days that aren't on disk yet (up to `backfill` trading days back), newest first.
    /// Stops after 20 days in a row that NSE doesn't have — its archive likely ends there.
    static func update(days: [String]) async {
        loadOnce()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let recent = Set(days.suffix(10))
        var gone = missing()
        let want = days.suffix(backfill).reversed().filter { !has($0) && (recent.contains($0) || !gone.contains($0)) }
        guard !want.isEmpty else { return }
        await note("VaR", "downloading NSE VaR files: \(want.count) day(s) to fetch")
        var got = 0, failed = 0, run = 0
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
                got += 1; run = 0
            } else {
                failed += 1; run += 1
                if !recent.contains(d) { gone.insert(d) }
                if run >= 20 { break }
            }
            if (got + failed) % 25 == 0 { await note("VaR", "\(got) day(s) downloaded, \(failed) not available so far") }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        try? gone.sorted().joined(separator: "\n").write(to: missingURL, atomically: true, encoding: .utf8)
        let oldest = byDayKeys().min() ?? "—"
        status = "VaR: \(got) day(s) downloaded, \(failed) not available from NSE" + (run >= 20 ? " (NSE's archive seems to end around here)" : "")
            + " · on disk back to \(oldest)"
        await note("VaR", status)
    }

    private static func byDayKeys() -> [String] { lock.lock(); defer { lock.unlock() }; return Array(haveDays) }
    @MainActor private static func note(_ src: String, _ t: String) { AppActivity.shared.note(src, t) }

    static func legend(_ r: Rate) -> String {
        var s = String(format: "VaR %.2f%%", r.varMargin)
        if let e = r.elm { s += String(format: " · ELM %.2f%%", e) }
        if let a = r.applicable { s += String(format: " · margin %.2f%%", a) }
        return s
    }
}
