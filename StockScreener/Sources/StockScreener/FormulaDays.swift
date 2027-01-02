import SwiftUI
import Charts

// MARK: - Per-column condition counts (Filter header badges)

extension ScreenerViewModel {
    /// For each column with a condition in the Filter: how many of ALL stocks meet that column's condition(s) alone.
    /// Several conditions on one column are ANDed; formula conditions count under their own column (if set).
    func conditionCountsByColumn() -> [Int: Int] {
        var byColumn: [String: [FilterCondition]] = [:]
        func walk(_ g: FilterGroup) {
            guard g.isEnabled else { return }
            for c in g.conditions where c.isEnabled && !c.column.isEmpty { byColumn[c.column, default: []].append(c) }
            g.groups.forEach(walk)
        }
        walk(settings.filterGroup)
        var out: [Int: Int] = [:]
        for (col, conds) in byColumn {
            guard let i = table.index(of: col) else { continue }
            var issues: [String] = []
            guard let p = FilterCompiler.compile(FilterGroup(mode: .all, conditions: conds), table: table, issues: &issues) else { continue }
            out[i] = rows.reduce(0) { $0 + (p($1) ? 1 : 0) }
        }
        return out
    }
}

// MARK: - F formulas: how many stocks meet each one, day by day

struct FFormula: Identifiable, Hashable {
    var id: String { key }
    let name: String
    let source: String            // "Note · ABC (Aug 2026)", "Alert", "Combination"
    let group: FilterGroup
    var quick: String? = nil      // F text for editing (notes / my formulas)
    var mineID: UUID? = nil       // one of "My formulas" (edit in place)
    var alertID: UUID? = nil      // an F alert (edit updates the alert)
    var fresh = false             // count a stock only on the day it became true (true that day, not the previous day)
    var num = 0                   // permanent number: 1F, 2F, … (same everywhere)
    var label: String { num > 0 ? "\(num)F" : "F" }
    var titled: String { "\(label) · \(name)" }
    /// What the number is tied to: My formulas / F alerts keep their number when edited.
    var identity: String { mineID.map { "mine:" + $0.uuidString } ?? alertID.map { "alert:" + $0.uuidString } ?? "key:" + key }
    var key: String { group.describe + (fresh ? " ⟨just became true⟩" : "") + crossTag + (steps.isEmpty ? "" : " ⟨" + steps.joined(separator: " THEN ") + "⟩") }
    /// "A crosses above B" parts of the F text (they compile as A > B; the crossing is worked out day by day).
    var crosses: [(part: String, cond: String, dir: Int)] {
        guard let q = quick, q.lowercased().contains("crosses") else { return [] }
        return QuickF.parts(q).compactMap { p in CustomMarks.cross(p).map { (p, $0.cond, $0.dir) } }
    }
    /// PRO: the steps of "1 THEN 2 THEN (3 + 4)" (empty when it isn't a sequence).
    var steps: [String] { quick.map(QuickF.steps).flatMap { $0.count > 1 ? $0 : nil } ?? [] }
    private var crossTag: String { let c = crosses; return c.isEmpty ? "" : " ⟨" + c.map(\.part).joined(separator: " · ") + "⟩" }
    static func == (a: FFormula, b: FFormula) -> Bool { a.key == b.key }
    func hash(into h: inout Hasher) { h.combine(key) }
}

@MainActor final class FormulaDaysCenter: ObservableObject {
    static let shared = FormulaDaysCenter()
    /// formula key → day → matching symbols (nil = the day can't be judged: a column it uses wasn't stored)
    @Published private(set) var counts: [String: [String: [String]?]] = [:]
    var memoryMB: Double {
        var n = 0
        for d in counts.values { for v in d.values { n += 40 + (v?.count ?? 0) * 24 } }
        return Double(n) / 1_048_576
    }
    var why: [String: String] = [:]          // "day|formula key" → why that day is blank
    @Published private(set) var days: [String] = []          // oldest → newest; the last one is today's live data
    @Published private(set) var running = false
    @Published private(set) var progress = 0.0
    /// Set when "Also require" uses sheet columns: days before this one (no stored sheet) were counted without them.
    @Published private(set) var alsoSkippedBefore: String?
    private var cache: [String: [String]?] = [:]             // "day|formula" → symbols
    // Past days never change, so their results are kept on disk too: after the first count, opening the app or a
    // chart only judges today (and days not seen before) — no stored sheets are re-read.
    private var cacheLoaded = false
    private var cacheDirty = false
    private static var cacheURL: URL { AppFolders.base.appendingPathComponent("formula_days_cache.json") }

    /// Everything that changes what a delivery column means. Stored results were counted with the old meaning,
    /// so when any of these change they're thrown away (bump `v` whenever a column's formula changes).
    static var definitionSignature: String {
        let u = UserDefaults.standard
        let keys = ["deliv.metric", DeliveryChartBasis.key, "deliv.length", "deliv.full", "deliv.onlyRises",
                    "deliv.addDeals", "hichg.min", "del2.len", "deliv.jumpMode", "line.growN", "hi.stepsN", "pressure.band",
                    "t3fast", "t3slow", "t3fastM", "t3slowM", "slopes.defs"]
        return "v6|" + keys.map { "\(u.object(forKey: $0) ?? "-")" }.joined(separator: "|")
    }

    private func checkSignature() {
        let sig = Self.definitionSignature
        if UserDefaults.standard.string(forKey: "fdays.cacheSig") != sig {
            UserDefaults.standard.set(sig, forKey: "fdays.cacheSig")
            clearCache()
            cacheLoaded = true          // nothing on disk to load any more
        }
    }

    private func loadCache() async {
        checkSignature()
        guard !cacheLoaded else { return }
        cacheLoaded = true
        let url = Self.cacheURL
        let disk: [String: [String]?] = await Task.detached(priority: .userInitiated) {
            guard let d = try? Data(contentsOf: url), let m = try? JSONDecoder().decode([String: [String]?].self, from: d) else { return [:] }
            return m
        }.value
        for (k, v) in disk where cache[k] == nil { cache[k] = .some(v) }
    }

    private func saveCache() {
        guard cacheDirty else { return }
        cacheDirty = false
        let snap = cache, url = Self.cacheURL
        Task.detached(priority: .background) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let d = try? JSONEncoder().encode(snap) { try? d.write(to: url, options: .atomic) }
        }
    }

    /// Forget every stored result (e.g. after NSE delivery history was re-downloaded) and count again.
    func clearCache() {
        cache = [:]; cacheDirty = false
        try? FileManager.default.removeItem(at: Self.cacheURL)
    }

    /// Formulas you typed or edited here (kept for good).
    struct Mine: Codable, Identifiable, Equatable { var id = UUID(); var name: String; var quick: String; var fresh: Bool? = nil }
    @Published var mine: [Mine] = { (UserDefaults.standard.data(forKey: "fdays.mine")).flatMap { try? JSONDecoder().decode([Mine].self, from: $0) } ?? [] }() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(mine), forKey: "fdays.mine") }
    }
    /// Rows you hid (formula keys).
    @Published var hidden: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "fdays.hidden") ?? []) {
        didSet { UserDefaults.standard.set(Array(hidden), forKey: "fdays.hidden") }
    }
    static func group(_ quick: String, vm: ScreenerViewModel) -> FilterGroup? {
        guard let f = try? QuickF.formula(quick, headers: vm.headers) else { return nil }
        return FilterGroup(mode: .all, conditions: [FilterCondition(kind: .formula, formula: f)])
    }
    private var task: Task<Void, Never>?

    /// Every formula from F: note formulas, F alerts, saved F combinations (duplicates dropped).
    func formulas(_ vm: ScreenerViewModel, includeHidden: Bool = false) -> [FFormula] {
        var out: [FFormula] = [], seen = Set<String>()
        func add(_ f0: FFormula) {
            guard f0.group.activeCount > 0, includeHidden || !hidden.contains(f0.key), seen.insert(f0.key).inserted else { return }
            var f = f0; f.num = FormulaNumbers.number(f.identity)
            out.append(f)
        }
        for m in mine { if let g = Self.group(m.quick, vm: vm) { add(FFormula(name: m.name.isEmpty ? m.quick : m.name, source: "My formula · \(m.quick)" + (m.fresh == true ? " · only the day it became true" : ""), group: g, quick: m.quick, mineID: m.id, fresh: m.fresh == true)) } }
        for n in MBNoteStore.shared.notes.values.sorted(by: { $0.updated > $1.updated }) {
            let q = NoteAlerts.quick(n.text, headers: vm.headers)
            guard !q.isEmpty, let f = try? QuickF.formula(q, headers: vm.headers) else { continue }
            add(FFormula(name: q, source: "Note · \(n.symbol) \(n.month)",
                         group: FilterGroup(mode: .all, conditions: [FilterCondition(kind: .formula, formula: f)]), quick: q))
        }
        for r in NoteAlerts.rules(vm) {
            let q = String(r.name.dropFirst(NoteAlerts.prefix.count))
            add(FFormula(name: q, source: "F alert", group: r.filter, quick: q, alertID: r.id))
        }
        for c in MBFilterCenter.shared.combos { add(FFormula(name: c.name, source: "F combination", group: c.group)) }
        // the Filter's own conditions: the whole Filter, then each column's condition(s) alone
        let fg = vm.settings.filterGroup
        if fg.activeCount > 0 { add(FFormula(name: fg.describe, source: "Filter — all conditions", group: fg)) }
        var byColumn: [(String, [FilterCondition])] = []
        func walk(_ g: FilterGroup) {
            guard g.isEnabled else { return }
            for c in g.conditions where c.isEnabled {
                let k = c.column.isEmpty ? c.describe : c.column
                if let i = byColumn.firstIndex(where: { $0.0 == k }) { byColumn[i].1.append(c) } else { byColumn.append((k, [c])) }
            }
            g.groups.forEach(walk)
        }
        walk(fg)
        if byColumn.count > 1 || fg.groups.count > 0 {
            for (_, cs) in byColumn {
                let g = FilterGroup(mode: .all, conditions: cs)
                add(FFormula(name: g.describe, source: "Filter condition", group: g))
            }
        }
        return out
    }

    /// Extra conditions every formula must also meet ("Also require": e.g. Safety>2, and/or the Filter's conditions).
    var also: FilterGroup?

    /// The formula as counted: with "Also require" ANDed in.
    func effective(_ f: FFormula) -> FFormula {
        guard let a = also, a.activeCount > 0 else { return f }
        var e = FFormula(name: f.name, source: f.source, group: FilterGroup(mode: .all, groups: [f.group, a]), quick: f.quick, fresh: f.fresh)
        e.num = f.num
        return e
    }

    func run(_ vm: ScreenerViewModel, lastDays: Int) {
        task?.cancel()
        let fs = formulas(vm).map { (orig: $0, eff: effective($0)) }
        guard let label = vm.labelIndex else { return }
        let liveKey = HistoryStore.dayKey(vm.dataDay(of: vm.table))
        let storedAll = HistoryStore.days().filter { $0 < liveKey }
        let storedSet = Set(storedAll)
        // Formulas built only on NSE delivery columns (DELSMA, Z_PRANK, M_…, Pine) don't need a stored sheet: they
        // run on every NSE trading day, as far back as the delivery data goes (up to Days).
        let headers = vm.table.headers
        // judged on the formula itself: a sheet column in "Also require" doesn't hold it to sheet days
        let delOnly = Set(fs.filter { Self.deliveryOnly($0.orig, headers: headers) }.map(\.eff.key))
        // NSE-only days: "Also require" parts that use sheet columns are skipped (only fully-NSE parts are kept)
        var nseForm: [String: FFormula] = [:]
        var skipsAlso = false
        for p in fs where delOnly.contains(p.eff.key) {
            guard let a = also, a.activeCount > 0, !Self.deliveryOnly(p.eff, headers: headers) else { nseForm[p.eff.key] = p.eff; continue }
            let keep = a.groups.filter { $0.activeCount > 0 && Self.columns(of: $0, headers: headers).allSatisfy { ScreenerViewModel.isDeliveryColumn($0) || ScreenerViewModel.priceT3Names.contains($0) || SlopeDef.isSlope($0) } }
            var e = FFormula(name: p.orig.name, source: p.orig.source, group: FilterGroup(mode: .all, groups: [p.orig.group] + keep),
                             quick: p.orig.quick, fresh: p.orig.fresh)
            e.num = p.orig.num
            nseForm[p.eff.key] = e
            skipsAlso = true
        }
        let nseAll = delOnly.isEmpty ? [] : DeliveryCenter.shared.book.days.filter { $0 < liveKey }
        // the NSE book loads in the background at launch: count again once it's there
        if !delOnly.isEmpty && DeliveryCenter.shared.book.days.isEmpty { waitForBook(vm, lastDays: lastDays) }
        let axisAll = Array(Set(storedAll).union(nseAll)).sorted()
        let shown = Array(axisAll.suffix(max(1, lastDays)))
        days = shown + [liveKey]
        alsoSkippedBefore = skipsAlso && shown.contains(where: { !storedSet.contains($0) }) ? storedAll.first : nil
        // "just became true" formulas also need the day before the first one shown
        let anyCross = fs.contains { !$0.orig.crosses.isEmpty }
        // PRO sequences: each step evaluated on its own every day; a stock counts on the day the last step comes true
        // with every step after the one before it within `gap` trading days (same day allowed)
        let gap = FProSettings.gap
        var seqPlan: [String: [FFormula]] = [:]
        for p in fs where !p.orig.steps.isEmpty {
            let gs = p.orig.steps.compactMap { st in Self.group(st, vm: vm).map { FFormula(name: st, source: "", group: $0) } }
            if gs.count == p.orig.steps.count {
                var g2 = gs; g2[g2.count - 1] = effective(g2[g2.count - 1])      // Also require: on the last step
                seqPlan[p.eff.key] = g2
            }
        }
        let seqLook = seqPlan.values.map { gap * ($0.count - 1) }.max() ?? 0
        let before0: [String] = !Self.forward && (fs.contains { $0.orig.fresh } || UserDefaults.standard.bool(forKey: "fmarks.fresh"))
            ? Array(axisAll.dropLast(shown.count).suffix(Self.freshLookback))
            : anyCross ? Array(axisAll.dropLast(shown.count).suffix(1)) : []
        // "A[1]" formulas: the value n trading days back, filled in as extra columns ("A@1") day by day
        var lagSpecs: [(base: String, n: Int)] = []
        var lagKeys = Set<String>()
        for p in fs {
            let l = QuickF.lags(p.orig.quick ?? "", headers: headers)
            if !l.isEmpty { lagKeys.insert(p.eff.key) }
            for x in l where !lagSpecs.contains(where: { $0.base == x.base && $0.n == x.n }) { lagSpecs.append(x) }
        }
        let maxLag = lagSpecs.map(\.n).max() ?? 0
        let before1 = maxLag > before0.count ? Array(axisAll.dropLast(shown.count).suffix(maxLag)) : before0
        let before = seqLook > before1.count ? Array(axisAll.dropLast(shown.count).suffix(seqLook)) : before1
        // crossing formulas: the non-cross parts (+ Also require) and each "A > B", tracked from day to day
        var crossPlan: [String: (plain: FFormula, conds: [(FFormula, Int)])] = [:]
        for p in fs where !p.orig.crosses.isEmpty {
            let xs = p.orig.crosses
            let rest = QuickF.parts(p.orig.quick ?? "").filter { part in !xs.contains { $0.part == part } }.joined(separator: " + ")
            let g = rest.isEmpty ? FilterGroup() : (Self.group(rest, vm: vm) ?? FilterGroup())
            let plain = effective(FFormula(name: p.orig.name, source: p.orig.source, group: g))
            let conds = xs.compactMap { x in Self.group(x.cond, vm: vm).map { (FFormula(name: x.part, source: "", group: $0), x.dir) } }
            crossPlan[p.eff.key] = (plain, conds)
        }
        let usedCols: [String: Set<String>] = Dictionary(fs.map { p in (p.eff.key, Self.columns(of: p.eff.group, headers: headers)) },
                                                         uniquingKeysWith: { a, _ in a })
        let evalDays = before + days
        running = true; progress = 0
        task = Task { @MainActor in
            await loadCache()
            var result: [String: [String: [String]?]] = [:]
            var prevCross: [String: [Set<String>]] = [:]     // each crossing formula's "A > B" sets on the day before
            var seqAt: [String: [[String: Int]]] = [:]
            var lastShape = Date.distantPast       // PRO: formula → step → stock → last day index that step was reached
            var lagHist: [String: [String: [String: (String, Double?)]]] = [:]   // day → stock → column → value (for A[n])
            let current = vm.table
            // saved sheets of the days that still need counting load ahead on other cores while a day is counted
            let loadDays = evalDays.enumerated().filter { k, d in
                let live = d == liveKey && k == evalDays.count - 1
                return !live && storedSet.contains(d) && fs.contains { p in
                    crossPlan[p.eff.key] != nil || seqPlan[p.eff.key] != nil || lagKeys.contains(p.eff.key) || cache[d + "|" + p.eff.key] == nil }
            }.map(\.element)
            let pre = HistoryPrefetch(loadDays, to: current, ahead: 4)
            let loadAt = Dictionary(loadDays.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            for (k, d) in evalDays.enumerated() {
                if Task.isCancelled { break }
                let isLive = d == liveKey && k == evalDays.count - 1
                let hasSheet = isLive || storedSet.contains(d)
                let todo = fs.filter { p in
                    if !isLive, crossPlan[p.eff.key] == nil, seqPlan[p.eff.key] == nil, !lagKeys.contains(p.eff.key), let c = cache[d + "|" + p.eff.key] { result[p.orig.key, default: [:]][d] = .some(c); return false }
                    if !hasSheet && !delOnly.contains(p.eff.key) {                                 // needs a stored sheet
                        result[p.orig.key, default: [:]][d] = .some(nil)
                        why[d + "|" + p.orig.key] = "No saved sheet on \(d), and this formula reads sheet columns: " + (usedCols[p.eff.key] ?? []).filter { !ScreenerViewModel.isDeliveryColumn($0) && !ScreenerViewModel.priceT3Names.contains($0) && !SlopeDef.isSlope($0) }.sorted().joined(separator: ", ")
                        return false
                    }
                    return true
                }
                if !todo.isEmpty {
                    var table: SheetTable?
                    if isLive { table = current }
                    else if hasSheet {
                        if let j = loadAt[d] { table = await pre.table(j) }
                        else {
                            table = await Task.detached(priority: .userInitiated) {
                                HistoryStore.load(d).flatMap { ScreenerViewModel.align($0, to: current) }
                            }.value
                        }
                    } else { table = current }       // NSE-only day: today's list of stocks, delivery columns as of that day
                    if !isLive, let tt = table {
                        let need = todo.reduce(into: Set<String>()) { acc, p in acc.formUnion((usedCols[p.eff.key] ?? []).filter { ScreenerViewModel.isDeliveryColumn($0) }) }
                        if !need.isEmpty { table = await vm.withDeliveryValuesAsync(tt, asOf: d, only: need, who: "Formula counts") }
                        // T3F / T3S / T3FM / T3SM … from prices as of that day (stored sheets don't have them)
                        let px = todo.reduce(into: Set<String>()) { acc, p in acc.formUnion((usedCols[p.eff.key] ?? []).filter { ScreenerViewModel.priceT3Names.contains($0) }) }
                        if !px.isEmpty, let t2 = table { table = vm.withPriceT3Values(t2, asOf: d, only: px) }
                        // SLOPE_ columns as of that day (each day's base columns are worked out once and kept)
                        let sl = todo.reduce(into: Set<String>()) { acc, p in acc.formUnion((usedCols[p.eff.key] ?? []).filter(SlopeDef.isSlope)) }
                        if !sl.isEmpty, let t2 = table {
                            let defs = SlopeDef.all.filter { sl.contains($0.name) }
                            let v = await SlopeHistory.shared.values(defs, asOf: d)
                            table = vm.setSlopeValues(t2, defs: defs, values: v)
                        }
                    }
                    if !lagSpecs.isEmpty, let tt = table {
                        table = Self.addLags(tt, specs: lagSpecs, label: label, day: d, k: k, days: evalDays, hist: &lagHist)
                    }
                    // the plain formulas of this day: evaluated together off the main thread (the window stays usable)
                    var plainRes: [String: [String]?] = [:]
                    if let t = table {
                        let plain = todo.filter { seqPlan[$0.eff.key] == nil && crossPlan[$0.eff.key] == nil }
                        let forms = plain.map { hasSheet ? $0.eff : (nseForm[$0.eff.key] ?? $0.eff) }
                        if !forms.isEmpty {
                            let rs = await Task.detached(priority: .userInitiated) { Par.map(forms.count) { Self.evaluate(forms[$0], table: t, label: label) } }.value
                            for (i, p) in plain.enumerated() { plainRes[p.eff.key] = rs[i] ?? nil }
                        }
                    }
                    for p in todo {
                        guard let t = table else { result[p.orig.key, default: [:]][d] = .some(nil); continue }
                        if let steps = seqPlan[p.eff.key] {
                            var at = seqAt[p.eff.key] ?? Array(repeating: [:], count: steps.count)
                            var done: [String] = []
                            var note: [String] = []
                            for (si, sf) in steps.enumerated() {
                                let r = Self.evaluate(sf, table: t, label: label)
                                if r == nil { note.append("step \(si + 1): " + Self.whyNil(sf, table: t)) }
                                let hit = r ?? []
                                var reached = 0
                                defer { note.append("step \(si + 1) true for \(hit.count), reached in order by \(si == 0 ? hit.count : reached)") }
                                for sym in hit {
                                    if si == 0 { at[0][sym] = k; continue }
                                    guard let prev = at[si - 1][sym], k - prev <= gap else { continue }   // step before, recent enough
                                    at[si][sym] = k
                                    reached += 1
                                    if si == steps.count - 1 { done.append(sym) }
                                }
                            }
                            seqAt[p.eff.key] = at
                            why[d + "|" + p.orig.key] = "PRO on \(d) (gap \(gap) days): " + note.joined(separator: " · ")
                            result[p.orig.key, default: [:]][d] = .some(done.sorted())
                            continue
                        }
                        if let plan = crossPlan[p.eff.key] {
                            // nothing besides the crossing (no other parts, no Also require) → every stock
                            var keep = Set(Self.evaluate(plan.plain, table: t, label: label)
                                           ?? t.rows.map { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() })
                            var now: [Set<String>] = []
                            for (i, (cf, dir)) in plan.conds.enumerated() {
                                let a = Set(Self.evaluate(cf, table: t, label: label) ?? [])
                                now.append(a)
                                guard let was = prevCross[p.eff.key], i < was.count else { keep = []; continue }
                                let b = was[i]
                                let hit: Set<String> = dir > 0 ? a.subtracting(b) : dir < 0 ? b.subtracting(a) : a.symmetricDifference(b)
                                keep.formIntersection(hit)
                            }
                            prevCross[p.eff.key] = now
                            result[p.orig.key, default: [:]][d] = .some(keep.sorted())
                            continue
                        }
                        let r: [String]? = plainRes.keys.contains(p.eff.key) ? (plainRes[p.eff.key] ?? nil)
                            : Self.evaluate(hasSheet ? p.eff : (nseForm[p.eff.key] ?? p.eff), table: t, label: label)
                        if r == nil { why[d + "|" + p.orig.key] = Self.whyNil(hasSheet ? p.eff : (nseForm[p.eff.key] ?? p.eff), table: t) }
                        if !isLive {
                            if cache.count > 150_000 { cache.removeAll() }    // bounded: re-evaluated on demand
                            cache[d + "|" + p.eff.key] = .some(r)
                            cacheDirty = true
                        }
                        result[p.orig.key, default: [:]][d] = .some(r)
                    }
                }
                progress = Double(k + 1) / Double(evalDays.count)
                if Date().timeIntervalSince(lastShape) > 0.5 {              // the table refreshes twice a second, not every day
                    lastShape = Date()
                    counts = Self.shape(result, fs.map(\.orig), evalDays, shownFrom: before.count)
                }
                await Task.yield()
            }
            counts = Self.shape(result, fs.map(\.orig), evalDays, shownFrom: before.count)
            running = false
            saveCache()
            MemoryRelief.giveBack()
        }
    }

    /// Adds "A@n" columns (A on the n-th evaluated day before) and remembers today's A for the days after.
    static func addLags(_ t: SheetTable, specs: [(base: String, n: Int)], label: Int, day: String, k: Int,
                        days: [String], hist: inout [String: [String: [String: (String, Double?)]]]) -> SheetTable {
        let bases = Array(Set(specs.map(\.base)))
        let idx = bases.compactMap { b in t.headers.firstIndex(of: b).map { (b, $0) } }
        var today: [String: [String: (String, Double?)]] = [:]
        for r in t.rows {
            let s = r.text(label).trimmingCharacters(in: .whitespaces).uppercased()
            var m: [String: (String, Double?)] = [:]
            for (b, i) in idx { m[b] = (r.text(i), r.number(i)) }
            today[s] = m
        }
        hist[day] = today
        let maxN = specs.map(\.n).max() ?? 0
        if k - maxN - 1 >= 0 { hist[days[k - maxN - 1]] = nil }        // keep only what's still needed
        let names = specs.map { "\($0.base)@\($0.n)" }
        let rows = t.rows.map { r -> SheetRow in
            let s = r.text(label).trimmingCharacters(in: .whitespaces).uppercased()
            var cells = r.cells, nums = r.numbers
            for x in specs {
                let v = k - x.n >= 0 ? hist[days[k - x.n]]?[s]?[x.base] : nil
                cells.append(v?.0 ?? ""); nums.append(v?.1 ?? nil)
            }
            return SheetRow(id: r.id, cells: cells, numbers: nums)
        }
        return SheetTable(headers: t.headers + names, rows: rows, originalHeaders: t.originalHeaders + names)
    }

    /// A formula that reads only columns the app computes from NSE delivery data (and Pine columns).
    static func deliveryOnly(_ f: FFormula, headers: [String]) -> Bool {
        let used = columns(of: f.group, headers: headers)
        return !used.isEmpty && used.allSatisfy { ScreenerViewModel.isDeliveryColumn($0) || ScreenerViewModel.priceT3Names.contains($0) || SlopeDef.isSlope($0) }
    }

    /// Sheet columns a formula reads (none = can run on NSE-only days). Shown under each formula in Formula counts.
    func sheetColumns(_ f: FFormula, headers: [String]) -> [String] {
        Self.columns(of: f.group, headers: headers).filter { !ScreenerViewModel.isDeliveryColumn($0) && !ScreenerViewModel.priceT3Names.contains($0) && !SlopeDef.isSlope($0) }.sorted()
    }

    /// The columns a group's enabled conditions read: the exact column names of compare conditions, and for
    /// formula conditions every header that appears as a whole name (so DELSMA inside M_DELSMA isn't counted twice
    /// and a short sheet header like "SMA" inside "DELSMA" isn't mistaken for a sheet column).
    nonisolated static func columns(of g: FilterGroup, headers: [String]) -> Set<String> {
        guard g.isEnabled else { return [] }
        var out = Set<String>()
        for c in g.conditions where c.isEnabled {
            if c.kind == .formula {
                out.formUnion(headers.filter { $0.count > 1 && containsWhole($0, in: c.formula) })
            } else {
                if !c.column.isEmpty { out.insert(c.column) }
                if c.target == .column, c.op.needsValue, c.op.allowsColumnTarget, !c.otherColumn.isEmpty { out.insert(c.otherColumn) }
            }
        }
        for sub in g.groups { out.formUnion(columns(of: sub, headers: headers)) }
        return out
    }

    nonisolated private static func containsWhole(_ name: String, in text: String) -> Bool {
        func word(_ ch: Character?) -> Bool { guard let ch else { return false }; return ch.isLetter || ch.isNumber || ch == "_" }
        var from = text.startIndex
        while let r = text.range(of: name, range: from..<text.endIndex) {
            let before = r.lowerBound > text.startIndex ? text[text.index(before: r.lowerBound)] : nil
            let after = r.upperBound < text.endIndex ? text[r.upperBound] : nil
            if !word(before) && !word(after) { return true }
            from = text.index(after: r.lowerBound)
        }
        return false
    }

    private var bookWait: Task<Void, Never>?
    private func waitForBook(_ vm: ScreenerViewModel, lastDays: Int) {
        guard bookWait == nil else { return }
        bookWait = Task { @MainActor [weak self] in
            for _ in 0..<120 {                                   // up to ~2 minutes
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if !DeliveryCenter.shared.book.days.isEmpty { break }
            }
            self?.bookWait = nil
            if !DeliveryCenter.shared.book.days.isEmpty { self?.run(vm, lastDays: lastDays) }
        }
    }

    /// What "just became true" means (set in Formula counts / the Formula marks menu):
    /// 0 = true that day, not the day before · 1 = the original first day of the run — a stock that drops out for up
    /// to `freshGap` days and comes back is still the same run, so it isn't marked again at the end of a rise.
    static var freshMode: Int { UserDefaults.standard.integer(forKey: "fresh.mode") }
    static var freshGap: Int { UserDefaults.standard.object(forKey: "fresh.gap") as? Int ?? 5 }
    /// Extra earlier days judged so a run that began before the first day shown is recognised (and not marked late).
    static var freshLookback: Int { freshMode == 1 ? freshGap + 30 : 1 }

    /// For "just became true" formulas: keep a stock only on the day its run began.
    /// Back (default): each day shows the stocks meeting the formula that day ("just became true" formulas: run starts).
    /// Forward: from the first day shown (the start, "Look back" days ago) walking forward, each stock is counted only
    /// on the FIRST day it meets the formula — stocks already meeting it on the start day land on that first bar.
    static var forward: Bool { UserDefaults.standard.bool(forKey: "fdir.forward") }

    static func shape(_ r: [String: [String: [String]?]], _ fs: [FFormula], _ days: [String], shownFrom: Int) -> [String: [String: [String]?]] {
        guard forward else { return freshOnly(r, fs, days) }
        var out: [String: [String: [String]?]] = [:]
        let span = Array(days.dropFirst(shownFrom))
        for f in fs {
            guard let m = r[f.key] else { continue }
            var seen = Set<String>(), n: [String: [String]?] = [:]
            for d in span {
                guard let e = m[d] else { continue }
                guard let syms = e else { n[d] = .some(nil); continue }
                let first = syms.filter { !seen.contains($0) }
                seen.formUnion(first)
                n[d] = .some(first)
            }
            out[f.key] = n
        }
        return out
    }

    static func freshOnly(_ r: [String: [String: [String]?]], _ fs: [FFormula], _ days: [String]) -> [String: [String: [String]?]] {
        var out = r
        for f in fs where f.fresh {
            guard let m = r[f.key] else { continue }
            out[f.key] = runStarts(m, days: days, mode: freshMode, gap: freshGap)
        }
        return out
    }

    /// Day → stocks whose run (of days meeting a formula) began that day.
    /// mode 0: began = not true the day before (unknown when either day can't be judged; the first day stays unknown).
    /// mode 1: began = not true in any of the `gap` days before (gaps of up to `gap` days don't end a run).
    static func runStarts(_ m: [String: [String]?], days: [String], mode: Int, gap: Int) -> [String: [String]?] {
        var n: [String: [String]?] = [:]
        if mode == 0 {
            for (k, d) in days.enumerated() {
                guard let cur = m[d] else { continue }
                guard k > 0, let curS = cur, let prevE = m[days[k - 1]], let prev = prevE else { n[d] = .some(nil); continue }
                let was = Set(prev)
                n[d] = .some(curS.filter { !was.contains($0) })
            }
            return n
        }
        var lastTrue: [String: Int] = [:]
        for (k, d) in days.enumerated() {
            guard let cur = m[d] else { continue }
            guard let curS = cur else { n[d] = .some(nil); continue }
            var starts: [String] = []
            for sym in curS {
                if let l = lastTrue[sym], k - l - 1 <= gap { } else if k > 0 { starts.append(sym) }
                lastTrue[sym] = k
            }
            n[d] = k > 0 ? .some(starts) : .some(nil)       // the first day: can't tell if the run began earlier
        }
        return n
    }

    /// Symbols meeting the formula in `t`; nil when a column it uses has no values that day.
    /// Why evaluate gave nothing on a day: the columns it reads that are empty for every stock, or a compile problem.
    nonisolated static func whyNil(_ f: FFormula, table t: SheetTable) -> String {
        let names = columns(of: f.group, headers: t.headers)
        let used = t.headers.indices.filter { names.contains(t.headers[$0]) }
        let empty = used.filter { i in !t.rows.contains(where: { $0.number(i) != nil || !$0.text(i).isEmpty }) }.map { t.headers[$0] }
        if !empty.isEmpty { return "Empty for every stock that day: " + empty.joined(separator: ", ") }
        var issues: [String] = []
        _ = FilterCompiler.compile(f.group, table: t, issues: &issues)
        return issues.isEmpty ? "Could not be worked out that day" : issues.joined(separator: "; ")
    }

    nonisolated static func evaluate(_ f: FFormula, table t: SheetTable, label: Int) -> [String]? {
        let names = columns(of: f.group, headers: t.headers)
        let used = t.headers.indices.filter { names.contains(t.headers[$0]) }
        for i in used where !t.rows.contains(where: { $0.number(i) != nil || !$0.text(i).isEmpty }) { return nil }
        var issues: [String] = []
        guard let p = FilterCompiler.compile(f.group, table: t, issues: &issues) else { return nil }
        return t.rows.filter(p).map { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() }
    }
}

struct FormulaDaysView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @ObservedObject private var c = FormulaDaysCenter.shared
    @Environment(\.openWindow) private var openWindow
    @AppStorage("fdays.last") private var lastDays = 60
    @AppStorage("fdays.horizon") private var horizon = 30
    @AppStorage("fdays.mode") private var mode = 0                 // 0 = stocks count, 1 = change %
    @AppStorage("fdays.sort") private var sortBy = 0
    @AppStorage("fdays.split") private var splitOn = false
    @AppStorage("fdir.forward") private var forward = false
    @AppStorage("fdays.splitDays") private var splitDays = 10
    @AppStorage("fdays.splitPct") private var splitPct = 5.0               // 0 = as listed, 1 = avg %, 2 = win %
    @State private var success: [String: FSuccess] = [:]
    @State private var lead: [String: LeadMath.Result] = [:]
    @AppStorage("lead.gain") private var leadGain = 30.0
    @AppStorage("lead.within") private var leadWithin = 22
    @AppStorage("lead.lookback") private var leadLookback = 60
    @State private var editing: FFormula?
    @State private var deleting: FFormula?
    @State private var newFormula = false
    @State private var showHidden = false
    @AppStorage("fdays.alsoText") private var alsoText = ""
    @AppStorage("fdays.alsoFilter") private var alsoFilter = false
    @State private var alsoError: String?
    @State private var analysing: FFormula?
    @State private var selected: String?
    @State private var cell: (formula: String, day: String)?
    @State private var showCell = false
    @State private var leadMath: LeadMath?
    @State private var showBefore = false
    @State private var showCheckAll = false
    @State private var showPro = false
    @State private var saveNote = ""
    @State private var askNote = false
    @State private var showSaved = false
    @State private var savedFlash = false
    @ObservedObject private var snapshots = FCountsSnapshots.shared

    var body: some View {
        let fs = c.formulas(vm, includeHidden: showHidden)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("F formulas & Filter conditions — stocks meeting each one, and how they did").font(.title3.bold())
                Spacer()
                LookDirectionPicker { recount() }
                Text(forward ? "Start" : "Look back")
                TextField("", value: $lastDays, format: .number).frame(width: 44).textFieldStyle(.roundedBorder)
                Stepper("", value: $lastDays, in: 1...1500, step: 10).labelsHidden()
                Text(forward ? "days ago →" : "days")
                if c.running { ProgressView(value: c.progress).frame(width: 100) }
                Button { newFormula = true } label: { Label("New formula", systemImage: "plus") }
                    .popover(isPresented: $newFormula) { FormulaEditor(start: nil) { recount() }.environmentObject(vm) }
                Button { c.run(vm, lastDays: lastDays) } label: { Label("Recount", systemImage: "arrow.clockwise") }.disabled(c.running)
                saveButtons(fs)
            }
            HStack(spacing: 10) {
                Picker("", selection: $mode) { Text("Stocks count").tag(0); Text("Change %").tag(1) }.pickerStyle(.segmented).fixedSize()
                Text("Success = % change after")
                TextField("", value: $horizon, format: .number).frame(width: 44).textFieldStyle(.roundedBorder)
                Stepper("", value: $horizon, in: 1...500).labelsHidden()
                Text("trading days")
                Menu("Presets") { ForEach([5, 10, 22, 30, 60, 90, 120, 250], id: \.self) { d in Button("\(d) days") { horizon = d } } }.fixedSize()
                Spacer()
                Button { sortBy = sortBy == 4 ? 0 : 4 } label: { Label("Rank", systemImage: "trophy") }
                    .help("Rank formulas by Lift, Median, Up, Caught and Worst together (≥ 30 signals) — top 5 shaded")
                Picker("Sort", selection: $sortBy) { Text("As listed").tag(0); Text("Avg %").tag(1); Text("Win %").tag(2); Text("Signals").tag(3); Text("Rank").tag(4) }.fixedSize()
            }
            Text("Formulas come from your F notes (the recognised chips), F alerts and saved F combinations. Each cell = how many stocks met the formula that day (formulas using only NSE delivery columns go back as far as the delivery data; others only to stored sheet days); the last column is today's live data. — = a column the formula uses wasn't stored that day. Click a number for the stocks.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(alsoActive ? Color.orange : Color.secondary)
                Text("Also require")
                TextField("e.g. Safety>2 + DLVR>40  (any Filter columns)", text: $alsoText).textFieldStyle(.roundedBorder).font(.callout.monospaced())
                    .onSubmit { applyAlso() }
                Toggle("and the Filter's conditions", isOn: $alsoFilter).toggleStyle(.checkbox)
                Button("Apply") { applyAlso() }
                if alsoActive { Button("Clear") { alsoText = ""; alsoFilter = false; applyAlso() } }
            }
            .help("Every formula below is counted only for stocks that also meet these — counts, success and the stock lists all change")
            if let alsoError { Text(alsoError).font(.caption).foregroundStyle(.red) }
            if let b = c.alsoSkippedBefore {
                Text("Before \(b.suffix(5)) there's no stored sheet: NSE-only formulas are counted there without the sheet columns of \u{201C}Also require\u{201D}.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !c.hidden.isEmpty {
                Button(showHidden ? "Hide hidden rows" : "Show \(c.hidden.count) hidden row\(c.hidden.count == 1 ? "" : "s")") { showHidden.toggle() }
                    .buttonStyle(.link).font(.caption)
            }
            if fs.isEmpty {
                Text("No formulas yet — write a note in F (count=5 + DELSMA>70 …), make an F alert, or save an F combination.").foregroundStyle(.secondary)
                Spacer()
            } else {
                FilterTimerPanel(horizon: max(1, horizon), leadLookback: leadLookback, success: success, lead: lead, lm: leadMath)
                if let s = selected ?? fs.first?.key { chart(s, name: fs.first { $0.key == s }?.titled ?? "") }
                grid(sorted(fs))
            }
        }
        .padding(16)
        .onAppear { if c.counts.isEmpty && !c.running { applyAlso() } }
        .onChange(of: vm.settings.filterGroup) { _ in if alsoFilter { applyAlso() } }
        .sheet(item: $analysing) { f in GainerAnalysisView(formula: f, horizon: max(1, horizon)).environmentObject(vm) }
        .sheet(item: $editing) { f in FormulaEditor(start: f) { recount() }.environmentObject(vm) }
        .confirmationDialog(deleting.map { deleteTitle($0) } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let f = deleting {
                Button(f.mineID != nil || f.alertID != nil ? "Delete" : "Remove from this list", role: .destructive) { delete(f) }
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            if let f = deleting { Text(deleteMessage(f)) }
        }
        .onChange(of: lastDays) { _ in c.run(vm, lastDays: max(1, lastDays)) }
        .task(id: "\(c.counts.count)|\(c.running)|\(horizon)|\(c.days.count)") {
            guard !c.running else { return }
            var out: [String: FSuccess] = [:]
            for f in c.formulas(vm) {
                out[f.key] = FSuccessMath.compute(c.counts[f.key] ?? [:], horizon: max(1, horizon), vm: vm)
                await Task.yield()
            }
            success = out
            // lead time before ≥ leadGain% moves (same settings as the Lead-time matrix)
            let lm = LeadMath(vm: vm, days: c.days, gain: leadGain, within: max(1, leadWithin))
            leadMath = lm
            var l: [String: LeadMath.Result] = [:]
            for f in c.formulas(vm) { l[f.key] = lm.stats(c.counts[f.key] ?? [:], lookback: max(0, leadLookback)); await Task.yield() }
            lead = l
        }
        .sheet(isPresented: $showCell) { cellPopover }
    }

    private func chart(_ key: String, name: String) -> some View {
        let pts: [(String, Int)] = c.days.compactMap { d in c.counts[key]?[d].flatMap { $0 }.map { (d, $0.count) } }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(name).font(.callout.monospaced()).lineLimit(1)
                Spacer()
                splitControls
            }
            Group {
                if splitOn { FSplitChart(bars: splitBars(key, pts)) { label in tap(key, pts, label) } }
                else { countChart(pts) { label in tap(key, pts, label) } }
            }
            .frame(height: splitOn ? 155 : 130)
        }
    }

    private func tap(_ key: String, _ pts: [(String, Int)], _ label: String) {
        guard let day = pts.map(\.0).last(where: { $0.hasSuffix(label) }) else { return }
        cell = (key, day); showCell = true
    }

    /// Copy / save the table as it is now (results + the settings behind them), and open the saved copies.
    @ViewBuilder private func saveButtons(_ fs: [FFormula]) -> some View {
        Menu {
            Button("Copy table (results)") { FCountsSnapshots.copy(snapshot(fs).tsv(withDays: false)) }
            Button("Copy table with daily counts") { FCountsSnapshots.copy(snapshot(fs).tsv()) }
        } label: { Label("Copy", systemImage: "doc.on.doc") }
            .fixedSize().disabled(c.running || fs.isEmpty)
            .help("Tab-separated — paste into Numbers, Excel or Google Sheets")
        Button { saveNote = ""; askNote = true } label: { Label(savedFlash ? "Saved ✓" : "Save results", systemImage: "tray.and.arrow.down") }
            .disabled(c.running || fs.isEmpty)
            .help("Keep a copy of these results with today's date and settings, to look back at later")
            .popover(isPresented: $askNote) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Save these results").font(.headline)
                    TextField("Note (optional) — e.g. testing DELSMA 90 vs 99", text: $saveNote).frame(width: 320).textFieldStyle(.roundedBorder)
                        .onSubmit { saveNow(fs) }
                    HStack { Spacer(); Button("Cancel") { askNote = false }; Button("Save") { saveNow(fs) }.keyboardShortcut(.defaultAction) }
                }
                .padding(12)
            }
        Button("PRO ⛓") { showPro = true }
            .help("Formula counts PRO: conditions in order — 1 then 2 then 3 then (4 and 5 and 6)")
            .sheet(isPresented: $showPro) { FProBuilder(onSaved: { recount() }).environmentObject(vm) }
        Button("Check all") { showCheckAll = true }
            .disabled(c.running || fs.isEmpty)
            .help("Pool every formula's signals by date: on which dates they generally worked, and the hardest dates")
            .sheet(isPresented: $showCheckAll) { FCheckAllView(counts: c.counts, keys: fs.map(\.key)).environmentObject(vm) }
        Button("Before the moves") { showBefore = true }
            .disabled(leadMath == nil || c.running)
            .help("Reverse view: for every big move, which of your formulas were true just before it")
            .sheet(isPresented: $showBefore) { if let lm = leadMath { BeforeMovesView(lm: lm).environmentObject(vm) } }
        Button("Saved (\(snapshots.list.count))") { showSaved = true }
            .sheet(isPresented: $showSaved) { FCountsSnapshotsView() }
    }

    private func saveNow(_ fs: [FFormula]) {
        var snap = snapshot(fs)
        snap.note = saveNote.trimmingCharacters(in: .whitespaces)
        snapshots.add(snap)
        askNote = false
        savedFlash = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { savedFlash = false }
    }

    private func snapshot(_ fs: [FFormula]) -> FCountsSnapshot {
        let rows: [FCountsSnapshot.Row] = sorted(fs).map { f in
            let st = success[f.key], ld = lead[f.key]
            var counts: [String: Int] = [:]
            for (d, v) in c.counts[f.key] ?? [:] { if let v { counts[d] = v.count } }
            return FCountsSnapshot.Row(formula: f.titled, source: f.source, signals: st?.signals ?? 0, full: st?.full ?? 0,
                                       avg: st?.avg, median: st?.median, win: st?.win, best: st?.best, worst: st?.worst,
                                       leadMedian: ld?.median, caught: ld?.caught ?? 0, events: ld?.events ?? 0,
                                       precision: ld?.precision, lift: ld?.lift, counts: counts)
        }
        return FCountsSnapshot(days: c.days, lookBack: lastDays, horizon: horizon, forward: forward,
                               also: alsoActive ? alsoText + (alsoFilter ? " + the Filter's conditions" : "") : "",
                               leadGain: leadGain, leadWithin: leadWithin, rows: rows)
    }

    private func countChart(_ pts: [(String, Int)], onTap: @escaping (String) -> Void) -> some View {
        Chart(pts, id: \.0) { p in
            BarMark(x: .value("Day", String(p.0.suffix(5))), y: .value("Stocks", p.1))
                .foregroundStyle(p.0 == c.days.last ? Color.orange : Color.accentColor)
                .annotation(position: .top) { Text("\(p.1)").font(.system(size: 8)).foregroundStyle(.secondary) }
        }
        .modifier(BarTap(onTap: onTap))
    }

    /// Toggle + horizon (5/10/22 trading days) + threshold %: colours each bar by how many of its stocks did well.
    private var splitControls: some View {
        HStack(spacing: 6) {
            Toggle("Did they work?", isOn: $splitOn).toggleStyle(.checkbox)
                .help("Green = stocks up at least the threshold N trading days after that day, red = the rest, grey = not N days yet")
            if splitOn {
                Picker("", selection: $splitDays) { Text("5d").tag(5); Text("10d").tag(10); Text("22d").tag(22) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Text("≥")
                TextField("", value: $splitPct, format: .number).frame(width: 40).textFieldStyle(.roundedBorder)
                Text("%")
            }
        }
        .font(.caption)
    }

    private func splitBars(_ key: String, _ pts: [(String, Int)]) -> [FSplitBar] {
        pts.map { p in
            let syms = (c.counts[key]?[p.0] ?? nil) ?? []
            return FSuccessMath.split(syms, day: p.0, horizon: max(1, splitDays), threshold: splitPct / 100, vm: vm)
        }
    }

    private func deleteTitle(_ f: FFormula) -> String {
        f.mineID != nil ? "Delete this formula?" : (f.alertID != nil ? "Delete this F alert?" : "Remove this formula from the list?")
    }
    private func deleteMessage(_ f: FFormula) -> String {
        if f.mineID != nil { return "\(f.name)\n\nIt's removed from My formulas. This can't be undone." }
        if f.alertID != nil { return "\(f.name)\n\nThe F alert is deleted too, so it stops notifying. This can't be undone." }
        return "\(f.name)\n\nIt comes from a note (\(f.source)). The note stays; the row is hidden here — bring it back with “Show hidden rows”."
    }
    /// A copy in My formulas ("<name> copy"), counted straight away.
    private func duplicate(_ f: FFormula) {
        guard let q = f.quick else { return }
        c.mine.append(.init(name: f.name.isEmpty ? "" : f.name + " copy", quick: q))
        recount()
    }

    private func delete(_ f: FFormula) {
        if let id = f.mineID { c.mine.removeAll { $0.id == id } }
        else if let aid = f.alertID { vm.settings.buyTriggers.removeAll { $0.id == aid } }
        else { c.hidden.insert(f.key) }
        if selected == f.key { selected = nil }
        deleting = nil
        recount()
    }

    private func recount() { c.run(vm, lastDays: max(1, lastDays)) }

    /// Under each formula: whether it can count NSE-only days, or which sheet columns hold it to stored sheet days.
    @ViewBuilder private func daysTag(_ f: FFormula) -> some View {
        let sheet = c.sheetColumns(f, headers: vm.table.headers)
        if sheet.isEmpty {
            Text("all NSE days").font(.caption2).foregroundStyle(.green)
        } else {
            Text("sheet days only · " + sheet.prefix(3).joined(separator: ", ") + (sheet.count > 3 ? " …" : ""))
                .font(.caption2).foregroundStyle(.orange).lineLimit(1)
                .help("These columns come from your Google Sheet, so days without a stored sheet can't be judged")
        }
    }

    private var alsoActive: Bool { !alsoText.trimmingCharacters(in: .whitespaces).isEmpty || alsoFilter }

    private func applyAlso() {
        var groups: [FilterGroup] = []
        alsoError = nil
        let t = alsoText.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty {
            if let g = FormulaDaysCenter.group(t, vm: vm) { groups.append(g) }
            else { alsoError = "Also require: " + ((try? QuickF.formula(t, headers: vm.headers)).map { _ in "" } ?? "check the column names / syntax") }
        }
        if alsoFilter, vm.settings.filterGroup.activeCount > 0 { groups.append(vm.settings.filterGroup) }
        c.also = groups.isEmpty ? nil : FilterGroup(mode: .all, groups: groups)
        recount()
    }

    private func sorted(_ fs: [FFormula]) -> [FFormula] {
        switch sortBy {
        case 1: return fs.sorted { (success[$0.key]?.avg ?? -9) > (success[$1.key]?.avg ?? -9) }
        case 2: return fs.sorted { (success[$0.key]?.win ?? -9) > (success[$1.key]?.win ?? -9) }
        case 3: return fs.sorted { (success[$0.key]?.signals ?? 0) > (success[$1.key]?.signals ?? 0) }
        case 4: let r = rankOrder(fs); return fs.sorted { (r[$0.key] ?? 999) < (r[$1.key] ?? 999) }
        default: return fs
        }
    }

    /// Rank: each formula's place on Lift, Median, Up, Caught and Worst, averaged (formulas with ≥ 30 signals).
    /// 1 = best overall.
    private func rankOrder(_ fs: [FFormula]) -> [String: Int] {
        let ok = fs.filter { (success[$0.key]?.signals ?? 0) >= 30 }
        let measures: [(FFormula) -> Double] = [
            { lead[$0.key]?.lift ?? 0 }, { success[$0.key]?.median ?? -9 }, { success[$0.key]?.win ?? 0 },
            { l in lead[l.key].map { $0.events > 0 ? Double($0.caught) / Double($0.events) : 0 } ?? 0 },
            { success[$0.key]?.worst ?? -9 }]
        var score: [String: Double] = [:]
        for m in measures {
            for (i, f) in ok.sorted(by: { m($0) > m($1) }).enumerated() { score[f.key, default: 0] += Double(i) }
        }
        var out: [String: Int] = [:]
        for (i, f) in ok.sorted(by: { (score[$0.key] ?? 0) < (score[$1.key] ?? 0) }).enumerated() { out[f.key] = i + 1 }
        return out
    }

    private func grid(_ fs: [FFormula]) -> some View {
        let days = Array(c.days.reversed())                   // newest first
        return ScrollView([.horizontal, .vertical]) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    Text("Formula").font(.caption.bold()).frame(width: 320, alignment: .leading).padding(4)
                    Text("Signals").font(.caption2.bold()).frame(width: 52)
                    Text("Avg \(horizon)d").font(.caption2.bold()).frame(width: 58)
                    Text("Median").font(.caption2.bold()).frame(width: 54)
                    Text("Up").font(.caption2.bold()).frame(width: 40)
                    Text("Best").font(.caption2.bold()).frame(width: 54)
                    Text("Worst").font(.caption2.bold()).frame(width: 54)
                    Text("Lead d").font(.caption2.bold()).frame(width: 50)
                        .help("Median trading days between the formula's last true day and the start of a ≥\(Int(leadGain))%-in-\(leadWithin)-days move (within \(leadLookback) days before it). Settings: Lead-time matrix")
                    Text("Caught").font(.caption2.bold()).frame(width: 56)
                        .help("Moves it was true before (within the look-back) / all moves in these days")
                    Text("Lift").font(.caption2.bold()).frame(width: 46)
                        .help("How much more often a move followed within \(leadWithin) days on the formula's days than on any stock-day")
                    ForEach(days, id: \.self) { d in
                        Text(d == c.days.last ? "Today" : String(d.suffix(5))).font(.caption2.bold()).frame(width: 46).padding(.vertical, 4)
                    }
                }
                Divider()
                let ranks: [String: Int] = sortBy == 4 ? rankOrder(fs) : [:]
                ForEach(fs) { f in
                    let row = c.counts[f.key] ?? [:]
                    let place = ranks[f.key]
                    let maxV = max(1, row.values.compactMap { $0?.count }.max() ?? 1)
                    GridRow {
                        Button { selected = f.key } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text((place.map { "#\($0)  " } ?? "") + f.titled).font(.caption.monospaced()).lineLimit(1)
                                Text(f.source).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                daysTag(f)
                            }
                            .frame(width: 320, alignment: .leading).padding(4)
                            .background(selected == f.key ? Color.accentColor.opacity(0.12)
                                        : ((place ?? 99) <= 5 ? Color.green.opacity(0.18) : Color.clear))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Edit…") { editing = f }
                            Button("Analyse max gainers → suggest a better formula…") { analysing = f }
                            Button("Duplicate") { duplicate(f) }.disabled(f.quick == nil)
                            Button(f.mineID != nil || f.alertID != nil ? "Delete…" : "Remove from list…", role: .destructive) { deleting = f }
                            Button(c.hidden.contains(f.key) ? "Show this row" : "Hide this row") {
                                if c.hidden.contains(f.key) { c.hidden.remove(f.key) } else { c.hidden.insert(f.key) }
                            }
                        }
                        .overlay(alignment: .trailing) {
                            HStack(spacing: 8) {
                                Button { analysing = f } label: { Image(systemName: "wand.and.stars") }
                                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                                    .help("What do this formula's biggest gainers have in common? Suggests a sharper formula")
                                Button { editing = f } label: { Image(systemName: "pencil") }
                                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                                    .help("Edit this formula (right-click for more)")
                                Button { duplicate(f) } label: { Image(systemName: "plus.square.on.square") }
                                    .buttonStyle(.borderless).foregroundStyle(.secondary).disabled(f.quick == nil)
                                    .help(f.quick == nil ? "This one has no F text to copy" : "Duplicate: a copy in My formulas, to change without losing this one")
                                Button { deleting = f } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                                    .help(f.mineID != nil ? "Delete this formula" : (f.alertID != nil ? "Delete this F alert" : "Remove this formula from the list (the note it comes from stays)"))
                            }.padding(.trailing, 6)
                        }
                        let st = success[f.key]
                        Text("\(st?.signals ?? 0)").font(.caption.monospacedDigit()).frame(width: 52)
                            .help("\(st?.signals ?? 0) stock-days with prices after them · \(st?.full ?? 0) have the full \(horizon) days (the rest are measured to the latest close)")
                        Text(FSuccessMath.pct(st?.avg)).font(.caption.monospacedDigit().bold()).foregroundStyle(FSuccessMath.color(st?.avg)).frame(width: 58)
                        Text(FSuccessMath.pct(st?.median)).font(.caption.monospacedDigit()).foregroundStyle(FSuccessMath.color(st?.median)).frame(width: 54)
                        Text(st?.win.map { String(format: "%.0f%%", $0 * 100) } ?? "—").font(.caption.monospacedDigit()).frame(width: 40)
                        Text(FSuccessMath.pct(st?.best)).font(.caption.monospacedDigit()).foregroundStyle(.green).frame(width: 54)
                        Text(FSuccessMath.pct(st?.worst)).font(.caption.monospacedDigit()).foregroundStyle(.red).frame(width: 54)
                        let ld = lead[f.key]
                        Text(ld?.median.map { String(format: "%.0f", $0) } ?? "—").font(.caption.monospacedDigit().bold()).frame(width: 50)
                        Text(ld.map { $0.events > 0 ? String(format: "%.0f%%", Double($0.caught) / Double($0.events) * 100) : "—" } ?? "—")
                            .font(.caption.monospacedDigit()).frame(width: 56)
                            .help(ld.map { "\($0.caught) of \($0.events) moves" } ?? "")
                        Text(ld?.lift.map { String(format: "%.1f×", $0) } ?? "—").font(.caption.monospacedDigit())
                            .foregroundStyle((ld?.lift ?? 1) >= 1.5 ? Color.green : ((ld?.lift ?? 1) < 1 ? Color.red : Color.primary))
                            .frame(width: 46)
                            .help(ld?.precision.map { String(format: "%.1f%% of its stock-days had a move start within %d days", $0, leadWithin) } ?? "")
                        ForEach(days, id: \.self) { d in
                            let v = row[d]
                            Group {
                                if mode == 1, let v, let syms = v, !syms.isEmpty {
                                    let a = st?.byDay[d]
                                    Button(a.map { String(format: "%+.0f", $0 * 100) } ?? "…") { cell = (f.key, d); showCell = true }
                                        .buttonStyle(.plain).font(.caption.monospacedDigit())
                                        .foregroundStyle(FSuccessMath.color(a))
                                        .frame(width: 46, height: 26)
                                        .background(FSuccessMath.color(a).opacity(a == nil ? 0 : min(0.45, 0.08 + abs(a!) * 1.5)))
                                        .help(a == nil ? "\(syms.count) stocks — no prices after this day yet" : "\(syms.count) stocks · average \(FSuccessMath.pct(a)) after \(horizon) days (or to the latest close)")
                                } else if let v, let syms = v {
                                    Button("\(syms.count)") { cell = (f.key, d); showCell = true }
                                        .buttonStyle(.plain).font(.caption.monospacedDigit())
                                        .frame(width: 46, height: 26)
                                        .background(Color.green.opacity(syms.isEmpty ? 0 : 0.08 + 0.42 * Double(syms.count) / Double(maxV)))
                                        .help(c.why[d + "|" + f.key] ?? "")
                                } else if v != nil {
                                    Text("—").font(.caption).foregroundStyle(.tertiary).frame(width: 46, height: 26)
                                        .help(c.why[d + "|" + f.key] ?? "Not counted that day (counted before this version: press Recount to see why)")
                                } else {
                                    Text("").frame(width: 46, height: 26)
                                }
                            }
                        }
                    }
                    Divider()
                }
            }
        }
    }

    /// " +12%" — that stock's change `horizon` trading days after `day` (or to the latest close).
    private func changeText(_ sym: String, from day: String) -> String {
        let v: ([String], [Double])? = vm.priceBook.series(for: sym).map { ($0.days, $0.closes) }
            ?? DeliveryCenter.shared.book.series[sym].map { ($0.days, $0.close) }
        guard let (days, closes) = v, let i = FSuccessMath.index(days, day), i < closes.count - 1, closes[i] > 0 else { return "" }
        let r = closes[min(i + max(1, horizon), closes.count - 1)] / closes[i] - 1
        return String(format: " %+.0f%%", r * 100)
    }

    @ViewBuilder private var cellPopover: some View {
        if let cell, let syms = c.counts[cell.formula]?[cell.day] ?? nil {
            DayStocksView(day: cell.day, isToday: cell.day == c.days.last, formulaKey: cell.formula, formula: FormulaDaysCenter.shared.formulas(vm).first { $0.key == cell.formula }?.titled ?? "",
                          symbols: syms, close: { showCell = false })
                .environmentObject(vm)
        }
    }
}


// MARK: - Success: % change after a signal

struct FSuccess {
    var signals = 0               // stock-days that met the formula (with at least 1 day after)
    var full = 0                  // of those, with the whole horizon after them
    var avg: Double?              // average % change after `horizon` trading days (or to the latest close)
    var median: Double?
    var win: Double?              // share that were up
    var best: Double?             // average best close within the horizon
    var worst: Double?            // average worst close within the horizon
    var byDay: [String: Double] = [:]
}

enum FSuccessMath {
    /// Day index of the first trading day on/after `day` (binary search).
    static func index(_ days: [String], _ day: String) -> Int? {
        var lo = 0, hi = days.count
        while lo < hi { let m = (lo + hi) / 2; if days[m] < day { lo = m + 1 } else { hi = m } }
        return lo < days.count ? lo : nil
    }

    @MainActor static func compute(_ perDay: [String: [String]?], horizon: Int, vm: ScreenerViewModel) -> FSuccess {
        var r = FSuccess()
        var rets: [Double] = [], bests: [Double] = [], worsts: [Double] = []
        var series: [String: ([String], [Double])] = [:]
        func s(_ sym: String) -> ([String], [Double])? {
            if let x = series[sym] { return x.0.isEmpty ? nil : x }
            var v: ([String], [Double]) = ([], [])
            if let p = vm.priceBook.series(for: sym), !p.days.isEmpty { v = (p.days, p.closes) }
            else if let d = DeliveryCenter.shared.book.series[sym], !d.days.isEmpty { v = (d.days, d.close) }
            series[sym] = v
            return v.0.isEmpty ? nil : v
        }
        for (day, syms) in perDay {
            guard let syms, !syms.isEmpty else { continue }
            var dayRets: [Double] = []
            for sym in syms {
                guard let (days, closes) = s(sym), let i = index(days, day), i < closes.count - 1, closes[i] > 0 else { continue }
                let j = min(i + horizon, closes.count - 1)
                let base = closes[i]
                let ret = closes[j] / base - 1
                let win = closes[(i + 1)...j]
                rets.append(ret); dayRets.append(ret)
                bests.append((win.max() ?? base) / base - 1)
                worsts.append((win.min() ?? base) / base - 1)
                r.signals += 1
                if i + horizon <= closes.count - 1 { r.full += 1 }
            }
            if !dayRets.isEmpty { r.byDay[day] = dayRets.reduce(0, +) / Double(dayRets.count) }
        }
        guard !rets.isEmpty else { return r }
        let n = Double(rets.count)
        r.avg = rets.reduce(0, +) / n
        let sorted = rets.sorted(); r.median = sorted[sorted.count / 2]
        r.win = Double(rets.filter { $0 > 0 }.count) / n
        r.best = bests.reduce(0, +) / n
        r.worst = worsts.reduce(0, +) / n
        return r
    }

    /// One day's stocks split by how they did `horizon` trading days later: up ≥ threshold, below it, or not yet.
    @MainActor static func split(_ syms: [String], day: String, horizon: Int, threshold: Double, vm: ScreenerViewModel) -> FSplitBar {
        var b = FSplitBar(day: day)
        for sym in syms {
            let v: ([String], [Double])? = vm.priceBook.series(for: sym).flatMap { $0.days.isEmpty ? nil : ($0.days, $0.closes) }
                ?? DeliveryCenter.shared.book.series[sym].flatMap { $0.days.isEmpty ? nil : ($0.days, $0.close) }
            guard let (days, closes) = v, let i = index(days, day), closes[i] > 0, i + horizon <= closes.count - 1 else { b.pending += 1; continue }
            if closes[i + horizon] / closes[i] - 1 >= threshold { b.good += 1 } else { b.bad += 1 }
        }
        return b
    }

    static func pct(_ v: Double?) -> String { v.map { String(format: "%+.1f%%", $0 * 100) } ?? "—" }
    static func color(_ v: Double?) -> Color { guard let v else { return .secondary }; return v > 0 ? .green : (v < 0 ? .red : .secondary) }
}


// MARK: - One day's stocks and how they did after (5d, 15d, 30d, till date)

struct DayStocksView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.openWindow) private var openWindow
    let day: String
    let isToday: Bool
    var formulaKey = ""
    let formula: String
    let symbols: [String]
    let close: () -> Void
    @State private var sortKey = "Till date"
    @ObservedObject private var notes = FNotes.shared
    @State private var rows: [Row] = []

    struct Row: Identifiable {
        var id: String { symbol }
        let symbol: String
        var price: Double?
        var r5: Double?, r15: Double?, r30: Double?, now: Double?, best: Double?, worst: Double?
        var bars = 0
    }
    private static let cols = ["5d", "15d", "30d", "Till date", "Best", "Worst"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(symbols.count) stocks · \(isToday ? "today" : day)").font(.title3.bold())
                    Text(formula).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button {                    // close this popup first, or the new window opens hidden behind it
                    FResults.shared.open(formulaKey, title: formula, counts: FResults.shared.dayCounts(formulaKey))
                    close()
                    DispatchQueue.main.async { openWindow(id: "fresults") }
                } label: {
                    Label("All days in a table", systemImage: "tablecells")
                }
                .help("Every day's stocks for this formula with 5d / 15d / 30d / till date / best / worst and your notes — sort, then export for Excel")
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(symbols.sorted().joined(separator: ","), forType: .string)
                } label: { Label("Copy CSV", systemImage: "doc.on.doc") }
                .help("These \(symbols.count) stocks, comma-separated — paste into Separator")
                AddToWatchlistButton(groups: [("These stocks", symbols.sorted())], source: "F formula \(day)")
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
            // averages
            HStack(spacing: 18) {
                ForEach(Self.cols, id: \.self) { k in
                    let v = avg(k)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Avg \(k)").font(.caption2).foregroundStyle(.secondary)
                        Text(FSuccessMath.pct(v.avg)).font(.callout.monospacedDigit().bold()).foregroundStyle(FSuccessMath.color(v.avg))
                        Text(v.n == 0 ? "no data yet" : "\(v.up)/\(v.n) up").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            TextField("Note for this day — why did it work or not?", text: notes.binding(formulaKey, day, nil), axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(1...3)
            Divider()
            HStack(spacing: 0) {
                header("Symbol", 130, align: .leading)
                header("Close", 80)
                ForEach(Self.cols, id: \.self) { header($0, 72) }
                Text("  Note").font(.caption.bold()).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sorted) { r in
                        HStack(spacing: 0) {
                            Button(r.symbol) { vm.openChart(r.symbol, queue: sorted.map(\.symbol), goTo: isToday ? nil : day, openWindow: openWindow) }
                                .buttonStyle(.link).font(.callout.monospaced()).frame(width: 130, alignment: .leading)
                            Text(r.price.map { String(format: "%.2f", $0) } ?? "—").frame(width: 80, alignment: .trailing)
                            cellText(r.r5); cellText(r.r15); cellText(r.r30); cellText(r.now); cellText(r.best); cellText(r.worst)
                            TextField("note", text: notes.binding(formulaKey, day, r.symbol)).textFieldStyle(.plain)
                                .font(.caption).padding(.leading, 10)
                        }
                        .font(.callout.monospacedDigit())
                        .padding(.vertical, 3)
                        Divider()
                    }
                }
            }
            Text("% from the close on \(isToday ? "today" : day) (Yahoo closes, else NSE) to the close 5 / 15 / 30 trading days later and to the latest close. Best / Worst = highest / lowest close since. — = not that many trading days yet.")
                .font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 980, height: 600)
        .onAppear { rows = symbols.map(compute) }
    }

    private func header(_ k: String, _ w: CGFloat, align: Alignment = .trailing) -> some View {
        Button { sortKey = k } label: {
            Text(k + (sortKey == k ? " ▼" : "")).font(.caption.bold()).frame(width: w, alignment: align)
        }.buttonStyle(.plain).foregroundStyle(sortKey == k ? Color.accentColor : Color.secondary)
    }

    private func cellText(_ v: Double?) -> some View {
        Text(FSuccessMath.pct(v)).frame(width: 72, alignment: .trailing).foregroundStyle(FSuccessMath.color(v))
    }

    private func value(_ r: Row, _ k: String) -> Double? {
        switch k { case "5d": return r.r5; case "15d": return r.r15; case "30d": return r.r30; case "Best": return r.best; case "Worst": return r.worst
                   case "Close": return r.price; default: return r.now }
    }

    private var sorted: [Row] {
        if sortKey == "Symbol" { return rows.sorted { $0.symbol < $1.symbol } }
        return rows.sorted { (value($0, sortKey) ?? -.infinity) > (value($1, sortKey) ?? -.infinity) }
    }

    private func avg(_ k: String) -> (avg: Double?, n: Int, up: Int) {
        let v = rows.compactMap { value($0, k) }
        return (v.isEmpty ? nil : v.reduce(0, +) / Double(v.count), v.count, v.filter { $0 > 0 }.count)
    }

    private func compute(_ sym: String) -> Row { Self.compute(vm, sym, day: day, isToday: isToday) }

    static func compute(_ vm: ScreenerViewModel, _ sym: String, day: String, isToday: Bool) -> Row {
        var r = Row(symbol: sym)
        let v: ([String], [Double])? = vm.priceBook.series(for: sym).map { ($0.days, $0.closes) }
            ?? DeliveryCenter.shared.book.series[sym].map { ($0.days, $0.close) }
        guard let (days, closes) = v, !closes.isEmpty else { return r }
        let i: Int
        if isToday { i = closes.count - 1 } else { guard let x = FSuccessMath.index(days, day) else { return r }; i = x }
        guard i < closes.count, closes[i] > 0 else { return r }
        let base = closes[i]
        r.price = base
        func after(_ k: Int) -> Double? { i + k < closes.count ? closes[i + k] / base - 1 : nil }
        r.r5 = after(5); r.r15 = after(15); r.r30 = after(30)
        r.bars = closes.count - 1 - i
        if r.bars > 0 {
            r.now = closes[closes.count - 1] / base - 1
            let rest = closes[(i + 1)...]
            r.best = rest.max().map { $0 / base - 1 }
            r.worst = rest.min().map { $0 / base - 1 }
        }
        return r
    }
}


// MARK: - Editing a formula

/// Edit an F formula. My formulas change in place; F alerts update the alert; note / combination / Filter rows
/// are saved as a new "My formula" (the note itself is left as you wrote it).
struct FormulaEditor: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @ObservedObject private var c = FormulaDaysCenter.shared
    @Environment(\.dismiss) private var dismiss
    let start: FFormula?
    let saved: () -> Void
    /// Set when the editor sits inside a window (not a sheet): called instead of dismissing.
    var onClose: (() -> Void)? = nil
    private func close() { if let onClose { onClose() } else { dismiss() } }
    @State private var name = ""
    @State private var quick = ""
    @State private var error: String?
    @State private var now: Int?
    @State private var fresh = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(start == nil ? "New formula" : "Edit formula").font(.headline)
            if let s = start { Text(s.source).font(.caption).foregroundStyle(.secondary) }
            TextField("Name (optional)", text: $name).textFieldStyle(.roundedBorder)
            // column names complete as you type (↓ / ↑ to pick, Return to take one)
            FormulaField(columns: vm.table.headers, placeholder: "count=5 and DELSMA>90 and C/DL2C>1", text: $quick)
                .frame(height: 24)
            Text("+ or and = AND · | or or = OR · NOT col · col>5, col=1, col<0.9 … column names as in the Filter").font(.caption2).foregroundStyle(.secondary)
            if start?.alertID == nil {
                Toggle("Only when it just became true", isOn: $fresh)
                    .help("Counts (and measures success of) a stock only on the day the formula turned true, not on every day it stays true")
                if fresh { FreshModePicker().padding(.leading, 20) }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            else if let now { Text("\(now) stocks meet it today").font(.caption).foregroundStyle(.green) }
            HStack {
                if start?.mineID == nil, start != nil { Text(note).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button(start?.mineID != nil || start?.alertID != nil || start == nil ? "Save" : "Save as my formula") { save() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(error != nil || quick.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16).frame(width: 520)
        .onAppear {
            quick = start?.quick ?? start?.name ?? ""
            if let id = start?.mineID { name = c.mine.first { $0.id == id }?.name ?? ""; fresh = c.mine.first { $0.id == id }?.fresh == true }
            else { fresh = start?.fresh ?? false }
        }
        .task(id: quick) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            do {
                let f = try QuickF.formula(quick, headers: vm.headers)
                error = nil; now = NoteAlerts.matches(f, vm: vm).count
            } catch { self.error = (error as? FormulaError)?.message ?? error.localizedDescription; now = nil }
        }
    }

    private var note: String {
        if start?.alertID != nil { return "" }
        return "Saved as a new row under My formulas — the original note / combination stays as it is."
    }

    private func save() {
        let q = quick.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = start?.mineID, let i = c.mine.firstIndex(where: { $0.id == id }) {
            c.mine[i].quick = q; c.mine[i].name = name; c.mine[i].fresh = fresh ? true : nil
        } else if let aid = start?.alertID, let i = vm.settings.buyTriggers.firstIndex(where: { $0.id == aid }),
                  let f = try? QuickF.formula(q, headers: vm.headers) {
            vm.settings.buyTriggers[i].name = NoteAlerts.prefix + q
            vm.settings.buyTriggers[i].filter = FilterGroup(mode: .all, conditions: [FilterCondition(kind: .formula, formula: f)])
        } else {
            c.mine.insert(.init(name: name, quick: q, fresh: fresh ? true : nil), at: 0)
            if let s = start, s.mineID == nil, s.alertID == nil, s.quick != nil { c.hidden.insert(s.key) }   // the edited copy replaces the note's row
        }
        saved()
        close()
    }
}


// MARK: - Bars split green / red by how the stocks did

struct FSplitBar {
    let day: String
    var good = 0, bad = 0, pending = 0
    var judged: Int { good + bad }
    var label: String { String(day.suffix(5)) }
    var share: String { judged == 0 ? "" : "\(Int((Double(good) / Double(judged) * 100).rounded()))%" }
}

/// Stacked bars: green = up ≥ threshold after N days, red = below, grey = not N trading days yet. % on top = green share.
struct FSplitChart: View {
    let bars: [FSplitBar]
    var onTap: (String) -> Void = { _ in }

    private struct Seg: Identifiable {
        let id: String; let day: String; let kind: String; let n: Int
    }
    private var segs: [Seg] {
        bars.flatMap { b in
            [Seg(id: b.day + "g", day: b.label, kind: "Did well", n: b.good),
             Seg(id: b.day + "r", day: b.label, kind: "Didn't", n: b.bad),
             Seg(id: b.day + "p", day: b.label, kind: "Not yet", n: b.pending)]
        }
    }

    var body: some View {
        Chart {
            ForEach(segs) { s in
                BarMark(x: .value("Day", s.day), y: .value("Stocks", s.n))
                    .foregroundStyle(by: .value("Result", s.kind))
            }
            ForEach(bars, id: \.day) { b in
                PointMark(x: .value("Day", b.label), y: .value("Stocks", b.good + b.bad + b.pending))
                    .opacity(0)
                    .annotation(position: .top) {
                        Text(b.share).font(.system(size: 8)).foregroundStyle(.secondary)
                    }
            }
        }
        .chartForegroundStyleScale(["Did well": Color.green, "Didn't": Color.red, "Not yet": Color.gray.opacity(0.5)])
        .chartLegend(position: .bottom, alignment: .leading)
        .modifier(BarTap(onTap: onTap))
    }
}

/// Click a bar → its day label (the x value).
struct BarTap: ViewModifier {
    let onTap: (String) -> Void
    func body(content: Content) -> some View {
        content.chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onTapGesture { loc in
                        let x = loc.x - geo[proxy.plotAreaFrame].origin.x
                        if let label: String = proxy.value(atX: x) { onTap(label) }
                    }
                    .help("Click a bar for that day's stocks and how they did")
            }
        }
    }
}


/// Back ↔ Forward for Formula counts and the F marks on charts (one setting for both).
struct LookDirectionPicker: View {
    var changed: () -> Void = {}
    @AppStorage("fdir.forward") private var forward = false

    var body: some View {
        Picker("", selection: $forward) {
            Text("◀ Back").tag(false)
            Text("Forward ▶").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .help("Back: each day shows the stocks meeting the formula that day. Forward: start N days ago and walk forward — each stock is counted only on the first day it meets the formula (stocks already meeting it on the start day are on the first bar).")
        .onChange(of: forward) { _ in changed() }
    }
}

/// Formula counts PRO settings.
enum FProSettings {
    /// Most trading days allowed between one step and the next.
    static var gap: Int {
        get { let v = UserDefaults.standard.integer(forKey: "fpro.gap"); return v > 0 ? v : 10 }
        set { UserDefaults.standard.set(newValue, forKey: "fpro.gap") }
    }
}

/// Formula counts PRO: build "1 then 2 then 3 then (4 and 5 and 6)" — steps in order, each step one or more
/// conditions that must hold together; saved as a row in My formulas.
struct FProBuilder: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var c = FormulaDaysCenter.shared
    @State private var name = ""
    @State private var steps: [String] = ["", ""]
    @State private var gap = FProSettings.gap
    var onSaved: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Formula counts PRO — a sequence").font(.title3.bold())
            Text("Step 1 comes true on a day, then step 2 (same day or later), then step 3 … each within the gap below. A stock is counted on the day the last step comes true. In a step, join conditions with + to need them together, e.g. DELSMA > 60 + JMP > 80.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Name (optional)", text: $name).textFieldStyle(.roundedBorder)
            ForEach(steps.indices, id: \.self) { i in
                HStack {
                    Text("\(i + 1)").font(.headline.monospacedDigit()).frame(width: 22)
                    TextField(i == 0 ? "first, e.g. LINE_STEPS > 5" : "then, e.g. DELSMA > 60 + JMP > 80", text: $steps[i])
                        .textFieldStyle(.roundedBorder).font(.body.monospaced())
                    Image(systemName: valid(steps[i]) ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(steps[i].isEmpty ? Color.secondary : valid(steps[i]) ? Color.green : Color.orange)
                    Button { if i > 0 { steps.swapAt(i, i - 1) } } label: { Image(systemName: "arrow.up") }.disabled(i == 0)
                    Button { if i < steps.count - 1 { steps.swapAt(i, i + 1) } } label: { Image(systemName: "arrow.down") }.disabled(i == steps.count - 1)
                    Button { steps.remove(at: i) } label: { Image(systemName: "minus.circle") }.disabled(steps.count <= 2)
                }.buttonStyle(.borderless)
            }
            Button { steps.append("") } label: { Label("Add a step", systemImage: "plus") }
            Stepper("Most trading days between steps: \(gap)", value: $gap, in: 0...120)
            Text(text.isEmpty ? " " : text).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save to My formulas") {
                    FProSettings.gap = gap
                    c.mine.insert(.init(name: name, quick: text), at: 0)
                    onSaved(); dismiss()
                }.keyboardShortcut(.defaultAction)
                .disabled(steps.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count < 2 || !steps.allSatisfy { $0.isEmpty || valid($0) })
            }
            Text("The gap is one setting for all PRO formulas. You can also type a sequence straight into any formula: A > 1 THEN B > 2 THEN (C > 3 + D < 4).")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(16).frame(width: 620)
    }

    private var text: String {
        steps.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .map { s in QuickF.parts(s).count > 1 ? "(\(s))" : s }.joined(separator: " THEN ")
    }
    private func valid(_ s: String) -> Bool { (try? QuickF.formula(s, headers: vm.headers)) != nil }
}
