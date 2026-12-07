import SwiftUI

/// Filter → Timer: a stock enters on the first day the Timer formula is true within N trading days after the
/// Filter formula was true (one entry per Filter signal). Scored with the same columns as Formula counts.
enum FilterTimer {
    static func entries(filter: [String: [String]?], timer: [String: [String]?], days: [String], within: Int) -> [String: [String]?] {
        var armed: [String: Int] = [:]                    // stock → last day index it may enter
        var rest: [String: Int] = [:]                     // after an entry: no new one for `within` days
        var out: [String: [String]?] = [:]
        for (k, d) in days.enumerated() {
            for s in (filter[d] ?? nil) ?? [] where (rest[s] ?? -1) < k { armed[s] = k + within }
            guard let ts = timer[d] ?? nil else { out[d] = .some(nil); continue }
            var hit: [String] = []
            for s in ts where (armed[s] ?? -1) >= k { hit.append(s); armed[s] = nil; rest[s] = k + within }
            out[d] = .some(hit)
        }
        return out
    }
}

struct FilterTimerPanel: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @ObservedObject private var c = FormulaDaysCenter.shared
    let horizon: Int, leadGain: Double, leadWithin: Int, leadLookback: Int
    @AppStorage("ftimer.filter") private var filterKey = ""
    @AppStorage("ftimer.timer") private var timerKey = ""
    @AppStorage("ftimer.within") private var within = 30
    @State private var rows: [(String, FSuccess, LeadMath.Result)] = []
    @State private var newTimer = false

    var body: some View {
        let fs = c.formulas(vm)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Filter").bold()
                picker(fs, $filterKey)
                Text("→ Timer").bold()
                picker(fs, $timerKey)
                Button { newTimer = true } label: { Image(systemName: "plus") }
                    .help("Write a new formula to use as the Timer")
                    .popover(isPresented: $newTimer) { FormulaEditor(start: nil) { c.run(vm, lastDays: max(1, UserDefaults.standard.integer(forKey: "fdays.last"))) }.environmentObject(vm) }
                Text("within")
                TextField("", value: $within, format: .number).frame(width: 40).textFieldStyle(.roundedBorder)
                Stepper("", value: $within, in: 1...250).labelsHidden()
                Text("days")
            }
            .font(.callout)
            if !rows.isEmpty {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 3) {
                    GridRow { ForEach(["", "Signals", "Avg", "Median", "Up", "Best", "Worst", "Lead d", "Caught", "Lift"], id: \.self) { Text($0).foregroundStyle(.secondary) } }
                    ForEach(rows, id: \.0) { r in
                        GridRow {
                            Text(r.0).bold(r.0 == "Filter → Timer").frame(width: 110, alignment: .leading)
                            Text("\(r.1.signals)")
                            Text(FSuccessMath.pct(r.1.avg)).foregroundStyle(FSuccessMath.color(r.1.avg))
                            Text(FSuccessMath.pct(r.1.median)).foregroundStyle(FSuccessMath.color(r.1.median))
                            Text(r.1.win.map { String(format: "%.0f%%", $0 * 100) } ?? "—")
                            Text(FSuccessMath.pct(r.1.best)).foregroundStyle(.green)
                            Text(FSuccessMath.pct(r.1.worst)).foregroundStyle(.red)
                            Text(r.2.median.map { String(format: "%.0f", $0) } ?? "—")
                            Text(r.2.events > 0 ? String(format: "%.0f%%", Double(r.2.caught) / Double(r.2.events) * 100) : "—")
                            Text(r.2.lift.map { String(format: "%.1f×", $0) } ?? "—")
                                .foregroundStyle((r.2.lift ?? 1) >= 1.5 ? Color.green : ((r.2.lift ?? 1) < 1 ? Color.red : Color.primary))
                        }
                    }
                }
                .font(.caption.monospacedDigit())
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
        .task(id: "\(filterKey)|\(timerKey)|\(within)|\(c.days.count)|\(c.running)|\(horizon)") { evaluate() }
    }

    private func picker(_ fs: [FFormula], _ sel: Binding<String>) -> some View {
        Picker("", selection: sel) {
            Text("choose…").tag("")
            ForEach(fs) { Text($0.titled).lineLimit(1).tag($0.key) }
        }
        .labelsHidden().frame(maxWidth: 260)
    }

    private func evaluate() {
        guard !c.running, let f = c.counts[filterKey], let t = c.counts[timerKey] else { rows = []; return }
        let e = FilterTimer.entries(filter: f, timer: t, days: c.days, within: max(1, within))
        let lm = LeadMath(vm: vm, days: c.days, gain: leadGain, within: max(1, leadWithin))
        func row(_ name: String, _ p: [String: [String]?]) -> (String, FSuccess, LeadMath.Result) {
            (name, FSuccessMath.compute(p, horizon: max(1, horizon), vm: vm), lm.stats(p, lookback: max(0, leadLookback)))
        }
        rows = [row("Filter → Timer", e), row("Filter alone", f), row("Timer alone", t)]
    }
}
