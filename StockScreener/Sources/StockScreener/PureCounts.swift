import SwiftUI
import Charts
import Combine

/// Pure counts: for each condition you type (e.g. HI_STEPS = 1, or LINE_STEPS crosses above HI_STEPS), how many
/// stocks met it on each past day — one line per condition on one chart. Counts are kept on disk and only new days
/// (plus the latest day) are worked out when fresh data arrives.
struct PureStudy: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var conds: [PureCond] = []
    var fresh: Bool? = nil        // count a stock only on the day the condition first became true (false the day before)
}

struct PureCond: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var on = true
}

@MainActor final class PureCountsCenter: ObservableObject {
    static let shared = PureCountsCenter()
    /// Studies: named sets of conditions, each its own chart (counts are shared, so a condition in two studies is counted once).
    @Published var studies: [PureStudy] = [PureStudy(name: "Study 1")] { didSet { if studies != oldValue { save() } } }
    @Published var currentID: UUID?
    var currentIndex: Int { studies.firstIndex { $0.id == currentID } ?? 0 }
    /// The conditions of the study on screen.
    var conds: [PureCond] {
        get { studies.isEmpty ? [] : studies[currentIndex].conds }
        set { if studies.isEmpty { studies = [PureStudy(name: "Study 1")] }; studies[currentIndex].conds = newValue }
    }
    private var allConds: [PureCond] {
        var seen = Set<String>()
        return studies.flatMap(\.conds).filter { seen.insert($0.text).inserted }
    }
    /// Where a condition's counts are kept: "new|" + text when its study counts first-true days only.
    func key(_ text: String, fresh: Bool) -> String { fresh ? "new|" + text : text }
    func key(_ c: PureCond) -> String { key(c.text, fresh: studies[currentIndex].fresh == true) }
    private var allKeys: [(key: String, text: String, fresh: Bool)] {
        var seen = Set<String>()
        return studies.flatMap { st in st.conds.map { (key: key($0.text, fresh: st.fresh == true), text: $0.text, fresh: st.fresh == true) } }
            .filter { seen.insert($0.key).inserted }
    }
    func addStudy() { let st = PureStudy(name: "Study \(studies.count + 1)"); studies.append(st); currentID = st.id }
    func removeStudy(_ id: UUID) {
        guard studies.count > 1 else { return }
        studies.removeAll { $0.id == id }; currentID = studies.first?.id
        let live = Set(allKeys.map(\.key)); counts = counts.filter { live.contains($0.key) }; save()
    }
    @Published private(set) var counts: [String: [String: Int]] = [:]     // condition text → day → stocks (missing = no data)
    /// The stocks themselves, for the days counted since the app started (Copy CSV).
    private(set) var stocks: [String: [String: [String]]] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var progress: Double?
    @Published var lastDays = UserDefaults.standard.object(forKey: "pure.days") as? Int ?? 250 { didSet { UserDefaults.standard.set(lastDays, forKey: "pure.days") } }
    weak var vm: ScreenerViewModel?
    private var task: Task<Void, Never>?
    private var again = false
    private var sub: AnyCancellable?

    private static var url: URL {
        HistoryStore.folder.deletingLastPathComponent().appendingPathComponent("pure_counts.json")
    }
    private struct Disk: Codable { var conds: [PureCond]?; var studies: [PureStudy]?; var counts: [String: [String: Int]]; var sig: String }

    init() {
        if let d = try? Data(contentsOf: Self.url), let disk = try? JSONDecoder().decode(Disk.self, from: d) {
            let st = disk.studies ?? [PureStudy(name: "Study 1", conds: disk.conds ?? [])]
            studies = st.isEmpty ? [PureStudy(name: "Study 1")] : st
            currentID = studies.first?.id
            counts = disk.sig == FormulaDaysCenter.definitionSignature ? disk.counts : [:]
        }
        // keep counting new days even with the window closed
        sub = DeliveryCenter.shared.$revision.dropFirst().debounce(for: .seconds(5), scheduler: RunLoop.main)
            .sink { [weak self] _ in Task { @MainActor in self?.update() } }
    }
    private func save() {
        let disk = Disk(conds: nil, studies: studies, counts: counts, sig: FormulaDaysCenter.definitionSignature)
        if let d = try? JSONEncoder().encode(disk) {
            try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: Self.url, options: .atomic)
        }
    }

    func add(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !conds.contains(where: { $0.text == t }) else { return }
        conds.append(PureCond(text: t))
        update(full: true)
    }
    func remove(_ c: PureCond) {
        conds.removeAll { $0.id == c.id }
        let live = Set(allKeys.map(\.key)); counts = counts.filter { live.contains($0.key) }
        save()
    }
    func recountAll() { counts = [:]; update(full: true) }

    /// Count every day that's missing for any condition, and always the latest day.
    /// `full`: count every missing day (the window is open); otherwise only the newest few (quiet background).
    func update(full: Bool = false) {
        guard let vm, let label = vm.labelIndex else { return }
        if task != nil { again = true; return }
        let stored = Set(HistoryStore.days())
        let axis = Array(Array(stored.union(DeliveryCenter.shared.book.days)).sorted().suffix(max(5, lastDays)))
        guard let latest = axis.last else { return }
        let current = vm.table
        // each condition → (non-cross part as a Formula, [(cross condition Formula, direction)])
        struct Plan { let text: String; let fresh: Bool; let plain: String?; let crosses: [(String, Int)] }
        var plans: [Plan] = []
        errors = [:]
        for c in allKeys {
            let parts = QuickF.parts(c.text)
            let xs = parts.compactMap { CustomMarks.cross($0) }
            let rest = parts.filter { CustomMarks.cross($0) == nil }.joined(separator: " + ")
            do {
                let plain = rest.isEmpty ? nil : try QuickF.formula(rest, headers: current.headers)
                let cx = try xs.map { (try QuickF.formula($0.cond, headers: current.headers), $0.dir) }
                plans.append(Plan(text: c.key, fresh: c.fresh && plain != nil, plain: plain, crosses: cx))
            } catch { errors[c.text] = "\(error)" }
        }
        guard !plans.isEmpty else { return }
        let all = plans.map { ([$0.plain].compactMap { $0 } + $0.crosses.map(\.0)).joined(separator: " and ") }.joined(separator: " and ")
        let used = FormulaDaysCenter.columns(of: .formula(all), headers: current.headers)
        let delCols = Set(used.filter { ScreenerViewModel.isDeliveryColumn($0) })
        let sheetCols = !used.allSatisfy { ScreenerViewModel.isDeliveryColumn($0) }
        let needCross = plans.contains { !$0.crosses.isEmpty || $0.fresh }
        let recent = Set(axis.suffix(5))
        let todo = axis.filter { d in d == latest || ((full || recent.contains(d)) && plans.contains { counts[$0.text]?[d] == nil }) }
        guard !todo.isEmpty else { return }
        progress = 0
        task = Task { @MainActor in
            @MainActor func table(_ d: String) async -> SheetTable? {
                var t = current
                if d != latest {
                    if stored.contains(d) {
                        guard let h = await Task.detached(priority: .utility, operation: { HistoryStore.load(d).flatMap { ScreenerViewModel.align($0, to: current) } }).value else { return nil }
                        t = h
                    } else if sheetCols { return nil }
                }
                return delCols.isEmpty ? t : await vm.withDeliveryValuesAsync(t, asOf: d, only: delCols, who: "Pure counts", background: true)
            }
            @MainActor func set(_ f: String, _ t: SheetTable) -> Set<String> {
                guard let p = try? Formula.compile(f, table: t).predicate else { return [] }
                return Set(t.rows.filter(p).map { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() })
            }
            var prevSets: [String: [Set<String>]] = [:]     // plan → cross sets on the day before
            var prevDay: String?
            for (k, d) in todo.enumerated() {
                if Task.isCancelled { break }
                // a cross needs the day before: work it out when it isn't the day just done
                if needCross, prevDay == nil || axis.firstIndex(of: d).map({ $0 > 0 ? axis[$0 - 1] : "" }) != prevDay {
                    prevSets = [:]
                    if let i = axis.firstIndex(of: d), i > 0, let tp = await table(axis[i - 1]) {
                        for p in plans where !p.crosses.isEmpty { prevSets[p.text] = p.crosses.map { set($0.0, tp) } }
                        for p in plans where p.fresh { if let f = p.plain { prevSets["plain|" + p.text] = [set(f, tp)] } }
                    }
                }
                guard let t = await table(d) else { prevDay = nil; continue }
                for p in plans {
                    var keep = p.plain.map { set($0, t) } ?? Set(t.rows.map { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() })
                    var now: [Set<String>] = []
                    var known = true
                    if p.fresh {                                   // first became true: true today, not the day before
                        let today = keep
                        if let was = prevSets["plain|" + p.text]?.first { keep.subtract(was) } else { known = false }
                        prevSets["plain|" + p.text] = [today]
                    }
                    for (i, (f, dir)) in p.crosses.enumerated() {
                        let a = set(f, t)
                        now.append(a)
                        guard let was = prevSets[p.text], i < was.count else { known = false; continue }
                        let b = was[i]
                        keep.formIntersection(dir > 0 ? a.subtracting(b) : dir < 0 ? b.subtracting(a) : a.symmetricDifference(b))
                    }
                    if !p.crosses.isEmpty { prevSets[p.text] = now }
                    if known { counts[p.text, default: [:]][d] = keep.count; stocks[p.text, default: [:]][d] = keep.sorted() }
                }
                prevDay = d
                progress = Double(k + 1) / Double(todo.count)
                if k % 10 == 9 { save() }
                try? await Task.sleep(nanoseconds: 150_000_000)      // breathing room: keeps the fan quiet
            }
            save()
            progress = nil
            task = nil
            if again { again = false; update(full: full) }
            MemoryRelief.giveBack()
        }
    }
}

struct PureCountsView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @ObservedObject private var pc = PureCountsCenter.shared
    @ObservedObject private var dc = DeliveryCenter.shared
    @State private var input = ""
    @State private var hover: String?
    @State private var picked: String?           // the day you clicked (Copy CSV)
    @State private var renameID: UUID?
    @State private var showStats = false
    @State private var renameText = ""

    private func rename() {
        if let id = renameID, let i = pc.studies.firstIndex(where: { $0.id == id }), !renameText.trimmingCharacters(in: .whitespaces).isEmpty {
            pc.studies[i].name = renameText.trimmingCharacters(in: .whitespaces)
        }
        renameID = nil
    }

    private struct Pt: Identifiable { let cond: String; let day: Date; let key: String; let n: Int; var id: String { cond + key } }
    private static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "Asia/Kolkata"); return f }()

    var body: some View {
        let shown = pc.conds.filter(\.on).map { pc.key($0) }
        let pts: [Pt] = shown.flatMap { c in
            (pc.counts[c] ?? [:]).compactMap { k, n in Self.fmt.date(from: k).map { Pt(cond: c, day: $0, key: k, n: n) } }
        }.sorted { $0.day < $1.day }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(pc.studies) { st in
                            let on = st.id == pc.studies[pc.currentIndex].id
                            Button { pc.currentID = st.id } label: {
                                Text("\(st.name) (\(st.conds.count))").padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(on ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Rename…") { renameID = st.id; renameText = st.name }
                                Button("Delete study", role: .destructive) { pc.removeStudy(st.id) }.disabled(pc.studies.count < 2)
                            }
                        }
                    }
                }
                Toggle("Only first day true", isOn: Binding(get: { pc.studies[pc.currentIndex].fresh == true },
                                                             set: { pc.studies[pc.currentIndex].fresh = $0; pc.update(full: true) }))
                    .toggleStyle(.checkbox).font(.caption)
                    .help("Count a stock only on the day the condition became true (it wasn't true the trading day before)")
                Button { pc.addStudy() } label: { Label("New study", systemImage: "plus") }
            }
            .popover(isPresented: Binding(get: { renameID != nil }, set: { if !$0 { renameID = nil } })) {
                HStack {
                    TextField("Study name", text: $renameText).frame(width: 200).onSubmit(rename)
                    Button("Rename", action: rename).keyboardShortcut(.defaultAction)
                }.padding(10)
            }
            HStack {
                FormulaField(columns: vm.table.headers, placeholder: "HI_STEPS = 1   ·   LINE_STEPS crosses above HI_STEPS   ·   A + B (= and)", text: $input) { pc.add(input); input = "" }
                Button("Add") { pc.add(input); input = "" }.keyboardShortcut(.defaultAction)
                Stepper("last \(pc.lastDays) days", value: $pc.lastDays, in: 20...1500, step: 50).fixedSize()
                    .onChange(of: pc.lastDays) { _ in pc.update(full: true) }
                if let p = pc.progress { ProgressView(value: p).frame(width: 90) }
            }
            if pts.isEmpty {
                Text(pc.conds.isEmpty ? "Type a condition and press Add — each one becomes a line: how many stocks met it on every past day."
                                      : "Counting…").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 200)
            } else {
                Chart(pts) { p in
                    LineMark(x: .value("Day", p.day), y: .value("Stocks", p.n)).foregroundStyle(by: .value("Condition", p.cond))
                    if hover == p.key { PointMark(x: .value("Day", p.day), y: .value("Stocks", p.n)).foregroundStyle(by: .value("Condition", p.cond)) }
                }
                .chartOverlay { proxy in
                    GeometryReader { g in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { ph in
                                guard case .active(let loc) = ph, let d: Date = proxy.value(atX: loc.x - g[proxy.plotAreaFrame].origin.x) else { hover = nil; return }
                                hover = pts.min { abs($0.day.timeIntervalSince(d)) < abs($1.day.timeIntervalSince(d)) }?.key
                            }
                            .onTapGesture { picked = hover }
                    }
                }
                .frame(minHeight: 260)
                if let h = hover {
                    Text(h + " · " + shown.map { "\($0): \(pc.counts[$0]?[h].map(String.init) ?? "—")" }.joined(separator: " · ") + "   (click to pick this day)")
                        .font(.caption.monospacedDigit())
                }
                if let d = picked {
                    HStack(spacing: 6) {
                        Text("\(d):").font(.caption.bold())
                        ForEach(shown, id: \.self) { c in
                            let list = pc.stocks[c]?[d]
                            Button("Copy CSV · \(c) (\(list?.count ?? 0))") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString((list ?? []).joined(separator: ","), forType: .string)
                            }
                            .controlSize(.small).disabled(list == nil)
                            .help(list == nil ? "The stocks are kept for days counted since the app started — press Update (full) to count this day again" : "These stocks, comma-separated — paste into Separator")
                        }
                        Button { picked = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
                    }
                }
            }
            List {
                ForEach($pc.studies[pc.currentIndex].conds) { $c in
                    HStack {
                        Toggle("", isOn: $c.on).labelsHidden()
                        Text(c.text).font(.body.monospaced())
                        if let e = pc.errors[c.text] { Text(e).font(.caption).foregroundStyle(.red) }
                        Spacer()
                        let latest = pc.counts[pc.key(c)]?.max { $0.key < $1.key }
                        Text(latest.map { "\($0.value) on \($0.key)" } ?? "—").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Button(role: .destructive) { pc.remove(c) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
            }
            .frame(minHeight: 120)
            HStack {
                Text("Updates by itself when new data arrives. NSE delivery columns are counted on every trading day; conditions with sheet columns only on days with a saved sheet.")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Statistics") { showStats = true }.font(.caption).disabled(pc.conds.isEmpty)
                    .sheet(isPresented: $showStats) {
                        PureStatsView(series: pc.conds.filter(\.on).map { c in (c.text, (pc.counts[pc.key(c)] ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }) })
                    }
                Button("Recount all") { pc.recountAll() }.font(.caption)
            }
        }
        .padding(12)
        .onAppear { pc.vm = vm; pc.update(full: true) }
        .onChange(of: dc.revision) { _ in pc.update(full: true) }
        .onChange(of: vm.table.rows.count) { _ in pc.update(full: true) }
    }
}

/// Statistics of the study's counts: level, spread, where today sits, trend, persistence, spikes, and how the
/// conditions move together.
struct PureStatsView: View {
    @Environment(\.dismiss) private var dismiss
    let series: [(String, [(String, Int)])]      // condition → (day, count) ascending

    struct S {
        let n: Int, mean: Double, median: Double, sd: Double, minV: Int, minDay: String, maxV: Int, maxDay: String
        let last: Int, lastDay: String, pctRank: Double, chg22: Double?, ac1: Double?, spikes: Int, lastSpike: String?, zeroShare: Double
    }

    static func stats(_ s: [(String, Int)]) -> S? {
        guard let lastP = s.last, s.count >= 3 else { return nil }
        let v = s.map { Double($0.1) }
        let n = v.count, mean = v.reduce(0, +) / Double(n)
        let sd = (v.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(n - 1)).squareRoot()
        let sorted = v.sorted()
        let median = n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2
        let mn = s.min { $0.1 < $1.1 }!, mx = s.max { $0.1 < $1.1 }!
        let pr = Double(v.dropLast().filter { $0 <= v[n - 1] }.count) / Double(max(1, n - 1)) * 100
        let chg: Double? = n > 22 ? v[n - 1] - v[n - 23] : nil
        var ac: Double?
        if sd > 0 {
            var c = 0.0
            for i in 1..<n { c += (v[i] - mean) * (v[i - 1] - mean) }
            ac = c / (Double(n - 1) * sd * sd)
        }
        let cut = mean + 2 * sd
        let spikes = s.filter { Double($0.1) > cut && sd > 0 }
        return S(n: n, mean: mean, median: median, sd: sd, minV: mn.1, minDay: mn.0, maxV: mx.1, maxDay: mx.0,
                 last: lastP.1, lastDay: lastP.0, pctRank: pr, chg22: chg, ac1: ac, spikes: spikes.count,
                 lastSpike: spikes.last?.0, zeroShare: Double(v.filter { $0 == 0 }.count) / Double(n))
    }

    /// Pearson correlation of two conditions' counts on the days both have.
    static func corr(_ a: [(String, Int)], _ b: [(String, Int)]) -> Double? {
        let bm = Dictionary(b.map { ($0.0, Double($0.1)) }, uniquingKeysWith: { x, _ in x })
        let pairs = a.compactMap { p in bm[p.0].map { (Double(p.1), $0) } }
        guard pairs.count >= 5 else { return nil }
        let mx = pairs.map(\.0).reduce(0, +) / Double(pairs.count), my = pairs.map(\.1).reduce(0, +) / Double(pairs.count)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for (x, y) in pairs { sxy += (x - mx) * (y - my); sxx += (x - mx) * (x - mx); syy += (y - my) * (y - my) }
        return sxx > 0 && syy > 0 ? sxy / (sxx * syy).squareRoot() : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text("Statistics").font(.headline); Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(series, id: \.0) { item in
                        if let st = Self.stats(item.1) { card(item.0, st) }
                    }
                    if series.count > 1 {
                        Text("How the conditions move together (correlation of daily counts: +1 rise and fall together, 0 unrelated, −1 opposite)")
                            .font(.caption.bold())
                        ForEach(0..<series.count, id: \.self) { i in
                            ForEach((i + 1)..<series.count, id: \.self) { j in
                                let c = Self.corr(series[i].1, series[j].1)
                                Text("\(series[i].0)  ↔  \(series[j].0):  \(c.map { String(format: "%+.2f", $0) } ?? "—")")
                                    .font(.caption.monospaced())
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(minWidth: 620, minHeight: 460)
    }

    private func card(_ name: String, _ s: S) -> some View {
        let z = s.sd > 0 ? (Double(s.last) - s.mean) / s.sd : 0
        let read = z > 1.5 ? "unusually high today" : z < -1.5 ? "unusually low today" : "about normal today"
        let persist = (s.ac1 ?? 0) > 0.7 ? "slow-moving: a high count tends to stay high for days"
            : (s.ac1 ?? 0) > 0.3 ? "somewhat persistent" : "jumpy: day-to-day counts change a lot"
        return VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.body.monospaced().bold())
            Text("Today (\(s.lastDay)): \(s.last) stocks — higher than \(Int(s.pctRank.rounded()))% of the \(s.n - 1) earlier days · \(read) (z \(String(format: "%+.1f", z)))")
            Text("Typical: average \(String(format: "%.1f", s.mean)) · median \(String(format: "%.0f", s.median)) · spread ±\(String(format: "%.1f", s.sd))")
            Text("Range: lowest \(s.minV) on \(s.minDay) · highest \(s.maxV) on \(s.maxDay)" + (s.zeroShare > 0 ? " · zero on \(Int((s.zeroShare * 100).rounded()))% of days" : ""))
            Text("Last 22 days: " + (s.chg22.map { String(format: "%+.0f stocks", $0) } ?? "—") + " · persistence \(s.ac1.map { String(format: "%.2f", $0) } ?? "—") — \(persist)")
            Text("Spikes (above average + 2× spread): \(s.spikes) days" + (s.lastSpike.map { " · last on \($0)" } ?? ""))
        }
        .font(.caption)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }
}
