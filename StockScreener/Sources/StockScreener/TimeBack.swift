import SwiftUI

/// Timeback machine: one stock, an end date and your conditions. Goes back day by day and plays, as an animation,
/// when each condition became true — in the order it happened. The sequence found can go to Formula counts PRO
/// (all of it, or its first steps) or, as one formula true on the end day, to Formula counts.
struct TimeBackView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("tb.symbol") private var symbol = ""
    @AppStorage("tb.lookback") private var lookback = 66
    @AppStorage("tb.conds") private var condsRaw = "LINE_STEPS = 4\nDELSMA > 60"
    @State private var end = Date()
    @State private var res: TimeBack.Result?
    @State private var busy = false
    @State private var error: String?
    @State private var play = 0                  // animation playhead: days revealed
    @State private var playing = false
    @State private var firstK = 2
    @State private var sent: String?
    @StateObject private var lw = LWChartHolder()
    @State private var showChart = true

    private var conds: [String] { condsRaw.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("⏪ Timeback machine").font(.title2.bold())
            HStack {
                TextField("Symbol, e.g. HMAAGRO", text: $symbol).textFieldStyle(.roundedBorder).frame(width: 180)
                DatePicker("End date", selection: $end, displayedComponents: .date).frame(width: 220)
                Picker("Look back", selection: $lookback) { ForEach([22, 44, 66, 132, 250], id: \.self) { Text("\($0) days").tag($0) } }.frame(width: 190)
                Button(busy ? "Working…" : "Go back") { Task { await run() } }.keyboardShortcut(.defaultAction).disabled(busy || symbol.isEmpty || conds.isEmpty)
            }
            Text("Conditions, one per line (F syntax: LINE_STEPS = 4 · DELSMA > 60 + JMP > 80 · A crosses B)").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $condsRaw).font(.body.monospaced()).frame(height: 90)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
            suggestions
            actions
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            if let sent { Text(sent).font(.caption).foregroundStyle(.green) }
            if let r = res { result(r) } else if busy { ProgressView("Going back through \(symbol.uppercased())'s days…") }
            Spacer(minLength: 0)
        }
        .padding(16).frame(minWidth: 820, minHeight: 620)
        .task(id: "\(playing)|\(play)") {
            guard playing, let r = res else { return }
            guard play < r.days.count else { playing = false; return }
            try? await Task.sleep(nanoseconds: 90_000_000)
            if playing { withAnimation(.easeOut(duration: 0.15)) { play += 1 } }
        }
        .onChange(of: play) { p in
            guard let r = res, !r.days.isEmpty, showChart else { return }
            let i = max(0, min(r.days.count - 1, p - 1))
            lw.setRange(from: r.days[0], to: r.days[max(i, min(5, r.days.count - 1))])
        }
    }

    // MARK: result

    @ViewBuilder private func result(_ r: TimeBack.Result) -> some View {
        HStack {
            Button { if play >= r.days.count { play = 0 }; playing.toggle() } label: { Label(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") }
            Slider(value: Binding(get: { Double(play) }, set: { playing = false; play = Int($0) }), in: 0...Double(max(1, r.days.count)), step: 1).frame(maxWidth: 360)
            Text(play > 0 && play <= r.days.count ? r.days[play - 1] : "—").font(.callout.monospacedDigit())
            Spacer()
        }
        // the grid: a row per condition, a cell per day; the moment each became true pulses
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(r.conds.indices, id: \.self) { ci in
                    HStack(spacing: 1) {
                        Text(r.conds[ci]).font(.caption.monospaced()).lineLimit(1).frame(width: 200, alignment: .leading)
                        ForEach(r.days.indices, id: \.self) { di in
                            let on = di < play && (r.truth[ci][di] ?? false)
                            let start = di < play && r.became[ci] == di
                            Rectangle().fill(on ? (start ? Color.orange : Color.green.opacity(0.75)) : (r.truth[ci][di] == nil ? Color.gray.opacity(0.08) : Color.gray.opacity(0.2)))
                                .frame(width: 7, height: 16)
                                .scaleEffect(start ? 1.35 : 1)
                                .help("\(r.days[di]) · \(r.conds[ci]) · \(r.truth[ci][di].map { $0 ? "true" : "false" } ?? "no data")")
                        }
                    }
                }
            }.padding(.vertical, 4)
        }
        // the sequence found
        let seq = r.sequence
        VStack(alignment: .leading, spacing: 3) {
            Text("In your order, up to \(r.days.last ?? ""): step \(seq.count) of \(r.conds.count) reached").font(.headline)
            ForEach(Array(seq.enumerated()), id: \.offset) { i, s in
                let shown = play > s.day
                Text("\(i + 1). \(r.conds[s.cond])  —  \(r.days[s.day])" + (i > 0 ? "  · +\(s.day - seq[i - 1].day) days" : ""))
                    .font(.callout.monospaced()).opacity(shown ? 1 : 0.25)
            }
            let never = r.conds.indices.filter { ci in !seq.contains { $0.cond == ci } }
            if !never.isEmpty { Text("Not reached in order: " + never.map { r.conds[$0] }.joined(separator: " → ")).font(.caption).foregroundStyle(.orange) }
        }
        if showChart, !symbol.isEmpty {
            // the delivery chart grows day by day with the animation; orange arrows = the day each became true
            DeliveryMiniChart(symbol: symbol.uppercased(), lw: lw).frame(minHeight: 220, idealHeight: 280)
        }
    }

    // MARK: actions (always shown; enabled once there's a sequence)

    private var seq: [(cond: Int, day: Int)] { res?.sequence ?? [] }
    private var gap: Int { max(1, zip(seq.dropFirst(), seq).map { $0.day - $1.day }.max() ?? 1) }

    @ViewBuilder private var actions: some View {
        HStack {
            Button("Copy full sequence to PRO") { if let r = res { send(seq.map { r.conds[$0.cond] }, gap: gap, pro: true) } }
                .disabled(seq.count < 2)
            Stepper("first \(firstK)", value: $firstK, in: 2...max(2, seq.count)).fixedSize()
            Button("Copy first steps to PRO") { if let r = res { send(seq.prefix(firstK).map { r.conds[$0.cond] }, gap: gap, pro: true) } }
                .disabled(seq.count < 2)
            Button("End formula → Formula counts") { if let r = res { send(seq.map { r.conds[$0.cond] }, gap: gap, pro: false) } }
                .disabled(seq.isEmpty)
            Toggle("Delivery chart", isOn: $showChart).toggleStyle(.checkbox)
        }
        .help(res == nil ? "Press Go back first" : seq.count < 2 ? "Fewer than 2 conditions true on the end day" : "PRO gap will be \(gap) trading days (longest wait between steps here)")
    }

    // MARK: spelling suggestions for the word being typed (last word of the text)

    private var allNames: [String] {
        Array(Set(vm.headers + ScreenerViewModel.deliveryColumnNames + ScreenerViewModel.priceT3Names + SlopeDef.all.map(\.name))).sorted()
    }
    private var partial: String {
        let tail = condsRaw.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "/" }
        return String(tail.reversed())
    }
    @ViewBuilder private var suggestions: some View {
        let p = partial.uppercased()
        let m = p.count < 2 ? [] : allNames.filter { $0.uppercased().hasPrefix(p) && $0.uppercased() != p }.prefix(8)
            + allNames.filter { !$0.uppercased().hasPrefix(p) && $0.uppercased().contains(p) }.prefix(p.count < 2 ? 0 : 4)
        if !m.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "text.cursor").foregroundStyle(.secondary)
                ForEach(Array(m), id: \.self) { n in
                    Button(n) { condsRaw = String(condsRaw.dropLast(partial.count)) + n + " " }
                        .buttonStyle(.bordered).controlSize(.small).font(.caption.monospaced())
                }
            }
        }
    }

    private func send(_ steps: [String], gap: Int, pro: Bool) {
        let wrap = { (s: String) in QuickF.parts(s).count > 1 ? "(\(s))" : s }
        let text = pro ? steps.map(wrap).joined(separator: " THEN ") : steps.joined(separator: " + ")
        if pro { FProSettings.gap = gap }
        let name = "⏪ \(symbol.uppercased()) " + (pro ? "\(steps.count)-step" : "end")
        FormulaDaysCenter.shared.mine.insert(.init(name: name, quick: text), at: 0)
        FormulaDaysCenter.shared.run(vm, lastDays: max(1, UserDefaults.standard.integer(forKey: "fdays.last") == 0 ? 60 : UserDefaults.standard.integer(forKey: "fdays.last")))
        openWindow(id: "fdays")
        sent = "Added to My formulas as “\(name)”: \(text)"
    }

    private func run() async {
        error = nil; res = nil; play = 0; playing = false; sent = nil
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        busy = true; defer { busy = false }
        switch await TimeBack.run(vm, symbol: symbol, end: f.string(from: end), lookback: lookback, conds: conds) {
        case .success(let r):
            res = r
            lw.extraMarkers = r.sequence.enumerated().map { i, s in
                LWChartData.Marker(time: r.days[s.day], text: "\(i + 1)", color: "#FF9800", shape: "arrowUp", info: r.conds[s.cond])
            }
            UserDefaults.standard.set(UserDefaults.standard.integer(forKey: "chart.styleRev") + 1, forKey: "chart.styleRev")   // chart redraws with the arrows
            playing = true
        case .failure(let e): error = e.message
        }
    }
}

enum TimeBack {
    struct Err: Error { let message: String }
    struct Result {
        let conds: [String]
        let days: [String]
        let truth: [[Bool?]]            // condition × day (nil = couldn't be worked out that day)
        let became: [Int?]              // the day index each became true for its final run up to the end day
        /// The steps reached, in your order.
        var sequence: [(cond: Int, day: Int)] { became.enumerated().compactMap { i, d in d.map { (i, $0) } } }
    }

    /// Each condition on each of the stock's last `lookback` NSE days up to `end`: that day's saved sheet (sheet
    /// columns) + delivery columns as of the day. Worked out off the main thread.
    @MainActor static func run(_ vm: ScreenerViewModel, symbol: String, end: String, lookback: Int, conds: [String]) async -> Swift.Result<Result, Err> {
        let sym = symbol.uppercased().trimmingCharacters(in: .whitespaces)
        guard let label = vm.labelIndex else { return .failure(Err(message: "No sheet loaded yet.")) }
        guard let s = DeliveryCenter.shared.book.series[sym] else { return .failure(Err(message: "\(sym): no NSE delivery history in the app.")) }
        let groups = conds.map { FormulaDaysCenter.group($0, vm: vm) }
        if let bad = groups.firstIndex(where: { $0 == nil }) { return .failure(Err(message: "Can't read: \(conds[bad])")) }
        let forms = zip(conds, groups).map { FFormula(name: $0, source: "", group: $1!) }
        let current = vm.table
        let headers = current.headers
        let stored = Set(HistoryStore.days())
        guard let endI = s.days.lastIndex(where: { $0 <= end }) else { return .failure(Err(message: "\(sym) has no NSE day on or before \(end).")) }
        let idx = Array(max(0, endI - lookback + 1)...endI)
        let days = idx.map { s.days[$0] }
        let used = Set(forms.flatMap { FormulaDaysCenter.columns(of: $0.group, headers: headers) })
        let delCols = used.filter { ScreenerViewModel.isDeliveryColumn($0) }
        let sheetCols = used.contains { !ScreenerViewModel.isDeliveryColumn($0) && !ScreenerViewModel.priceT3Names.contains($0) }
        let t3Cols = used.filter { ScreenerViewModel.priceT3Names.contains($0) }
        func one(_ t: SheetTable) -> SheetTable {
            SheetTable(headers: t.headers, rows: t.rows.filter { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() == sym }, originalHeaders: t.originalHeaders)
        }
        let today = one(current)
        guard !today.rows.isEmpty else { return .failure(Err(message: "\(sym) isn't in the sheet.")) }
        // per day: the row (saved sheet if the conditions read sheet columns) with delivery values — off the main thread
        let extras = delCols.contains { ["STEEP_Z", "Z_PRANK", "Z_PRANK_DAYS", "DEAL_PRANK"].contains($0) }
        var tables: [SheetTable?] = await Task.detached(priority: .userInitiated) { () -> [SheetTable?] in
            let cs = delCols.isEmpty ? [] : Par.map(days.count) { DeliveryColumns.of(s, latestDay: days[$0], extras: extras) }
            return days.indices.map { k -> SheetTable? in
                var base = today
                if sheetCols {
                    guard stored.contains(days[k]), let h = HistoryStore.load(days[k]).flatMap({ ScreenerViewModel.align($0, to: current) }).map(one),
                          !h.rows.isEmpty else { return nil }
                    base = h
                }
                guard var r = base.rows.first else { return nil }
                if !delCols.isEmpty, k < cs.count, let c = cs[k] {
                    var cells = r.cells, nums = r.numbers
                    for n in delCols {
                        guard let i = base.index(of: n), i < cells.count else { continue }
                        let v = c.value(n); cells[i] = v.map { String(format: "%g", $0) } ?? ""; nums[i] = v
                    }
                    r = SheetRow(id: r.id, cells: cells, numbers: nums)
                }
                return SheetTable(headers: base.headers, rows: [r], originalHeaders: base.originalHeaders)
            }
        }.value
        if !t3Cols.isEmpty {                                   // T3 columns: one stock, cheap
            for k in tables.indices { if let t = tables[k] { tables[k] = vm.withPriceT3Values(t, asOf: days[k], only: Set(t3Cols)) } }
        }
        let tabs = tables
        let truth: [[Bool?]] = await Task.detached(priority: .userInitiated) {
            forms.map { f in tabs.map { t in t.flatMap { FormulaDaysCenter.evaluate(f, table: $0, label: label) }.map { !$0.isEmpty } } }
        }.value
        // your list, in your order: condition 1 true on a day, then 2 on that day or later, then 3 …
        // reach[k][d] = the latest day ≤ d on which step k was reached in order
        let n = truth.count, D = days.count
        var reach = [[Int?]](repeating: [Int?](repeating: nil, count: D), count: n)
        for d in 0..<D {
            for k in 0..<n {
                var now = d > 0 ? reach[k][d - 1] : nil
                if truth[k][d] == true && (k == 0 || reach[k - 1][d] != nil) { now = d }
                reach[k][d] = now
            }
        }
        // the chain that got furthest by the end day, traced back: each step on the latest day before the next one
        var became = [Int?](repeating: nil, count: n)
        if D > 0, let top = (0..<n).last(where: { reach[$0][D - 1] != nil }) {
            became[top] = reach[top][D - 1]
            var k = top - 1
            while k >= 0, let next = became[k + 1] { became[k] = reach[k][next]; k -= 1 }
        }
        return .success(Result(conds: conds, days: days, truth: truth, became: became))
    }
}
