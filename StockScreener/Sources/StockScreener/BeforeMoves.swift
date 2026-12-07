import SwiftUI
import AppKit

/// The reverse of Formula counts: for every big move (≥ gain% within N days), which of your formulas were true
/// on its start day or up to `before` trading days earlier — and how often each, and each combination, shows up.
struct BeforeMovesView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var c = FormulaDaysCenter.shared
    let lm: LeadMath
    @AppStorage("before.days") private var before = 5

    static func tag(_ f: FFormula) -> String { f.num > 0 ? f.label : f.titled }

    private struct Hit { let sym: String; let day: String; let nums: [String] }

    private var data: (hits: [Hit], per: [(FFormula, Int, Double)], combos: [(String, Int)]) {
        let fs = c.formulas(vm)
        let idx = Dictionary(uniqueKeysWithValues: c.days.enumerated().map { ($1, $0) })
        // which stocks each formula had on each day
        let sets: [String: [String: Set<String>]] = Dictionary(uniqueKeysWithValues: fs.map { f in
            (f.key, (c.counts[f.key] ?? [:]).compactMapValues { $0.map(Set.init) })
        })
        var hits: [Hit] = []
        for m in lm.moves {
            guard let k = idx[m.day] else { continue }
            let window = c.days[max(0, k - before)...k]
            let on = fs.filter { f in window.contains { sets[f.key]?[$0]?.contains(m.sym) == true } }
            hits.append(Hit(sym: m.sym, day: m.day, nums: on.map(Self.tag)))
        }
        let n = Double(max(1, hits.count))
        // base: share of all stock-days the formula is true
        let stocks = Double(max(1, vm.table.rows.count)), days = Double(max(1, c.days.count))
        let per: [(FFormula, Int, Double)] = fs.map { f in
            let cnt = hits.filter { h in h.nums.contains(Self.tag(f)) }.count
            let trueDays = (c.counts[f.key] ?? [:]).values.reduce(0) { $0 + (($1 ?? []).count) }
            let base = Double(trueDays) / (stocks * days)
            return (f, cnt, base > 0 ? (Double(cnt) / n) / base : 0)
        }.sorted { $0.1 > $1.1 }
        var combo: [String: Int] = [:]
        for h in hits { combo[h.nums.isEmpty ? "none" : h.nums.joined(separator: " + "), default: 0] += 1 }
        return (hits, per, combo.sorted { $0.value > $1.value }.map { ($0.key, $0.value) })
    }

    var body: some View {
        let d = data
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Before the moves · \(d.hits.count) big moves").font(.title3.bold())
                Spacer()
                Text("true on the start day or up to"); Stepper("\(before) days before", value: $before, in: 0...60)
                Button("Copy") { copy(d) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("A big move = the Lead-time setting (e.g. ≥30% within 22 days). “× usual” = how much more often the formula was true before a move than on an ordinary stock-day.")
                .font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading) {
                    Text("Each condition").bold()
                    List(d.per, id: \.0.key) { r in
                        HStack {
                            Text(r.0.titled).font(.caption.monospaced()).lineLimit(1)
                            Spacer()
                            Text("\(r.1) · \(d.hits.isEmpty ? 0 : r.1 * 100 / d.hits.count)%").monospacedDigit()
                            Text(String(format: "%.1f× usual", r.2)).monospacedDigit()
                                .foregroundStyle(r.2 >= 1.5 ? Color.green : (r.2 < 1 ? Color.red : Color.primary))
                        }
                    }
                }
                VStack(alignment: .leading) {
                    Text("Combinations true together").bold()
                    List(d.combos, id: \.0) { r in
                        HStack { Text(r.0).font(.caption.monospaced()); Spacer(); Text("\(r.1)").monospacedDigit() }
                    }
                }
                .frame(width: 300)
            }
            Text("Moves").bold()
            List(Array(d.hits.enumerated()), id: \.offset) { _, h in
                HStack {
                    Text(h.day).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                    Text(h.sym).frame(width: 120, alignment: .leading)
                    Text(h.nums.isEmpty ? "—" : h.nums.joined(separator: " ")).font(.caption.monospaced())
                }
            }
        }
        .padding(14)
        .frame(minWidth: 900, minHeight: 640)
    }

    private func copy(_ d: (hits: [Hit], per: [(FFormula, Int, Double)], combos: [(String, Int)])) {
        var out = ["Condition\tMoves\t% of moves\t× usual"]
        for r in d.per { out.append("\(r.0.titled)\t\(r.1)\t\(d.hits.isEmpty ? 0 : r.1 * 100 / d.hits.count)\t\(String(format: "%.2f", r.2))") }
        out += ["", "Combination\tMoves"] + d.combos.map { "\($0.0)\t\($0.1)" }
        out += ["", "Day\tStock\tTrue before"] + d.hits.map { "\($0.day)\t\($0.sym)\t\($0.nums.joined(separator: " "))" }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(out.joined(separator: "\n"), forType: .string)
    }
}
