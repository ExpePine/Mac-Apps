import SwiftUI

/// Chart Reel band: your conditions (e.g. LINE_GROW > 2) as tick boxes for the stock on screen.
/// Left mark = the app's check on the chart's day (✓ / ✗ / ? can't tell); the box = your own tick, kept per stock + day.
struct ChecksBand: View {
    @EnvironmentObject var vm: ScreenerViewModel
    let symbol: String
    let day: String?
    @AppStorage("checks.list") private var listRaw = "LINE_GROW > 2"
    @State private var auto: [String: Bool] = [:]
    @State private var errors: [String: String] = [:]
    @State private var asOf = ""
    @State private var mine: Set<String> = []
    @State private var adding = ""

    private var list: [String] { listRaw.split(separator: "\n").map(String.init) }
    private var key: String { symbol.uppercased() + "|" + (day ?? "") }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text(asOf).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                ForEach(list, id: \.self) { chip($0) }
                TextField("+ condition, e.g. LINE_GROW > 2", text: $adding)
                    .textFieldStyle(.roundedBorder).font(.caption).frame(width: 190)
                    .onSubmit(add)
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
        }
        .task(id: key + listRaw) { mine = Self.loadMine(key); await check() }
    }

    private func chip(_ f: String) -> some View {
        let a = auto[f]
        let icon = a == true ? "checkmark.circle.fill" : (a == false ? "xmark.circle" : "questionmark.circle")
        let tint: Color = a == true ? .green : (a == false ? .red : .secondary)
        let mineOn = Binding(get: { mine.contains(f) }, set: { on in
            if on { mine.insert(f) } else { mine.remove(f) }
            Self.saveMine(key, mine)
        })
        return HStack(spacing: 3) {
            Image(systemName: icon).foregroundStyle(tint)
                .help(errors[f] ?? "App's check on \(asOf.isEmpty ? "this day" : asOf)")
            Toggle(f, isOn: mineOn).toggleStyle(.checkbox).font(.caption.monospaced())
                .help("Your own tick for \(symbol)")
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(tint.opacity(0.12), in: Capsule())
        .contextMenu { Button("Remove") { listRaw = list.filter { $0 != f }.joined(separator: "\n") } }
    }

    private func add() {
        let f = adding.trimmingCharacters(in: .whitespaces)
        adding = ""
        guard !f.isEmpty, !list.contains(f) else { return }
        listRaw = (list + [f]).joined(separator: "\n")
    }

    /// The stock's row on the chart's day (stored sheet + delivery columns as of that day), then each condition.
    @MainActor private func check() async {
        auto = [:]; errors = [:]
        guard let label = vm.labelIndex else { return }
        let sym = symbol.uppercased()
        let current = vm.table
        let today = HistoryStore.dayKey(vm.dataDay(of: current))
        func one(_ t: SheetTable) -> SheetTable {
            SheetTable(headers: t.headers, rows: t.rows.filter { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() == sym },
                       originalHeaders: t.originalHeaders)
        }
        var t: SheetTable
        if let d = day, d < today {
            guard let stored = HistoryStore.days().last(where: { $0 <= d }) else { asOf = "no stored day ≤ \(d)"; return }
            let loaded = await Task.detached(priority: .userInitiated) {
                HistoryStore.load(stored).flatMap { ScreenerViewModel.align($0, to: current) }
            }.value
            guard let loaded else { asOf = "\(stored) not readable"; return }
            t = await vm.withDeliveryValuesAsync(one(loaded), asOf: d)
            asOf = d
        } else {
            t = one(current); asOf = today
        }
        guard let row = t.rows.first else { asOf += " · not in sheet"; return }
        for f in list {
            do { auto[f] = try Formula.compile(f, table: t).predicate(row) }
            catch { errors[f] = "\(error)" }
        }
    }

    private static func loadMine(_ k: String) -> Set<String> {
        Set((UserDefaults.standard.dictionary(forKey: "checks.mine")?[k] as? [String]) ?? [])
    }
    private static func saveMine(_ k: String, _ s: Set<String>) {
        var d = UserDefaults.standard.dictionary(forKey: "checks.mine") ?? [:]
        d[k] = s.isEmpty ? nil : Array(s)
        UserDefaults.standard.set(d, forKey: "checks.mine")
    }
}
