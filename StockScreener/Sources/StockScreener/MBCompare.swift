import SwiftUI

/// Multibagger comparo: two multibaggers side by side (Chart 1, Chart 2, Delivery or 1 + Delivery), and a row of
/// your conditions as buttons on each side (tap what you see in that chart; Flash shows them one at a time). The top row compares your picks (and the app's own check on the chart day, Day at 0% by
/// default): green when both had it, a half shade when only one did.
@MainActor final class MBCompare: ObservableObject {
    static let shared = MBCompare()
    @Published var left: MBEvent.ID?
    @Published var right: MBEvent.ID?
    @Published var conds: [String] = UserDefaults.standard.stringArray(forKey: "mbcmp.conds") ?? ["LINE_STEPS = 1"] {
        didSet { UserDefaults.standard.set(conds, forKey: "mbcmp.conds") }
    }
    /// Your picks: multibagger id → the conditions you saw in its chart.
    @Published var mine: [String: Set<String>] = (UserDefaults.standard.dictionary(forKey: "mbcmp.mine") as? [String: [String]] ?? [:])
        .mapValues(Set.init) {
        didSet { UserDefaults.standard.set(mine.mapValues { Array($0) }, forKey: "mbcmp.mine") }
    }
    func toggle(_ c: String, for id: String) {
        var s = mine[id] ?? []
        if s.contains(c) { s.remove(c) } else { s.insert(c) }
        mine[id] = s.isEmpty ? nil : s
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
            return base.rows.isEmpty ? nil : await vm.withDeliveryValuesAsync(base, asOf: d)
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
    @AppStorage("mbcmp.single") private var single = false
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
                Toggle("Single chart", isOn: $single).toggleStyle(.button)
                    .help("Just one multibagger, full width — tap / flash its conditions on its own")
                Text("Checked on: \(center.rawValue)").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            condBar(l, r)
            if single {
                side(l, pool: leftPool, lw: leftLW, pick: $cmp.left)
            } else {
                HSplitView {
                    side(l, pool: leftPool, lw: leftLW, pick: $cmp.left)
                    side(r, pool: rightPool, lw: rightLW, pick: $cmp.right)
                }
            }
        }
        .padding(8)
        .onAppear { mb.loadIfNeeded() }
        .task(id: "\(cmp.left ?? "")|\(cmp.right ?? "")|\(cmp.conds)|\(centerRaw)") { await check() }
    }

    // MARK: condition buttons

    /// The comparison row: every condition, shaded by what you picked on each side
    /// (green = both, half green = one side, grey = neither); the app's own ✓/✗ in small text.
    private func condBar(_ l: MBEvent?, _ r0: MBEvent?) -> some View {
        let r = single ? nil : r0
        let lm = l.flatMap { cmp.mine[$0.id] } ?? [], rm = r.flatMap { cmp.mine[$0.id] } ?? []
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("Compare").font(.caption.bold())
                ForEach(cmp.conds, id: \.self) { c in
                    let a: Bool? = l == nil ? nil : lm.contains(c), b: Bool? = r == nil ? nil : rm.contains(c)
                    VStack(spacing: 1) {
                        HStack(spacing: 4) {
                            Text(a == true ? "●" : "○").foregroundStyle(a == true ? .green : .secondary)
                            Text(c).font(.caption.monospaced())
                            Text(b == true ? "●" : "○").foregroundStyle(b == true ? .green : .secondary)
                        }
                        Text("app \(mark(leftHits[c])) \(mark(rightHits[c]))").font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(shade(true, a, b), in: RoundedRectangle(cornerRadius: 6))
                    .help("Left: you \(a == true ? "saw it" : "didn't pick it"), app \(mark(leftHits[c])) · Right: you \(b == true ? "saw it" : "didn't pick it"), app \(mark(rightHits[c]))")
                    .contextMenu { Button("Remove condition", role: .destructive) { cmp.conds.removeAll { $0 == c } } }
                }
                FormulaField(columns: vm.table.headers, placeholder: "+ condition, e.g. LINE_STEPS = 1", text: $newCond, onSubmit: addCond)
                    .frame(width: 230)
                if l != nil, r != nil {
                    Text("\(lm.intersection(rm).count) in common").font(.caption.bold()).foregroundStyle(.green)
                }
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
        return AnyShapeStyle(Color.secondary.opacity(0.1))
    }

    private func addCond() {
        let c = newCond.trimmingCharacters(in: .whitespaces)
        newCond = ""
        guard !c.isEmpty, !cmp.conds.contains(c) else { return }
        cmp.conds.append(c)
    }

    private func check() async {
        let list = cmp.conds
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
                MBPickBand(eventID: e.id)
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

/// Type a symbol: matching multibaggers drop down as you type (symbol · month · gain); click one to show it.
struct MBEventPicker: View {
    @ObservedObject private var mb = MultibaggerCenter.shared
    @Binding var selection: MBEvent.ID?
    @State private var query = ""
    @State private var open = false

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces).uppercased()
        let starts = mb.events.filter { $0.symbol.hasPrefix(q) }
        let hits = q.isEmpty ? [] : Array((starts.isEmpty ? mb.events.filter { $0.symbol.contains(q) } : starts)
            .sorted { $0.symbol != $1.symbol ? $0.symbol < $1.symbol : $0.month > $1.month }.prefix(40))
        HStack {
            TextField("Stock… (type to search)", text: $query)
                .frame(width: 180)
                .onChange(of: query) { _ in open = !query.isEmpty }
                .onSubmit { if let e = hits.first { pick(e) } }
                .popover(isPresented: $open, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 0) {
                        if hits.isEmpty { Text("No multibagger for “\(q)”").padding(8).foregroundStyle(.secondary) }
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(hits) { e in
                                    Button { pick(e) } label: {
                                        HStack {
                                            Text(e.symbol).bold().frame(width: 120, alignment: .leading)
                                            Text(e.monthTitle).frame(width: 80, alignment: .leading)
                                            Text(String(format: "%+.0f%%", e.gain)).foregroundStyle(.green).monospacedDigit()
                                        }
                                        .padding(.horizontal, 8).padding(.vertical, 3)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(width: 300, height: min(320, CGFloat(max(1, hits.count)) * 24 + 8))
                    }
                }
            if let e = selection.flatMap({ id in mb.events.first { $0.id == id } }) {
                Text("\(e.symbol) · \(e.monthTitle)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .controlSize(.small)
    }

    private func pick(_ e: MBEvent) { selection = e.id; query = ""; open = false }
}

/// One side's band: your conditions as buttons — tap the ones you can see in this chart. "▶ Flash" shows them
/// one at a time for a second or two; tap while it's up if it's there.
struct MBPickBand: View {
    @ObservedObject private var cmp = MBCompare.shared
    let eventID: String
    @AppStorage("mbcmp.flashSecs2") private var secs = 3.0
    @State private var flashing: Int?          // index of the condition on show
    @State private var timer: Timer?

    var body: some View {
        let mine = cmp.mine[eventID] ?? []
        HStack(spacing: 6) {
            if let i = flashing, i < cmp.conds.count {
                let c = cmp.conds[i]
                Text("\(i + 1)/\(cmp.conds.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button { cmp.toggle(c, for: eventID) } label: {
                    Text(c).font(.title3.monospaced().bold()).padding(.horizontal, 16).padding(.vertical, 6)
                        .background(mine.contains(c) ? Color.green.opacity(0.4) : Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.space, modifiers: [])
                Text("in the chart? tap (or Space)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Stop") { stop() }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(cmp.conds, id: \.self) { c in
                            let on = mine.contains(c)
                            Button { cmp.toggle(c, for: eventID) } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: on ? "checkmark.square.fill" : "square")
                                    Text(c).font(.caption.monospaced())
                                }
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(on ? Color.green.opacity(0.3) : Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Button { start() } label: { Label("Flash", systemImage: "play.fill") }.disabled(cmp.conds.isEmpty)
                    .help("Show the conditions one by one for \(String(format: "%.1f", secs)) s each — tap the ones you see in this chart")
                Stepper(String(format: "%.1f s each", secs), value: $secs, in: 0.5...10, step: 0.5).fixedSize()
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 4).padding(.vertical, 3)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        .onDisappear { stop() }
    }

    private func start() {
        flashing = 0
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: secs, repeats: true) { _ in
            Task { @MainActor in
                if let i = flashing, i + 1 < cmp.conds.count { flashing = i + 1 } else { stop() }
            }
        }
    }
    private func stop() { timer?.invalidate(); timer = nil; flashing = nil }
}
