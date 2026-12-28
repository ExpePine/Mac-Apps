import SwiftUI

/// ↺ Rewind: one stock's values on its past days — close, day %, and your Filter columns as they were that day
/// (the saved sheet for sheet columns; delivery and T3 columns worked out as of the day).
struct RewindView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    let symbol: String
    @AppStorage("rewind.days") private var n = 7
    @State private var rows: [(day: String, close: String, chg: Double?, cells: [String], saved: Bool)] = []
    @State private var cols: [String] = []
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("↺ \(symbol)").font(.title3.bold())
                Picker("", selection: $n) { ForEach([7, 15, 22, 44, 66], id: \.self) { Text("last \($0) days").tag($0) } }.fixedSize()
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Chart") { vm.openChart(symbol, queue: [symbol], goTo: rows.last?.day, context: .gainers, openWindow: openWindow) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                    GridRow {
                        Text("Day").gridColumnAlignment(.leading); Text("Close"); Text("Day %")
                        ForEach(cols, id: \.self) { Text($0) }
                    }
                    .font(.caption.bold()).foregroundStyle(.secondary)
                    Divider()
                    ForEach(rows, id: \.day) { r in
                        GridRow {
                            Text(r.day + (r.saved ? "" : " ·")).monospacedDigit().gridColumnAlignment(.leading)
                                .help(r.saved ? "Sheet saved that day" : "No saved sheet that day: sheet columns are blank, delivery / T3 columns are exact")
                            Text(r.close).monospacedDigit()
                            Text(r.chg.map { String(format: "%+.2f%%", $0) } ?? "—").monospacedDigit()
                                .foregroundStyle((r.chg ?? 0) > 0 ? .green : (r.chg ?? 0) < 0 ? .red : .secondary)
                            ForEach(Array(r.cells.enumerated()), id: \.offset) { Text($0.element).monospacedDigit() }
                        }
                        .font(.caption)
                    }
                }
                .padding(4)
            }
            Text("Columns = your Filter columns. “·” after a date: no saved sheet that day, so only delivery / T3 columns have values.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(minWidth: 720, minHeight: 420)
        .task(id: n) { await build() }
    }

    private func build() async {
        guard let label = vm.labelIndex else { return }
        busy = true; defer { busy = false }
        let sym = symbol.uppercased()
        let current = vm.table
        let stored = Set(HistoryStore.days())
        let days = Array(Array(stored.union(DeliveryCenter.shared.book.days)).sorted().suffix(n).reversed())
        let want = vm.settings.filterColumns.filter { current.index(of: $0) != nil && $0 != current.headers[label] }
        cols = want
        let del = Set(want.filter { ScreenerViewModel.isDeliveryColumn($0) })
        let px = Set(want.filter { ScreenerViewModel.priceT3Names.contains($0) })
        func one(_ t: SheetTable) -> SheetTable {
            SheetTable(headers: t.headers, rows: t.rows.filter { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() == sym },
                       originalHeaders: t.originalHeaders)
        }
        let price = vm.priceBook.series(for: sym)
        var out: [(day: String, close: String, chg: Double?, cells: [String], saved: Bool)] = []
        let latest = days.first
        for d in days {
            var t: SheetTable
            let saved = stored.contains(d) || d == latest
            if d == latest { t = one(current) }
            else if stored.contains(d), let h = await Task.detached(priority: .userInitiated, operation: { HistoryStore.load(d).flatMap { ScreenerViewModel.align($0, to: current) } }).value {
                t = one(h)
            } else {
                t = one(current)                                   // only the delivery / T3 columns are kept from this
                t = SheetTable(headers: t.headers, rows: t.rows.map { r in
                    SheetRow(id: r.id, cells: r.cells.enumerated().map { $0.offset == label ? $0.element : "" },
                             numbers: r.numbers.enumerated().map { $0.offset == label ? $0.element : nil })
                }, originalHeaders: t.originalHeaders)
            }
            if !del.isEmpty { t = vm.withDeliveryValues(t, asOf: d, only: del) }
            if !px.isEmpty { t = vm.withPriceT3Values(t, asOf: d, only: px) }
            let row = t.rows.first
            let cells = want.map { c in t.index(of: c).flatMap { i in row?.text(i) } ?? "" }
            var close = "—", chg: Double?
            if let p = price, let i = p.index(onOrBefore: d), p.days[i] == d {
                close = String(format: "%.2f", p.closes[i])
                if i > 0, p.closes[i - 1] > 0 { chg = (p.closes[i] / p.closes[i - 1] - 1) * 100 }
            }
            out.append((d, close, chg, cells, saved))
            rows = out
            await Task.yield()
        }
    }
}
