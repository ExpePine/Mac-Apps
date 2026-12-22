import SwiftUI

/// Multibagger comparo: two multibaggers side by side (Chart 1, Chart 2, Delivery or 1 + Delivery), and a row of
/// your conditions as buttons. A pressed button is checked for both stocks on their chart day (Day at 0% by
/// default): green when both had it, a half shade when only one did.
@MainActor final class MBCompare: ObservableObject {
    static let shared = MBCompare()
    @Published var left: MBEvent.ID?
    @Published var right: MBEvent.ID?
    @Published var conds: [String] = UserDefaults.standard.stringArray(forKey: "mbcmp.conds") ?? ["LINE_STEPS = 1"] {
        didSet { UserDefaults.standard.set(conds, forKey: "mbcmp.conds") }
    }
    @Published var on: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "mbcmp.on") ?? []) {
        didSet { UserDefaults.standard.set(Array(on), forKey: "mbcmp.on") }
    }

    /// Each condition for one stock on a day: true / false, nil = couldn't tell. "A crosses above B" compares with the day before.
    static func evaluate(_ conds: [String], symbol: String, day: String, vm: ScreenerViewModel) async -> [String: Bool] {
        guard let label = vm.labelIndex, !conds.isEmpty else { return [:] }
        let sym = symbol.uppercased()
        let current = vm.table
        let today = HistoryStore.dayKey(vm.dataDay(of: current))
        let stored = HistoryStore.days()
        let axis = Array(Set(stored).union(DeliveryCenter.shared.book.days)).sorted()
        func one(_ t: SheetTable) -> SheetTable {
            SheetTable(headers: t.headers, rows: t.rows.filter { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() == sym },
                       originalHeaders: t.originalHeaders)
        }
        @MainActor func row(_ d: String) async -> SheetTable? {
            var base = one(current)
            if d < today, let s = stored.last(where: { $0 <= d }) {
                if let t = await Task.detached(priority: .userInitiated, operation: { HistoryStore.load(s).flatMap { ScreenerViewModel.align($0, to: current) } }).value { base = one(t) }
            }
            return base.rows.isEmpty ? nil : vm.withDeliveryValues(base, asOf: d)
        }
        guard let t = await row(day), let r = t.rows.first else { return [:] }
        let prev = axis.lastIndex(of: day).flatMap { $0 > 0 ? axis[$0 - 1] : nil }
        var tp: SheetTable?
        if conds.contains(where: { CustomMarks.cross($0) != nil }), let p = prev { tp = await row(p) }
        var out: [String: Bool] = [:]
        for c in conds {
            if let x = CustomMarks.cross(c) {
                guard let tp, let rp = tp.rows.first,
                      let f = try? QuickF.formula(x.cond, headers: current.headers),
                      let a = try? Formula.compile(f, table: t).predicate(r), let b = try? Formula.compile(f, table: tp).predicate(rp) else { continue }
                out[c] = x.dir > 0 ? (a && !b) : x.dir < 0 ? (!a && b) : a != b
            } else if let f = try? QuickF.formula(c, headers: current.headers), let v = try? Formula.compile(f, table: t).predicate(r) {
                out[c] = v
            }
        }
        return out
    }
}

struct MBCompareView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @ObservedObject private var mb = MultibaggerCenter.shared
    @ObservedObject private var cmp = MBCompare.shared
    @AppStorage("mbcmp.panes") private var panes = "1 + Delivery"
    @AppStorage("mb.center") private var centerRaw = MBCenter.zero.rawValue
    @State private var newCond = ""
    @State private var leftHits: [String: Bool] = [:]
    @State private var rightHits: [String: Bool] = [:]
    @StateObject private var leftPool = ReelPool()
    @StateObject private var rightPool = ReelPool()
    @StateObject private var leftLW = LWChartHolder()
    @StateObject private var rightLW = LWChartHolder()

    private var center: MBCenter { MBCenter(rawValue: centerRaw) ?? .zero }
    private func event(_ id: MBEvent.ID?) -> MBEvent? { id.flatMap { i in mb.events.first { $0.id == i } } }

    var body: some View {
        let l = event(cmp.left), r = event(cmp.right)
        VStack(spacing: 6) {
            HStack {
                Picker("", selection: $panes) { ForEach(["Chart 1", "Chart 2", "Delivery", "1 + Delivery"], id: \.self) { Text($0).tag($0) } }
                    .pickerStyle(.segmented).fixedSize()
                Text("Checked on: \(center.rawValue)").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            condBar(l, r)
            HSplitView {
                side(l, pool: leftPool, lw: leftLW, pick: $cmp.left)
                side(r, pool: rightPool, lw: rightLW, pick: $cmp.right)
            }
        }
        .padding(8)
        .onAppear { mb.loadIfNeeded() }
        .task(id: "\(cmp.left ?? "")|\(cmp.right ?? "")|\(cmp.on.sorted())|\(centerRaw)") { await check() }
    }

    // MARK: condition buttons

    private func condBar(_ l: MBEvent?, _ r: MBEvent?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(cmp.conds, id: \.self) { c in
                    let pressed = cmp.on.contains(c)
                    let a = leftHits[c], b = rightHits[c]
                    Button { if pressed { cmp.on.remove(c) } else { cmp.on.insert(c) } } label: {
                        HStack(spacing: 4) {
                            Image(systemName: pressed ? "checkmark.square.fill" : "square")
                            Text(c).font(.caption.monospaced())
                            if pressed { Text("\(mark(a)) \(mark(b))").font(.caption2) }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(shade(pressed, a, b), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(pressed ? Color.accentColor : Color.secondary.opacity(0.3)))
                    }
                    .buttonStyle(.plain)
                    .help(pressed ? "Left \(mark(a)) · right \(mark(b)) — green when both had it" : "Press to check this on both stocks")
                    .contextMenu { Button("Remove", role: .destructive) { cmp.conds.removeAll { $0 == c }; cmp.on.remove(c) } }
                }
                FormulaField(columns: vm.table.headers, placeholder: "+ condition, e.g. LINE_STEPS = 1", text: $newCond, onSubmit: addCond)
                    .frame(width: 230)
                let common = cmp.on.filter { leftHits[$0] == true && rightHits[$0] == true }.count
                if !cmp.on.isEmpty, l != nil, r != nil { Text("\(common) of \(cmp.on.count) in common").font(.caption.bold()).foregroundStyle(.green) }
            }
            .padding(.vertical, 2)
        }
    }

    private func mark(_ v: Bool?) -> String { v == true ? "✓" : v == false ? "✗" : "?" }
    private func shade(_ pressed: Bool, _ a: Bool?, _ b: Bool?) -> AnyShapeStyle {
        guard pressed else { return AnyShapeStyle(Color.secondary.opacity(0.08)) }
        if a == true && b == true { return AnyShapeStyle(Color.green.opacity(0.35)) }
        if a == true || b == true {
            return AnyShapeStyle(LinearGradient(colors: [a == true ? .green.opacity(0.3) : .clear, b == true ? .green.opacity(0.3) : .clear],
                                                startPoint: .leading, endPoint: .trailing))
        }
        return AnyShapeStyle(Color.red.opacity(0.15))
    }

    private func addCond() {
        let c = newCond.trimmingCharacters(in: .whitespaces)
        newCond = ""
        guard !c.isEmpty, !cmp.conds.contains(c) else { return }
        cmp.conds.append(c); cmp.on.insert(c)
    }

    private func check() async {
        let list = cmp.conds.filter { cmp.on.contains($0) }
        let l = event(cmp.left), r = event(cmp.right)
        var a: [String: Bool] = [:], b: [String: Bool] = [:]
        if let l { a = await MBCompare.evaluate(list, symbol: l.symbol, day: l.day(for: center), vm: vm) }
        if let r { b = await MBCompare.evaluate(list, symbol: r.symbol, day: r.day(for: center), vm: vm) }
        leftHits = a; rightHits = b
    }

    // MARK: one side

    @ViewBuilder private func side(_ e: MBEvent?, pool: ReelPool, lw: LWChartHolder, pick: Binding<MBEvent.ID?>) -> some View {
        VStack(spacing: 4) {
            MBEventPicker(selection: pick)
            if let e {
                HStack(spacing: 8) {
                    Text(e.symbol).font(.headline)
                    Text(e.monthTitle).foregroundStyle(.secondary)
                    Text(String(format: "%+.0f%%", e.gain)).foregroundStyle(.green).monospacedDigit()
                    Text("📅 \(e.day(for: center))").font(.caption.monospacedDigit())
                    Spacer()
                }
                let goTo = e.day(for: center)
                switch panes {
                case "Chart 1": pane(e.symbol, 0, goTo, pool)
                case "Chart 2": pane(e.symbol, 1, goTo, pool)
                case "Delivery": DeliveryMiniChart(symbol: e.symbol, lw: lw, focus: goTo, forChart: 0)
                default:
                    VSplitView {
                        pane(e.symbol, 0, goTo, pool).frame(minHeight: 220)
                        DeliveryMiniChart(symbol: e.symbol, lw: lw, focus: goTo, forChart: 0).frame(minHeight: 110, idealHeight: 220)
                    }
                }
            } else {
                Text("Pick a multibagger above, or right-click one in Multibaggers → Compare").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 380)
    }

    @ViewBuilder private func pane(_ sym: String, _ c: Int, _ goTo: String, _ pool: ReelPool) -> some View {
        if let u = vm.chartURL(sym, column: min(c, vm.chartCount - 1)) {
            ReelWebView(web: pool.view(for: u, slot: c, goTo: goTo))
        } else {
            Text("No chart link for \(sym)").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Type a symbol, pick one of its multibagger months.
struct MBEventPicker: View {
    @ObservedObject private var mb = MultibaggerCenter.shared
    @Binding var selection: MBEvent.ID?
    @State private var query = ""

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces).uppercased()
        let hits = q.isEmpty ? [] : Array(mb.events.filter { $0.symbol.hasPrefix(q) }.sorted { $0.month > $1.month }.prefix(60))
        HStack {
            TextField("Stock…", text: $query).frame(width: 110)
            Picker("", selection: $selection) {
                Text(selection.flatMap { id in mb.events.first { $0.id == id }.map { "\($0.symbol) · \($0.monthTitle)" } } ?? "—").tag(selection)
                ForEach(hits) { e in Text("\(e.symbol) · \(e.monthTitle) · \(String(format: "%+.0f%%", e.gain))").tag(Optional(e.id)) }
            }
            .labelsHidden()
        }
        .controlSize(.small)
    }
}
