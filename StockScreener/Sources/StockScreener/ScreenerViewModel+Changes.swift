import Foundation

extension ScreenerViewModel {

    /// Stored days older than the live data, newest first (what the Changes screen can compare with).
    var changeDayOptions: [String] {
        let live = HistoryStore.dayKey(dataDay(of: table))
        return historyDays.filter { $0 < live }.reversed()
    }

    /// "By stock" columns: the ones you picked, else the Filter screen's columns (without the stock name).
    var changeWatchColumnIndices: [Int] {
        let picked = settings.changeWatchColumns.compactMap { table.index(of: $0) }
        let cols = settings.changeWatchColumns.isEmpty ? filterColumnIndices : picked
        return cols.filter { $0 != labelIndex }
    }

    /// The close column for price alerts: D_close, else a column named like "close".
    var closeColumnName: String {
        if let i = table.index(of: "D_close") { return headers[i] }
        return headers.first { $0.lowercased().contains("close") } ?? headers.first ?? ""
    }

    /// Manual alerts (rules for one stock).
    var manualAlerts: [BuyTrigger] { settings.buyTriggers.filter { !$0.symbol.isEmpty } }

    /// Adds a one-stock alert, e.g. D_close > 1250 for TATAMOTORS.
    func addManualAlert(symbol: String, column: String, op: RuleOperator, value: String, email: Bool) {
        var rule = BuyTrigger(isEnabled: true, name: "\(symbol): \(column) \(op.rawValue) \(value)")
        rule.symbol = symbol
        rule.filter = FilterGroup(conditions: [FilterCondition(column: column, op: op, value: value)])
        rule.sendEmail = email
        rule.alertInApp = true
        settings.buyTriggers.append(rule)
    }

    /// A stored day's table with the delivery columns (DLVR / Safety / DQ_PRANK) as they were on that day.
    /// Every column the app computes from NSE delivery data (stored snapshots hold only the sheet, so these are
    /// empty for past days until recomputed here).
    static let deliveryColumnNames = ["DLVR", "Safety", "DQ_PRANK", "JUMP", "DELSMA", "STREAK", "t3Color", "HI/T3",
                                      "DAYS_DELSMA", "DELSMAC", "DEL2", "DEL2C", "C/DL2C", "NSE_SERIES", "DEAL_PRANK", "STEEP_Z", "Z_PRANK", "Z_PRANK_DAYS", "HI_CHG", "HI_CHG_DAYS",
                                      "DELIV_LINE", "DELIV_HIGH", "DELIV_SMA22", "DELIV_SMA66", "DELIV_PRANK", "DELIV_PCT",
                                      "DEAL_BUY", "DEAL_SELL", "DEAL_NET", "DEALSIZE", "HI_RATIO", "LINE_GROW", "LINE_GROW_5", "LINE_GROW_10", "LINE_GROW_20", "LINE_GROW_30", "LINE_GROW_44", "LINE_GROW_66", "LINE_GROW_100", "HI_STEPS", "HI_CLIMB", "LINE_STEPS", "LINE_CLIMB", "PRESSURE", "LINE_STEPS_PRANK", "PRICE_LINE_PR", "LINE_CLIMB_PRANK", "PRICE_CHANGE_PRANK", "VD", "VDP", "VOLSMA", "JMP", "JP", "CP", "JPD", "CAP_C", "CAPM"]
    static func isDeliveryColumn(_ h: String) -> Bool {
        var base = h.hasSuffix(" (NSE)") ? String(h.dropLast(6)) : h
        if base.hasPrefix("M_") || base.hasPrefix("W_") { base = String(base.dropFirst(2)) }   // monthly / weekly versions (M_DELSMA, W_DELSMA …)
        return deliveryColumnNames.contains(base) || PineColumns.shared.has(h)
    }

    /// The last NSE trading day of the month before `day`'s month (M_ columns hold the values on that day).
    static func monthEnd(before day: String) -> String? {
        let first = String(day.prefix(7)) + "-01"
        return DeliveryCenter.shared.book.days.last { $0 < first }
    }

    /// The Monday of `day`'s week (weeks run Monday–Friday), "yyyy-MM-dd".
    nonisolated static func weekStart(_ day: String) -> String {
        // plain arithmetic on the date (no formatter: this runs for every bar of every delivery chart)
        let p = day.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return day }
        func days(_ y: Int, _ m: Int, _ d: Int) -> Int {          // days since 1970-01-01 (civil calendar)
            let y2 = m <= 2 ? y - 1 : y
            let era = (y2 >= 0 ? y2 : y2 - 399) / 400
            let yoe = y2 - era * 400
            let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            return era * 146097 + doe - 719468
        }
        func civil(_ z0: Int) -> (Int, Int, Int) {
            let z = z0 + 719468
            let era = (z >= 0 ? z : z - 146096) / 146097
            let doe = z - era * 146097
            let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
            let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
            let mp = (5 * doy + 2) / 153
            let d = doy - (153 * mp + 2) / 5 + 1
            let m = mp < 10 ? mp + 3 : mp - 9
            return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
        }
        let z = days(p[0], p[1], p[2])
        let back = ((z + 3) % 7 + 7) % 7                          // 1970-01-01 was a Thursday → Monday = 0
        let (y, m, d) = civil(z - back)
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// The last NSE trading day of the week before `day`'s week (W_ columns hold the values on that day).
    static func weekEnd(before day: String) -> String? {
        let first = weekStart(day)
        return DeliveryCenter.shared.book.days.last { $0 < first }
    }

    static func periodEnd(_ prefix: String, before day: String) -> String? {
        prefix == "W_" ? weekEnd(before: day) : monthEnd(before: day)
    }

    static let periodPrefixes = ["M_", "W_"]

    /// Fills the M_ columns (M_DELSMA, M_Z_PRANK …) with each delivery column's value at the end of the last
    /// completed month before `day` — a month's figure stays fixed through the next month, like a monthly chart's
    /// closed bar.
    /// …and the W_ columns the same way from the last completed week.
    func fillMonthColumns(_ t: SheetTable, day: String, only: Set<String>? = nil) -> SheetTable {
        var out = t
        for p in Self.periodPrefixes where only.map({ o in o.contains { $0.hasPrefix(p) } }) ?? true {
            out = fillPeriodColumns(out, day: day, prefix: p)
        }
        return out
    }

    private func fillPeriodColumns(_ t: SheetTable, day: String, prefix: String) -> SheetTable {
        let mIdx = t.headers.enumerated().filter { $0.element.hasPrefix(prefix) && Self.isDeliveryColumn($0.element) }
        guard !mIdx.isEmpty, let label = labelIndex ?? (t.headers.isEmpty ? nil : 0) else { return t }
        guard let me = Self.periodEnd(prefix, before: day) else { return t }
        // the same table on the month-end day (memoised: every day of a month uses the same month-end)
        let key = me + "|" + mIdx.map(\.element).joined(separator: ",")
        var bySym: [String: [String: (String, Double?)]]
        if let m = monthMemo[key] { bySym = m } else {
            let base = withDeliveryValues(t, asOf: me, monthCols: false)
            bySym = [:]
            for r in base.rows {
                let sym = r.text(label).trimmingCharacters(in: .whitespaces).uppercased()
                var m: [String: (String, Double?)] = [:]
                for (i, h) in base.headers.enumerated() where Self.isDeliveryColumn(h) && !h.hasPrefix("M_") && !h.hasPrefix("W_") && i < r.cells.count {
                    m[h] = (r.cells[i], i < r.numbers.count ? r.numbers[i] : nil)
                }
                bySym[sym] = m
            }
            if monthMemo.count > 60 { monthMemo = [:] }
            monthMemo[key] = bySym
        }
        let rows = t.rows.map { r -> SheetRow in
            var cells = r.cells, nums = r.numbers
            let m = bySym[r.text(label).trimmingCharacters(in: .whitespaces).uppercased()] ?? [:]
            for (i, h) in mIdx where i < cells.count {
                let baseName = String(h.dropFirst(2))
                let v = m[baseName] ?? m[baseName + " (NSE)"]
                cells[i] = v?.0 ?? ""
                if i < nums.count { nums[i] = v?.1 ?? nil }
            }
            return SheetRow(id: r.id, cells: cells, numbers: nums)
        }
        return SheetTable(headers: t.headers, rows: rows, originalHeaders: t.originalHeaders)
    }

    /// Your Pine scripts' Filter columns (PineCenter), on the sheet's data day.
    func withPineColumns(_ t: SheetTable) -> SheetTable {
        let names = PineColumns.shared.names
        let pc = PineCenter.shared
        if pc.vm == nil { pc.vm = self }
        if names.isEmpty {
            if !pc.autoStarted, !MenuLayout.hidden.contains("pine"), !DeliveryCenter.shared.storedDays.isEmpty, pc.scripts.contains(where: { s in s.enabled && s.outputs.values.contains { $0.filter } }) {
                pc.autoStarted = true
                DispatchQueue.main.async { pc.computeColumns() }
            }
            return t
        }
        guard let label = t.index(of: settings.labelColumn) ?? (t.headers.isEmpty ? nil : 0) else { return t }
        let day = HistoryStore.dayKey(dataDay(of: t))
        let rows = t.rows.map { row -> SheetRow in
            let sym = row.text(label).trimmingCharacters(in: .whitespaces).uppercased()
            var cells = row.cells, nums = row.numbers
            for n in names {
                let v = PineColumns.shared.value(n, sym, day)
                cells.append(v.map { String(format: abs($0) >= 1000 ? "%.0f" : "%.3f", $0) } ?? "")
                nums.append(v)
            }
            return SheetRow(id: row.id, cells: cells, numbers: nums)
        }
        return SheetTable(headers: t.headers + names, rows: rows, originalHeaders: t.originalHeaders + names)
    }

    /// The delivery columns as they were on `day` (C/DL2C = that day's close ÷ that day's DEL2C).
    /// `only`: just these columns (a formula's) are recalculated — the rest keep whatever the table had.
    /// withDeliveryValues with its costly part (every stock's delivery columns for that day) done off the main
    /// thread — for the studies that walk through many days (the screen stays responsive meanwhile).
    func withDeliveryValuesAsync(_ t: SheetTable, asOf day: String, monthCols: Bool = true, only: Set<String>? = nil,
                                 who: String = "", background: Bool = false) async -> SheetTable {
        let dc = DeliveryCenter.shared
        guard !dc.storedDays.isEmpty, let label = labelIndex else { return t }
        let names = t.headers.filter { Self.isDeliveryColumn($0) && (only?.contains($0) ?? true) }
            .map { $0.hasSuffix(" (NSE)") ? String($0.dropLast(6)) : $0 }
        guard !names.isEmpty else { return t }
        let extras = names.contains { ["STEEP_Z", "Z_PRANK", "Z_PRANK_DAYS", "DEAL_PRANK"].contains($0) }
        let book = dc.book
        let syms = t.rows.map { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() }
        let cols = await Task.detached(priority: background ? .utility : .userInitiated) { () -> [String: DeliveryColumns] in
            if syms.count > 50 { return DeliveryColumns.all(book, asOf: day, extras: extras, who: who, background: background) }
            var o: [String: DeliveryColumns] = [:]
            let d = book.days.last(where: { $0 <= day }) ?? book.days.last ?? ""
            for sym in syms { if let s = book.series[sym] { o[sym] = DeliveryColumns.of(s, latestDay: d, extras: extras) } }
            return o
        }.value
        return withDeliveryValues(t, asOf: day, monthCols: monthCols, only: only, who: who, background: background, pre: cols)
    }

    func withDeliveryValues(_ t: SheetTable, asOf day: String, monthCols: Bool = true, only: Set<String>? = nil,
                            who: String = "", background: Bool = false, pre: [String: DeliveryColumns]? = nil) -> SheetTable {
        let dc = DeliveryCenter.shared
        guard !dc.storedDays.isEmpty, let label = labelIndex else { return t }
        let idx = t.headers.enumerated().filter { Self.isDeliveryColumn($0.element) && (only?.contains($0.element) ?? true) }
            .map { (n: $0.element.hasSuffix(" (NSE)") ? String($0.element.dropLast(6)) : $0.element, i: $0.offset) }
        guard !idx.isEmpty else { return t }
        // the per-stock delivery columns (the costly part) only when one of them is wanted
        let basic: Set<String> = ["DLVR", "Safety", "DQ_PRANK", "JUMP", "DELSMA", "STREAK", "t3Color", "HI/T3", "DAYS_DELSMA", "DELSMAC", "DEL2", "DEL2C", "C/DL2C", "HI_CHG", "HI_CHG_DAYS",
                     "DELIV_LINE", "DELIV_HIGH", "DELIV_SMA22", "DELIV_SMA66", "DELIV_PRANK", "DELIV_PCT",
                     "DEAL_BUY", "DEAL_SELL", "DEAL_NET", "DEALSIZE", "HI_RATIO", "LINE_GROW", "LINE_GROW_5", "LINE_GROW_10", "LINE_GROW_20", "LINE_GROW_30", "LINE_GROW_44", "LINE_GROW_66", "LINE_GROW_100", "HI_STEPS", "HI_CLIMB", "LINE_STEPS", "LINE_CLIMB", "PRESSURE", "LINE_STEPS_PRANK", "PRICE_LINE_PR", "LINE_CLIMB_PRANK", "PRICE_CHANGE_PRANK", "VD", "VDP", "VOLSMA", "JMP", "JP", "CP", "JPD", "CAP_C", "CAPM"]
        let needCols = idx.contains { basic.contains($0.n) }
        // only the stocks in this table (a one-row table — the trace-back — then costs one stock, not all of them)
        let cols: [String: DeliveryColumns] = {
            if !needCols { return [:] }
            if let pre { return pre }                                     // worked out already (off the main thread)
            // the costly STEEP_Z / Z_PRANK / DEAL_PRANK only when one of them is wanted
            let extras = idx.contains { ["STEEP_Z", "Z_PRANK", "Z_PRANK_DAYS", "DEAL_PRANK"].contains($0.n) }
            if t.rows.count > 50 { return DeliveryColumns.all(dc.book, asOf: day, extras: extras, who: who, background: background) }
            var o: [String: DeliveryColumns] = [:]
            let d = dc.book.days.last(where: { $0 <= day }) ?? dc.book.days.last ?? ""
            for r in t.rows {
                let sym = r.text(label).trimmingCharacters(in: .whitespaces).uppercased()
                if let s = dc.book.series[sym] { o[sym] = DeliveryColumns.of(s, latestDay: d, extras: extras) }
            }
            return o
        }()
        let rows = t.rows.map { r -> SheetRow in
            var cells = r.cells, nums = r.numbers
            let sym = r.text(label).trimmingCharacters(in: .whitespaces).uppercased()
            let c = cols[sym]
            for (n, i) in idx where i < cells.count {
                if n.hasPrefix("M_") || n.hasPrefix("W_") { continue }   // filled below from the month- / week-end day
                if PineColumns.shared.has(n) {
                    let v = PineColumns.shared.value(n, sym, day)
                    cells[i] = v.map { String(format: abs($0) >= 1000 ? "%.0f" : "%.3f", $0) } ?? ""; nums[i] = v
                    continue
                }
                if n == "NSE_SERIES" {
                    var code = ""
                    if let bs = dc.book.series[sym], let k = bs.days.lastIndex(where: { $0 <= day }), k < bs.seriesCode.count { code = bs.seriesCode[k] }
                    cells[i] = code; nums[i] = nil
                    continue
                }
                if n == "Z_PRANK" || n == "Z_PRANK_DAYS" {
                    var v: Double? = nil
                    if let c = cols[sym] { v = n == "Z_PRANK" ? c.zPRank : c.zDays.map(Double.init) }
                    else if let bs = dc.book.series[sym], let k = bs.days.lastIndex(where: { $0 <= day }) {
                        let r = Steep.zAndPRank(bs, at: k)
                        v = n == "Z_PRANK" ? r.pr : r.days.map(Double.init)
                    }
                    cells[i] = v.map { String(format: n == "Z_PRANK" ? "%.1f" : "%.0f", $0) } ?? ""; nums[i] = v
                    continue
                }
                if n == "STEEP_Z" {
                    var z: Double? = nil
                    if let bs = dc.book.series[sym], let k = bs.days.lastIndex(where: { $0 <= day }) { z = Steep.zAt(bs, at: k).map { ($0 * 100).rounded() / 100 } }
                    cells[i] = z.map { String(format: "%.2f", $0) } ?? ""; nums[i] = z
                    continue
                }
                if n == "DEAL_PRANK" {
                    var bp: Double? = nil
                    if let bs = dc.book.series[sym], let k = bs.days.lastIndex(where: { $0 <= day }), !DealsCenter.shared.deals.isEmpty {
                        bp = DealsCenter.dealPRank(DealsCenter.shared.sizeByDay(sym), axis: Array(bs.days[...k])).last ?? nil
                    }
                    cells[i] = bp.map { String(format: "%.1f", $0) } ?? ""; nums[i] = bp
                    continue
                }
                let v: Double?, f: String
                switch n {
                case "DLVR": v = c?.dlvr ?? 0; f = "%.2f"
                case "Safety": v = c?.safety; f = "%.0f"
                case "DQ_PRANK": v = c?.pctRank; f = "%.1f"
                case "JUMP": v = c?.jump; f = "%.2f"
                case "DELSMA": v = c?.delSma; f = "%.1f"
                case "STREAK": v = c?.streak.map(Double.init); f = "%.0f"
                case "t3Color": v = c?.t3Color.map(Double.init); f = "%.0f"
                case "HI/T3": v = c?.hiT3; f = "%.2f"
                case "DAYS_DELSMA": v = c?.delsmaDays.map(Double.init); f = "%.0f"
                case "DELSMAC": v = c?.delSmaC; f = "%.1f"
                case "DEL2": v = c?.del2; f = "%.1f"
                case "DEL2C": v = c?.del2c; f = "%.2f"
                case "HI_CHG": v = c?.hiChg; f = "%.1f"
                case "HI_CHG_DAYS": v = c?.hiChgDays.map(Double.init); f = "%.0f"
                case "DELIV_LINE": v = c?.dLine; f = "%.2f"
                case "DELIV_HIGH": v = c?.dHigh; f = "%.2f"
                case "DELIV_SMA22": v = c?.dSma22; f = "%.2f"
                case "DELIV_SMA66": v = c?.dSma66; f = "%.2f"
                case "DELIV_PRANK": v = c?.dPrank; f = "%.1f"
                case "DELIV_PCT": v = c?.delivPct; f = "%.0f"
                case "DEAL_BUY": v = c?.dealBuy; f = "%.2f"
                case "DEAL_SELL": v = c?.dealSell; f = "%.2f"
                case "DEAL_NET": v = c.map { ($0.dealBuy ?? 0) - ($0.dealSell ?? 0) }; f = "%.2f"
                case "DEALSIZE": v = c.map { ($0.dealBuy ?? 0) + ($0.dealSell ?? 0) }; f = "%.2f"
                case "HI_RATIO": v = c?.hiRatio; f = "%.2f"
                case "LINE_GROW": v = c?.lineGrow; f = "%.2f"
                case "HI_STEPS": v = c?.hiSteps; f = "%.0f"
                case "HI_CLIMB": v = c?.hiClimb; f = "%.1f"
                case "LINE_STEPS": v = c?.lineSteps; f = "%.0f"
                case "LINE_CLIMB": v = c?.lineClimb; f = "%.1f"
                case "PRESSURE": v = c?.pressure; f = "%.2f"
                case "LINE_STEPS_PRANK": v = c?.lineStepsPR; f = "%.1f"
                case "PRICE_LINE_PR": v = c?.priceLinePR; f = "%.2f"
                case "LINE_CLIMB_PRANK": v = c?.lineClimbPR; f = "%.1f"
                case "PRICE_CHANGE_PRANK": v = c?.priceChgPR; f = "%.1f"
                case "VD": v = c?.vd; f = "%.2f"
                case "VDP": v = c?.vdp; f = "%.1f"
                case "JMP": v = c?.jmp; f = "%.1f"
                case "JP": v = c?.jp; f = "%.3f"
                case "CP": v = c?.cp; f = "%.3f"
                case "JPD": v = c?.jpd; f = "%.3f"
                case "CAP_C": v = c?.capC; f = "%.1f"
                case "CAPM": v = c?.capM; f = "%.2f"
                case "VOLSMA": v = c?.volSma; f = "%.1f"
                case let x where x.hasPrefix("LINE_GROW_"): v = c?.value(x); f = "%.2f"
                default:                                   // C/DL2C on that day
                    let close = Self.close(of: sym, on: day, prices: priceBook.series(for: sym), nse: dc.book.series[sym])
                    v = (close != nil && (c?.del2c ?? 0) > 0) ? close! / c!.del2c! : nil; f = "%.3f"
                }
                cells[i] = v.map { n == "DLVR" && $0 == 0 ? "0" : String(format: f, $0) } ?? ""
                nums[i] = v
            }
            return SheetRow(id: r.id, cells: cells, numbers: nums)
        }
        let out = SheetTable(headers: t.headers, rows: rows, originalHeaders: t.originalHeaders)
        return monthCols ? fillMonthColumns(out, day: day, only: only) : out
    }

    /// Close on (or the last trading day before) `day`: Yahoo, else NSE.
    nonisolated static func close(of sym: String, on day: String, prices: PriceSeries?, nse: DeliverySeries?) -> Double? {
        if let p = prices, let i = p.days.lastIndex(where: { $0 <= day }), i < p.closes.count { return p.closes[i] }
        if let s = nse, let i = s.days.lastIndex(where: { $0 <= day }), i < s.close.count { return s.close[i] }
        return nil
    }

    /// Recomputes every card: live data vs the chosen (or previous) stored day.
    func computeChanges() {
        guard hasData, let label = labelIndex else { changeStatus = "No data imported yet"; return }
        let options = changeDayOptions
        guard let day = changeCompareDay.flatMap({ d in options.contains(d) ? d : nil }) ?? options.first else {
            changeResults = [:]
            changeComparedDay = nil
            changeStatus = "No earlier day stored yet — the app saves one snapshot per trading day. Come back after the next update."
            return
        }
        isComputingChanges = true
        changeStatus = nil
        let current = table
        let cards = settings.changeCards.filter(\.isEnabled)
        let deliveryDay = day
        let group = settings.filterGroup
        let watch = Set(watchlists.flatMap { $0.items.map { $0.symbol.uppercased() } })
        let conds = settings.changeConditions.filter { current.index(of: $0.column) != nil }
        let watchCols = changeWatchColumnIndices + conds.compactMap { current.index(of: $0.column) }.filter { !changeWatchColumnIndices.contains($0) }
        let scopeName = settings.changeStockScope
        Task { [weak self] in
            guard let self, let loaded = await self.loadAlignedDay(day) else {
                self?.isComputingChanges = false
                self?.changeStatus = "Couldn't read the stored day \(day)"
                return
            }
            let previous = self.withDeliveryValues(loaded, asOf: deliveryDay)   // DLVR / Safety / DQ_PRANK as they were that day
            var issues: [String] = []
            let pNow = FilterCompiler.compile(group, table: current, issues: &issues)
            let pBefore = FilterCompiler.compile(group, table: previous, issues: &issues)
            let condPreds: [(String, Bool, RowPredicate?, RowPredicate?)] = conds.map { c in
                let fc = FilterCondition(column: c.column, op: c.op, value: c.value)
                return (c.label, c.became, FilterCompiler.compile(fc, table: current, issues: &issues), FilterCompiler.compile(fc, table: previous, issues: &issues))
            }
            let results = await Task.detached(priority: .userInitiated) { () -> ([UUID: ChangeResult], [StockChange], [String: [String]]) in
                let fNow = ChangeEngine.symbols(current, label: label, where: pNow)
                let fBefore = ChangeEngine.symbols(previous, label: label, where: pBefore)
                var out: [UUID: ChangeResult] = [:]
                for card in cards {
                    out[card.id] = ChangeEngine.evaluate(card, current: current, previous: previous, label: label,
                                                         filterNow: fNow, filterBefore: fBefore, watch: watch)
                }
                let scope: Set<String>? = scopeName == "All stocks" ? nil : (scopeName == "Watchlists" ? watch : fNow)
                // conditions: which stocks moved this way
                var matches: [String: [String]] = [:]
                if !condPreds.isEmpty {
                    func key(_ r: SheetRow) -> String { r.text(label).trimmingCharacters(in: .whitespaces).uppercased() }
                    var before: [String: SheetRow] = [:]
                    for r in previous.rows { let k = key(r); if !k.isEmpty, before[k] == nil { before[k] = r } }
                    for r in current.rows {
                        let k = key(r)
                        guard !k.isEmpty, matches[k] == nil else { continue }
                        if let scope, !scope.contains(k) { continue }
                        var met: [String] = []
                        for (name, became, now, then) in condPreds {
                            guard let now, now(r) else { continue }
                            if became, let b = before[k], let then, then(b) { continue }     // was already true → didn't move
                            met.append(name)
                        }
                        if !met.isEmpty { matches[k] = met }
                    }
                }
                let byStock = ChangeEngine.byStock(current: current, previous: previous, label: label, columns: watchCols,
                                                   scope: scope, filterNow: fNow, filterBefore: fBefore, include: Set(matches.keys))
                return (out, byStock, matches)
            }.value
            self.changeResults = results.0
            self.stockChanges = results.1
            self.stockChangeMatches = results.2
            self.changeComparedDay = day
            self.isComputingChanges = false
        }
    }
}
