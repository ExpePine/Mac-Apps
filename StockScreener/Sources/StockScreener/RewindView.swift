import SwiftUI

/// ↺ Replay: one stock's row as it was on each of its last N days, played in place in the gainers table.
/// Sheet columns come from the sheet saved that day; delivery / T3 Filter columns are worked out as of the day.
struct Rewind {
    struct Frame { let day: String; let row: SheetRow; let close: Double?; let chg: Double?; let saved: Bool }

    @MainActor static func frames(_ vm: ScreenerViewModel, symbol: String, n: Int) async -> [Frame] {
        guard let label = vm.labelIndex else { return [] }
        let sym = symbol.uppercased()
        let current = vm.table
        let stored = Set(HistoryStore.days())
        let days = Array(stored.union(DeliveryCenter.shared.book.days)).sorted().suffix(n)
        let want = vm.settings.filterColumns.filter { current.index(of: $0) != nil }
        let del = Set(want.filter { ScreenerViewModel.isDeliveryColumn($0) })
        let px = Set(want.filter { ScreenerViewModel.priceT3Names.contains($0) })
        func one(_ t: SheetTable) -> SheetTable {
            SheetTable(headers: t.headers, rows: t.rows.filter { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() == sym },
                       originalHeaders: t.originalHeaders)
        }
        let price = vm.priceBook.series(for: sym)
        let latest = days.last
        var out: [Frame] = []
        for d in days {
            var t: SheetTable
            let saved = stored.contains(d) || d == latest
            if d == latest { t = one(current) }
            else if stored.contains(d), let h = await Task.detached(priority: .userInitiated, operation: { HistoryStore.load(d).flatMap { ScreenerViewModel.align($0, to: current) } }).value {
                t = one(h)
            } else {                                                // no saved sheet: blank sheet cells, keep the symbol
                t = one(current)
                t = SheetTable(headers: t.headers, rows: t.rows.map { r in
                    SheetRow(id: r.id, cells: r.cells.enumerated().map { $0.offset == label ? $0.element : "" },
                             numbers: r.numbers.enumerated().map { $0.offset == label ? $0.element : nil })
                }, originalHeaders: t.originalHeaders)
            }
            if !del.isEmpty { t = await vm.withDeliveryValuesAsync(t, asOf: d, only: del) }
            if !px.isEmpty { t = vm.withPriceT3Values(t, asOf: d, only: px) }
            guard let row = t.rows.first else { continue }
            var close: Double?, chg: Double?
            if let p = price, let i = p.index(onOrBefore: d), p.days[i] == d {
                close = p.closes[i]
                if i > 0, p.closes[i - 1] > 0 { chg = (p.closes[i] / p.closes[i - 1] - 1) * 100 }
            }
            out.append(Frame(day: d, row: row, close: close, chg: chg, saved: saved))
            await Task.yield()
        }
        return out
    }
}

extension Rewind {
    /// Rows of `symbols` as they were on `day`: the sheet saved that day (or blank sheet cells if none was saved),
    /// with your delivery / T3 Filter columns worked out as of that day. Keyed by symbol.
    @MainActor static func dayRows(_ vm: ScreenerViewModel, day d: String, symbols: Set<String>) async -> [String: SheetRow] {
        guard let label = vm.labelIndex, !symbols.isEmpty else { return [:] }
        let current = vm.table
        func pick(_ t: SheetTable) -> SheetTable {
            SheetTable(headers: t.headers, rows: t.rows.filter { symbols.contains($0.text(label).trimmingCharacters(in: .whitespaces).uppercased()) },
                       originalHeaders: t.originalHeaders)
        }
        var t: SheetTable
        if HistoryStore.days().contains(d),
           let h = await Task.detached(priority: .userInitiated, operation: { HistoryStore.load(d).flatMap { ScreenerViewModel.align($0, to: current) } }).value {
            t = pick(h)
        } else {
            let c = pick(current)
            t = SheetTable(headers: c.headers, rows: c.rows.map { r in
                SheetRow(id: r.id, cells: r.cells.enumerated().map { $0.offset == label ? $0.element : "" },
                         numbers: r.numbers.enumerated().map { $0.offset == label ? $0.element : nil })
            }, originalHeaders: c.originalHeaders)
        }
        let want = vm.settings.filterColumns.filter { current.index(of: $0) != nil }
        let del = Set(want.filter { ScreenerViewModel.isDeliveryColumn($0) })
        let px = Set(want.filter { ScreenerViewModel.priceT3Names.contains($0) })
        if !del.isEmpty { t = await vm.withDeliveryValuesAsync(t, asOf: d, only: del, who: "Gainer pages") }
        if !px.isEmpty { t = vm.withPriceT3Values(t, asOf: d, only: px) }
        var out: [String: SheetRow] = [:]
        for r in t.rows { out[r.text(label).trimmingCharacters(in: .whitespaces).uppercased()] = r }
        return out
    }
}

/// The replay controls shown above the gainers table while a stock replays.
struct ReplayState: Equatable {
    var symbol: String
    var frames: [Rewind.Frame] = []
    var idx = 0
    var playing = true
    var loading = true
    var token = 0
    static func == (a: ReplayState, b: ReplayState) -> Bool {
        a.symbol == b.symbol && a.idx == b.idx && a.playing == b.playing && a.loading == b.loading && a.token == b.token && a.frames.count == b.frames.count
    }
    var frame: Rewind.Frame? { frames.indices.contains(idx) ? frames[idx] : nil }
}

struct ReplayBar: View {
    @Binding var state: ReplayState?
    @AppStorage("rewind.days") private var n = 7
    @AppStorage("rewind.secs") private var secs = 1.0
    var body: some View {
        if let s = state {
            HStack(spacing: 8) {
                Text("↺ \(s.symbol)").font(.callout.bold()).foregroundStyle(.teal)
                if s.loading { ProgressView().controlSize(.small); Text("loading \(n) days…").font(.caption) }
                else if let f = s.frame {
                    Text(f.day + (f.saved ? "" : " (no saved sheet: sheet columns blank)")).font(.callout.monospacedDigit())
                    Text("\(s.idx + 1)/\(s.frames.count)").font(.caption).foregroundStyle(.secondary)
                    Button { step(-1) } label: { Image(systemName: "backward.frame") }.disabled(s.idx == 0)
                    Button { state?.playing.toggle(); if s.idx == s.frames.count - 1 { state?.idx = 0 } } label: {
                        Image(systemName: s.playing ? "pause.fill" : "play.fill")
                    }
                    Button { step(1) } label: { Image(systemName: "forward.frame") }.disabled(s.idx == s.frames.count - 1)
                    if s.frames.count > 1 {
                        // drag to scrub through the days (pauses the replay)
                        Text(s.frames.first!.day.suffix(5)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        Slider(value: Binding(get: { Double(state?.idx ?? 0) },
                                              set: { v in state?.playing = false; state?.idx = Int(v.rounded()) }),
                               in: 0...Double(s.frames.count - 1), step: 1)
                            .controlSize(.mini).tint(.teal).frame(minWidth: 160, maxWidth: 520)
                            .help("Drag through the days")
                        Text("today").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Picker("", selection: $n) { ForEach([7, 15, 22, 44, 66], id: \.self) { Text("\($0) days").tag($0) } }.fixedSize()
                Picker("", selection: $secs) { ForEach([0.3, 0.6, 1.0, 2.0, 3.0], id: \.self) { Text("\($0, specifier: "%g") s/day").tag($0) } }.fixedSize()
                Spacer()
                Button { state = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).help("Stop replay (back to today)")
            }
            .controlSize(.small).padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.teal.opacity(0.08))
        }
    }
    private func step(_ d: Int) {
        guard var s = state else { return }
        s.playing = false; s.idx = max(0, min(s.frames.count - 1, s.idx + d)); state = s
    }
}

/// Day pages for the gainers lists: ◀ older / newer ▶, a drag bar over the trading days, and play
/// (pages back a day at a time: yesterday, the day before …). Each page slides in.
struct DayPager: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Binding var older: Bool
    var loading = false
    @AppStorage("pages.secs") private var secs = 1.5
    @State private var playing = false

    var body: some View {
        let days = vm.gainerDays                       // newest first
        let i = vm.gainersDay.flatMap { days.firstIndex(of: $0) } ?? 0
        HStack(spacing: 8) {
            Button { go(i + 1, days) } label: { Image(systemName: "chevron.left") }.disabled(i >= days.count - 1)
                .help("Older day")
            Button { playing.toggle() } label: { Image(systemName: playing ? "pause.fill" : "play.fill") }
                .help("Play the pages back in time, one day at a time")
            Button { go(i - 1, days) } label: { Image(systemName: "chevron.right") }.disabled(i == 0)
                .help("Newer day")
            Text(label(i, days)).font(.callout.monospacedDigit()).frame(width: 190, alignment: .leading)
            if loading { ProgressView().controlSize(.mini).help("Loading that day's values") }
            if days.count > 1 {
                Text(days.last!.suffix(5)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                Slider(value: Binding(get: { Double(days.count - 1 - i) },
                                      set: { v in playing = false; go(days.count - 1 - Int(v.rounded()), days) }),
                       in: 0...Double(days.count - 1), step: 1)
                    .controlSize(.mini).tint(.accentColor).frame(minWidth: 200)
                    .help("Drag through the days")
                Text("latest").font(.caption2).foregroundStyle(.secondary)
            }
            Picker("", selection: $secs) { ForEach([0.5, 1.0, 1.5, 2.0, 3.0], id: \.self) { Text("\($0, specifier: "%g") s/page").tag($0) } }
                .fixedSize()
        }
        .controlSize(.small).padding(.horizontal, 8).padding(.vertical, 4)
        .task(id: "\(playing)|\(i)|\(loading)") {
            guard playing else { return }
            guard i < days.count - 1 else { playing = false; return }
            guard !loading else { return }                         // let the page fill first (restarts when it has)
            try? await Task.sleep(nanoseconds: UInt64(secs * 1e9))
            if !Task.isCancelled, playing { go(i + 1, days) }
        }
    }

    private func go(_ k: Int, _ days: [String]) {
        guard days.indices.contains(k) else { return }
        let cur = vm.gainersDay.flatMap { days.firstIndex(of: $0) } ?? 0
        older = k > cur
        withAnimation(.easeInOut(duration: 0.35)) { vm.gainersDay = k == 0 ? nil : days[k] }
    }

    private func label(_ i: Int, _ days: [String]) -> String {
        guard days.indices.contains(i) else { return "—" }
        let ago = i == 0 ? "latest" : i == 1 ? "previous trading day" : "\(i) trading days back"
        return "\(days[i])  ·  \(ago)"
    }
}
