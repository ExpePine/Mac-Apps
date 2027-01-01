import SwiftUI
import AppKit

enum FreshnessLevel {
    case waiting, fresh, stale, offline

    var color: Color {
        switch self {
        case .waiting: return .secondary
        case .fresh:   return .green
        case .stale:   return .orange
        case .offline: return .red
        }
    }

    var symbol: String {
        switch self {
        case .waiting: return "hourglass"
        case .fresh:   return "checkmark.circle.fill"
        case .stale:   return "exclamationmark.triangle.fill"
        case .offline: return "wifi.exclamationmark"
        }
    }
}

struct FreshnessInfo {
    let level: FreshnessLevel
    let title: String
    let detail: String
}

@MainActor
final class ScreenerViewModel: ObservableObject {
    @Published var settings: AppSettings {
        didSet {
            Persistence.save(settings)
            settingsChanged(from: oldValue)
        }
    }

    // Data
    @Published private(set) var table = SheetTable() { didSet { rowMapCache = nil; tableStamp &+= 1 } }
    private(set) var tableStamp = 0             // changes with every new table (cache keys)
    private var rawTable = SheetTable()          // as downloaded, before your column names
    @Published private(set) var isLoading = false
    @Published private(set) var freshness: FreshnessState
    @Published private(set) var lastFetchFailed = false
    @Published private(set) var lastFetchInfo: FetchInfo?

    // In-app alerts ("E" rules)
    @Published var inAppAlerts: [InAppAlert] = []
    @Published var showAlertsPopup = false
    @Published var showAlertsBanner = false
    @Published var showRulesEditor = false        // the "E" sheet on the Filter screen
    private var launchAlertDone = false

    // History / animation
    @Published var selectedStock: String?        // stock picked in a table
    // Filter time slider: nil = live data; otherwise an index into timelineDays
    @Published var showTimeline = false
    @Published var timelineDays: [String] = []
    @Published var timelineIndex: Int?
    @Published var timelineTable: SheetTable?
    @Published var isTimelineLoading = false
    @Published var isTimelinePlaying = false
    var timelineCache: [String: SheetTable] = [:]
    /// M_ / W_ columns: the table's delivery columns on a month- / week-end day, by stock (see fillMonthColumns).
    var monthMemo: [String: [String: [String: (String, Double?)]]] = [:]
    var monthMemoRev = -1
    var timelineCacheOrder: [String] = []
    var timelinePlayTask: Task<Void, Never>?
    var timelineLoadTask: Task<Void, Never>?

    // Yahoo prices, Top Gainers, neural net, change flash
    @Published var priceBook: PriceBook = PriceStore.load()
    @Published var isFetchingPrices = false
    @Published var priceProgress: (Int, Int) = (0, 0)
    @Published var priceError: String?
    var priceTask: Task<Void, Never>?
    @Published var tgMode = false
    @Published var tgSummary: TGSummary?
    @Published var isTraining = false
    @Published var combiReport: CombiReport?
    @Published var combiStatus: String?
    @Published var isMiningCombos = false
    @Published var nnStatus: String?
    @Published var nnError: String?
    @Published var nnReport: NNReport?
    @Published var nnScores: [String: Double] = [:]
    @Published var nnConf: [String: Double] = [:]      // ensemble agreement 0–100 (ranking model)
    @Published var flashSpec: FlashSpec?
    @Published var flashSummary: String?

    // Screenshots (S column), watchlists
    @Published var shotIndex: [String: Date] = ScreenshotStore.index()
    @Published var shotSymbol: String?
    @Published var watchlists: [Watchlist] = WatchlistStore.load() { didSet { WatchlistStore.save(watchlists) } }
    @Published var selectedWatchlistID: UUID?
    @Published var isFetchingWatch = false
    @Published var watchError: String?
    @Published var filterSelection: [SheetRow] = []

    // Changes screen
    @Published var changeResults: [UUID: ChangeResult] = [:]
    @Published var stockChanges: [StockChange] = []
    @Published var stockChangeMatches: [String: [String]] = [:]     // symbol → conditions it met
    @Published var changeCompareDay: String?          // nil = the previous stored day
    @Published var changeComparedDay: String?         // the day actually used
    @Published var changeStatus: String?
    @Published var isComputingChanges = false

    // Performance pane
    @Published var expTable: SheetTable = ExperimentStore.load()
    @Published var expStatus: String?
    @Published var isLoadingExp = false
    @Published var perfResults: [UUID: PerfResult] = [:]
    @Published var perfRunning: UUID?
    @Published var perfStatus: String?
    @Published var perfProgress: (Int, Int) = (0, 0)
    @Published var perfRuns: [PerfRun] = PerfRunStore.loadAll()
    @Published var compareSelection: Set<UUID> = []
    @Published var compareResult: ComparisonResult?
    @Published var isComparing = false

    // Sectors & regime alerts
    @Published var sectorReport: SectorReport?
    @Published var isComputingSectors = false
    @Published var sectorFetch: (Int, Int)?
    @Published var regimeLog: [RegimeLogEntry] = RegimeLogStore.load()
    @Published var regimeLastSeen: Date = (UserDefaults.standard.object(forKey: "StockScreener.regimeLastSeen") as? Date) ?? .distantPast
    @Published var regimeBanner: [RegimeChange] = []

    // Daily gainers
    @Published var indexIntraday: [String: IntradaySeries] = [:]     // ^NSEI, ^BSESN
    @Published var gainersDay: String?                                // nil = latest trading day
    @Published var newsCache = NewsCache.load()
    @Published var isExplaining = false
    @Published var explainProgress: (Int, Int)?
    @Published var newsStatus: String?

    // Chart links & in-app chart viewer
    @Published var chartBook = ChartLinkBook.load()
    @Published var chartSymbol: String?
    /// Date the Chart viewer centres TradingView (and the delivery chart) on after loading — e.g. a gainer's day.
    @Published var chartGoTo: String?
    var rebuildWork: DispatchWorkItem?
    var rowMapCache: (key: String, map: [String: SheetRow])?
    var chartSoftGoTo: String?
    @Published var chartContext: ChartContext = .other
    var chartExactGoTo = false
    @Published var chartQueue: [String] = []        // the list the chart was opened from (for ◀ ▶)
    @Published var chartStatus: String?
    @Published var isImportingCharts = false

    // My picks
    @Published var picks: [Pick] = PickStore.load() { didSet { PickStore.save(picks) } }

    // Manual / hidden symbols
    @Published var symbolBook = SymbolBook.load()
    @Published var isCheckingSymbols = false
    @Published var symbolStatus: String?
    var flashToken = 0

    // E column: per-row status on the Filter screen
    @Published private(set) var eStatus: [Int: EState] = [:]

    // Alerts browser
    @Published var alertEvents: [AlertEvent] = AlertEventStore.loadDeduplicated()
    @Published var alertsLastSeen: Date = (UserDefaults.standard.object(forKey: "StockScreener.alertsLastSeen") as? Date) ?? .distantPast
    @Published private(set) var historyDays: [String] = HistoryStore.days()
    @Published private(set) var historyBytes: Int = HistoryStore.totalBytes()
    @Published var errorMessage: String?

    // Alerts
    @Published var alertState: AlertState { didSet { Persistence.saveAlertState(alertState) } }
    @Published var isSendingEmail = false
    @Published private(set) var triggerMatchCounts: [UUID: Int] = [:]

    // Data Import screen (search + sort run in the background)
    @Published var importSearch = "" { didSet { scheduleImportRecompute(delayMs: 250) } }
    @Published var importSortColumn: Int? { didSet { scheduleImportRecompute(delayMs: 0) } }
    @Published var importSortDescending = false { didSet { scheduleImportRecompute(delayMs: 0) } }
    @Published private(set) var importRows: [SheetRow] = []
    @Published private(set) var importVersion = 0

    // Filter screen
    @Published private(set) var filterRows: [SheetRow] = []
    @Published private(set) var filterIssues: [String] = []
    @Published private(set) var filterVersion = 0
    @Published private(set) var isFiltering = false
    private(set) var painter = CellPainter()

    private var refreshTask: Task<Void, Never>?
    private var appNapActivity: NSObjectProtocol?
    private var wakeObservers: [NSObjectProtocol] = []
    @Published private(set) var lastAttemptAt: Date?
    /// Result of the last "Import / Re-import now" click, shown next to the button.
    @Published private(set) var manualResult: (text: String, isNew: Bool, at: Date)?
    private var importTask: Task<Void, Never>?
    private var filterTask: Task<Void, Never>?
    private var countsTask: Task<Void, Never>?

    var headers: [String] { table.headers }
    var rows: [SheetRow] { table.rows }
    var hasData: Bool { !table.rows.isEmpty }

    init() {
        settings = Persistence.load()
        freshness = Persistence.loadFreshness()
        alertState = Persistence.loadAlertState()
        FindRouter.install()
        Airplane.install()
        CustomMarks.shared.vm = self
        PureCountsCenter.shared.vm = self
    }

    // MARK: Data source

    func updateSource(link: String, minutes: Int, staleHours: Int, dateColumn: String) {
        let newLink = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let linkChanged = newLink != settings.sheetLink

        settings.sheetLink = newLink
        settings.refreshMinutes = minutes
        settings.staleAfterHours = staleHours
        settings.dateColumn = dateColumn

        if linkChanged {
            setTable(SheetTable())
            errorMessage = nil
            lastFetchFailed = false
            freshness = FreshnessState()
            Persistence.saveFreshness(freshness)
        }
        startAutoRefresh()
    }

    /// Fetches now, then again every `refreshMinutes`.
    ///
    /// Robust against macOS App Nap and sleep: instead of one long sleep (which macOS may postpone
    /// for a background app), it wakes every 20 seconds and checks the wall clock.
    func startAutoRefresh() {
        keepAwakeForChecks()
        // NSE delivery data → DLVR / Safety columns, refreshed whenever new days arrive
        DeliveryCenter.shared.onReload = { [weak self] in
            guard let self else { return }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAdded3") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAdded3")
                for n in ["DLVR", "Safety", "DQ_PRANK", "JUMP"] where !self.settings.filterColumns.contains(n) { self.settings.filterColumns.append(n) }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAdded4") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAdded4")
                if !self.settings.filterColumns.contains("DELSMA") { self.settings.filterColumns.append("DELSMA") }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAdded5") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAdded5")
                if !self.settings.filterColumns.contains("STREAK") { self.settings.filterColumns.append("STREAK") }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAdded6") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAdded6")
                if !self.settings.filterColumns.contains("t3Color") { self.settings.filterColumns.append("t3Color") }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAdded9") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAdded9")
                if !self.settings.filterColumns.contains("DAYS_DELSMA") { self.settings.filterColumns.append("DAYS_DELSMA") }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAddedD2") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAddedD2")
                if !self.settings.filterColumns.contains("C/DL2C") { self.settings.filterColumns.append("C/DL2C") }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAddedHR") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAddedHR")
                if !self.settings.filterColumns.contains("HI_RATIO") { self.settings.filterColumns.append("HI_RATIO") }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "shape.added") {
                UserDefaults.standard.set(true, forKey: "shape.added")
                if !self.settings.filterColumns.contains("SHAPE") { self.settings.filterColumns.insert("SHAPE", at: min(1, self.settings.filterColumns.count)) }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAddedPR") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAddedPR")
                if !self.settings.filterColumns.contains("PRESSURE") { self.settings.filterColumns.append("PRESSURE") }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAddedLSP11") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAddedLSP11")
                for n in ["LINE_STEPS_PRANK", "PRICE_LINE_PR", "LINE_CLIMB_PRANK", "PRICE_CHANGE_PRANK", "VD", "VDP", "VOLSMA", "JMP", "JP", "CP", "JPD", "CAP_C", "CAPM"] where !self.settings.filterColumns.contains(n) { self.settings.filterColumns.append(n) }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAddedHS") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAddedHS")
                for n in ["HI_STEPS", "HI_CLIMB", "LINE_STEPS", "LINE_CLIMB"] where !self.settings.filterColumns.contains(n) { self.settings.filterColumns.append(n) }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAddedLH2") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAddedLH2")
                for n in ["DELIV_LINE", "DELIV_HIGH", "LINE_GROW"] where !self.settings.filterColumns.contains(n) { self.settings.filterColumns.append(n) }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAddedHC2") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAddedHC2")
                if !self.settings.filterColumns.contains("HI_CHG") { self.settings.filterColumns.append("HI_CHG") }
                if !self.settings.filterColumns.contains("HI_CHG_DAYS") { self.settings.filterColumns.append("HI_CHG_DAYS") }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAddedC") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAddedC")
                if !self.settings.filterColumns.contains("DELSMAC") { self.settings.filterColumns.append("DELSMAC") }
            }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAdded7") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAdded7")
                if !self.settings.filterColumns.contains("HI/T3") { self.settings.filterColumns.append("HI/T3") }
            }
            self.scheduleTableRebuild()
        }
        // New columns appear in the Filter once (MOR / DAY from 5-min data, T3 fast / slow on prices)
        if !settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "cols.added9") {
            UserDefaults.standard.set(true, forKey: "cols.added9")
            for n in ["MOR", "DAY", "T3_FAST", "T3_SLOW"] where !settings.filterColumns.contains(n) { settings.filterColumns.append(n) }
        }
        if !settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "cols.added10") {
            UserDefaults.standard.set(true, forKey: "cols.added10")
            for n in ["T3F", "T3S"] where !settings.filterColumns.contains(n) { settings.filterColumns.append(n) }
        }
        if !settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "t3m.added") {
            UserDefaults.standard.set(true, forKey: "t3m.added")
            for n in ["T3FM", "T3SM"] where !settings.filterColumns.contains(n) { settings.filterColumns.append(n) }
        }
        // NSE results dates → EARNINGS / EARN_DATE columns (downloaded once a day)
        if !settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "cols.addedEarnings") {
            UserDefaults.standard.set(true, forKey: "cols.addedEarnings")
            if !settings.filterColumns.contains("EARNINGS") { settings.filterColumns.append("EARNINGS") }
        }
        EarningsCenter.shared.onReload = { [weak self] in self?.scheduleTableRebuild() }
        ResultsGrowthCenter.shared.onReload = { [weak self] in self?.scheduleTableRebuild() }
        if !settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "cols.addedGrowth") {
            UserDefaults.standard.set(true, forKey: "cols.addedGrowth")
            for n in ["REV_YOY", "PAT_YOY"] where !settings.filterColumns.contains(n) { settings.filterColumns.append(n) }
        }
        EarningsCenter.shared.refreshIfDue()
        // 5-minute data → MOR / DAY columns
        Intraday5mCenter.shared.onReload = { [weak self] in
            guard let self else { return }
            if !self.settings.filterColumns.isEmpty && !UserDefaults.standard.bool(forKey: "deliv.colsAdded8") {
                UserDefaults.standard.set(true, forKey: "deliv.colsAdded8")
                for n in ["MOR", "DAY"] where !self.settings.filterColumns.contains(n) { self.settings.filterColumns.append(n) }
            }
            self.scheduleTableRebuild()
        }
        DeliveryCenter.shared.loadIfNeeded()
        DealsCenter.shared.onChange = { [weak self] in self?.scheduleTableRebuild() }
        DealsCenter.shared.loadIfNeeded()
        MemoryRelief.install(self)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            if let self { AutoPredictCenter.shared.runIfDue(self) }
        }
        observeWakeAndActivation()
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.isRefreshDue(now: Date()) {
                    await self.refresh()
                }
                DeliveryCenter.shared.autoUpdateIfDue()          // NSE delivery data: new days, once an hour
                MarketHolidays.shared.checkIfDue()               // market closed today / tomorrow
                ScraperCenter.shared.runIfDue()                  // GitHub scraper at your set time (Scraper window)
                ScraperHealth.shared.checkIfDue()                // after 18:00 IST: did every scraper workflow run?
                EarningsCenter.shared.refreshIfDue()             // NSE results dates, once a day
                if self.hasData { await self.runEndOfDayAlertsIfDue() }   // the day's alerts, once, after the close
                Intraday5mCenter.allSheetSymbols = self.allSymbols
                if self.hasData, Self.fiveMinuteDue() { Intraday5mCenter.shared.update(self.allSymbols) }   // 5-min bars, once a day
                try? await Task.sleep(nanoseconds: 20 * 1_000_000_000)
            }
        }
    }

    /// When the next automatic check should happen.
    var nextCheckDate: Date? {
        guard !settings.sheetLink.isEmpty else { return nil }
        let interval = TimeInterval(max(1, settings.refreshMinutes) * 60)
        let last = max(lastAttemptAt ?? .distantPast, freshness.lastCheckedAt ?? .distantPast)
        return last == .distantPast ? Date() : last.addingTimeInterval(interval)
    }

    private func isRefreshDue(now: Date) -> Bool {
        guard let next = nextCheckDate else { return false }
        return now >= next
    }

    /// Stops App Nap from throttling the timer while still letting the Mac sleep normally.
    private func keepAwakeForChecks() {
        guard appNapActivity == nil else { return }
        appNapActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Checking the Google Sheet for new data")
    }

    /// Check right after the Mac wakes, and when you switch back to the app if the data is over a minute old.
    private func observeWakeAndActivation() {
        guard wakeObservers.isEmpty else { return }
        let wake = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5 * 1_000_000_000)   // let Wi-Fi reconnect
                await self?.refresh()
            }
        }
        let active = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let last = self.freshness.lastCheckedAt ?? .distantPast
                if Date().timeIntervalSince(last) > 60 { await self.refresh() }
            }
        }
        wakeObservers = [wake, active]
    }

    /// "Import data" button.
    func importNow() {
        Task { await refresh(force: true) }
    }

    func refresh(force: Bool = false) async {
        // Airplane mode: the newest stored daily sheet instead of Google
        if Airplane.on {
            if !hasData || force, let d = HistoryStore.days().last, let raw = HistoryStore.load(d),
               let t = try? SheetService.parse(raw).table {
                await setTableNow(t); adoptColumnSpelling()
            }
            errorMessage = nil; lastFetchFailed = false
            return
        }
        guard !settings.sheetLink.isEmpty else { return }
        guard let url = SheetService.csvURL(from: settings.sheetLink) else {
            errorMessage = "Couldn't understand the sheet link. Open Sheet settings and paste it again."
            lastFetchFailed = true
            return
        }
        guard !isLoading else { return }

        isLoading = true
        lastAttemptAt = Date()
        defer { isLoading = false }

        do {
            let result = try await SheetService.fetch(from: url)
            let now = Date()
            let src = SheetService.describe(settings.sheetLink)
            let contentChanged = result.hash != freshness.dataHash
            var info = FetchInfo(sourceKind: src.kind, tab: src.tab,
                                 cacheAgeSeconds: result.ageSeconds, lastModified: result.lastModified)
            info.fetchedAt = now
            info.urlUsed = result.urlUsed.absoluteString
            info.endpoint = result.endpoint
            info.httpStatus = result.httpStatus
            info.bytes = result.bytes
            info.rowCount = result.table.rows.count
            info.columnCount = result.table.headers.count
            info.firstRowSample = result.table.rows.first.map { row in
                row.cells.prefix(12).filter { !$0.isEmpty }.prefix(8).joined(separator: " · ")
            } ?? ""
            info.changed = contentChanged
            lastFetchInfo = info
            if contentChanged {
                freshness.dataHash = result.hash
                freshness.lastChangedAt = now
            }
            freshness.lastCheckedAt = now
            Persistence.saveFreshness(freshness)
            errorMessage = nil
            lastFetchFailed = false

            // Only swap in the new table if something changed (or nothing is loaded yet):
            // re-filtering identical data every few minutes would just waste time.
            if force {
                let rowsNow = result.table.rows.count
                manualResult = contentChanged
                    ? ("Imported new data · \(rowsNow) rows at \(now.formatted(date: .omitted, time: .standard))", true, now)
                    : ("Downloaded at \(now.formatted(date: .omitted, time: .standard)) — Google's copy is identical to what's shown (unchanged since \((freshness.lastChangedAt ?? now).formatted(date: .omitted, time: .shortened)))", false, now)
            }
            if contentChanged || !hasData || force {
                await setTableNow(result.table)
                adoptColumnSpelling()
            }

            saveSnapshotIfNeeded(raw: result.raw, table: result.table, changed: contentChanged)

            // Alerts run only after the sheet's data has actually been updated (or once a day after the close).
            if contentChanged {
                if !AlertSchedule.endOfDay { await runAlertChecks() }
                Task { [weak self] in await self?.sectorDailyUpdate() }
            } else if sectorReport == nil {
                Task { [weak self] in await self?.computeSectors(notify: true) }      // from cached prices
            }
            // In-app alert: once when the app opens (first data), then whenever new data arrives.
            if AlertSchedule.endOfDay {
                launchAlertDone = true
                await runEndOfDayAlertsIfDue()
            } else if !launchAlertDone {
                launchAlertDone = true
                raiseInAppAlerts(asPopup: true)
            } else if contentChanged {
                raiseInAppAlerts(asPopup: false)
            }
        } catch {
            errorMessage = error.localizedDescription   // keep showing the last good data
            lastFetchFailed = true
            if force { manualResult = ("Import failed: \(error.localizedDescription)", false, Date()) }
        }
    }

    /// Rebuilds the table from the last download (e.g. after new NN scores).
    func setTableKeepingRaw() { setTable(rawTable) }

    /// Background jobs (NSE delivery, results dates, growth numbers) finish in bursts — rebuild the table once
    /// per burst instead of after every stock.
    func scheduleTableRebuild() {
        rebuildWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.setTableKeepingRaw() }
        rebuildWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)      // jobs finishing within 3 s share one rebuild
    }

    /// Today's rows by symbol (upper-cased), built once per table.
    func rowMap() -> [String: SheetRow] {
        let key = "t"                                   // cleared whenever `table` changes
        if let c = rowMapCache, c.key == key { return c.map }
        guard let label = labelIndex else { return [:] }
        let m = Dictionary(table.rows.map { ($0.text(label).trimmingCharacters(in: .whitespaces).uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        rowMapCache = (key, m)
        return m
    }

    /// Demo screenshots only (see DemoShots).
    func applyDemoTable(_ t: SheetTable) { setTable(t) }

    /// Adds DLVR (₹ Cr on the day ta.highest(DELIV_QTY×CLOSE, 300) updated — the latest NSE day — else blank)
    /// and Safety (ta.sma(DELIV_QTY, 100) × 0.05) from the stored NSE delivery data.
    private func withDeliveryColumns(_ t: SheetTable) -> SheetTable {
        if monthMemoRev != DeliveryCenter.shared.revision {   // delivery data changed: month / week ends again
            monthMemo = [:]; monthMemoRev = DeliveryCenter.shared.revision
        }
        Del2.syncDeals()                                  // deal ₹ by day for DEAL_BUY / SELL / NET / DEALSIZE
        let dc = DeliveryCenter.shared
        guard !dc.storedDays.isEmpty else { return t }
        // Same day as the sheet's data (or the last NSE day before it), not each stock's own last row
        let asOf = HistoryStore.dayKey(dataDay(of: t))
        let cols = dc.columns(asOf: asOf)
        let book = dc.book
        guard !cols.isEmpty, let label = t.index(of: settings.labelColumn) ?? (t.headers.isEmpty ? nil : 0) else { return t }
        let dName = t.index(of: "DLVR") == nil ? "DLVR" : "DLVR (NSE)"
        let sName = t.index(of: "Safety") == nil ? "Safety" : "Safety (NSE)"
        let pName = t.index(of: "DQ_PRANK") == nil ? "DQ_PRANK" : "DQ_PRANK (NSE)"
        let jName = t.index(of: "JUMP") == nil ? "JUMP" : "JUMP (NSE)"
        let mName = t.index(of: "DELSMA") == nil ? "DELSMA" : "DELSMA (NSE)"
        let kName = t.index(of: "STREAK") == nil ? "STREAK" : "STREAK (NSE)"
        let tName = t.index(of: "t3Color") == nil ? "t3Color" : "t3Color (NSE)"
        let hName = t.index(of: "HI/T3") == nil ? "HI/T3" : "HI/T3 (NSE)"
        let yName = t.index(of: "DAYS_DELSMA") == nil ? "DAYS_DELSMA" : "DAYS_DELSMA (NSE)"
        let cName = t.index(of: "DELSMAC") == nil ? "DELSMAC" : "DELSMAC (NSE)"
        func nm(_ n: String) -> String { t.index(of: n) == nil ? n : n + " (NSE)" }
        let d2Names = ["DEL2", "DEL2C", "C/DL2C"].map(nm)
        let serName = nm("NSE_SERIES")
        let dpName = nm("DEAL_PRANK")
        let szName = nm("STEEP_Z")
        let zpName = nm("Z_PRANK")
        let zdName = nm("Z_PRANK_DAYS")
        let dealsOn = !DealsCenter.shared.deals.isEmpty
        let rows = t.rows.map { row -> SheetRow in
            let c = cols[row.text(label).trimmingCharacters(in: .whitespaces).uppercased()]
            let d: Double = c?.dlvr ?? 0                 // DLVR 0 = no new 300-day high today
            let sf: Double? = c?.safety
            let pr: Double? = c?.pctRank
            let jp: Double? = c?.jump
            let ms: Double? = c?.delSma
            let sk: Double? = c?.streak.map(Double.init)
            let t3: Double? = c?.t3Color.map(Double.init)
            let ht: Double? = c?.hiT3
            let dd: Double? = c?.delsmaDays.map(Double.init)
            let dc = c?.delSmaC
            // C/DL2C = current close (Yahoo, live while NSE is open; else NSE's close) ÷ DEL2C
            let sym = row.text(label).trimmingCharacters(in: .whitespaces).uppercased()
            let now = priceBook.series(for: sym)?.closes.last ?? dc_close(sym)
            let d2 = c?.del2, d2c = c?.del2c
            let cdl: Double? = (now != nil && d2c != nil && d2c! > 0) ? now! / d2c! : nil
            // NSE SERIES on that day (EQ, BE, BZ, SM …)
            let code = c?.seriesCode ?? ""
            func f(_ v: Double?, _ fmtS: String) -> String { v.map { String(format: fmtS, $0) } ?? "" }
            var cells: [String] = row.cells
            cells.append(d == 0 ? "0" : String(format: "%.2f", d))
            cells += [f(sf, "%.0f"), f(pr, "%.1f"), f(jp, "%.2f"), f(ms, "%.1f"), f(sk, "%.0f")]
            cells += [f(t3, "%.0f"), f(ht, "%.2f"), f(dd, "%.0f"), f(dc, "%.1f"), f(d2, "%.1f")]
            cells += [f(d2c, "%.2f"), f(cdl, "%.3f"), code]
            // worked out with the other delivery columns in the background (cached per NSE day)
            let dp: Double? = dealsOn ? c?.dealPR : nil
            cells.append(f(dp, "%.1f"))
            let sz: Double? = c?.steepZ, zp: Double? = c?.zPRank, zd: Double? = c?.zDays.map(Double.init)
            cells.append(f(sz, "%.2f"))
            cells.append(f(zp, "%.1f"))
            cells.append(f(zd, "%.0f"))
            let hc: Double? = c?.hiChg
            let hcd: Double? = c?.hiChgDays.map(Double.init)
            cells.append(f(hc, "%.1f"))
            cells.append(f(hcd, "%.0f"))
            let dn: Double? = c.map { ($0.dealBuy ?? 0) - ($0.dealSell ?? 0) }
            let dsz: Double? = c.map { ($0.dealBuy ?? 0) + ($0.dealSell ?? 0) }
            let more: [Double?] = [c?.dLine, c?.dHigh, c?.dSma22, c?.dSma66, c?.dPrank, c?.delivPct, c?.dealBuy, c?.dealSell, dn, dsz, c?.hiRatio, c?.lineGrow, c?.hiSteps, c?.hiClimb, c?.lineSteps, c?.lineClimb, c?.pressure, c?.lineStepsPR, c?.priceLinePR, c?.lineClimbPR, c?.priceChgPR, c?.vd, c?.vdp, c?.volSma, c?.jmp, c?.jp, c?.cp, c?.jpd, c?.capC, c?.capM]
                + DeliveryColumns.lineGrowNs.map { c?.lineGrows[$0] }
            let fmts = ["%.2f", "%.2f", "%.2f", "%.2f", "%.1f", "%.0f", "%.2f", "%.2f", "%.2f", "%.2f", "%.2f", "%.2f", "%.0f", "%.1f", "%.0f", "%.1f", "%.2f", "%.1f", "%.2f", "%.1f", "%.1f", "%.2f", "%.1f", "%.1f", "%.1f", "%.3f", "%.3f", "%.3f", "%.1f", "%.2f"] + DeliveryColumns.lineGrowNs.map { _ in "%.2f" }
            for (k, v) in more.enumerated() { cells.append(f(v, fmts[k])) }
            var nums: [Double?] = row.numbers
            nums += [d, sf, pr, jp, ms, sk, t3]
            nums += [ht, dd, dc, d2, d2c, cdl, nil, dp, sz, zp, zd, hc, hcd]
            nums += more
            return SheetRow(id: row.id, cells: cells, numbers: nums)
        }
        var extra: [String] = [dName, sName, pName, jName, mName, kName, tName, hName, yName, cName]
        extra += d2Names
        extra += [serName, dpName, szName, zpName, zdName, nm("HI_CHG"), nm("HI_CHG_DAYS")]
        for n in ["DELIV_LINE", "DELIV_HIGH", "DELIV_SMA22", "DELIV_SMA66", "DELIV_PRANK", "DELIV_PCT",
                  "DEAL_BUY", "DEAL_SELL", "DEAL_NET", "DEALSIZE", "HI_RATIO", "LINE_GROW", "HI_STEPS", "HI_CLIMB", "LINE_STEPS", "LINE_CLIMB", "PRESSURE", "LINE_STEPS_PRANK", "PRICE_LINE_PR", "LINE_CLIMB_PRANK", "PRICE_CHANGE_PRANK", "VD", "VDP", "VOLSMA", "JMP", "JP", "CP", "JPD", "CAP_C", "CAPM"] { extra.append(nm(n)) }
        for n in DeliveryColumns.lineGrowNs { extra.append(nm("LINE_GROW_\(n)")) }
        // monthly / weekly versions: M_ / W_ + each column = its value at the end of the last completed month / week
        let mExtra = ["M_", "W_"].flatMap { p in extra.map { e -> String in
            let b = e.hasSuffix(" (NSE)") ? String(e.dropLast(6)) : e
            return t.index(of: p + b) == nil ? p + b : p + b + " (NSE)"
        } }
        let rows2 = rows.map { r in SheetRow(id: r.id, cells: r.cells + mExtra.map { _ in "" }, numbers: r.numbers + mExtra.map { _ in nil }) }
        let withM = SheetTable(headers: t.headers + extra + mExtra, rows: rows2, originalHeaders: t.originalHeaders + extra + mExtra)
        return fillMonthColumns(withM, day: asOf)
    }

    /// The latest NSE close stored for a stock (when Yahoo has none).
    func dc_close(_ sym: String) -> Double? { DeliveryCenter.shared.book.series[sym]?.close.last }

    /// EARNINGS = days from the results board meeting (NSE) to the data day: −10 = results in 10 days,
    /// +10 = results were 10 days ago (the next announced meeting if there is one, else the latest). EARN_DATE = its date.
    private func withEarningsColumns(_ t: SheetTable) -> SheetTable {
        guard let label = t.index(of: settings.labelColumn) ?? (t.headers.isEmpty ? nil : 0) else { return t }
        let ec = EarningsCenter.shared
        let day = HistoryStore.dayKey(dataDay(of: t))
        let eName = t.index(of: "EARNINGS") == nil ? "EARNINGS" : "EARNINGS (NSE)"
        let dName = t.index(of: "EARN_DATE") == nil ? "EARN_DATE" : "EARN_DATE (NSE)"
        let gc = ResultsGrowthCenter.shared
        func name(_ n: String) -> String { t.index(of: n) == nil ? n : n + " (NSE)" }
        let gNames = ["REV_YOY", "PAT_YOY", "REV_QOQ", "PAT_QOQ"].map(name)
        var due: [(symbol: String, earnDate: String)] = []
        let growthDays = ResultsGrowthCenter.days
        let rows = t.rows.map { row -> SheetRow in
            let sym = row.text(label).trimmingCharacters(in: .whitespaces).uppercased()
            let v = ec.value(sym, on: day)
            if let v, growthDays.contains(v.days), !gc.has(sym, since: v.date) { due.append((sym, v.date)) }
            // growth from the latest results (kept until the next ones)
            let g = gc.bySymbol[sym]
            let gv: [Double?] = [g?.revYoY, g?.patYoY, g?.revQoQ, g?.patQoQ]
            return SheetRow(id: row.id, cells: row.cells + [v.map { String($0.days) } ?? "", v?.date ?? ""] + gv.map { $0.map { String(format: "%.1f", $0) } ?? "" },
                            numbers: row.numbers + [v.map { Double($0.days) }, nil] + gv)
        }
        if !due.isEmpty {
            let m = settings.groqModel
            DispatchQueue.main.async { ResultsGrowthCenter.shared.consider(due, model: m) }
        }
        let extra = [eName, dName] + gNames
        return SheetTable(headers: t.headers + extra, rows: rows, originalHeaders: t.originalHeaders + extra)
    }

    /// 5-minute bars: right away the first time (60-day backfill), then once a day after 15:40 IST.
    static func fiveMinuteDue() -> Bool {
        let last = Intraday5mCenter.lastUpdateDay
        if last.isEmpty { return true }
        guard last != AlertSchedule.today() else { return false }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        let c = cal.dateComponents([.hour, .minute], from: Date())
        return (c.hour ?? 0) * 60 + (c.minute ?? 0) >= 15 * 60 + 40
    }

    /// T3_FAST / T3_SLOW on Yahoo daily prices (length, factor and source set with the "T3 Fast / Slow" button).
    private func withPriceT3Columns(_ t: SheetTable) -> SheetTable {
        guard let label = t.index(of: settings.labelColumn) ?? (t.headers.isEmpty ? nil : 0) else { return t }
        let day = HistoryStore.dayKey(dataDay(of: t))
        let f = PriceT3.fast, s = PriceT3.slow
        let fName = t.index(of: "T3_FAST") == nil ? "T3_FAST" : "T3_FAST (Yahoo)"
        let sName = t.index(of: "T3_SLOW") == nil ? "T3_SLOW" : "T3_SLOW (Yahoo)"
        let fr = t.index(of: "T3F") == nil ? "T3F" : "T3F (Yahoo)"
        let sr = t.index(of: "T3S") == nil ? "T3S" : "T3S (Yahoo)"
        let fm = PriceT3.fastM, sm = PriceT3.slowM
        // each stock's 8 values only change with the day, the T3 settings or new prices: kept between rebuilds
        // (the table is rebuilt dozens of times a day; this step was ~0.8 s each time)
        let sig = "\(day)|\(f.length),\(f.factor),\(f.source)|\(s.length),\(s.factor),\(s.source)|\(fm.length),\(fm.factor),\(fm.source)|\(sm.length),\(sm.factor),\(sm.source)|\(priceBook.fetchedAt.timeIntervalSince1970)|\(priceBook.series.count)"
        if T3Memo.sig != sig { T3Memo.sig = sig; T3Memo.rows = [:] }
        let rows = t.rows.map { row -> SheetRow in
            let key = row.text(label).trimmingCharacters(in: .whitespaces).uppercased()
            if let m = T3Memo.rows[key] { return SheetRow(id: row.id, cells: row.cells + m.cells, numbers: row.numbers + m.numbers) }
            let ser = priceBook.series(for: row.text(label))
            let a = ser.map { f.valueAndRising($0, on: day) }, b = ser.map { s.valueAndRising($0, on: day) }
            let av = a?.value, bv = b?.value
            let ar = a?.rising.map(Double.init), br = b?.rising.map(Double.init)       // 1 = T3 > T3[1], else 0
            // the same on monthly bars: rising = this month's T3 above last month's
            let mser = ser?.monthly()
            let am = mser.map { fm.valueAndRising($0, on: day) }, bm = mser.map { sm.valueAndRising($0, on: day) }
            let amv = am?.value, bmv = bm?.value
            let amr = am?.rising.map(Double.init), bmr = bm?.rising.map(Double.init)
            func n(_ v: Double?, _ f: String) -> String { v.map { String(format: f, $0) } ?? "" }
            let cells = [n(av, "%.2f"), n(bv, "%.2f"), n(ar, "%.0f"), n(br, "%.0f"), n(amv, "%.2f"), n(bmv, "%.2f"), n(amr, "%.0f"), n(bmr, "%.0f")]
            let nums = [av, bv, ar, br, amv, bmv, amr, bmr]
            T3Memo.rows[key] = (cells, nums)
            return SheetRow(id: row.id, cells: row.cells + cells, numbers: row.numbers + nums)
        }
        let extra = [fName, sName, fr, sr, "T3_FAST_M", "T3_SLOW_M", "T3FM", "T3SM"]
        return SheetTable(headers: t.headers + extra, rows: rows, originalHeaders: t.originalHeaders + extra)
    }

    /// The price-T3 columns, worked out from Yahoo prices on any day (so Formula counts can count them on past days).
    static let priceT3Names: Set<String> = ["T3_FAST", "T3_SLOW", "T3F", "T3S", "T3_FAST_M", "T3_SLOW_M", "T3FM", "T3SM"]

    /// T3 columns as they were on `day` (prices up to that day; monthly bars end with that day's month so far).
    func withPriceT3Values(_ t: SheetTable, asOf day: String, only: Set<String>) -> SheetTable {
        guard let label = t.index(of: settings.labelColumn) ?? (t.headers.isEmpty ? nil : 0) else { return t }
        let idx = only.compactMap { n in t.index(of: n).map { (n, $0) } }
        guard !idx.isEmpty else { return t }
        let f = PriceT3.fast, s = PriceT3.slow, fm = PriceT3.fastM, sm = PriceT3.slowM
        let needM = idx.contains { ["T3_FAST_M", "T3_SLOW_M", "T3FM", "T3SM"].contains($0.0) }
        // T3 only looks back (EMAs), so each stock's daily T3 over its whole history is worked out ONCE and any
        // day is a lookup — it was re-worked from a copied price history for every stock on every day counted
        let sig = "\(f)|\(s)|\(priceBook.fetchedAt.timeIntervalSince1970)|\(priceBook.series.count)"
        if T3Full.sig != sig { T3Full.sig = sig; T3Full.map = [:] }
        let syms = t.rows.map { $0.text(label).trimmingCharacters(in: .whitespaces).uppercased() }
        let missing = Array(Set(syms.filter { T3Full.map[$0] == nil }))
        if !missing.isEmpty {
            let book = priceBook
            let built = Par.map(missing.count) { j -> T3Full.Entry? in
                guard let p = book.series(for: missing[j]) else { return nil }
                return T3Full.Entry(fast: T3Def(length: max(1, f.length), factor: f.factor, useQty: false).t3(f.series(p)),
                                    slow: T3Def(length: max(1, s.length), factor: s.factor, useQty: false).t3(s.series(p)))
            }
            for (j, e) in built.enumerated() { T3Full.map[missing[j]] = e ?? T3Full.Entry(fast: [], slow: []) }
        }
        let book = priceBook
        let out = Par.map(t.rows.count) { ri -> SheetRow in
            let row = t.rows[ri]
            var cells = row.cells, nums = row.numbers
            guard let full = book.series(for: row.text(label)), let i = full.index(onOrBefore: day) else {
                for (_, k) in idx where k < cells.count { cells[k] = ""; nums[k] = nil }
                return SheetRow(id: row.id, cells: cells, numbers: nums)
            }
            let e = T3Full.peek(syms[ri])
            func at(_ a: [Double?]) -> (value: Double?, rising: Int?) {
                guard i < a.count, let now = a[i] else { return (nil, nil) }
                guard i >= 1, let prev = a[i - 1] else { return (now, nil) }
                return (now, now > prev ? 1 : 0)
            }
            // monthly bars as of that day: the finished months, then this month so far (as monthly() of the cut)
            var m: PriceSeries?
            if needM {
                var k = i
                while k > 0 && full.days[k - 1].prefix(7) == full.days[i].prefix(7) { k -= 1 }
                let before = PriceSeries(days: Array(full.days[..<k]), closes: Array(full.closes[..<k]),
                                         opens: full.opens.map { Array($0.prefix(k)) }, highs: full.highs.map { Array($0.prefix(k)) },
                                         lows: full.lows.map { Array($0.prefix(k)) }).monthly()
                let cur = PriceSeries(days: Array(full.days[k...i]), closes: Array(full.closes[k...i]),
                                      opens: full.opens.map { Array($0[min(k, $0.count)..<min(i + 1, $0.count)]) },
                                      highs: full.highs.map { Array($0[min(k, $0.count)..<min(i + 1, $0.count)]) },
                                      lows: full.lows.map { Array($0[min(k, $0.count)..<min(i + 1, $0.count)]) }).monthly()
                m = PriceSeries(days: before.days + cur.days, closes: before.closes + cur.closes,
                                opens: (before.opens ?? []) + (cur.opens ?? []), highs: (before.highs ?? []) + (cur.highs ?? []),
                                lows: (before.lows ?? []) + (cur.lows ?? []))
            }
            for (n, k) in idx where k < cells.count {
                var v: Double?
                switch n {
                case "T3_FAST": v = e.map { at($0.fast).value } ?? f.valueAndRising(full, on: day).value
                case "T3_SLOW": v = e.map { at($0.slow).value } ?? s.valueAndRising(full, on: day).value
                case "T3F": v = (e.map { at($0.fast).rising } ?? f.valueAndRising(full, on: day).rising).map(Double.init)
                case "T3S": v = (e.map { at($0.slow).rising } ?? s.valueAndRising(full, on: day).rising).map(Double.init)
                case "T3_FAST_M": v = m.flatMap { fm.valueAndRising($0, on: day).value }
                case "T3_SLOW_M": v = m.flatMap { sm.valueAndRising($0, on: day).value }
                case "T3FM": v = m.flatMap { fm.valueAndRising($0, on: day).rising.map(Double.init) }
                case "T3SM": v = m.flatMap { sm.valueAndRising($0, on: day).rising.map(Double.init) }
                default: continue
                }
                cells[k] = v.map { String(format: n.hasPrefix("T3_") ? "%.2f" : "%.0f", $0) } ?? ""
                nums[k] = v
            }
            return SheetRow(id: row.id, cells: cells, numbers: nums)
        }
        return SheetTable(headers: t.headers, rows: out.enumerated().map { $0.element ?? t.rows[$0.offset] }, originalHeaders: t.originalHeaders)
    }

    /// SHAPE: the close as a tiny text sparkline (▁▂▃▅▇), daily / weekly / monthly — its number is the % change
    /// over that stretch, so the column sorts.
    private func withShapeColumn(_ t: SheetTable) -> SheetTable {
        guard let label = t.index(of: settings.labelColumn) ?? (t.headers.isEmpty ? nil : 0) else { return t }
        let mode = UserDefaults.standard.string(forKey: "shape.mode") ?? "D"
        let n = 24
        let rows = t.rows.map { row -> SheetRow in
            var closes: [Double] = []
            if let p = priceBook.series(for: row.text(label)) {
                if mode == "D" { closes = Array(p.closes.suffix(n)) }
                else {                                         // last close of each week / month
                    var last: [String: Double] = [:], order: [String] = []
                    for (d, c) in zip(p.days, p.closes) {
                        let k = mode == "M" ? String(d.prefix(7)) : ScreenerViewModel.weekStart(d)
                        if last[k] == nil { order.append(k) }
                        last[k] = c
                    }
                    closes = order.suffix(n).compactMap { last[$0] }
                }
            }
            let shape = Self.spark(closes)
            let chg: Double? = closes.count > 1 && closes[0] > 0 ? (closes[closes.count - 1] / closes[0] - 1) * 100 : nil
            return SheetRow(id: row.id, cells: row.cells + [shape], numbers: row.numbers + [chg])
        }
        let name = t.index(of: "SHAPE") == nil ? "SHAPE" : "SHAPE (Yahoo)"
        return SheetTable(headers: t.headers + [name], rows: rows, originalHeaders: t.originalHeaders + [name])
    }

    nonisolated static func spark(_ v: [Double]) -> String {
        guard let lo = v.min(), let hi = v.max(), hi > lo else { return v.isEmpty ? "" : String(repeating: "▄", count: v.count) }
        let bars = Array("▁▂▃▄▅▆▇█")
        return String(v.map { bars[min(7, Int(($0 - lo) / (hi - lo) * 7.999))] })
    }

    /// MOR / DAY from the stored Yahoo 5-minute bars (see Intraday5m.swift), on the sheet's data day.
    /// The columns are always there (blank until the 5-minute data is downloaded and calculated).
    private func withIntradayColumns(_ t: SheetTable) -> SheetTable {
        let cols = Intraday5mCenter.shared.columns(asOf: HistoryStore.dayKey(dataDay(of: t)))
        guard let label = t.index(of: settings.labelColumn) ?? (t.headers.isEmpty ? nil : 0) else { return t }
        let mName = t.index(of: "MOR") == nil ? "MOR" : "MOR (5m)"
        let dName = t.index(of: "DAY") == nil ? "DAY" : "DAY (5m)"
        let rows = t.rows.map { row -> SheetRow in
            let c = cols[row.text(label).trimmingCharacters(in: .whitespaces).uppercased()]
            let m = c?.mor ?? nil, d = c?.day ?? nil
            return SheetRow(id: row.id, cells: row.cells + [m.map { String(format: "%.1f", $0) } ?? "", d.map { String(format: "%.1f", $0) } ?? ""],
                            numbers: row.numbers + [m, d])
        }
        return SheetTable(headers: t.headers + [mName, dName], rows: rows, originalHeaders: t.originalHeaders + [mName, dName])
    }

    /// Adds the neural net's NN_score column (0–100) when a model has been trained.
    private func withScores(_ t: SheetTable) -> SheetTable {
        guard !nnScores.isEmpty, let label = t.index(of: settings.labelColumn) ?? (t.headers.isEmpty ? nil : 0) else { return t }
        let addConf = !nnConf.isEmpty
        let rows = t.rows.map { row -> SheetRow in
            let key = row.text(label).trimmingCharacters(in: .whitespaces).uppercased()
            let score = nnScores[key]
            var cells = row.cells + [score.map { String(format: "%.1f", $0) } ?? ""]
            var numbers = row.numbers + [score]
            if addConf {
                let c = nnConf[key]
                cells.append(c.map { String(format: "%.0f", $0) } ?? "")
                numbers.append(c)
            }
            return SheetRow(id: row.id, cells: cells, numbers: numbers)
        }
        let extra = addConf ? ["NN_score", "NN_conf"] : ["NN_score"]
        return SheetTable(headers: t.headers + extra, rows: rows, originalHeaders: t.originalHeaders + extra)
    }

    static let weightsColumn = "WEIGHTS"

    /// WEIGHTS = sum of the weights of the colour rules that colour this row's cells (0 when none do).
    func withWeights(_ t: SheetTable) -> SheetTable {
        var t = t
        for name in [Self.weightsColumn, Self.weightsAutoColumn] {     // recomputing: drop the old columns
            guard let i = t.index(of: name) else { continue }
            t = SheetTable(headers: t.headers.enumerated().filter { $0.offset != i }.map(\.element),
                           rows: t.rows.map { r in
                               SheetRow(id: r.id, cells: r.cells.enumerated().filter { $0.offset != i }.map(\.element),
                                        numbers: r.numbers.enumerated().filter { $0.offset != i }.map(\.element))
                           },
                           originalHeaders: t.originalHeaders.enumerated().filter { $0.offset != i }.map(\.element))
        }
        var extra: [(String, CellPainter)] = []
        if settings.cellRules.contains(where: { ($0.weight ?? 0) > 0 && $0.condition.isEnabled }) {
            extra.append((Self.weightsColumn, makePainter(t)))
        }
        let auto = WeightsAuto.shared.weights
        if !auto.isEmpty {
            let rules = settings.cellRules.map { r -> CellRule in var r = r; r.weight = auto[r.id] ?? 0; return r }
            extra.append((Self.weightsAutoColumn, makePainter(t, rules: rules)))
        }
        guard !extra.isEmpty else { return t }
        let rows = t.rows.map { r -> SheetRow in
            let ws = extra.map { $0.1.weight(for: r) }
            return SheetRow(id: r.id, cells: r.cells + ws.map { String(format: "%g", $0) }, numbers: r.numbers + ws.map { Optional($0) })
        }
        let names = extra.map(\.0)
        return SheetTable(headers: t.headers + names, rows: rows, originalHeaders: t.originalHeaders + names)
    }

    static let weightsAutoColumn = "WEIGHTS_AUTO"

    /// Recompute WEIGHTS / WEIGHTS_AUTO (after training or rule edits).
    func refreshWeights() {
        table = withWeights(table)
        for n in [Self.weightsColumn, Self.weightsAutoColumn] where table.index(of: n) != nil && !settings.filterColumns.isEmpty && !settings.filterColumns.contains(n) {
            settings.filterColumns.append(n)
        }
        painter = makePainter(table)
        scheduleFilterRecompute(delayMs: 100)
        filterVersion += 1
    }

    /// Cell colours, with the previous stored day for rules ticked "only when it just became true".
    func makePainter(_ t: SheetTable, rules: [CellRule]? = nil) -> CellPainter {
        // the previous day's rows are looked up once (not once per row)
        var prevRows: [String: SheetRow]?? = nil
        return CellPainter(rules ?? settings.cellRules, table: t, previous: { [weak self] row in
            guard let self, self.timelineIndex == nil, let label = self.labelIndex else { return nil }
            if prevRows == nil { prevRows = .some(Profiler.shared.measure("Weights · previous day") { self.previousDayRows()?.rows }) }
            guard let m = prevRows ?? nil else { return nil }
            return m[row.text(label).trimmingCharacters(in: .whitespaces).uppercased()]
        })
    }

    /// Rebuilds the table without holding up the screen: the steps run one at a time with the main thread handed
    /// back between them (clicks, scrolling and typing go through), a newer rebuild cancels an older one, and the
    /// result is published once at the end.
    private func setTable(_ downloaded: SheetTable) {
        rebuildWork?.cancel(); rebuildWork = nil          // this rebuild covers any that was waiting
        rawTable = downloaded
        buildTask?.cancel()
        buildTask = Task { @MainActor in await buildTable(downloaded) }
    }
    /// Same, for callers that need the new table before going on (alerts after a download).
    private func setTableNow(_ downloaded: SheetTable) async {
        setTable(downloaded)
        await buildTask?.value
    }
    private var buildTask: Task<Void, Never>?

    private func buildTable(_ downloaded: SheetTable) async {
        // each step timed for the Profiler window
        let P = Profiler.shared
        func step(_ name: String, _ f: () -> SheetTable) async -> SheetTable? {
            await Task.yield()                            // let the UI in between steps
            if Task.isCancelled { return nil }
            return P.measure(name, f)
        }
        guard let t0 = await step("Table · manual symbols", { withManualSymbols(downloaded.renamed(with: settings.columnAliases)) }),
              let t1 = await step("Table · delivery columns", { withDeliveryColumns(t0) }),
              let t2 = await step("Table · Pine columns", { withPineColumns(t1) }),
              let t3 = await step("Table · intraday columns", { withIntradayColumns(t2) }),
              let t4 = await step("Table · price T3 columns", { withSlopeColumns(withShapeColumn(withPriceT3Columns(t3))) }),
              let t5 = await step("Table · earnings columns", { withEarningsColumns(t4) }),
              let base = await step("Table · scores", { withScores(t5) }),
              let newTable = await step("Table · weights", { withWeights(base) }) else { return }
        await Task.yield()
        if Task.isCancelled { return }
        table = newTable
        if let c = importSortColumn, c >= newTable.headers.count { importSortColumn = nil }
        painter = makePainter(newTable)
        clearTimelineCache()
        if let i = timelineIndex { setTimelinePosition(i) }   // re-align the past day to the new columns
        scheduleImportRecompute(delayMs: 0)
        scheduleFilterRecompute(delayMs: 0)
        scheduleTriggerCounts(delayMs: 0)
    }

    /// If a configured column matches the sheet only by letter case (D_Trigger vs D_TRIGGER),
    /// switch the setting to the sheet's exact spelling so pickers show it selected.
    private func adoptColumnSpelling() {
        func fix(_ name: String) -> String {
            guard !name.isEmpty, !headers.contains(name), let i = table.index(of: name) else { return name }
            return headers[i]
        }
        var s = settings
        s.triggerColumn = fix(s.triggerColumn)
        s.labelColumn = fix(s.labelColumn)
        s.filterSortColumn = fix(s.filterSortColumn)
        s.filterColumns = s.filterColumns.map(fix)
        s.mv2.monthColumn = fix(s.mv2.monthColumn)
        s.mv2.dayColumn = fix(s.mv2.dayColumn)
        if s.triggerColumn != settings.triggerColumn || s.labelColumn != settings.labelColumn
            || s.filterSortColumn != settings.filterSortColumn || s.filterColumns != settings.filterColumns
            || s.mv2 != settings.mv2 {
            settings = s
        }
    }

    // MARK: React to settings edits

    private func settingsChanged(from old: AppSettings) {
        if old.columnAliases != settings.columnAliases {
            setTable(rawTable)                            // re-apply names, then re-filter everything
            return
        }
        if old.filterGroup != settings.filterGroup {
            scheduleFilterRecompute(delayMs: 300)        // wait for typing to pause
        } else if old.filterSortColumn != settings.filterSortColumn
                    || old.filterSortDescending != settings.filterSortDescending {
            scheduleFilterRecompute(delayMs: 0)
        }
        if old.tgThreshold != settings.tgThreshold && tgMode {
            scheduleFilterRecompute(delayMs: 200)
        }
        if old.cellRules != settings.cellRules {
            let hadW = old.cellRules.contains { ($0.weight ?? 0) > 0 }, hasW = settings.cellRules.contains { ($0.weight ?? 0) > 0 }
            if hadW || hasW || !WeightsAuto.shared.weights.isEmpty {
                table = withWeights(table)               // WEIGHTS / WEIGHTS_AUTO follow the rules
                if hasW, !settings.filterColumns.isEmpty, !settings.filterColumns.contains(Self.weightsColumn) { settings.filterColumns.append(Self.weightsColumn) }
                scheduleFilterRecompute(delayMs: 300)
            }
            painter = makePainter(table)
            filterVersion += 1                           // repaint
        }
        if old.buyTriggers != settings.buyTriggers {
            scheduleTriggerCounts(delayMs: 400)
            scheduleFilterRecompute(delayMs: 300)        // refresh E column colors
        }
    }

    // MARK: Background recomputation

    private func scheduleImportRecompute(delayMs: UInt64) {
        importTask?.cancel()
        let table = self.table
        let query = importSearch.trimmingCharacters(in: .whitespaces)
        let sortColumn = importSortColumn
        let descending = importSortDescending
        importTask = Task { [weak self] in
            if delayMs > 0 { try? await Task.sleep(nanoseconds: delayMs * 1_000_000) }
            if Task.isCancelled { return }
            let result = await Task.detached(priority: .userInitiated) { () -> [SheetRow] in
                var rows = table.rows
                if !query.isEmpty {
                    rows = rows.filter { row in
                        row.cells.contains { $0.range(of: query, options: .caseInsensitive) != nil }
                    }
                }
                if let c = sortColumn { rows = Sorter.sort(rows, column: c, descending: descending) }
                return rows
            }.value
            if Task.isCancelled { return }
            self?.importRows = result
            self?.importVersion += 1
        }
    }

    func scheduleFilterRecompute(delayMs: UInt64) {
        filterTask?.cancel()
        let table = self.timelineTable ?? self.table      // a past day while the time slider is used
        let group = settings.filterGroup
        let rules = settings.buyTriggers.filter { $0.isEnabled }
        let labelCol = labelIndex
        let tg = tgMode ? tgChanges(for: table, day: displayedDayKey) : nil
        let tgMin = settings.tgThreshold
        let tgDay = displayedDayKey
        let safetyCol = table.index(of: "Safety_limit") ?? table.index(of: "safety limit")
        let sortColumn = table.index(of: settings.filterSortColumn)
        let descending = settings.filterSortDescending
        filterTask = Task { [weak self] in
            if delayMs > 0 { try? await Task.sleep(nanoseconds: delayMs * 1_000_000) }
            if Task.isCancelled { return }
            self?.isFiltering = true
            var issues: [String] = []
            let predicate = FilterCompiler.compile(group, table: table, issues: &issues)
            let compiledRules = Self.compileRules(rules, table: table)
            let (result, status) = await Task.detached(priority: .userInitiated) { () -> ([SheetRow], [Int: EState]) in
                var rows = predicate.map { table.rows.filter($0) } ?? table.rows
                if let tg { rows = rows.filter { (tg[$0.id]?.0 ?? -.infinity) > tgMin } }
                if let c = sortColumn { rows = Sorter.sort(rows, column: c, descending: descending) }
                let status = Self.eStatuses(rows: rows, rules: compiledRules, labelColumn: labelCol)
                return (rows, status)
            }.value
            if Task.isCancelled { return }
            guard let self else { return }
            if let tg {
                let yahoo = result.filter { tg[$0.id]?.1 == true }.count
                let safety = safetyCol.map { c in result.reduce(0.0) { $0 + ($1.number(c) ?? 0) } }
                self.tgSummary = TGSummary(day: tgDay, count: result.count, safetySum: safety,
                                           fromYahoo: yahoo, fromSheet: result.count - yahoo)
            } else {
                self.tgSummary = nil
            }
            self.filterRows = result
            self.eStatus = status
            self.filterIssues = issues
            self.filterVersion += 1
            self.isFiltering = false
        }
    }

    private func scheduleTriggerCounts(delayMs: UInt64) {
        countsTask?.cancel()
        let table = self.table
        let triggers = settings.buyTriggers
        countsTask = Task { [weak self] in
            if delayMs > 0 { try? await Task.sleep(nanoseconds: delayMs * 1_000_000) }
            if Task.isCancelled { return }
            let compiled = Self.compileRules(triggers, table: table)
            let labelCol = self?.labelIndex
            let counts = await Task.detached(priority: .utility) { () -> [UUID: Int] in
                var out: [UUID: Int] = [:]
                for rule in compiled {
                    out[rule.id] = table.rows.reduce(0) { $0 + (rule.matches($1, labelCol) ? 1 : 0) }
                }
                return out
            }.value
            if Task.isCancelled { return }
            self?.triggerMatchCounts = counts
        }
    }

    // MARK: Daily history (for the animation)

    /// The trading day the data belongs to: from D_MONTH / D_DAY if readable, otherwise today.
    func dataDay(of table: SheetTable, now: Date = Date()) -> Date {
        let cal = Calendar.current
        guard let mi = table.index(of: settings.mv2.monthColumn), let di = table.index(of: settings.mv2.dayColumn) else {
            return now
        }
        var counts: [String: Int] = [:]
        for row in table.rows.prefix(500) {
            guard let m = row.number(mi), let d = row.number(di),
                  (1...12).contains(Int(m)), (1...31).contains(Int(d)) else { continue }
            counts["\(Int(m))-\(Int(d))", default: 0] += 1
        }
        guard let top = counts.max(by: { $0.value < $1.value })?.key else { return now }
        let parts = top.split(separator: "-").compactMap { Int($0) }
        var comps = cal.dateComponents([.year], from: now)
        comps.month = parts[0]; comps.day = parts[1]
        guard var date = cal.date(from: comps) else { return now }
        // December data read in January belongs to last year.
        if date > now.addingTimeInterval(2 * 86400) {
            comps.year = (comps.year ?? 0) - 1
            date = cal.date(from: comps) ?? date
        }
        return date
    }

    private func saveSnapshotIfNeeded(raw: Data, table: SheetTable, changed: Bool) {
        let day = HistoryStore.dayKey(dataDay(of: table))
        guard changed || !HistoryStore.exists(day) else { return }
        let keep = settings.historyKeepForever ? Int.max : max(5, settings.historyKeepDays)
        Task { [weak self] in
            let info = await Task.detached(priority: .utility) { () -> ([String], Int) in
                try? HistoryStore.save(csv: raw, day: day, keepDays: keep)
                return (HistoryStore.days(), HistoryStore.totalBytes())
            }.value
            self?.historyDays = info.0
            self?.historyBytes = info.1
            if let self { AutoPredictCenter.shared.runIfDue(self) }     // a new day → AUTO-PREDICT re-learns
        }
    }

    func refreshHistoryInfo() {
        historyDays = HistoryStore.days()
        historyBytes = HistoryStore.totalBytes()
    }

    /// Loads one stock's stored days (background).
    func loadHistory(for symbol: String) async -> [HistoryStore.Point] {
        let labelOriginal: String = {
            guard let i = labelIndex, i < table.originalHeaders.count else { return "" }
            return table.originalHeaders[i]
        }()
        let originals = table.originalHeaders
        return await Task.detached(priority: .userInitiated) {
            HistoryStore.series(symbol: symbol, labelOriginalHeader: labelOriginal, currentOriginalHeaders: originals)
        }.value
    }

    /// All stock names in today's data (for the picker).
    var allSymbols: [String] {
        guard let i = labelIndex else { return [] }
        return rows.map { $0.text(i).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func selectStock(from row: SheetRow?) {
        guard let row, let i = labelIndex else { return }
        let name = row.text(i).trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { selectedStock = name }
    }

    // MARK: Column names

    /// Sheet column names, exactly as in Google Sheets.
    var sheetColumnNames: [String] { rawTable.headers }

    /// Saves your real column names and updates every filter, formula, color rule and trigger to use them.
    func applyColumnNames(_ aliases: [String: String]) {
        var cleaned: [String: String] = [:]
        for (orig, name) in aliases {
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !n.isEmpty && n != orig { cleaned[orig] = n }
        }
        let before = table
        let after = rawTable.renamed(with: cleaned)

        var pairs: [(old: String, new: String)] = []
        for i in after.headers.indices {
            if i < before.headers.count, before.headers[i] != after.headers[i] {
                pairs.append((before.headers[i], after.headers[i]))
            }
            // References still using the sheet's own name also move to the new name.
            if after.originalHeaders[i] != after.headers[i] {
                pairs.append((after.originalHeaders[i], after.headers[i]))
            }
        }

        var s = ColumnRenamer.rename(settings, pairs: pairs)
        s.columnAliases = cleaned
        settings = s          // didSet re-applies names and re-filters
    }

    // MARK: Filter screen columns

    /// Visible columns on the Filter screen, as indices. Default: the trigger column and everything after it.
    var filterColumnIndices: [Int] {
        if !settings.filterColumns.isEmpty {
            var seen = Set<Int>()
            return settings.filterColumns.compactMap { table.index(of: $0) }.filter { seen.insert($0).inserted }
        }
        if let t = table.index(of: settings.triggerColumn) { return Array(t..<headers.count) }
        return Array(headers.indices)
    }

    var labelIndex: Int? {
        table.index(of: settings.labelColumn) ?? (headers.isEmpty ? nil : 0)
    }

    // MARK: Freshness ("is the data updated?")

    /// Newest date found in the chosen date column, if one is set.
    var latestDataDate: Date? {
        guard let col = table.index(of: settings.dateColumn) else { return nil }
        return rows.compactMap { DateParser.parse($0.text(col)) }.max()
    }

    func freshnessInfo(now: Date = Date()) -> FreshnessInfo {
        if lastFetchFailed {
            var detail = errorMessage ?? "Couldn't download the sheet."
            if let checked = freshness.lastCheckedAt {
                detail += " Showing data from \(checked.formatted(date: .abbreviated, time: .shortened))."
            }
            return FreshnessInfo(level: .offline, title: "Can't reach the sheet", detail: detail)
        }

        guard let changed = freshness.lastChangedAt else {
            return FreshnessInfo(level: .waiting, title: "Not imported yet", detail: "Click Import data to download the sheet.")
        }

        var parts = ["\(rows.count) rows × \(headers.count) columns",
                     "data last changed \(changed.formatted(.relative(presentation: .named)))"]
        if let checked = freshness.lastCheckedAt {
            parts.append("last checked \(checked.formatted(date: .omitted, time: .shortened))")
        }
        if let next = nextCheckDate {
            parts.append(next <= now ? "checking now" : "next check \(next.formatted(date: .omitted, time: .shortened))")
        }
        let src = SheetService.describe(settings.sheetLink)
        parts.append("\(src.kind.lowercased()), \(src.tab)")
        if let age = lastFetchInfo?.cacheAgeSeconds, age > 0 {
            parts.append("Google served a cached copy \(age / 60 > 0 ? "\(age / 60) min" : "\(age) s") old")
        }

        var level: FreshnessLevel = .fresh
        var title = "Data imported"
        if src.isPublished {
            parts.append("published copies can lag the live sheet — use the normal share link for live data")
        }

        if now.timeIntervalSince(changed) > Double(settings.staleAfterHours) * 3600 {
            level = .stale
            title = "No new data for over \(settings.staleAfterHours) h"
        }

        if let latest = latestDataDate {
            parts.append("latest row dated \(latest.formatted(date: .abbreviated, time: .omitted))")
        }

        return FreshnessInfo(level: level, title: title, detail: parts.joined(separator: " · "))
    }
}

/// withPriceT3Columns' per-stock results (see there).
@MainActor enum T3Memo {
    static var sig = ""
    static var rows: [String: (cells: [String], numbers: [Double?])] = [:]
}

/// Each stock's daily T3 fast / slow over its whole price history (withPriceT3Values). Filled on the main
/// thread; worker threads only read it while the main thread waits for them.
enum T3Full {
    struct Entry { let fast: [Double?]; let slow: [Double?] }
    static var sig = ""
    static var map: [String: Entry] = [:]
    static func peek(_ k: String) -> Entry? { let e = map[k]; return (e?.fast.isEmpty ?? true) ? nil : e }
}
