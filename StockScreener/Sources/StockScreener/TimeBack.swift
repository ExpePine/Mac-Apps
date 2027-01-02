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
    @State private var showChart = false
    @AppStorage("tb.endOnHigh") private var endOnHigh = true
    @State private var sel: ClosedRange<Int>?          // the slice you dragged on the chart (day indexes)
    @AppStorage("tb.speed") private var speed = 8.0          // seconds for the whole window

    /// The events: one per line, or separated by commas (commas inside brackets stay).
    private var conds: [String] { TimeBack.events(condsRaw) }
    static func letter(_ i: Int) -> String { i < 26 ? String(UnicodeScalar(65 + i)!) : "E\(i + 1)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("⏪ Timeback machine").font(.title2.bold())
            HStack {
                TextField("Symbol, e.g. HMAAGRO", text: $symbol).textFieldStyle(.roundedBorder).frame(width: 180)
                DatePicker("End date", selection: $end, displayedComponents: .date).frame(width: 220)
                Toggle("on its high", isOn: $endOnHigh).toggleStyle(.checkbox)
                    .help("End date = the day of the stock's highest close in the year up to the date you set (e.g. the top of a move)")
                Picker("Look back", selection: $lookback) { ForEach([22, 44, 66, 132, 250], id: \.self) { Text("\($0) days").tag($0) } }.frame(width: 190)
                Button(busy ? "Working…" : "Go back") { Task { await run() } }.keyboardShortcut(.defaultAction).disabled(busy || symbol.isEmpty || conds.isEmpty)
            }
            symbolSuggestions
            Text("Events, one per line — A, B, C … in the order you list them (F syntax: LINE_STEPS = 4 · DELSMA > 60 + JMP > 80 · A crosses B). The machine finds the order they actually happened in.")
                .font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $condsRaw).font(.body.monospaced()).frame(height: 80)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
            // the events as the machine reads them
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(conds.indices, id: \.self) { i in
                        HStack(spacing: 4) {
                            Text(Self.letter(i)).font(.caption.bold()).foregroundStyle(.white).padding(.horizontal, 5).background(Circle().fill(TimeBackChart.color(i)))
                            Text(conds[i]).font(.caption.monospaced())
                        }
                    }
                }
            }
            suggestions
            HStack {
                Stepper("A sequence ends after \(epGap) quiet trading days (no event starting)", value: $epGap, in: 1...120).fixedSize()
                Toggle("Also the full delivery chart", isOn: $showChart).toggleStyle(.checkbox)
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
            try? await Task.sleep(nanoseconds: UInt64(max(0.02, speed / Double(max(1, r.days.count))) * 1e9))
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
            Picker("", selection: $speed) { Text("slow").tag(16.0); Text("normal").tag(8.0); Text("fast").tag(4.0) }.fixedSize()
            Spacer()
        }
        // the chart plays through the days; each event pops up on the day it happened
        TimeBackChart(r: r, play: play, sel: $sel).frame(height: 300)
        if let a = sel {
            // the slice: the events that began inside it, in the order they happened
            let sq = r.slice(a)
            HStack(spacing: 8) {
                Text("Slice \(TimeBackChart.short(r.days[a.lowerBound])) – \(TimeBackChart.short(r.days[a.upperBound])):").font(.callout.bold())
                Text(sq.isEmpty ? "no event began here" : sq.map { Self.letter($0.cond) }.joined(separator: " → ")).font(.body.monospaced().bold())
                Spacer()
                let g = max(1, zip(sq.dropFirst(), sq).map { $0.day - $1.day }.max() ?? 1)
                Button("Slice → PRO") { send(sq.map { r.conds[$0.cond] }, gap: g, pro: true) }.disabled(sq.count < 2)
                Button("Slice → Formula counts") { send(sq.map { r.conds[$0.cond] }, gap: g, pro: false) }.disabled(sq.isEmpty)
                Button { sel = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
            }
            .padding(6).background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.1)))
        } else {
            Text("Drag across the chart to slice out a sequence.").font(.caption).foregroundStyle(.secondary)
        }
        // the story so far, in the order things happened
        let ons = r.onsets.filter { $0.day < play }
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(Array(ons.enumerated()), id: \.offset) { i, o in
                    if i > 0 { Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary) }
                    HStack(spacing: 4) {
                        Text(Self.letter(o.cond)).font(.caption.bold()).foregroundStyle(.white).padding(.horizontal, 5).background(Circle().fill(TimeBackChart.color(o.cond)))
                        Text(r.conds[o.cond]).font(.caption.monospaced())
                        Text(TimeBackChart.short(r.days[o.day])).font(.caption2).foregroundStyle(.secondary)
                    }
                    .transition(.scale.combined(with: .opacity))
                }
            }.padding(.vertical, 2)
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

    // MARK: symbol autocomplete

    @State private var symFocus = false
    private static var allSymbols: [String] = []
    @ViewBuilder private var symbolSuggestions: some View {
        let q = symbol.uppercased().trimmingCharacters(in: .whitespaces)
        let book = DeliveryCenter.shared.book.series
        let all: [String] = {
            if Self.allSymbols.count != book.count { Self.allSymbols = book.keys.sorted() }
            return Self.allSymbols
        }()
        let m = q.isEmpty || book[q] != nil ? [] : Array((all.filter { $0.hasPrefix(q) } + all.filter { !$0.hasPrefix(q) && $0.contains(q) }).prefix(10))
        if !m.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                ForEach(m, id: \.self) { s in
                    Button(s) { symbol = s }.buttonStyle(.bordered).controlSize(.small).font(.caption.monospaced())
                }
            }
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
        sel = nil
        var endKey = f.string(from: end)
        if endOnHigh, let s = DeliveryCenter.shared.book.series[symbol.uppercased().trimmingCharacters(in: .whitespaces)],
           let ei = s.days.lastIndex(where: { $0 <= endKey }) {
            // the highest close in the year (≈250 trading days) up to the date set
            let from = max(0, ei - 249)
            if let hi = (from...ei).max(by: { s.close[$0] < s.close[$1] }), hi < s.days.count {
                endKey = s.days[hi]
                if let d = f.date(from: endKey) { end = d }
            }
        }
        switch await TimeBack.run(vm, symbol: symbol, end: endKey, lookback: lookback, conds: conds) {
        case .success(let r): res = r; mark(r); playing = true
        case .failure(let e): error = e.message
        }
    }
}

enum TimeBack {
    struct Err: Error { let message: String }

    /// The day of the highest close in the ≈250 trading days up to `day`.
    @MainActor static func highDay(_ sym: String, upTo day: String) -> String? {
        guard let s = DeliveryCenter.shared.book.series[sym], let ei = s.days.lastIndex(where: { $0 <= day }) else { return nil }
        let from = max(0, ei - 249)
        guard let hi = (from...ei).max(by: { s.close[$0] < s.close[$1] }) else { return nil }
        return s.days[hi]
    }

    static func events(_ raw: String) -> [String] {
        var out: [String] = [], cur = "", depth = 0
        for ch in raw {
            if ch == "(" || ch == "[" { depth += 1 } else if ch == ")" || ch == "]" { depth = max(0, depth - 1) }
            if (ch == "," && depth == 0) || ch == "\n" || ch == ";" { out.append(cur); cur = ""; continue }
            cur.append(ch)
        }
        out.append(cur)
        return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    struct Result {
        let conds: [String]
        let days: [String]
        let truth: [[Bool?]]            // event × day (nil = couldn't be worked out that day)
        var closes: [Double] = []
        var qty: [Double] = []
        /// Every start of every event, in day order (an event can start again later).
        var onsets: [(cond: Int, day: Int)] {
            var o: [(cond: Int, day: Int)] = []
            for d in days.indices { for c in conds.indices where onset(c, d) { o.append((c, d)) } }
            return o
        }
        /// The event began that day: true, and not true the day before (the first day counts if true).
        /// Events that began inside a range of days, each once at its first start, in day order.
        func slice(_ a: ClosedRange<Int>) -> [(cond: Int, day: Int)] {
            var out: [(cond: Int, day: Int)] = []
            for d in a where d < days.count { for c in conds.indices where onset(c, d) && !out.contains(where: { $0.cond == c }) { out.append((c, d)) } }
            return out
        }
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
    @MainActor static func run(_ vm: ScreenerViewModel, symbol: String, end: String, lookback: Int, conds: [String],
                               pre: [String: [String: SheetTable]]? = nil) async -> Swift.Result<Result, Err> {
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
        let isSheet = { (c: String) in !ScreenerViewModel.isDeliveryColumn(c) && !ScreenerViewModel.priceT3Names.contains(c) && !SlopeDef.isSlope(c) }
        let needsSheet = forms.map { FormulaDaysCenter.columns(of: $0.group, headers: headers).contains(where: isSheet) }
        let anySheet = needsSheet.contains(true)
        let t3Cols = used.filter { ScreenerViewModel.priceT3Names.contains($0) }
        func one(_ t: SheetTable) -> SheetTable {
            SheetTable(headers: t.headers, rows: t.rows.filter { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() == sym }, originalHeaders: t.originalHeaders)
        }
        let today = one(current)
        guard !today.rows.isEmpty else { return .failure(Err(message: "\(sym) isn't in the sheet.")) }
        // per day: the row (saved sheet if the conditions read sheet columns) with delivery values — off the main thread
        let extras = delCols.contains { ["STEEP_Z", "Z_PRANK", "Z_PRANK_DAYS", "DEAL_PRANK"].contains($0) }
        let blank: SheetTable = {                           // today's row with only the symbol: for days without a saved sheet
            guard let r0 = today.rows.first else { return today }
            let r = SheetRow(id: r0.id, cells: r0.cells.enumerated().map { $0.offset == label ? $0.element : "" },
                             numbers: r0.numbers.enumerated().map { $0.offset == label ? $0.element : nil })
            return SheetTable(headers: today.headers, rows: [r], originalHeaders: today.originalHeaders)
        }()
        let liveKey = HistoryStore.dayKey(vm.dataDay(of: current))
        let built: [(SheetTable?, Bool)] = await Task.detached(priority: .userInitiated) { () -> [(SheetTable?, Bool)] in
            let cs = delCols.isEmpty ? [] : Par.map(days.count) { DeliveryColumns.of(s, latestDay: days[$0], extras: extras) }
            return days.indices.map { k -> (SheetTable?, Bool) in
                var base = days[k] == liveKey ? today : blank
                var has = days[k] == liveKey              // today's sheet is the live one
                if anySheet, stored.contains(days[k]),
                   let h = pre != nil ? pre?[days[k]]?[sym] : HistoryStore.load(days[k]).flatMap({ ScreenerViewModel.align($0, to: current) }).map(one),
                   !h.rows.isEmpty { base = h; has = true }
                guard var r = base.rows.first else { return (nil, false) }
                if !delCols.isEmpty, k < cs.count, let c = cs[k] {
                    var cells = r.cells, nums = r.numbers
                    for n in delCols {
                        guard let i = base.index(of: n), i < cells.count else { continue }
                        let v = c.value(n); cells[i] = v.map { String(format: "%g", $0) } ?? ""; nums[i] = v
                    }
                    r = SheetRow(id: r.id, cells: cells, numbers: nums)
                }
                return (SheetTable(headers: base.headers, rows: [r], originalHeaders: base.originalHeaders), has)
            }
        }.value
        var tables = built.map(\.0)
        let hasSheet = built.map(\.1)
        if !t3Cols.isEmpty {                                   // T3 columns: one stock, cheap
            for k in tables.indices { if let t = tables[k] { tables[k] = vm.withPriceT3Values(t, asOf: days[k], only: Set(t3Cols)) } }
        }
        let tabs = tables
        let truth: [[Bool?]] = await Task.detached(priority: .userInitiated) {
            forms.enumerated().map { e, f in
                tabs.enumerated().map { k, t -> Bool? in
                    if needsSheet[e] && !hasSheet[k] { return nil }          // reads sheet columns, no sheet saved that day
                    return t.flatMap { FormulaDaysCenter.evaluate(f, table: $0, label: label) }.map { !$0.isEmpty }
                }
            }
        }.value
        return .success(Result(conds: conds, days: days, truth: truth, closes: idx.map { $0 < s.close.count ? s.close[$0] : 0 }, qty: idx.map { $0 < s.qty.count ? s.qty[$0] : 0 }))
    }
}


/// The Timeback animation: the stock's close drawn day by day (delivery qty as faint bars), and each event
/// appearing as a lettered pin on the day it happened — the newest one large, with its condition.
struct TimeBackChart: View {
    let r: TimeBack.Result
    let play: Int
    @Binding var sel: ClosedRange<Int>?
    @State private var dragFrom: Int?
    // the plot area inside the canvas (same numbers as the drawing)
    private static let top: CGFloat = 46, bottom: CGFloat = 22, left: CGFloat = 8, right: CGFloat = 60
    private func index(_ x: CGFloat, width: CGFloat) -> Int {
        let n = r.days.count, w = width - Self.left - Self.right
        guard n > 1, w > 0 else { return 0 }
        return max(0, min(n - 1, Int(((x - Self.left) / w * CGFloat(n - 1)).rounded())))
    }
    static let palette: [Color] = [.orange, .blue, .pink, .green, .purple, .yellow, .teal, .red, .mint, .indigo]
    static func color(_ i: Int) -> Color { palette[i % palette.count] }
    static func short(_ d: String) -> String {
        let p = d.split(separator: "-"); guard p.count == 3, let m = Int(p[1]) else { return d }
        let mm = ["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"][max(0, min(11, m - 1))]
        return "\(Int(p[2]) ?? 0) \(mm) \(p[0].suffix(2))"
    }

    var body: some View {
        Canvas { ctx, size in
            let n = r.days.count
            guard n > 1, !r.closes.isEmpty else { return }
            let top = Self.top, bottom = Self.bottom, left = Self.left, right = Self.right
            let w = size.width - left - right, h = size.height - top - bottom
            let lo = r.closes.min() ?? 0, hi = r.closes.max() ?? 1
            func x(_ i: Int) -> CGFloat { left + w * CGFloat(i) / CGFloat(n - 1) }
            func y(_ v: Double) -> CGFloat { top + h * CGFloat(1 - (v - lo) / max(1e-9, hi - lo)) }
            let shown = max(1, min(n, play))
            // the slice you dragged
            if let a = sel {
                let rect = CGRect(x: x(a.lowerBound), y: top - 10, width: max(2, x(a.upperBound) - x(a.lowerBound)), height: h + 10)
                ctx.fill(Path(rect), with: .color(Color.accentColor.opacity(0.15)))
                ctx.stroke(Path(rect), with: .color(Color.accentColor.opacity(0.6)), lineWidth: 1)
            }
            // month ticks
            var lastM = ""
            for i in 0..<n {
                let m = String(r.days[i].prefix(7))
                if m != lastM {
                    lastM = m
                    var p = Path(); p.move(to: CGPoint(x: x(i), y: top)); p.addLine(to: CGPoint(x: x(i), y: top + h))
                    ctx.stroke(p, with: .color(.secondary.opacity(0.15)), lineWidth: 1)
                    ctx.draw(Text(Self.short(r.days[i]).split(separator: " ").dropFirst().joined(separator: " ")).font(.caption2).foregroundColor(.secondary),
                             at: CGPoint(x: x(i) + 18, y: size.height - 10))
                }
            }
            // delivery qty bars (faint), up to the playhead
            let qmax = max(1, r.qty.max() ?? 1)
            for i in 0..<shown where i < r.qty.count {
                let bh = h * 0.22 * CGFloat(r.qty[i] / qmax)
                ctx.fill(Path(CGRect(x: x(i) - 1.5, y: top + h - bh, width: 3, height: bh)), with: .color(.gray.opacity(0.35)))
            }
            // the close, drawn up to the playhead
            var line = Path()
            for i in 0..<shown { let pt = CGPoint(x: x(i), y: y(r.closes[i])); i == 0 ? line.move(to: pt) : line.addLine(to: pt) }
            ctx.stroke(line, with: .color(.primary), lineWidth: 1.6)
            let last = shown - 1
            ctx.fill(Path(ellipseIn: CGRect(x: x(last) - 3, y: y(r.closes[last]) - 3, width: 6, height: 6)), with: .color(.primary))
            ctx.draw(Text(String(format: "%.2f", r.closes[last])).font(.caption.monospacedDigit()), at: CGPoint(x: x(last) + 30, y: y(r.closes[last])))
            // events: a pin per start, on the close of that day; the newest one big with its text
            let ons = r.onsets.filter { $0.day < shown }
            for (k, o) in ons.enumerated() {
                let c = Self.color(o.cond)
                let px = x(o.day), py = y(r.closes[o.day])
                var stem = Path(); stem.move(to: CGPoint(x: px, y: py)); stem.addLine(to: CGPoint(x: px, y: top - 6))
                ctx.stroke(stem, with: .color(c.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                let newest = k == ons.count - 1 && shown - o.day <= 8
                let rad: CGFloat = newest ? 11 : 8
                ctx.fill(Path(ellipseIn: CGRect(x: px - rad, y: py - rad, width: 2 * rad, height: 2 * rad)), with: .color(c))
                ctx.draw(Text(TimeBackView.letter(o.cond)).font(.system(size: newest ? 12 : 10, weight: .bold)).foregroundColor(.white), at: CGPoint(x: px, y: py))
                ctx.draw(Text(TimeBackView.letter(o.cond)).font(.caption2.bold()).foregroundColor(c), at: CGPoint(x: px, y: top - 12))
            }
            if let o = ons.last {
                ctx.draw(Text("\(Self.short(r.days[o.day]))  ·  \(TimeBackView.letter(o.cond))  \(r.conds[o.cond])").font(.title3.bold()).foregroundColor(Self.color(o.cond)),
                         at: CGPoint(x: left + 4, y: 14), anchor: .leading)
            } else {
                ctx.draw(Text(Self.short(r.days[last])).font(.title3).foregroundColor(.secondary), at: CGPoint(x: left + 4, y: 14), anchor: .leading)
            }
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
        .overlay(GeometryReader { g in
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 4)
                    .onChanged { v in
                        let a = dragFrom ?? index(v.startLocation.x, width: g.size.width)
                        dragFrom = a
                        let b = index(v.location.x, width: g.size.width)
                        sel = min(a, b)...max(a, b)
                    }
                    .onEnded { _ in dragFrom = nil })
        })
        .animation(.easeOut(duration: 0.2), value: play)
    }
}
