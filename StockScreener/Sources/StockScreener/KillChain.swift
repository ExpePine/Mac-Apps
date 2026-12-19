import SwiftUI

/// Kill chain — a hindsight chain of entries and exits through a year, each hop a ≥ gain% move. Two ways to hop:
///  • Monthly: buy at the previous month's last close, sell at this month's last close (12 hops a year).
///  • Jump at +gain%: sell the day the stock first closes gain% up, and buy the next stock from that close.
/// You pick each hop from the candidates; filters: market cap then (issued shares × close), average traded value,
/// and your own formula (on today's sheet). Picked after the fact — the best possible run, not a tradable plan.
struct KillChainView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var dc = DeliveryCenter.shared
    @ObservedObject private var uni = UniverseStore.shared

    @AppStorage("kc.year") private var year = Calendar.current.component(.year, from: Date()) - 1
    @AppStorage("kc.jump") private var jump = false
    @AppStorage("kc.gain") private var gain = 30.0
    @AppStorage("kc.maxDays") private var maxDays = 66
    @AppStorage("kc.capMin") private var capMin = 0.0
    @AppStorage("kc.capMax") private var capMax = 0.0
    @AppStorage("kc.tvMin") private var tvMin = 0.0
    @AppStorage("kc.formula") private var formula = ""
    @State private var hops: [Hop] = []
    @State private var allowed: Set<String>?
    @State private var formulaNote = ""

    struct Hop: Identifiable { let sym: String; let buyDay: String; let sellDay: String; let ret: Double; var id: String { sym + buyDay } }
    struct Cand: Identifiable { let sym: String; let sellDay: String; let ret: Double; let days: Int; let cap: Double?; let tv: Double; var id: String { sym } }

    private var days: [String] { dc.book.days }
    private var years: [Int] { Array(Set(days.compactMap { Int($0.prefix(4)) })).sorted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Hindsight: stocks are picked after the fact — this is the best possible run, not something you could have traded.")
                .font(.caption).foregroundStyle(.orange)
            HStack(spacing: 8) {
                Picker("Year", selection: $year) { ForEach(years, id: \.self) { Text(String($0)).tag($0) } }.fixedSize()
                Picker("", selection: $jump) { Text("One hop per month").tag(false); Text("Exit at +gain%, jump on").tag(true) }
                    .pickerStyle(.segmented).fixedSize()
                Text("gain ≥"); TextField("", value: $gain, format: .number).frame(width: 40); Text("%")
                if jump { Text("within"); TextField("", value: $maxDays, format: .number).frame(width: 40); Text("days") }
            }
            HStack(spacing: 8) {
                Text("Market cap ₹ Cr ≥"); TextField("0", value: $capMin, format: .number).frame(width: 70)
                Text("≤"); TextField("0 = any", value: $capMax, format: .number).frame(width: 70)
                Text("· avg traded value ≥ ₹"); TextField("0", value: $tvMin, format: .number).frame(width: 50); Text("Cr/day")
            }
            HStack {
                Text("Only stocks where")
                FormulaField(columns: vm.table.headers, placeholder: "optional, e.g. ROE > 15 + DEBT_EQ < 1", text: $formula, onSubmit: applyFormula)
                Button("Apply", action: applyFormula)
                Text(formulaNote).font(.caption).foregroundStyle(formulaNote.hasPrefix("⚠") ? .red : .secondary)
            }
            .font(.caption)
            Divider()
            chainView
            Divider()
            candidatesView
        }
        .padding(12)
        .font(.callout)
        .onChange(of: year) { _ in hops = [] }
        .onChange(of: jump) { _ in hops = [] }
        .onAppear { if !formula.isEmpty { applyFormula() } }
        .task(id: capMin + capMax) { if capMin > 0 || capMax > 0 { await uni.ensure(.all, needMcap: true) } }
    }

    // MARK: chain

    private var chainView: some View {
        let total = hops.reduce(1.0) { $0 * (1 + $1.ret) } - 1
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Chain · \(hops.count) hops · ₹1 → ₹\(String(format: "%.2f", 1 + total)) (\(String(format: "%+.0f%%", total * 100)))").font(.headline)
                Spacer()
                Button("Undo last") { _ = hops.popLast() }.disabled(hops.isEmpty)
                Button("Clear") { hops = [] }.disabled(hops.isEmpty)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(hops) { h in
                        VStack(spacing: 1) {
                            Text(h.sym).font(.caption.bold())
                            Text(String(format: "%+.0f%%", h.ret * 100)).font(.caption2).foregroundStyle(.green)
                            Text("\(String(h.buyDay.suffix(5))) → \(String(h.sellDay.suffix(5)))").font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(5).background(Color.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                        .onTapGesture(count: 2) { vm.openChart(h.sym, goTo: h.buyDay, openWindow: openWindow) }
                    }
                }
            }
        }
    }

    // MARK: candidates for the next hop

    private var nextStart: (buy: Int, end: Int)? {
        let yi = days.indices.filter { $0 > 0 && days[$0].hasPrefix(String(year)) }
        guard let first = yi.first, let last = yi.last else { return nil }
        if jump {
            let b = hops.last.flatMap { h in days.firstIndex(of: h.sellDay) } ?? (first - 1)
            return b < last ? (b, min(last, b + max(1, maxDays))) : nil
        }
        // month hop k: buy at the last close before month k, sell at month k's last close
        let months = Array(Set(yi.map { String(days[$0].prefix(7)) })).sorted()
        guard hops.count < months.count else { return nil }
        let m = months[hops.count]
        guard let s = days.firstIndex(where: { $0.hasPrefix(m) }), let e = days.lastIndex(where: { $0.hasPrefix(m) }) else { return nil }
        return (s - 1, e)
    }

    struct Dropped { var made = 0, tv = 0, cap = 0, noCap = 0, formula = 0 }

    private var candidates: (list: [Cand], drop: Dropped) {
        var drop = Dropped()
        guard let ns = nextStart else { return ([], drop) }
        let b = ns.buy, end = ns.end
        let buyDay = days[b], g = gain / 100
        var out: [Cand] = []
        for (sym, s) in dc.book.series {
            guard let i = s.days.firstIndex(of: buyDay), s.close[i] > 0 else { continue }
            let c0 = s.close[i]
            var hit: Int?
            let endDay = days[end]
            var j = i + 1
            if jump {
                while j < s.days.count && s.days[j] <= endDay { if s.close[j] / c0 - 1 >= g { hit = j; break }; j += 1 }
            } else if let e = s.days.lastIndex(where: { $0 <= endDay }), e > i, s.close[e] / c0 - 1 >= g, s.days[e].prefix(7) == endDay.prefix(7) {
                hit = e
            }
            guard let h = hit else { continue }
            drop.made += 1
            if let a = allowed, !a.contains(sym) { drop.formula += 1; continue }
            // avg traded value (₹ Cr/day) over the 22 days up to the buy day
            let lo = max(0, i - 21)
            var tv = 0.0
            for k in lo...i where s.per[k] > 0 { tv += s.qty[k] * 100 / s.per[k] * s.close[k] }
            tv = tv / Double(i - lo + 1) / 1e7
            if tvMin > 0 && tv < tvMin { drop.tv += 1; continue }
            let cap = uni.shares[sym].map { $0 * c0 / 1e7 }
            if capMin > 0 || capMax > 0 {
                guard let cp = cap else { drop.noCap += 1; continue }
                if (capMin > 0 && cp < capMin) || (capMax > 0 && cp > capMax) { drop.cap += 1; continue }
            }
            out.append(Cand(sym: sym, sellDay: s.days[h], ret: s.close[h] / c0 - 1, days: h - i, cap: cap, tv: tv))
        }
        let sorted = jump ? out.sorted { $0.days != $1.days ? $0.days < $1.days : $0.ret > $1.ret } : out.sorted { $0.ret > $1.ret }
        return (sorted, drop)
    }

    private var candidatesView: some View {
        let cd = candidates
        let cs = cd.list, dr = cd.drop
        return VStack(alignment: .leading, spacing: 4) {
            if capMax > 0 && capMin > capMax {
                Text("⚠ Market cap ≤ \(Int(capMax)) is below ≥ \(Int(capMin)) — no stock can be in that range (leave ≤ at 0 for any)").font(.caption).foregroundStyle(.red)
            }
            if dr.made > cs.count {
                Text("\(dr.made) made the gain · left out: \(dr.formula) by your formula, \(dr.tv) by traded value, \(dr.cap) by market cap, \(dr.noCap) market cap not known" + (uni.busy ? " (loading shares…)" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let b = nextStart?.buy {
                Text("Next hop · buy at the close of \(days[b]) · \(cs.count) stocks made ≥ \(Int(gain))%" + (jump ? " within \(maxDays) days" : " in \(String(days[min(days.count - 1, b + 1)].prefix(7)))") + " — pick one")
                    .font(.caption.bold())
            } else {
                Text(hops.isEmpty ? "No NSE data for \(String(year))" : "Year done — the chain ends here").font(.caption.bold())
            }
            Table(cs) {
                TableColumn("Stock") { c in Text(c.sym).bold() }.width(110)
                TableColumn("Gain") { c in Text(String(format: "%+.0f%%", c.ret * 100)).foregroundStyle(.green) }.width(60)
                TableColumn("Sell") { c in Text(c.sellDay) }.width(90)
                TableColumn("Days") { c in Text("\(c.days)") }.width(45)
                TableColumn("Mkt cap ₹ Cr") { c in Text(c.cap.map { Int($0).formatted() } ?? "—") }.width(90)
                TableColumn("Traded ₹ Cr/day") { c in Text(String(format: "%.1f", c.tv)) }.width(95)
                TableColumn("") { c in Button("Take") { take(c) } }.width(50)
            }
            Text("Market cap = today's issued shares × the close on the buy day (—: shares not known, so left out when a cap filter is on). Your formula uses today's sheet values.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func take(_ c: Cand) {
        guard let b = nextStart?.buy else { return }
        hops.append(Hop(sym: c.sym, buyDay: days[b], sellDay: c.sellDay, ret: c.ret))
    }

    private func applyFormula() {
        let f = formula.trimmingCharacters(in: .whitespaces)
        guard !f.isEmpty else { allowed = nil; formulaNote = ""; return }
        guard let label = vm.labelIndex else { return }
        do {
            let text = (try? QuickF.formula(f, headers: vm.table.headers)) ?? f
            let p = try Formula.compile(text, table: vm.table).predicate
            allowed = Set(vm.table.rows.filter(p).map { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() })
            formulaNote = "\(allowed?.count ?? 0) stocks pass (today's values)"
        } catch { allowed = nil; formulaNote = "⚠ \(error)" }
    }
}
