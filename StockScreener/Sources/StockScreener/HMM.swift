import SwiftUI
import AppKit

// MARK: - Hidden Markov model of daily price + delivery behaviour
//
// One model for all stocks: every day of every stock is described by 5 numbers (below), the model learns 3 hidden
// states that explain them (Baum–Welch, Gaussian emissions with diagonal covariance) and how likely each state is
// to follow each other one (the transition matrix). The window draws the states as circles with arrows.

/// What the model sees each day.
enum HMMFeatures {
    static let names = ["Return", "Volatility", "Volume vs 20d", "Delivery vs 20d", "Delivery %"]
    static let count = 5
    static let warmup = 21

    /// Feature rows for days `warmup…` of a series (index into s.days = row + warmup).
    static func rows(_ s: DeliverySeries) -> [[Double]] {
        let n = min(s.close.count, s.qty.count, s.per.count)
        guard n > warmup + 5 else { return [] }
        var ret = [Double](repeating: 0, count: n)
        var traded = [Double](repeating: 0, count: n)
        for i in 0..<n {
            if i > 0, s.close[i] > 0, s.close[i - 1] > 0 { ret[i] = max(-0.25, min(0.25, log(s.close[i] / s.close[i - 1]))) }
            traded[i] = s.per[i] > 0 ? s.qty[i] / (s.per[i] / 100) : s.qty[i]
        }
        var out: [[Double]] = []
        out.reserveCapacity(n - warmup)
        for i in warmup..<n {
            let w = ret[(i - 9)...i]
            let m = w.reduce(0, +) / 10
            var ss: Double = 0
            for x in w { let e: Double = x - m; ss += e * e }
            let vol = sqrt(ss / 10)
            let avgT = traded[(i - 20)..<i].reduce(0, +) / 20
            let avgQ = s.qty[(i - 20)..<i].reduce(0, +) / 20
            let vr = avgT > 0 && traded[i] > 0 ? max(-4, min(4, log(traded[i] / avgT))) : 0
            let dr = avgQ > 0 && s.qty[i] > 0 ? max(-4, min(4, log(s.qty[i] / avgQ))) : 0
            out.append([ret[i], vol, vr, dr, max(0, min(1, s.per[i] / 100))])
        }
        return out
    }
}

struct HMMModel: Codable {
    var k: Int
    var start: [Double]
    var trans: [[Double]]          // trans[i][j] = P(next = j | now = i)
    var mean: [[Double]]           // raw feature units
    var vari: [[Double]]
    var share: [Double] = []       // share of all days in each state
    var next22: [Double] = []      // average % change over the following 22 trading days
    var nowCount: [Int] = []       // stocks whose last day is in each state
    var trainedAt = Date()
    var stocks = 0, days = 0, iterations = 0
    var logLik = 0.0

    /// Order states by average return so 0 = falling, last = rising.
    mutating func sortByReturn() {
        let o = (0..<k).sorted { mean[$0][0] < mean[$1][0] }
        start = o.map { start[$0] }
        trans = o.map { i in o.map { trans[i][$0] } }
        mean = o.map { mean[$0] }; vari = o.map { vari[$0] }
    }

    func name(_ i: Int) -> String {
        if k == 3 { return ["Falling", "Sideways", "Rising"][i] }
        return "State \(i + 1)"
    }
    func color(_ i: Int) -> Color {
        if k == 3 { return [Color.red, Color.gray, Color.green][i] }
        return [Color.red, .orange, .gray, .teal, .green, .blue][i % 6]
    }
    /// Expected days in a state before leaving it.
    func duration(_ i: Int) -> Double { 1 / max(1e-6, 1 - trans[i][i]) }

    // log N(x | mean, var) with diagonal covariance
    func logEmit(_ x: [Double], _ s: Int) -> Double {
        var l = 0.0
        for d in 0..<x.count {
            let v: Double = max(vari[s][d], 1e-8)
            let e: Double = x[d] - mean[s][d]
            let term: Double = log(2 * Double.pi * v) + e * e / v
            l -= 0.5 * term
        }
        return l
    }

    /// Most likely state path (Viterbi).
    func viterbi(_ xs: [[Double]]) -> [Int] {
        guard !xs.isEmpty else { return [] }
        let lt = trans.map { $0.map { log(max($0, 1e-12)) } }
        var dp = (0..<k).map { log(max(start[$0], 1e-12)) + logEmit(xs[0], $0) }
        var back = [[Int]](repeating: [Int](repeating: 0, count: k), count: xs.count)
        for t in 1..<xs.count {
            var nd = [Double](repeating: -.infinity, count: k)
            for j in 0..<k {
                var best = -Double.infinity, arg = 0
                for i in 0..<k { let v = dp[i] + lt[i][j]; if v > best { best = v; arg = i } }
                nd[j] = best + logEmit(xs[t], j); back[t][j] = arg
            }
            dp = nd
        }
        var path = [Int](repeating: 0, count: xs.count)
        path[xs.count - 1] = (0..<k).max { dp[$0] < dp[$1] } ?? 0
        if xs.count > 1 { for t in stride(from: xs.count - 1, to: 0, by: -1) { path[t - 1] = back[t][path[t]] } }
        return path
    }
}

enum HMMTrainer {
    /// Baum–Welch over many sequences (one per stock), scaled forward–backward.
    static func train(_ seqs: [[[Double]]], k: Int, iterations: Int, progress: @escaping (Int, Double) -> Void) -> HMMModel {
        let dim = HMMFeatures.count
        // start: split days into k groups by return
        let all = seqs.flatMap { $0 }
        let sorted = all.sorted { $0[0] < $1[0] }
        var mean = [[Double]](), vari = [[Double]]()
        for s in 0..<k {
            let part = sorted[(sorted.count * s / k)..<(sorted.count * (s + 1) / k)]
            let cnt = Double(max(1, part.count))
            var m = [Double](repeating: 0, count: dim), v = [Double](repeating: 0, count: dim)
            for x in part { for d in 0..<dim { m[d] += x[d] } }
            for d in 0..<dim { m[d] /= cnt }
            for x in part { for d in 0..<dim { let e: Double = x[d] - m[d]; v[d] += e * e } }
            for d in 0..<dim { v[d] = max(1e-6, v[d] / cnt) }
            mean.append(m); vari.append(v)
        }
        var model = HMMModel(k: k, start: [Double](repeating: 1 / Double(k), count: k),
                             trans: (0..<k).map { i in (0..<k).map { $0 == i ? 0.9 : 0.1 / Double(k - 1) } },
                             mean: mean, vari: vari)
        for it in 0..<iterations {
            // E-step: each sequence is independent → split them over up to 6 cores (fixed chunks, merged in
            // order, so a run gives the same result every time; sums can differ from one core in the last digits)
            struct Acc {
                var sumStart: [Double], sumTrans: [[Double]], sumG: [Double], sumX: [[Double]], sumXX: [[Double]], ll = 0.0
                init(k: Int, dim: Int, seed: Bool) {
                    sumStart = [Double](repeating: seed ? 1e-6 : 0, count: k)
                    sumTrans = [[Double]](repeating: [Double](repeating: seed ? 1e-6 : 0, count: k), count: k)
                    sumG = [Double](repeating: seed ? 1e-9 : 0, count: k)
                    sumX = [[Double]](repeating: [Double](repeating: 0, count: dim), count: k)
                    sumXX = [[Double]](repeating: [Double](repeating: 0, count: dim), count: k)
                }
                mutating func add(_ o: Acc) {
                    for s in sumStart.indices {
                        sumStart[s] += o.sumStart[s]; sumG[s] += o.sumG[s]
                        for j in sumTrans[s].indices { sumTrans[s][j] += o.sumTrans[s][j] }
                        for d in sumX[s].indices { sumX[s][d] += o.sumX[s][d]; sumXX[s][d] += o.sumXX[s][d] }
                    }
                    ll += o.ll
                }
            }
            let model0 = model
            let work = seqs.filter { $0.count > 2 }
            let parts = Par.map(min(6, max(1, work.count)), workers: 6) { w -> Acc in
                let model = model0
                var acc = Acc(k: k, dim: dim, seed: false)
                var q = w
                while q < work.count {
                    let xs = work[q]; q += min(6, max(1, work.count))
                    var ll = 0.0
                    do {
                let T = xs.count
                var b = [[Double]](repeating: [Double](repeating: 0, count: k), count: T)
                for t in 0..<T {
                    let l = (0..<k).map { model.logEmit(xs[t], $0) }
                    let mx = l.max() ?? 0
                    for s in 0..<k { b[t][s] = exp(l[s] - mx) }
                    ll += mx
                }
                var a = [[Double]](repeating: [Double](repeating: 0, count: k), count: T)
                var c = [Double](repeating: 1, count: T)
                for s in 0..<k { a[0][s] = model.start[s] * b[0][s] }
                c[0] = max(1e-300, a[0].reduce(0, +)); for s in 0..<k { a[0][s] /= c[0] }
                for t in 1..<T {
                    for j in 0..<k {
                        var v = 0.0
                        for i in 0..<k { v += a[t - 1][i] * model.trans[i][j] }
                        a[t][j] = v * b[t][j]
                    }
                    c[t] = max(1e-300, a[t].reduce(0, +)); for s in 0..<k { a[t][s] /= c[t] }
                }
                for t in 0..<T { ll += log(c[t]) }
                var beta = [Double](repeating: 1, count: k)
                for t in stride(from: T - 1, through: 0, by: -1) {
                    // gamma
                    var g = (0..<k).map { a[t][$0] * beta[$0] }
                    let gs = max(1e-300, g.reduce(0, +)); g = g.map { $0 / gs }
                    for s in 0..<k {
                        acc.sumG[s] += g[s]
                        for d in 0..<dim { acc.sumX[s][d] += g[s] * xs[t][d]; acc.sumXX[s][d] += g[s] * xs[t][d] * xs[t][d] }
                    }
                    if t == 0 { for s in 0..<k { acc.sumStart[s] += g[s] } ; break }
                    // xi(t-1, t)
                    var xiSum = 0.0
                    var xi = [[Double]](repeating: [Double](repeating: 0, count: k), count: k)
                    for i in 0..<k { for j in 0..<k { let v = a[t - 1][i] * model.trans[i][j] * b[t][j] * beta[j]; xi[i][j] = v; xiSum += v } }
                    if xiSum > 0 { for i in 0..<k { for j in 0..<k { acc.sumTrans[i][j] += xi[i][j] / xiSum } } }
                    // beta(t-1)
                    var nb = [Double](repeating: 0, count: k)
                    for i in 0..<k { var v = 0.0; for j in 0..<k { v += model.trans[i][j] * b[t][j] * beta[j] }; nb[i] = v / c[t] }
                    let ns = nb.reduce(0, +); beta = ns > 0 ? nb.map { $0 / ns * Double(k) } : [Double](repeating: 1, count: k)
                }
            
                    }
                    acc.ll += ll
                }
                return acc
            }
            var tot = Acc(k: k, dim: dim, seed: true)
            for p in parts { if let p { tot.add(p) } }
            let sumStart = tot.sumStart, sumTrans = tot.sumTrans, sumG = tot.sumG, sumX = tot.sumX, sumXX = tot.sumXX, ll = tot.ll
            let ss = sumStart.reduce(0, +)
            model.start = sumStart.map { $0 / ss }
            model.trans = sumTrans.map { row in let r = row.reduce(0, +); return row.map { $0 / r } }
            for s in 0..<k {
                model.mean[s] = (0..<dim).map { sumX[s][$0] / sumG[s] }
                model.vari[s] = (0..<dim).map { max(1e-6, sumXX[s][$0] / sumG[s] - model.mean[s][$0] * model.mean[s][$0]) }
            }
            model.logLik = ll
            model.iterations = it + 1
            progress(it + 1, ll)
        }
        model.sortByReturn()
        return model
    }
}

@MainActor final class HMMCenter: ObservableObject {
    static let shared = HMMCenter()
    @Published private(set) var model: HMMModel?
    @Published private(set) var running = false
    @Published private(set) var progress = ""
    @Published var symbol = ""
    @Published private(set) var path: [(day: String, state: Int, close: Double)] = []

    private static var url: URL { AppFolders.base.appendingPathComponent("hmm_model.json") }
    private var task: Task<Void, Never>?

    init() {
        if let d = try? Data(contentsOf: Self.url) { model = try? JSONDecoder().decode(HMMModel.self, from: d) }
    }

    /// Trains on up to `maxStocks` stocks × their last `lastDays` days of NSE delivery history.
    func train(maxStocks: Int = 400, lastDays: Int = 300, iterations: Int = 25) {
        guard !running else { return }
        let book = DeliveryCenter.shared.book
        guard !book.series.isEmpty else { progress = "NSE delivery data isn't loaded yet."; return }
        running = true; progress = "Preparing…"
        // the most traded stocks (by average delivered value) with enough history
        let picks: [DeliverySeries] = book.series.values
            .filter { $0.days.count > HMMFeatures.warmup + 60 }
            .map { s -> (DeliverySeries, Double) in
                let n = min(60, s.close.count)
                var tot: Double = 0
                for (q, c) in zip(s.qty.suffix(n), s.close.suffix(n)) { tot += q * c }
                return (s, tot / Double(max(1, n)))
            }
            .sorted { $0.1 > $1.1 }.prefix(maxStocks).map(\.0)
        let all: [DeliverySeries] = Array(book.series.values)
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let seqs = picks.map { Array(HMMFeatures.rows($0).suffix(lastDays)) }.filter { $0.count > 30 }
            var days = 0
            for q in seqs { days += q.count }
            var m = HMMTrainer.train(seqs, k: 3, iterations: iterations) { it, ll in
                Task { @MainActor in self?.progress = "Training · step \(it)/\(iterations) · fit \(Int(ll))" }
            }
            m.stocks = seqs.count; m.days = days; m.trainedAt = Date()
            // what each state looks like afterwards: share of days, next-22-day change, stocks in it now
            var share = [Double](repeating: 0, count: m.k), next = [Double](repeating: 0, count: m.k), nextN = [Double](repeating: 0, count: m.k)
            var now = [Int](repeating: 0, count: m.k)
            for s in all {
                let rows = HMMFeatures.rows(s)
                guard rows.count > 30 else { continue }
                let from = max(0, rows.count - lastDays)
                let p = m.viterbi(Array(rows[from...]))
                if let last = p.last { now[last] += 1 }
                for (t, st) in p.enumerated() {
                    share[st] += 1
                    let i = from + t + HMMFeatures.warmup
                    if i + 22 < s.close.count, s.close[i] > 0 { next[st] += (s.close[i + 22] / s.close[i] - 1) * 100; nextN[st] += 1 }
                }
            }
            let tot = max(1, share.reduce(0, +))
            m.share = share.map { $0 / tot }
            m.next22 = (0..<m.k).map { nextN[$0] > 0 ? next[$0] / nextN[$0] : 0 }
            m.nowCount = now
            let done = m
            await MainActor.run {
                guard let self else { return }
                self.model = done; self.running = false
                self.progress = "Trained on \(done.stocks) stocks · \(done.days) stock-days"
                try? FileManager.default.createDirectory(at: AppFolders.base, withIntermediateDirectories: true)
                if let d = try? JSONEncoder().encode(done) { try? d.write(to: Self.url) }
                self.show(self.symbol)
            }
        }
    }

    /// The state of each of the stock's last ~250 days.
    func show(_ sym: String) {
        symbol = sym.uppercased().trimmingCharacters(in: .whitespaces)
        guard let m = model, let s = DeliveryCenter.shared.book.series[symbol] else { path = []; return }
        let rows = HMMFeatures.rows(s)
        let from = max(0, rows.count - 250)
        let p = m.viterbi(Array(rows[from...]))
        path = p.enumerated().map { t, st in
            let i = from + t + HMMFeatures.warmup
            return (s.days[i], st, s.close[i])
        }
    }
}

// MARK: - Window

struct HMMView: View {
    @ObservedObject private var c = HMMCenter.shared
    @State private var sym = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let m = c.model {
                HStack(alignment: .top, spacing: 16) {
                    HMMDiagram(model: m).frame(minWidth: 420, minHeight: 360)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(0..<m.k, id: \.self) { stateCard(m, $0) }
                    }
                    .frame(width: 330)
                }
                Divider()
                stockStrip(m)
            } else {
                Spacer()
                Text("No model yet — press Train. It learns from the NSE delivery history of your 400 most-traded stocks (about a minute).")
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(14)
    }

    private var header: some View {
        HStack {
            Text("Hidden Markov model — price + delivery, all stocks").font(.headline)
            Spacer()
            if c.running { ProgressView().controlSize(.small) }
            Text(c.progress).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Button(c.model == nil ? "Train" : "Retrain") { c.train() }.disabled(c.running)
                .help("Learns 3 hidden states from each day's return, volatility, volume vs 20-day average, delivery vs 20-day average and delivery %")
        }
    }

    private func stateCard(_ m: HMMModel, _ i: Int) -> some View {
        let mu = m.mean[i]
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Circle().fill(m.color(i)).frame(width: 10, height: 10)
                Text(m.name(i)).font(.subheadline.bold())
                Spacer()
                Text(String(format: "%.0f%% of days", (m.share.indices.contains(i) ? m.share[i] : 0) * 100)).font(.caption).foregroundStyle(.secondary)
            }
            Group {
                Text(String(format: "Return %+.2f%%/day · volatility %.1f%%", (exp(mu[0]) - 1) * 100, mu[1] * 100))
                Text(String(format: "Volume ×%.2f · delivery ×%.2f of 20-day avg · delivery %.0f%%", exp(mu[2]), exp(mu[3]), mu[4] * 100))
                Text(String(format: "Lasts ~%.1f days · stays %.0f%% each day", m.duration(i), m.trans[i][i] * 100))
                if m.next22.indices.contains(i) {
                    Text(String(format: "Next 22 days afterwards: %+.1f%% on average", m.next22[i]))
                        .foregroundStyle(m.next22[i] >= 0 ? Color.green : Color.red)
                }
                if m.nowCount.indices.contains(i) { Text("\(m.nowCount[i]) stocks in it now") }
            }
            .font(.caption.monospacedDigit())
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(m.color(i).opacity(0.08)))
    }

    private func stockStrip(_ m: HMMModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Stock").font(.subheadline.bold())
                TextField("SYMBOL", text: $sym).frame(width: 140).textFieldStyle(.roundedBorder)
                    .onSubmit { c.show(sym) }
                Button("Show") { c.show(sym) }
                if let last = c.path.last {
                    let run = c.path.reversed().prefix { $0.state == last.state }.count
                    Text("now: \(m.name(last.state)) for \(run) day\(run == 1 ? "" : "s")").font(.caption.bold()).foregroundStyle(m.color(last.state))
                }
                Spacer()
            }
            if !c.path.isEmpty { HMMStrip(model: m, path: c.path).frame(height: 90) }
            else if !c.symbol.isEmpty { Text("No NSE delivery history for \(c.symbol)").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// Circles for the states, arrows for moving between them (thicker = more likely), loops for staying.
struct HMMDiagram: View {
    let model: HMMModel

    static func at(_ p: CGPoint, _ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: p.x + dx, y: p.y + dy) }

    var body: some View {
        Canvas { ctx, size in
            let k = model.k
            let cx = size.width / 2, cy = size.height / 2 + 10
            let R = min(size.width, size.height) * 0.32, r: CGFloat = 46
            var pts: [CGPoint] = []
            for i in 0..<k {
                let a: Double = -Double.pi / 2 + Double(i) * 2 * Double.pi / Double(k)
                pts.append(CGPoint(x: cx + R * CGFloat(cos(a)), y: cy + R * CGFloat(sin(a))))
            }
            // arrows between states (curved, so i→j and j→i don't overlap)
            for i in 0..<k { for j in 0..<k where i != j {
                let p = model.trans[i][j]
                let a = pts[i], b = pts[j]
                let dx = b.x - a.x, dy = b.y - a.y, len = max(1, hypot(dx, dy))
                let ux = dx / len, uy = dy / len, nx = -uy, ny = ux
                let s = Self.at(a, ux * r + nx * 10, uy * r + ny * 10)
                let e = Self.at(b, nx * 10 - ux * (r + 4), ny * 10 - uy * (r + 4))
                let mid = Self.at(s, (e.x - s.x) / 2, (e.y - s.y) / 2)
                let ctrl = Self.at(mid, nx * 28, ny * 28)
                var path = Path(); path.move(to: s); path.addQuadCurve(to: e, control: ctrl)
                let w = 1 + CGFloat(p) * 30
                ctx.stroke(path, with: .color(Color.secondary.opacity(0.35 + min(0.6, p * 4))), lineWidth: min(8, w))
                // arrow head
                let hx = e.x - ctrl.x, hy = e.y - ctrl.y, hl = max(1, hypot(hx, hy))
                let tx: CGFloat = hx / hl, ty: CGFloat = hy / hl
                let back = Self.at(e, -tx * 10, -ty * 10)
                var head = Path()
                head.move(to: e)
                head.addLine(to: Self.at(back, -ty * 5, tx * 5))
                head.addLine(to: Self.at(back, ty * 5, -tx * 5))
                head.closeSubpath()
                ctx.fill(head, with: .color(Color.secondary))
                let lp = Self.at(mid, nx * 22, ny * 22)
                ctx.draw(Text(String(format: "%.1f%%", p * 100)).font(.caption2.monospacedDigit().bold()), at: lp)
            } }
            // states + self loops
            for i in 0..<k {
                let p = pts[i]
                let ox: CGFloat = p.x - cx, oy: CGFloat = p.y - cy
                let ol: CGFloat = max(1, hypot(ox, oy))
                let ux: CGFloat = ox / ol, uy: CGFloat = oy / ol
                let lc = Self.at(p, ux * (r + 16), uy * (r + 16))
                ctx.stroke(Path(ellipseIn: CGRect(x: lc.x - 18, y: lc.y - 18, width: 36, height: 36)),
                           with: .color(model.color(i).opacity(0.7)), lineWidth: 2)
                ctx.draw(Text(String(format: "stay %.0f%%", model.trans[i][i] * 100)).font(.caption2.bold()),
                         at: Self.at(p, ux * (r + 50), uy * (r + 50)))
                let circle = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
                ctx.fill(circle, with: .color(model.color(i).opacity(0.85)))
                ctx.draw(Text(model.name(i)).font(.callout.bold()).foregroundColor(.white), at: CGPoint(x: p.x, y: p.y - 7))
                ctx.draw(Text(String(format: "%+.2f%%/d", (exp(model.mean[i][0]) - 1) * 100)).font(.caption2.monospacedDigit()).foregroundColor(.white),
                         at: CGPoint(x: p.x, y: p.y + 10))
            }
        }
    }
}

/// The stock's close with each day's state as a coloured band underneath.
struct HMMStrip: View {
    let model: HMMModel
    let path: [(day: String, state: Int, close: Double)]

    var body: some View {
        Canvas { ctx, size in
            guard path.count > 1 else { return }
            let n = CGFloat(path.count), w = size.width / n
            let band: CGFloat = 16
            for (t, p) in path.enumerated() {
                ctx.fill(Path(CGRect(x: CGFloat(t) * w, y: size.height - band, width: w + 0.5, height: band)),
                         with: .color(model.color(p.state).opacity(0.85)))
            }
            let cs = path.map(\.close).filter { $0 > 0 }
            guard let lo = cs.min(), let hi = cs.max(), hi > lo else { return }
            let h = size.height - band - 6
            var line = Path()
            for (t, p) in path.enumerated() where p.close > 0 {
                let frac = CGFloat((p.close - lo) / (hi - lo))
                let pt = CGPoint(x: (CGFloat(t) + 0.5) * w, y: h - frac * h + 2)
                if line.isEmpty { line.move(to: pt) } else { line.addLine(to: pt) }
            }
            ctx.stroke(line, with: .color(Color.primary.opacity(0.8)), lineWidth: 1.2)
            ctx.draw(Text(String(path.first!.day.suffix(5))).font(.caption2), at: CGPoint(x: 22, y: size.height - band - 8))
            ctx.draw(Text(String(path.last!.day.suffix(5))).font(.caption2), at: CGPoint(x: size.width - 22, y: size.height - band - 8))
        }
    }
}
