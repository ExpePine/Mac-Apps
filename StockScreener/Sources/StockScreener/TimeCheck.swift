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
            Text("[1] = 1 trading day ago · [0] or nothing = latest day · [2.12.2026] = that date (day.month.year) · “+” between conditions = and")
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
        if pieces.count > 1, pieces.allSatisfy({ $0.contains("=") || $0.contains("<") || $0.contains(">") }) {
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
        let current = vm.table
        let used = FormulaDaysCenter.columns(of: .formula(formula), headers: current.headers)
        let delCols = Set(used.filter { ScreenerViewModel.isDeliveryColumn($0) })
        let delOnly = used.allSatisfy { ScreenerViewModel.isDeliveryColumn($0) }
        running = true; status = "Checking \(day)…"
        Task { @MainActor in
            defer { running = false }
            var t = current, note = ""
            if day != days.last {
                if stored.contains(day) {
                    if let h = await Task.detached(priority: .userInitiated, operation: { HistoryStore.load(day).flatMap { ScreenerViewModel.align($0, to: current) } }).value { t = h }
                } else if !delOnly {
                    note = " · no saved sheet that day: sheet columns are today's values"
                }
            }
            if !delCols.isEmpty { t = vm.withDeliveryValues(t, asOf: day, only: delCols) }
            do {
                let p = try Formula.compile(formula, table: t).predicate
                let idx = used.sorted().compactMap { c in t.headers.firstIndex(of: c).map { (c, $0) } }
                cols = idx.map(\.0)
                rows = t.rows.filter(p).map { r in
                    (r.text(label).trimmingCharacters(in: .whitespaces).uppercased(), idx.map { r.text($0.1) })
                }.sorted { $0.0 < $1.0 }
                status = "\(rows.count) stocks · \(formula) · on \(day)" + note
            } catch {
                rows = []; status = "⚠ \(error)"
            }
        }
    }
}
