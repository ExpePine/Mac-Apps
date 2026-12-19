import SwiftUI
import Charts

/// Formula counts → Check all: every formula's signals pooled by date — on which dates signals generally worked
/// (up ≥ X % after N trading days) and on which it was hardest.
struct FCheckAllView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.dismiss) private var dismiss
    let counts: [String: [String: [String]?]]     // formula key → day → stocks
    let keys: [String]                            // formulas shown
    @AppStorage("fdays.splitDays") private var n = 10
    @AppStorage("fdays.splitPct") private var pct = 5.0
    @AppStorage("fcheck.min") private var minSignals = 5

    struct DayRow: Identifiable {
        let day: String
        var signals = 0, good = 0, bad = 0, formulas = 0
        var sumRet = 0.0
        var id: String { day }
        var judged: Int { good + bad }
        var rate: Double? { judged > 0 ? Double(good) / Double(judged) : nil }
        var avg: Double? { judged > 0 ? sumRet / Double(judged) : nil }
    }

    private var rows: [DayRow] {
        var by: [String: DayRow] = [:]
        var cache: [String: ([String], [Double])] = [:]
        func series(_ s: String) -> ([String], [Double])? {
            if let c = cache[s] { return c }
            let v: ([String], [Double])? = vm.priceBook.series(for: s).flatMap { $0.days.isEmpty ? nil : ($0.days, $0.closes) }
                ?? DeliveryCenter.shared.book.series[s].flatMap { $0.days.isEmpty ? nil : ($0.days, $0.close) }
            if let v { cache[s] = v }
            return v
        }
        for k in keys {
            for (day, v) in counts[k] ?? [:] {
                guard let syms = v, !syms.isEmpty else { continue }
                var r = by[day] ?? DayRow(day: day)
                r.formulas += 1
                for s in syms {
                    r.signals += 1
                    guard let (ds, cl) = series(s), let i = FSuccessMath.index(ds, day), cl[i] > 0, i + n < cl.count else { continue }
                    let ret = cl[i + n] / cl[i] - 1
                    r.sumRet += ret
                    if ret >= pct / 100 { r.good += 1 } else { r.bad += 1 }
                }
                by[day] = r
            }
        }
        return by.values.sorted { $0.day < $1.day }
    }

    /// Higher worked-share first; more judged signals break ties.
    static func better(_ a: DayRow, _ b: DayRow) -> Bool {
        let ra = a.rate ?? 0, rb = b.rate ?? 0
        return ra != rb ? ra > rb : a.judged > b.judged
    }

    var body: some View {
        let all = rows
        let judged = all.filter { $0.judged >= max(1, minSignals) }
        let good = all.reduce(0) { $0 + $1.good }, tot = all.reduce(0) { $0 + $1.judged }
        let byRate = judged.sorted(by: Self.better)
        let best = byRate.prefix(12)
        let worst = byRate.reversed().prefix(12)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Check all · \(keys.count) formulas pooled by date").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 6) {
                Text("Worked = up ≥"); TextField("", value: $pct, format: .number).frame(width: 40); Text("% after")
                Stepper("\(n) trading days", value: $n, in: 1...120).fixedSize()
                Text("· dates with ≥"); TextField("", value: $minSignals, format: .number).frame(width: 34); Text("judged signals")
            }
            .font(.caption)
            Text(tot > 0 ? "Overall \(Int((Double(good) / Double(tot) * 100).rounded()))% of \(tot) signals worked · \(judged.count) dates judged · newest \(n) days still pending"
                         : "No judged signals yet — count some days first, or shorten N")
                .font(.caption).foregroundStyle(.secondary)
            Chart(judged) { r in
                BarMark(x: .value("Day", r.day), y: .value("Worked %", (r.rate ?? 0) * 100))
                    .foregroundStyle((r.rate ?? 0) >= Double(good) / Double(max(1, tot)) ? Color.green.opacity(0.75) : Color.red.opacity(0.75))
            }
            .chartXAxis(.hidden)
            .chartYScale(domain: 0...100)
            .frame(height: 140)
            HStack(alignment: .top, spacing: 16) {
                list("Dates formulas worked best", Array(best))
                list("Hardest dates", Array(worst))
            }
            Text("Each formula's stocks on a date count as signals (a stock in 3 formulas counts 3×). Green bars beat the overall rate, red ones fell short.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(minWidth: 760, minHeight: 560)
    }

    private func list(_ title: String, _ rs: [DayRow]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.bold())
            HStack { Text("Date").frame(width: 82, alignment: .leading); Text("Worked").frame(width: 70, alignment: .trailing)
                     Text("Avg").frame(width: 60, alignment: .trailing); Text("Formulas").frame(width: 60, alignment: .trailing) }
                .font(.caption2).foregroundStyle(.secondary)
            ForEach(rs) { r in
                HStack {
                    Text(r.day).frame(width: 82, alignment: .leading)
                    Text("\(r.good)/\(r.judged) · \(Int(((r.rate ?? 0) * 100).rounded()))%").frame(width: 70, alignment: .trailing)
                        .foregroundStyle((r.rate ?? 0) >= 0.5 ? .green : .red)
                    Text(r.avg.map { String(format: "%+.1f%%", $0 * 100) } ?? "—").frame(width: 60, alignment: .trailing)
                    Text("\(r.formulas)").frame(width: 60, alignment: .trailing)
                }
                .font(.caption.monospacedDigit())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
