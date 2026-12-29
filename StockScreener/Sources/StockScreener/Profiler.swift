import SwiftUI
import AppKit
import WebKit
import Darwin

// MARK: - Measuring

/// Where the time and memory go: timed steps (the table pipeline, delivery columns, NSE history…), every job the
/// status strip knows about (with how long it ran), moments the app froze (main thread blocked), and memory —
/// the app itself plus each web page's own process. Shown in the Profiler window.
final class Profiler: @unchecked Sendable {
    static let shared = Profiler()
    let launch = Date()

    struct Stat { var runs = 0; var last = 0.0; var max = 0.0; var total = 0.0; var firstAt = 0.0; var lastAt = 0.0 }
    struct Run: Identifiable { let id = UUID(); let name: String; let start: Double; let seconds: Double; let main: Bool }
    struct Stall: Identifiable { let id = UUID(); let at: Double; let seconds: Double; let busy: String }

    private let lock = NSLock()
    private var _stats: [String: Stat] = [:]
    private var _runs: [Run] = []
    private var _stalls: [Stall] = []
    private var _open: [String: Double] = [:]          // job name → started (seconds since launch)
    private var _busyMain: [String] = []                // timed steps running on the main thread right now

    var since: Double { Date().timeIntervalSince(launch) }

    /// Time a step. Works on any thread.
    @discardableResult
    func measure<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        let main = Thread.isMainThread
        let t0 = since
        if main { lock.lock(); _busyMain.append(name); lock.unlock() }
        defer {
            let dt = since - t0
            lock.lock()
            if main, let i = _busyMain.lastIndex(of: name) { _busyMain.remove(at: i) }
            record(name, start: t0, seconds: dt, main: main)
            lock.unlock()
        }
        return try body()
    }

    /// Jobs reported by the status strip: start / finish.
    func began(_ name: String) { lock.lock(); _open[name] = since; lock.unlock() }
    func ended(_ name: String) {
        lock.lock()
        if let t0 = _open.removeValue(forKey: name) { record(name, start: t0, seconds: since - t0, main: false) }
        lock.unlock()
    }

    private func record(_ name: String, start: Double, seconds: Double, main: Bool) {
        var s = _stats[name] ?? Stat(firstAt: start)
        s.runs += 1; s.last = seconds; s.max = Swift.max(s.max, seconds); s.total += seconds; s.lastAt = start
        _stats[name] = s
        if seconds >= 0.05 {
            _runs.append(Run(name: name, start: start, seconds: seconds, main: main))
            if _runs.count > 400 { _runs.removeFirst(_runs.count - 400) }
        }
    }

    var stats: [String: Stat] { lock.lock(); defer { lock.unlock() }; return _stats }
    var runs: [Run] { lock.lock(); defer { lock.unlock() }; return _runs }
    var stalls: [Stall] { lock.lock(); defer { lock.unlock() }; return _stalls }
    var open: [String: Double] { lock.lock(); defer { lock.unlock() }; return _open }

    // MARK: freezes — a background watchdog pings the main thread every 0.2 s; a late answer = the app was frozen

    private var watching = false
    func startWatchdog() {
        lock.lock(); if watching { lock.unlock(); return }; watching = true; lock.unlock()
        let q = DispatchQueue(label: "profiler.watchdog", qos: .utility)
        func ping() {
            let sent = since
            let sem = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { sem.signal() }
            if sem.wait(timeout: .now() + 0.25) == .timedOut {
                // frozen: note what was running, then wait for the main thread to come back to measure how long
                lock.lock(); let busy = (_busyMain + Array(_open.keys)).joined(separator: ", "); lock.unlock()
                sem.wait()
                let dt = since - sent
                lock.lock()
                _stalls.append(Stall(at: sent, seconds: dt, busy: busy.isEmpty ? "—" : busy))
                if _stalls.count > 300 { _stalls.removeFirst(_stalls.count - 300) }
                lock.unlock()
            }
            q.asyncAfter(deadline: .now() + 0.2) { ping() }
        }
        q.async { ping() }
    }

    // MARK: memory / CPU of a process

    struct Usage { var mb: Double; var cpuSeconds: Double }
    static func usage(_ pid: pid_t) -> Usage? {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard r == 0 else { return nil }
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
        let ticks = Double(info.ri_user_time + info.ri_system_time)
        let ns = ticks * Double(tb.numer) / Double(max(1, tb.denom))
        return Usage(mb: Double(info.ri_phys_footprint) / 1_048_576, cpuSeconds: ns / 1e9)
    }
}

// MARK: - Live sampling for the window

@MainActor final class ProfilerSampler: ObservableObject {
    struct Page: Identifiable { let id: pid_t; var label: String; var mb: Double; var cpu: Double }
    @Published var appMB = 0.0
    @Published var appCPU = 0.0
    @Published var webMB = 0.0
    @Published var pages: [Page] = []
    @Published var history: [(t: Double, app: Double, web: Double)] = []
    private var lastCPU: [pid_t: (Double, Double)] = [:]      // pid → (cpu seconds, wall time)
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.sample() } }
    }
    func stop() { timer?.invalidate(); timer = nil }

    private func cpuPct(_ pid: pid_t, _ u: Profiler.Usage) -> Double {
        let now = Profiler.shared.since
        defer { lastCPU[pid] = (u.cpuSeconds, now) }
        guard let (c0, t0) = lastCPU[pid], now > t0 else { return 0 }
        return max(0, (u.cpuSeconds - c0) / (now - t0) * 100)
    }

    func sample() {
        let me = getpid()
        if let u = Profiler.usage(me) { appMB = u.mb; appCPU = cpuPct(me, u) }
        // each web page's own "Web Content" process (pages can share one)
        var byPid: [pid_t: [String]] = [:]
        let sel = NSSelectorFromString("_webProcessIdentifier")
        for v in PageCounter.pages.allObjects where v.responds(to: sel) {
            guard let n = v.value(forKey: "_webProcessIdentifier") as? NSNumber, n.int32Value > 0 else { continue }
            let host = v.url?.host?.replacingOccurrences(of: "www.", with: "") ?? "chart"
            let what = host.contains("tradingview") ? "TradingView " + (v.url.flatMap { TVRange.symbol(in: $0) } ?? "") : "app chart (\(host))"
            byPid[n.int32Value, default: []].append(what)
        }
        var ps: [Page] = []
        for (pid, labels) in byPid {
            guard let u = Profiler.usage(pid) else { continue }
            ps.append(Page(id: pid, label: labels.joined(separator: ", "), mb: u.mb, cpu: cpuPct(pid, u)))
        }
        pages = ps.sorted { $0.mb > $1.mb }
        webMB = ps.reduce(0) { $0 + $1.mb }
        history.append((Profiler.shared.since, appMB, webMB))
        if history.count > 300 { history.removeFirst(history.count - 300) }
        objectWillChange.send()
    }
}

// MARK: - Window

struct ProfilerView: View {
    @StateObject private var s = ProfilerSampler()
    @State private var tab = 0

    private var p: Profiler { Profiler.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            summary
            MemSparkline(history: s.history).frame(height: 70)
            Picker("", selection: $tab) {
                Text("Jobs & steps").tag(0); Text("Freezes").tag(1); Text("Timeline").tag(2); Text("Web pages").tag(3); Text("Data in memory").tag(4)
            }
            .pickerStyle(.segmented).labelsHidden()
            Group {
                switch tab {
                case 0: jobs
                case 1: freezes
                case 2: timeline
                case 3: webPages
                default: ScrollView { MemoryPanel() }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(14)
        .onAppear { s.start() }
        .onDisappear { s.stop() }
    }

    private var summary: some View {
        let st = p.stalls
        let frozen = st.reduce(0) { $0 + $1.seconds }
        return HStack(spacing: 18) {
            metric("App memory", String(format: "%.0f MB", s.appMB))
            metric("App CPU", String(format: "%.0f%%", s.appCPU))
            metric("Web pages", String(format: "%.0f MB · %ld", s.webMB, s.pages.count))
            metric("Total", String(format: "%.1f GB", (s.appMB + s.webMB) / 1024))
            metric("Open for", Self.dur(p.since))
            metric("Frozen", "\(Self.dur(frozen)) · \(st.count)×")
            Spacer()
            Button("Copy report") { copyReport() }
        }
    }

    private func metric(_ t: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(t).font(.caption).foregroundStyle(.secondary)
            Text(v).font(.title3.bold().monospacedDigit())
        }
    }

    // jobs: running now + finished, slowest first
    private var jobs: some View {
        let open = p.open
        let rows = p.stats.sorted { $0.value.max > $1.value.max }
        return ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    ForEach(["Job / step", "Now", "Last", "Slowest", "Total", "Runs", "First at"], id: \.self) {
                        Text($0).font(.caption.bold()).foregroundStyle(.secondary)
                    }
                }
                ForEach(open.sorted { $0.value < $1.value }, id: \.key) { name, t0 in
                    GridRow {
                        Text(name).bold()
                        Text("running " + Self.dur(p.since - t0)).foregroundStyle(.orange)
                        Text(""); Text(""); Text(""); Text(""); Text("+" + Self.dur(t0))
                    }
                }
                ForEach(rows, id: \.key) { name, x in
                    GridRow {
                        Text(name)
                        Text("")
                        Text(Self.dur(x.last))
                        Text(Self.dur(x.max)).foregroundStyle(x.max > 5 ? Color.red : (x.max > 1 ? Color.orange : Color.primary))
                        Text(Self.dur(x.total))
                        Text("\(x.runs)")
                        Text("+" + Self.dur(x.firstAt)).foregroundStyle(.secondary)
                    }
                }
            }
            .font(.caption.monospacedDigit())
        }
    }

    private var freezes: some View {
        let st = p.stalls.sorted { $0.seconds > $1.seconds }
        return VStack(alignment: .leading, spacing: 6) {
            Text("Moments the app didn't respond (the main thread was busy for more than 0.25 s), longest first — with what was running then.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                    ForEach(st.prefix(150)) { x in
                        GridRow {
                            Text(Self.dur(x.seconds)).bold().foregroundStyle(x.seconds > 2 ? Color.red : Color.orange)
                            Text("at +" + Self.dur(x.at)).foregroundStyle(.secondary)
                            Text(x.busy).lineLimit(2)
                        }
                    }
                }
                .font(.caption.monospacedDigit())
            }
        }
    }

    // a bar per run, along the time since launch
    private var timeline: some View {
        let rs = p.runs
        let end = max(10, p.since)
        let names = Array(Set(rs.map(\.name))).sorted { a, b in
            (rs.first { $0.name == a }?.start ?? 0) < (rs.first { $0.name == b }?.start ?? 0)
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                Text("Every job and step that took ≥ 0.05 s since the app opened (grey = background, orange = blocked the app)")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(names, id: \.self) { n in
                    HStack(spacing: 6) {
                        Text(n).font(.caption).lineLimit(1).frame(width: 190, alignment: .leading)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.secondary.opacity(0.08))
                                ForEach(rs.filter { $0.name == n }) { r in
                                    Rectangle().fill(r.main ? Color.orange : Color.gray)
                                        .frame(width: max(2, g.size.width * CGFloat(r.seconds / end)))
                                        .offset(x: g.size.width * CGFloat(r.start / end))
                                        .help("\(n): \(Self.dur(r.seconds)) at +\(Self.dur(r.start))")
                                }
                            }
                        }
                        .frame(height: 12)
                    }
                }
                HStack { Text("0"); Spacer(); Text("+" + Self.dur(end)) }.font(.caption2).foregroundStyle(.secondary).padding(.leading, 196)
            }
        }
    }

    private var webPages: some View {
        ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text("Process").font(.caption.bold()); Text("Memory").font(.caption.bold())
                    Text("CPU").font(.caption.bold()); Text("Pages").font(.caption.bold())
                }
                .foregroundStyle(.secondary)
                ForEach(s.pages) { pg in
                    GridRow {
                        Text("\(pg.id)").foregroundStyle(.secondary)
                        Text(String(format: "%.0f MB", pg.mb)).bold()
                        Text(String(format: "%.0f%%", pg.cpu))
                        Text(pg.label).lineLimit(2)
                    }
                }
            }
            .font(.caption.monospacedDigit())
            Text("Each web page runs in its own macOS “Web Content” process (Activity Monitor lists them separately). Memory pages free, see Data in memory.")
                .font(.caption2).foregroundStyle(.secondary).padding(.top, 6)
        }
    }

    static func dur(_ s: Double) -> String {
        if s < 1 { return String(format: "%.0f ms", s * 1000) }
        if s < 60 { return String(format: "%.1f s", s) }
        if s < 3600 { return String(format: "%dm %02ds", Int(s) / 60, Int(s) % 60) }
        return String(format: "%dh %02dm", Int(s) / 3600, Int(s) % 3600 / 60)
    }

    private func copyReport() {
        var out = [String(format: "Stock Screener profile · open %@ · app %.0f MB, %.0f%% CPU · web %.0f MB in %ld processes",
                          Self.dur(p.since), s.appMB, s.appCPU, s.webMB, s.pages.count)]
        out.append("\nJOBS (slowest first): name · last · slowest · total · runs · first at")
        for (n, x) in p.stats.sorted(by: { $0.value.max > $1.value.max }) {
            out.append("\(n) · \(Self.dur(x.last)) · \(Self.dur(x.max)) · \(Self.dur(x.total)) · \(x.runs) · +\(Self.dur(x.firstAt))")
        }
        for (n, t0) in p.open { out.append("RUNNING \(n) for \(Self.dur(p.since - t0))") }
        out.append("\nFREEZES (longest first): length · at · running")
        for x in p.stalls.sorted(by: { $0.seconds > $1.seconds }).prefix(40) { out.append("\(Self.dur(x.seconds)) · +\(Self.dur(x.at)) · \(x.busy)") }
        let dc = DeliveryCenter.shared, mb = MultibaggerCenter.shared
        let delPts = dc.book.series.values.reduce(0) { $0 + $1.qty.count }
        let mbPts = mb.book.series.values.reduce(0) { $0 + $1.closes.count }
        out.append("\nDATA IN MEMORY (estimates)")
        out.append(String(format: "NSE delivery history · %ld stocks × %ld days · %.0f MB", dc.book.series.count, dc.book.days.count, Double(delPts) * 42 / 1_048_576))
        out.append(String(format: "5-year multibagger prices · %ld stocks · %.0f MB", mb.book.series.count, Double(mbPts) * 56 / 1_048_576))
        out.append(String(format: "Pine caches · %.0f MB", PineCenter.shared.memoryMB))
        out.append(String(format: "Formula counts lists · %.0f MB", FormulaDaysCenter.shared.memoryMB))
        out.append("Delivery charts kept · \(DeliveryMiniChart.memo.count)")
        out.append("\nWEB PAGES: pid · MB · CPU · pages")
        for pg in s.pages { out.append(String(format: "%d · %.0f · %.0f%% · %@", pg.id, pg.mb, pg.cpu, pg.label)) }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(out.joined(separator: "\n"), forType: .string)
    }
}

/// App memory (blue) and web pages' memory (orange) over the last 5 minutes.
struct MemSparkline: View {
    let history: [(t: Double, app: Double, web: Double)]
    var body: some View {
        Canvas { ctx, size in
            guard history.count > 1 else { return }
            let top = max(100, history.map { $0.app + $0.web }.max() ?? 100)
            let n = CGFloat(history.count - 1)
            func line(_ v: (Double, Double) -> Double, _ c: Color) {
                var path = Path()
                for (i, h) in history.enumerated() {
                    let x = CGFloat(i) / n * size.width
                    let y = size.height - CGFloat(v(h.app, h.web) / top) * (size.height - 12)
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(path, with: .color(c), lineWidth: 1.5)
            }
            line({ a, w in a + w }, Color.orange)
            line({ a, _ in a }, Color.blue)
            ctx.draw(Text(String(format: "%.0f MB", top)).font(.caption2), at: CGPoint(x: 30, y: 6))
            ctx.draw(Text("app").font(.caption2).foregroundColor(.blue), at: CGPoint(x: size.width - 60, y: 6))
            ctx.draw(Text("+ web pages").font(.caption2).foregroundColor(.orange), at: CGPoint(x: size.width - 20 - 30, y: 18))
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
    }
}
