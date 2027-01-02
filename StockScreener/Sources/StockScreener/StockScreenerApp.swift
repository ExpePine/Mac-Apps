import SwiftUI

@main
struct StockScreenerApp: App {
    @StateObject private var vm = ScreenerViewModel()
    init() { Task { @MainActor in MenuLayout.startTracking() } }

    var body: some Scene {
        WindowGroup("Data Import", id: "data") {
            ImportView()
                .environmentObject(vm)
                .frame(minWidth: 900, minHeight: 520)
                .task { if DemoShots.active { await DemoShots.run(vm) } }
        }

        Window("Filter", id: "filter") {
            FilterView()
                .environmentObject(vm)
                .frame(minWidth: 1000, minHeight: 560)
        }
        .keyboardShortcut("1", modifiers: [.command, .shift])

        Window("Alerts", id: "alertlog") {
            AlertsBrowserView()
                .environmentObject(vm)
                .frame(minWidth: 820, minHeight: 480)
        }
        .keyboardShortcut("3", modifiers: [.command, .shift])

        Window("Email & Rules", id: "alerts") {
            AlertsView()
                .environmentObject(vm)
                .frame(minWidth: 680, minHeight: 600)
        }
        .keyboardShortcut("2", modifiers: [.command, .shift])


        Window("Watchlists", id: "watch") {
            WatchlistView()
                .environmentObject(vm)
                .frame(minWidth: 900, minHeight: 560)
        }
        .keyboardShortcut("5", modifiers: [.command, .shift])

        Window("Screenshots", id: "shots") {
            ScreenshotsView()
                .environmentObject(vm)
                .frame(minWidth: 1000, minHeight: 620)
        }
        .keyboardShortcut("6", modifiers: [.command, .shift])

        Window("Notes & Scripts", id: "notes") {
            NotesView()
                .frame(minWidth: 860, minHeight: 520)
        }
        .keyboardShortcut("7", modifiers: [.command, .shift])

        Window("Changes", id: "changes") {
            ChangesView()
                .environmentObject(vm)
                .frame(minWidth: 760, minHeight: 520)
        }
        .keyboardShortcut("8", modifiers: [.command, .shift])

        Window("Performance", id: "perf") {
            PerformanceView()
                .environmentObject(vm)
                .frame(minWidth: 1050, minHeight: 640)
        }
        .keyboardShortcut("9", modifiers: [.command, .shift])

        Window("Sectors", id: "sectors") {
            SectorsView()
                .environmentObject(vm)
                .frame(minWidth: 1000, minHeight: 600)
        }
        .keyboardShortcut("0", modifiers: [.command, .shift])

        Window("Daily Gainers", id: "gainers") {
            GainersView()
                .environmentObject(vm)
                .frame(minWidth: 1000, minHeight: 620)
        }
        .keyboardShortcut("g", modifiers: [.command, .shift])

        Window("Chart", id: "chart") {
            ChartViewer()
                .environmentObject(vm)
                .frame(minWidth: 900, minHeight: 600)
        }
        .keyboardShortcut("k", modifiers: [.command, .shift])

        Window("My Picks", id: "picks") {
            MyPicksView()
                .environmentObject(vm)
                .frame(minWidth: 900, minHeight: 560)
        }
        .keyboardShortcut("p", modifiers: [.command, .option])


        Window("Chart Reel", id: "reel") {
            ChartReelView()
                .environmentObject(vm)
                .frame(minWidth: 1000, minHeight: 650)
        }
        .keyboardShortcut("r", modifiers: [.command, .option])


        Window("Scraper", id: "scraper") {
            ScraperView()
        }
        .defaultSize(width: 1100, height: 760)
        .windowResizability(.contentMinSize)

        Window("DEL chart", id: "delchart") {
            DelChartView()
                .environmentObject(vm)
                .frame(minWidth: 760, minHeight: 520)
        }

        Window("Earnings Summary", id: "earnsum") {
            EarningsSummaryView()
                .environmentObject(vm)
                .frame(minWidth: 680, minHeight: 480)
        }
        .keyboardShortcut("e", modifiers: [.command, .option])

        Window("Chart Impressions", id: "impressions") {
            ImpressionsView()
                .environmentObject(vm)
                .frame(minWidth: 820, minHeight: 560)
        }
        .keyboardShortcut("i", modifiers: [.command, .option])

        Window("Data Storage", id: "storage") {
            StorageView().environmentObject(vm)
                .frame(minWidth: 760, minHeight: 480)
        }

        Window("Pine scripts", id: "pine") {
            PineView()
                .environmentObject(vm)
                .frame(minWidth: 900, minHeight: 620)
        }

        Window("Quick", id: "quick") {
            QuickGridView()
                .environmentObject(vm)
                .frame(minWidth: 900, minHeight: 600)
        }

        Window("Lead-time matrix", id: "leadtime") {
            LeadTimeView()
                .environmentObject(vm)
                .frame(minWidth: 900, minHeight: 520)
        }

        Window("Weights", id: "weights") {
            WeightsView()
                .environmentObject(vm)
                .frame(minWidth: 860, minHeight: 520)
        }

        Window("F Formula Counts", id: "fdays") {
            FormulaDaysView()
                .environmentObject(vm)
                .frame(minWidth: 820, minHeight: 520)
        }

        Window("TC — Time check", id: "timecheck") {
            TimeCheckView()
                .environmentObject(vm)
                .frame(minWidth: 640, minHeight: 420)
        }

        Window("Kill chain", id: "killchain") {
            KillChainView()
                .environmentObject(vm)
                .frame(minWidth: 820, minHeight: 600)
        }

        Window("Pure counts", id: "purecounts") {
            PureCountsView()
                .environmentObject(vm)
                .frame(minWidth: 760, minHeight: 520)
        }

        Window("Multibagger comparo", id: "mbcompare") {
            MBCompareView()
                .environmentObject(vm)
                .frame(minWidth: 900, minHeight: 600)
        }

        Window("Formula results — all days", id: "fresults") {
            FResultsView()
                .environmentObject(vm)
                .frame(minWidth: 980, minHeight: 560)
        }

        Window("EXPE PINE", id: "expepine") {
            ExpePineView()
                .environmentObject(vm)
                .frame(minWidth: 900, minHeight: 600)
        }

        Window("Profiler", id: "profiler") {
            ProfilerView()
                .environmentObject(vm)
                .frame(minWidth: 860, minHeight: 560)
        }

        Window("Hidden Markov model", id: "hmm") {
            HMMView()
                .frame(minWidth: 820, minHeight: 600)
        }

        Window("Patterns board", id: "patterns") {
            PatternBoardView()
                .environmentObject(vm)
                .frame(minWidth: 900, minHeight: 560)
        }

        Window("F Notes", id: "mbnotes") {
            MBNotesWindow()
                .environmentObject(vm)
                .frame(minWidth: 920, minHeight: 560)
        }
        .keyboardShortcut("n", modifiers: [.command, .option, .shift])

        Window("F Combinations", id: "mbcombos") {
            MBCombosWindow()
                .environmentObject(vm)
                .frame(minWidth: 920, minHeight: 560)
        }
        .keyboardShortcut("f", modifiers: [.command, .option])

        Window("Separator", id: "separator") {
            SeparatorView().environmentObject(vm)
        }
        Window("Timeback machine", id: "timeback") {
            TimeBackView().environmentObject(vm)
        }
        Window("Slopes", id: "slopes") {
            SlopesView().environmentObject(vm)
        }
        Window("Organise menu", id: "menuorg") {
            MenuOrganizerView()
        }
        Window("Settings", id: "hub") {
            SettingsHubView()
                .environmentObject(vm)
                .frame(minWidth: 640, minHeight: 520)
        }
        .keyboardShortcut(",", modifiers: [.command, .option])

        Window("Alert Tracker", id: "tracker") {
            TrackerView()
                .environmentObject(vm)
                .frame(minWidth: 1000, minHeight: 520)
        }
        .keyboardShortcut("j", modifiers: [.command, .option])

        Window("Event Scan", id: "eventscan") {
            EventScanView()
                .environmentObject(vm)
                .frame(minWidth: 1000, minHeight: 600)
        }
        .keyboardShortcut("l", modifiers: [.command, .option])


        Window("News & Deals", id: "newschart") {
            NewsChartView()
                .environmentObject(vm)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .keyboardShortcut("n", modifiers: [.command, .option])


        Window("Gainer Charts", id: "gainerCharts") {
            GainerChartsView()
                .environmentObject(vm)
                .frame(minWidth: 1000, minHeight: 700)
        }
        .keyboardShortcut("g", modifiers: [.command, .option])

        Window("Delivery Analysis", id: "delivery") {
            DeliveryView()
                .environmentObject(vm)
                .frame(minWidth: 1100, minHeight: 640)
        }
        .keyboardShortcut("d", modifiers: [.command, .option])

        Window("Multibaggers", id: "multibaggers") {
            MultibaggerView()
                .environmentObject(vm)
                .frame(minWidth: 1000, minHeight: 600)
        }
        .keyboardShortcut("m", modifiers: [.command, .option])


        Window("Symbols", id: "symbols") {
            SymbolsView()
                .environmentObject(vm)
                .frame(minWidth: 900, minHeight: 560)
        }
        .keyboardShortcut("y", modifiers: [.command, .option])
        .commands { ToolsCommands() }
    }
}


/// "Tools" menu: every window, with its shortcut.
struct ToolsCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @AppStorage(MenuLayout.layoutKey) private var layoutRaw = ""            // rebuild when you organise
    @AppStorage(MenuLayout.hiddenKey) private var hiddenRaw = ""

    var body: some Commands {
        CommandMenu("Tools") {
            Button("Settings…") { openWindow(id: "hub") }
            Button("Data Storage — what the app stores and how big it is") { openWindow(id: "storage") }
            Button("Update 5-minute data now (Yahoo, for MOR / DAY)") { Intraday5mCenter.shared.update(Intraday5mCenter.allSheetSymbols, force: true) }
            Button("Organise menu… (order, groups, templates, remove)") { openWindow(id: "menuorg") }
            ForEach(MenuLayout.groups) { g in
                Divider()
                Section(g.name) {
                    ForEach(g.windows) { w in
                        Button((MenuLayout.unused(w.id) ? "✕ " : "") + (w.note.isEmpty ? w.title : "\(w.title) — \(w.note)")) { MenuLayout.markUsed(w.id); openWindow(id: w.id) }
                    }
                }
            }
        }
    }
}
