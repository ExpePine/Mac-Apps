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
    func addStudy() { let st = PureStudy(name: "Study \(studies.count + 1)"); studies.append(st); currentID = st.id }
    func removeStudy(_ id: UUID) {
        guard studies.count > 1 else { return }
        studies.removeAll { $0.id == id }; currentID = studies.first?.id
        let live = Set(allConds.map(\.text)); counts = counts.filter { live.contains($0.key) }; save()
    }
    @Published private(set) var counts: [String: [String: Int]] = [:]     // condition text → day → stocks (missing = no data)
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
        update()
    }
    func remove(_ c: PureCond) {
        conds.removeAll { $0.id == c.id }
        if !allConds.contains(where: { $0.text == c.text }) { counts[c.text] = nil }
        save()
    }
    func recountAll() { counts = [:]; update() }

    /// Count every day that's missing for any condition, and always the latest day.
    func update() {
        guard let vm, let label = vm.labelIndex else { return }
        if task != nil { again = true; return }
        let stored = Set(HistoryStore.days())
        let axis = Array(Array(stored.union(DeliveryCenter.shared.book.days)).sorted().suffix(max(5, lastDays)))
        guard let latest = axis.last else { return }
        let current = vm.table
        // each condition → (non-cross part as a Formula, [(cross condition Formula, direction)])
        struct Plan { let text: String; let plain: String?; let crosses: [(String, Int)] }
        var plans: [Plan] = []
        errors = [:]
        for c in allConds {
            let parts = QuickF.parts(c.text)
            let xs = parts.compactMap { CustomMarks.cross($0) }
            let rest = parts.filter { CustomMarks.cross($0) == nil }.joined(separator: " + ")
            do {
                let plain = rest.isEmpty ? nil : try QuickF.formula(rest, headers: current.headers)
                let cx = try xs.map { (try QuickF.formula($0.cond, headers: current.headers), $0.dir) }
                plans.append(Plan(text: c.text, plain: plain, crosses: cx))
            } catch { errors[c.text] = "\(error)" }
        }
        guard !plans.isEmpty else { return }
        let all = plans.map { ([$0.plain].compactMap { $0 } + $0.crosses.map(\.0)).joined(separator: " and ") }.joined(separator: " and ")
        let used = FormulaDaysCenter.columns(of: .formula(all), headers: current.headers)
        let delCols = Set(used.filter { ScreenerViewModel.isDeliveryColumn($0) })
        let sheetCols = !used.allSatisfy { ScreenerViewModel.isDeliveryColumn($0) }
        let needCross = plans.contains { !$0.crosses.isEmpty }
        let todo = axis.filter { d in d == latest || plans.contains { counts[$0.text]?[d] == nil } }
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
                return delCols.isEmpty ? t : vm.withDeliveryValues(t, asOf: d, only: delCols)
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
                    }
                }
                guard let t = await table(d) else { prevDay = nil; continue }
                for p in plans {
                    var keep = p.plain.map { set($0, t) } ?? Set(t.rows.map { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() })
                    var now: [Set<String>] = []
                    var known = true
                    for (i, (f, dir)) in p.crosses.enumerated() {
                        let a = set(f, t)
                        now.append(a)
                        guard let was = prevSets[p.text], i < was.count else { known = false; continue }
                        let b = was[i]
                        keep.formIntersection(dir > 0 ? a.subtracting(b) : dir < 0 ? b.subtracting(a) : a.symmetricDifference(b))
                    }
                    if !p.crosses.isEmpty { prevSets[p.text] = now }
                    if known { counts[p.text, default: [:]][d] = keep.count }
                }
                prevDay = d
                progress = Double(k + 1) / Double(todo.count)
                if k % 10 == 9 { save(); await Task.yield() }
            }
            save()
            progress = nil
            task = nil
            if again { again = false; update() }
        }
    }
}

struct PureCountsView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @ObservedObject private var pc = PureCountsCenter.shared
    @ObservedObject private var dc = DeliveryCenter.shared
    @State private var input = ""
    @State private var hover: String?
    @State private var renameID: UUID?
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
        let shown = pc.conds.filter(\.on).map(\.text)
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
                    .onChange(of: pc.lastDays) { _ in pc.update() }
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
                    }
                }
                .frame(minHeight: 260)
                if let h = hover {
                    Text(h + " · " + shown.map { "\($0): \(pc.counts[$0]?[h].map(String.init) ?? "—")" }.joined(separator: " · "))
                        .font(.caption.monospacedDigit())
                }
            }
            List {
                ForEach($pc.studies[pc.currentIndex].conds) { $c in
                    HStack {
                        Toggle("", isOn: $c.on).labelsHidden()
                        Text(c.text).font(.body.monospaced())
                        if let e = pc.errors[c.text] { Text(e).font(.caption).foregroundStyle(.red) }
                        Spacer()
                        let latest = pc.counts[c.text]?.max { $0.key < $1.key }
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
                Button("Recount all") { pc.recountAll() }.font(.caption)
            }
        }
        .padding(12)
        .onAppear { pc.vm = vm; pc.update() }
        .onChange(of: dc.revision) { _ in pc.update() }
        .onChange(of: vm.table.rows.count) { _ in pc.update() }
    }
}
