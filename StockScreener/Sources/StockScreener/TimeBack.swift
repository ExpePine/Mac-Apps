import SwiftUI

/// Timeback machine: one stock, an end date and a list of EVENTS (conditions A, B, C …). It finds every day an
/// event began (became true), and groups those onsets into episodes — onsets no more than `gap` days apart — so
/// each episode is a sequence of how things actually happened, e.g. E → C → B → A, later E → A. Any sequence can go
/// to Formula counts PRO (all of it or its first steps) or, as one formula, to Formula counts.
struct TimeBackView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("tb.symbol") private var symbol = ""
    @AppStorage("tb.lookback") private var lookback = 66
    @AppStorage("tb.conds") private var condsRaw = "LINE_STEPS = 4\nDELSMA > 60"
    @AppStorage("tb.gap") private var epGap = 10
    @State private var end = Date()
    @State private var res: TimeBack.Result?
    @State private var busy = false
    @State private var error: String?
    @State private var play = 0                  // animation playhead: days revealed
    @State private var playing = false
    @State private var sent: String?
    @StateObject private var lw = LWChartHolder()
    @State private var showChart = true

    private var conds: [String] { condsRaw.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    static func letter(_ i: Int) -> String { i < 26 ? String(UnicodeScalar(65 + i)!) : "E\(i + 1)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("⏪ Timeback machine").font(.title2.bold())
            HStack {
                TextField("Symbol, e.g. HMAAGRO", text: $symbol).textFieldStyle(.roundedBorder).frame(width: 180)
                DatePicker("End date", selection: $end, displayedComponents: .date).frame(width: 220)
                Picker("Look back", selection: $lookback) { ForEach([22, 44, 66, 132, 250], id: \.self) { Text("\($0) days").tag($0) } }.frame(width: 190)
                Button(busy ? "Working…" : "Go back") { Task { await run() } }.keyboardShortcut(.defaultAction).disabled(busy || symbol.isEmpty || conds.isEmpty)
            }
            Text("Events, one per line — A, B, C … in the order you list them (F syntax: LINE_STEPS = 4 · DELSMA > 60 + JMP > 80 · A crosses B). The machine finds the order they actually happened in.")
                .font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(conds.indices, id: \.self) { i in Text(Self.letter(i)).font(.body.monospaced().bold()).foregroundStyle(.orange) }
                }.padding(.top, 1)
                TextEditor(text: $condsRaw).font(.body.monospaced()).frame(height: 100)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
            }
            suggestions
            HStack {
                Stepper("A sequence ends after \(epGap) quiet trading days (no event starting)", value: $epGap, in: 1...120).fixedSize()
                Toggle("Delivery chart", isOn: $showChart).toggleStyle(.checkbox)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            if let sent { Text(sent).font(.caption).foregroundStyle(.green) }
            if let r = res { result(r) } else if busy { ProgressView("Going back through \(symbol.uppercased())'s days…") }
            Spacer(minLength: 0)
        }
        .padding(16).frame(minWidth: 860, minHeight: 680)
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
        .onChange(of: epGap) { _ in if let r = res { mark(r) } }
    }

    // MARK: result

    @ViewBuilder private func result(_ r: TimeBack.Result) -> some View {
        HStack {
            Button { if play >= r.days.count { play = 0 }; playing.toggle() } label: { Label(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") }
            Slider(value: Binding(get: { Double(play) }, set: { playing = false; play = Int($0) }), in: 0...Double(max(1, r.days.count)), step: 1).frame(maxWidth: 360)
            Text(play > 0 && play <= r.days.count ? r.days[play - 1] : "—").font(.callout.monospacedDigit())
            Spacer()
        }
        // grid: a row per event, a cell per day; orange = the day the event began
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(r.conds.indices, id: \.self) { ci in
                    HStack(spacing: 1) {
                        Text("\(Self.letter(ci))  \(r.conds[ci])").font(.caption.monospaced()).lineLimit(1).frame(width: 220, alignment: .leading)
                        ForEach(r.days.indices, id: \.self) { di in
                            let on = di < play && (r.truth[ci][di] ?? false)
                            let start = di < play && r.onset(ci, di)
                            Rectangle().fill(on ? (start ? Color.orange : Color.green.opacity(0.75)) : (r.truth[ci][di] == nil ? Color.gray.opacity(0.08) : Color.gray.opacity(0.2)))
                                .frame(width: 7, height: 16)
                                .scaleEffect(start ? 1.35 : 1)
                                .help("\(r.days[di]) · \(Self.letter(ci)) \(r.conds[ci]) · \(r.truth[ci][di].map { $0 ? "true" : "false" } ?? "no data")")
                        }
                    }
                }
            }.padding(.vertical, 4)
        }
        // the sequences: how things happened
        let seqs = r.sequences(gap: epGap)
        VStack(alignment: .leading, spacing: 4) {
            Text(seqs.isEmpty ? "No event began in this window." : "Sequences found (\(seqs.count)) — how things happened:").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(seqs.indices, id: \.self) { si in
                        let sq = seqs[si]
                        let shown = play > (sq.last?.day ?? 0)
                        HStack(spacing: 8) {
                            Text(sq.map { Self.letter($0.cond) }.joined(separator: " → ")).font(.body.monospaced().bold())
                            Text(sq.map { r.days[$0.day].suffix(5) }.joined(separator: " → ")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Spacer()
                            let g = max(1, zip(sq.dropFirst(), sq).map { $0.day - $1.day }.max() ?? 1)
                            Button("PRO") { send(sq.map { r.conds[$0.cond] }, gap: g, pro: true) }.disabled(sq.count < 2)
                                .help("The whole sequence as a PRO formula (gap \(g) days)")
                            if sq.count > 2 {
                                Menu("PRO first…") {
                                    ForEach(2..<sq.count, id: \.self) { k in
                                        Button("first \(k): " + sq.prefix(k).map { Self.letter($0.cond) }.joined(separator: " → ")) {
                                            send(sq.prefix(k).map { r.conds[$0.cond] }, gap: g, pro: true)
                                        }
                                    }
                                }.fixedSize()
                            }
                            Button("Formula counts") { send(sq.map { r.conds[$0.cond] }, gap: g, pro: false) }
                                .help("All of this sequence's events true together, as one formula")
                        }
                        .controlSize(.small).opacity(shown ? 1 : 0.3)
                    }
                }
            }.frame(maxHeight: 150)
            let never = r.conds.indices.filter { ci in !r.days.indices.contains { r.onset(ci, $0) } }
            if !never.isEmpty { Text("Never began in the window: " + never.map { Self.letter($0) }.joined(separator: ", ")).font(.caption).foregroundStyle(.orange) }
        }
        if showChart, !symbol.isEmpty {
            // the delivery chart grows day by day with the animation; arrows = the day each event began
            DeliveryMiniChart(symbol: symbol.uppercased(), lw: lw).frame(minHeight: 220, idealHeight: 280)
        }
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
        let name = "⏪ \(symbol.uppercased()) " + (pro ? "\(steps.count)-step" : "together")
        FormulaDaysCenter.shared.mine.insert(.init(name: name, quick: text), at: 0)
        let ld = UserDefaults.standard.integer(forKey: "fdays.last")
        FormulaDaysCenter.shared.run(vm, lastDays: ld == 0 ? 60 : ld)
        openWindow(id: "fdays")
        sent = "Added to My formulas as “\(name)”: \(text)" + (pro ? "  (PRO gap set to \(gap) days)" : "")
    }

    /// Chart arrows: each event's start, labelled with its letter.
    private func mark(_ r: TimeBack.Result) {
        var ms: [LWChartData.Marker] = []
        for ci in r.conds.indices { for di in r.days.indices where r.onset(ci, di) {
            ms.append(LWChartData.Marker(time: r.days[di], text: Self.letter(ci), color: "#FF9800", shape: "arrowUp", info: r.conds[ci]))
        } }
        lw.extraMarkers = ms.sorted { $0.time < $1.time }
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: "chart.styleRev") + 1, forKey: "chart.styleRev")   // chart redraws with the arrows
    }

    private func run() async {
        error = nil; res = nil; play = 0; playing = false; sent = nil
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        busy = true; defer { busy = false }
        switch await TimeBack.run(vm, symbol: symbol, end: f.string(from: end), lookback: lookback, conds: conds) {
        case .success(let r): res = r; mark(r); playing = true
        case .failure(let e): error = e.message
        }
    }
}

enum TimeBack {
    struct Err: Error { let message: String }
    struct Result {
        let conds: [String]
        let days: [String]
        let truth: [[Bool?]]            // event × day (nil = couldn't be worked out that day)
        /// The event began that day: true, and not true the day before (the first day counts if true).
        func onset(_ c: Int, _ d: Int) -> Bool { truth[c][d] == true && (d == 0 || truth[c][d - 1] != true) }
        /// Every onset in day order, grouped into episodes: a new one starts after `gap` days with no onset.
        /// Inside an episode each event is listed once, at its first start.
        func sequences(gap: Int) -> [[(cond: Int, day: Int)]] {
            var ons: [(cond: Int, day: Int)] = []
            for d in days.indices { for c in conds.indices where onset(c, d) { ons.append((c, d)) } }
            var out: [[(cond: Int, day: Int)]] = []
            var cur: [(cond: Int, day: Int)] = []
            var lastDay = -1_000_000
            for o in ons {
                if !cur.isEmpty, o.day - lastDay > gap { out.append(cur); cur = [] }
                if !cur.contains(where: { $0.cond == o.cond }) { cur.append(o) }
                lastDay = o.day
            }
            if !cur.isEmpty { out.append(cur) }
            return out
        }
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
        return .success(Result(conds: conds, days: days, truth: truth))
    }
}
