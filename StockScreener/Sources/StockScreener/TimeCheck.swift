import SwiftUI
import AppKit

/// TC — Time check: which stocks met a condition on a past day.
/// `LINE_STEPS = 10 [1]` = 1 trading day ago · `LINE_STEPS = 10 [2.12.2026]` = on 2 Dec 2026 ·
/// `LINE_STEPS = 10 + HI_STEPS = 1 [2.12.2026]` = both (a "+" between conditions means and).
struct TimeCheckView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("tc.query") private var query = "LINE_STEPS = 10 [1]"
    @State private var rows: [(String, [String])] = []
    @State private var cols: [String] = []
    @State private var status = ""
    @State private var running = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                FormulaField(columns: vm.table.headers, placeholder: "LINE_STEPS = 10 + HI_STEPS = 1 [2.12.2026]", text: $query, onSubmit: run)
                Button(running ? "Checking…" : "Check", action: run).keyboardShortcut(.defaultAction).disabled(running)
            }
            Text("[1] = 1 trading day ago · [0] or nothing = latest day · [2.12.2026] = that date (day.month.year) · “+” between conditions = and · A crosses above / below B = crossed since the trading day before")
                .font(.caption2).foregroundStyle(.secondary)
            HStack {
                Text(status).font(.caption).foregroundStyle(status.hasPrefix("⚠") ? .red : .secondary)
                Spacer()
                Button("Copy symbols") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(rows.map(\.0).joined(separator: "\n"), forType: .string)
                }.disabled(rows.isEmpty)
            }
            List(rows, id: \.0) { r in
                HStack {
                    Text(r.0).font(.body.monospaced().bold()).frame(width: 130, alignment: .leading)
                    ForEach(Array(zip(cols, r.1)), id: \.0) { c, v in
                        Text("\(c) \(v)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { vm.openChart(r.0, queue: rows.map(\.0), openWindow: openWindow) }
            }
        }
        .padding(12)
    }

    /// "COND [when]" → (formula, day). "+" joins conditions as "and" when every piece is a comparison.
    private func parse(_ q: String, days: [String]) -> (String, String)? {
        var f = q.trimmingCharacters(in: .whitespaces), day = days.last ?? ""
        if let open = f.lastIndex(of: "["), f.hasSuffix("]") {
            let w = f[f.index(after: open)..<f.index(before: f.endIndex)].trimmingCharacters(in: .whitespaces)
            f = String(f[..<open]).trimmingCharacters(in: .whitespaces)
            if let n = Int(w) {
                guard n >= 0, n < days.count else { return nil }
                day = days[days.count - 1 - n]
            } else {
                let p = w.split(whereSeparator: { "./-".contains($0) }).compactMap { Int($0) }
                guard p.count == 3 else { return nil }
                let key = String(format: "%04d-%02d-%02d", p[2] < 100 ? p[2] + 2000 : p[2], p[1], p[0])
                guard let d = days.last(where: { $0 <= key }) else { return nil }
                day = d
            }
        }
        let pieces = f.components(separatedBy: "+")
        if pieces.count > 1, pieces.allSatisfy({ $0.contains("=") || $0.contains("<") || $0.contains(">") || $0.lowercased().contains("crosses") }) {
            f = pieces.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " and ")
        }
        // LINE_STEP → LINE_STEPS when only the plural is a column
        let heads = Set(vm.table.headers.map { $0.uppercased() })
        for w in Set(f.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }).map(String.init))
        where !heads.contains(w.uppercased()) && heads.contains(w.uppercased() + "S") {
            f = f.replacingOccurrences(of: "\\b\(w)\\b", with: w + "S", options: .regularExpression)
        }
        return (f, day)
    }

    private func run() {
        guard let label = vm.labelIndex else { status = "⚠ No symbol column in the sheet"; return }
        let stored = Set(HistoryStore.days())
        let days = Array(stored.union(DeliveryCenter.shared.book.days)).sorted()
        guard let parsed = parse(query, days: days) else { status = "⚠ Can't read the day in [ ] — use [1] or [2.12.2026]"; return }
        let (formula, day) = parsed
        // "A crosses above B" pieces (joined with and): A > B today vs the trading day before
        let pieces = formula.replacingOccurrences(of: "(?i)\\s+and\\s+", with: " and ", options: .regularExpression).components(separatedBy: " and ")
        let crosses = pieces.compactMap { CustomMarks.cross($0) }
        let plain = pieces.filter { CustomMarks.cross($0) == nil }.joined(separator: " and ")
        let prevDay = days.lastIndex(of: day).flatMap { $0 > 0 ? days[$0 - 1] : nil }
        if !crosses.isEmpty && prevDay == nil { status = "⚠ No trading day before \(day) to compare a cross with"; return }
        let current = vm.table
        let used = FormulaDaysCenter.columns(of: .formula(([plain] + crosses.map(\.cond)).filter { !$0.isEmpty }.joined(separator: " and ")), headers: current.headers)
        let delCols = Set(used.filter { ScreenerViewModel.isDeliveryColumn($0) })
        let delOnly = used.allSatisfy { ScreenerViewModel.isDeliveryColumn($0) }
        func sym(_ r: SheetRow) -> String { r.text(label).trimmingCharacters(in: .whitespaces).uppercased() }
        running = true; status = "Checking \(day)…"
        Task { @MainActor in
            defer { running = false }
            var note = ""
            @MainActor func table(_ d: String) async -> SheetTable {
                var t = current
                if d != days.last {
                    if stored.contains(d) {
                        if let h = await Task.detached(priority: .userInitiated, operation: { HistoryStore.load(d).flatMap { ScreenerViewModel.align($0, to: current) } }).value { t = h }
                    } else if !delOnly { note = " · no saved sheet that day: sheet columns are today's values" }
                }
                return delCols.isEmpty ? t : await vm.withDeliveryValuesAsync(t, asOf: d, only: delCols)
            }
            let t = await table(day)
            do {
                var keep = t.rows
                if !plain.isEmpty { let p = try Formula.compile(plain, table: t).predicate; keep = keep.filter(p) }
                if let pd = prevDay, !crosses.isEmpty {
                    let tp = await table(pd)
                    let before = Dictionary(tp.rows.map { (sym($0), $0) }, uniquingKeysWith: { a, _ in a })
                    for x in crosses {
                        let now = try Formula.compile(x.cond, table: t).predicate
                        let then = try Formula.compile(x.cond, table: tp).predicate
                        keep = keep.filter { r in
                            guard let o = before[sym(r)] else { return false }
                            let a = now(r), b = then(o)
                            return x.dir > 0 ? (a && !b) : x.dir < 0 ? (!a && b) : a != b
                        }
                    }
                }
                let idx = used.sorted().compactMap { c in t.headers.firstIndex(of: c).map { (c, $0) } }
                cols = idx.map(\.0)
                rows = keep.map { r in (sym(r), idx.map { r.text($0.1) }) }.sorted { $0.0 < $1.0 }
                status = "\(rows.count) stocks · \(formula) · on \(day)" + (crosses.isEmpty ? "" : " (cross vs \(prevDay ?? ""))") + note
            } catch {
                rows = []; status = "⚠ \(error)"
            }
        }
    }
}
