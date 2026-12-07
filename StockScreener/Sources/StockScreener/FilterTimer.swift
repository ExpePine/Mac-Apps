import SwiftUI
import AppKit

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
    let horizon: Int, leadLookback: Int
    // worked out once by Formula counts — reused here (building LeadMath scans every stock's prices)
    let success: [String: FSuccess]
    let lead: [String: LeadMath.Result]
    let lm: LeadMath?
    @AppStorage("ftimer.filter") private var filterKey = ""
    @AppStorage("ftimer.timer") private var timerKey = ""
    @AppStorage("ftimer.within") private var within = 30
    @State private var rows: [(String, FSuccess, LeadMath.Result)] = []
    @State private var newTimer = false
    @State private var entries: [String: [String]?] = [:]
    @State private var showList = false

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
                    .popover(isPresented: $newTimer) { FormulaEditor(start: nil) { c.run(vm, lastDays: max(1, UserDefaults.standard.object(forKey: "fdays.last") as? Int ?? 60)) }.environmentObject(vm) }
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
                            Group {
                                if r.0 == "Filter → Timer" {
                                    Button("Filter → Timer ▸") { showList = true }.buttonStyle(.link).bold()
                                        .help("The stocks and the days they entered")
                                } else { Text(r.0) }
                            }
                            .frame(width: 120, alignment: .leading)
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
        .task(id: "\(filterKey)|\(timerKey)|\(within)|\(c.days.count)|\(c.running)|\(horizon)|\(lm != nil)|\(success.count)") { await evaluate() }
        .sheet(isPresented: $showList) { FilterTimerList(entries: entries, horizon: horizon).environmentObject(vm) }
    }

    private func picker(_ fs: [FFormula], _ sel: Binding<String>) -> some View {
        Picker("", selection: sel) {
            Text("choose…").tag("")
            ForEach(fs) { Text($0.titled).lineLimit(1).tag($0.key) }
        }
        .labelsHidden().frame(maxWidth: 260)
    }

    private func evaluate() async {
        guard !c.running, let lm, let f = c.counts[filterKey], let t = c.counts[timerKey] else { rows = []; return }
        await Task.yield()
        let e = FilterTimer.entries(filter: f, timer: t, days: c.days, within: max(1, within))
        entries = e
        let ft = ("Filter → Timer", FSuccessMath.compute(e, horizon: max(1, horizon), vm: vm), lm.stats(e, lookback: max(0, leadLookback)))
        rows = [ft,
                ("Filter alone", success[filterKey] ?? FSuccess(), lead[filterKey] ?? LeadMath.Result()),
                ("Timer alone", success[timerKey] ?? FSuccess(), lead[timerKey] ?? LeadMath.Result())]
    }
}


/// Every Filter → Timer entry: stock, day it entered, change since (after `horizon` days, or to the latest close).
struct FilterTimerList: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    let entries: [String: [String]?]
    let horizon: Int

    private var rows: [(day: String, sym: String, chg: Double?)] {
        var out: [(String, String, Double?)] = []
        for (d, v) in entries { for s in v ?? [] { out.append((d, s, change(s, d))) } }
        return out.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
    }

    private func change(_ sym: String, _ day: String) -> Double? {
        guard let p = vm.priceBook.series(for: sym), let i = FSuccessMath.index(p.days, day), p.closes[i] > 0 else { return nil }
        return p.closes[min(p.closes.count - 1, i + horizon)] / p.closes[i] - 1
    }

    var body: some View {
        let rs = rows
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Filter → Timer entries · \(rs.count)").font(.headline)
                Spacer()
                Button("Copy") {
                    let t = rs.map { "\($0.day)\t\($0.sym)\t\($0.chg.map { String(format: "%.1f", $0 * 100) } ?? "")" }.joined(separator: "\n")
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString("Day\tStock\tChange %\n" + t, forType: .string)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("Change = after \(horizon) trading days, or to the latest close for recent entries · click a stock for its chart")
                .font(.caption).foregroundStyle(.secondary)
            List(Array(rs.enumerated()), id: \.offset) { _, r in
                HStack {
                    Text(r.day).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                    Button(r.sym) { vm.openChart(r.sym, queue: rs.map(\.sym), openWindow: openWindow) }.buttonStyle(.link)
                    Spacer()
                    Text(FSuccessMath.pct(r.chg)).font(.callout.monospacedDigit()).foregroundStyle(FSuccessMath.color(r.chg))
                }
            }
        }
        .padding(14)
        .frame(width: 460, height: 520)
    }
}
