import SwiftUI

/// Panel opened from the small ▼ in a Filter-screen column header:
/// sort on the fly, the advanced conditions for this column, and its cell colors.
struct ColumnMenuView: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @Environment(\.openWindow) private var openWindow
    let column: Int

    /// Chart Reel of this column's stocks, each chart centred on its own day.
    private func reel(_ centre: String) {
        let d = UserDefaults.standard
        d.set(ReelSource.column.rawValue, forKey: "reel.source")
        d.set(name, forKey: "reel.column"); d.set("has a value", forKey: "reel.op"); d.set("", forKey: "reel.value")
        d.set(true, forKey: "reel.alsoFilter")
        d.set(centre, forKey: "reel.centre")
        d.set(UUID().uuidString + "|", forKey: "reel.jump")
        if let o = ColumnMenuView.openReel { o() } else { openWindow(id: "reel") }
    }

    /// Set by the Filter window: this panel lives in an AppKit popover, where SwiftUI's openWindow may not reach the app.
    @MainActor static var openReel: (() -> Void)?
    /// Chart Reel of the Filter's stocks in the order shown (set by the Filter window).
    @MainActor static var reelInOrder: (() -> Void)?

    private var name: String { column < vm.headers.count ? vm.headers[column] : "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Title + sort
            HStack {
                Text(name).font(.headline).lineLimit(1)
                Spacer()
                FormulaHelpButton()
            }
            HStack(spacing: 8) {
                sortButton(descending: false)
                sortButton(descending: true)
            }

            HStack(spacing: 8) {
                Image(systemName: "film.stack").foregroundStyle(.secondary)
                Button("Charts in this order") { ColumnMenuView.reelInOrder?() }
                    .help("Chart Reel of the stocks shown, in the Filter's current order — sort with the buttons above first")
                Button("Charts: value = days ago (0 → n)") { reel("days") }
                    .help("Chart Reel of this Filter's stocks with a value in \(name), sorted 0 → n, each centred \(name) trading days back")
                Button("Charts: since it started") { reel("since") }
                    .help("Chart Reel centred on the day each stock's \(name) value began (from the stored daily snapshots)")
            }
            .controlSize(.small)

            DaysSinceEditor(column: name)
            if name.contains("HI_CHG") { HiChgSetting() }
            if name.contains("LINE_GROW") { LineGrowSetting() }
            if name.contains("_STEPS") || name.contains("_CLIMB") || name.contains("PRESSURE") { HiStepsSetting() }
            if name.hasPrefix("SHAPE") { ShapeSetting() }

            if ["REV_YOY", "PAT_YOY", "REV_QOQ", "PAT_QOQ", "EARNINGS"].contains(where: { name.hasPrefix($0) }) {
                GrowthDaysPicker(compact: true)
            }

            Divider()

            // Conditions on this column
            HStack {
                Text("Conditions on \(name)").font(.subheadline.bold())
                Spacer()
                Menu {
                    Button("\(name) vs a value") {
                        vm.settings.filterGroup.conditions.append(FilterCondition(column: name))
                    }
                    Button("\(name) vs another column") {
                        let other = vm.headers.first { $0 != name } ?? name
                        vm.settings.filterGroup.conditions.append(
                            FilterCondition(column: name, target: .column, otherColumn: other))
                    }
                    Button("Formula using \(name)") {
                        vm.settings.filterGroup.conditions.append(
                            FilterCondition(kind: .formula, formula: ColumnRenamer.formulaName(name) + " > "))
                    }
                    Divider()
                    Button("Has a value") {
                        vm.settings.filterGroup.conditions.append(FilterCondition(column: name, op: .hasValue))
                    }
                } label: {
                    Label("Add", systemImage: "plus.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if conditionIDs.isEmpty {
                Text("No conditions on this column yet.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(conditionIDs, id: \.self) { id in
                            ConditionRow(condition: conditionBinding(id), columns: vm.headers) {
                                vm.settings.filterGroup.conditions.removeAll { $0.id == id }
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
            Text("Combined with your other filters as \(vm.settings.filterGroup.mode.label). \(vm.filterRows.count) of \(vm.rows.count) rows match.")
                .font(.caption).foregroundStyle(.secondary)

            Divider()

            // Cell colors for this column
            HStack {
                Text("Cell colors").font(.subheadline.bold())
                Spacer()
                Button {
                    vm.settings.cellRules.append(CellRule(condition: Rule(column: name, op: .greaterThan, value: "0"), shade: .green))
                } label: { Label("Add", systemImage: "plus.circle") }
                Button {
                    vm.settings.cellRules.append(CellRule(condition: Rule(column: name, op: .greaterThan, value: "0"), shade: .green))
                    vm.settings.cellRules.append(CellRule(condition: Rule(column: name, op: .lessThan, value: "0"), shade: .red))
                } label: { Label("Green / red", systemImage: "plusminus") }
            }
            .buttonStyle(.borderless)

            ForEach(colorRuleIDs, id: \.self) { id in
                CellRuleRow(rule: colorBinding(id), columns: [name] + (vm.labelIndex.map { [vm.headers[$0]] } ?? []).filter { $0 != name }) {
                    vm.settings.cellRules.removeAll { $0.id == id }
                }
            }
        }
        .padding(14)
        .frame(width: 440)
        .background(Color(nsColor: .windowBackgroundColor))     // solid: the coloured column must not show through
    }

    private func sortButton(descending: Bool) -> some View {
        let active = vm.table.index(of: vm.settings.filterSortColumn) == column
            && vm.settings.filterSortDescending == descending
        return Button {
            vm.settings.filterSortColumn = name
            vm.settings.filterSortDescending = descending
        } label: {
            Label(descending ? "Sort high → low" : "Sort low → high",
                  systemImage: descending ? "arrow.down" : "arrow.up")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(active ? .accentColor : nil)
    }

    // Conditions at the top level of the Filter that use this column
    // (column comparisons on either side, or formulas that mention it).
    private var conditionIDs: [UUID] {
        vm.settings.filterGroup.conditions.filter { c in
            if c.kind == .formula {
                guard let f = try? Formula.compile(c.formula, table: vm.table) else {
                    return c.formula.localizedCaseInsensitiveContains(name)
                }
                return f.columns.contains(column)
            }
            return vm.table.index(of: c.column) == column
                || (c.target == .column && vm.table.index(of: c.otherColumn) == column)
        }.map(\.id)
    }

    private func conditionBinding(_ id: UUID) -> Binding<FilterCondition> {
        Binding(
            get: { vm.settings.filterGroup.conditions.first { $0.id == id } ?? FilterCondition() },
            set: { new in
                if let i = vm.settings.filterGroup.conditions.firstIndex(where: { $0.id == id }) {
                    vm.settings.filterGroup.conditions[i] = new
                }
            })
    }

    private var colorRuleIDs: [UUID] {
        vm.settings.cellRules.filter { vm.table.index(of: $0.condition.column) == column }.map(\.id)
    }

    private func colorBinding(_ id: UUID) -> Binding<CellRule> {
        Binding(
            get: { vm.settings.cellRules.first { $0.id == id } ?? CellRule() },
            set: { new in
                if let i = vm.settings.cellRules.firstIndex(where: { $0.id == id }) {
                    vm.settings.cellRules[i] = new
                }
            })
    }
}

extension ScreenerViewModel {
    /// Columns that have a top-level condition or a color rule (their header ▼ is highlighted).
    var columnsWithRules: Set<Int> {
        var out = Set<Int>()
        for c in settings.filterGroup.conditions where c.isEnabled {
            if c.kind == .formula {
                if let f = try? Formula.compile(c.formula, table: table) { out.formUnion(f.columns) }
            } else {
                if let i = table.index(of: c.column) { out.insert(i) }
                if c.target == .column, let i = table.index(of: c.otherColumn) { out.insert(i) }
            }
        }
        for r in settings.cellRules where r.condition.isEnabled {
            if let i = table.index(of: r.condition.column) { out.insert(i) }
        }
        return out
    }
}


/// HI_CHG_DAYS threshold: a step up of the highest by more than this % starts the count again.
struct HiChgSetting: View {
    @AppStorage("hichg.min") private var minPct = 20.0

    var body: some View {
        HStack(spacing: 6) {
            Text("HI_CHG_DAYS counts days since HI_CHG >")
            TextField("", value: $minPct, format: .number).frame(width: 46).textFieldStyle(.roundedBorder)
            Stepper("", value: $minPct, in: 0...1000, step: 5).labelsHidden()
            Text("%")
        }
        .font(.caption)
        .onChange(of: minPct) { _ in DeliveryCenter.shared.refreshColumns() }
        .help("HI_CHG = % the delivery chart's blue 'highest' rose at its last step up (follows the chart's Delivery metric and Length). Also in the chart legend and H+ markers.")
    }
}


/// LINE_GROW = smooth line ÷ smooth line N trading days ago — choose N.
struct LineGrowSetting: View {
    @AppStorage("line.growN") private var n = 10
    @AppStorage("line.growN2") private var n2 = 0
    @AppStorage("line.growN3") private var n3 = 0
    private let choices = [5, 10, 20, 30, 44, 66, 100]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("LINE_GROW = smooth QTY ÷ smooth QTY")
                Picker("", selection: $n) { ForEach(choices, id: \.self) { Text("\($0) days ago").tag($0) } }
                    .labelsHidden().fixedSize()
            }
            HStack(spacing: 6) {
                Text("Also in the chart legend:")
                Picker("", selection: $n2) { Text("—").tag(0); ForEach(choices, id: \.self) { Text("\($0)d").tag($0) } }.labelsHidden().fixedSize()
                Picker("", selection: $n3) { Text("—").tag(0); ForEach(choices, id: \.self) { Text("\($0)d").tag($0) } }.labelsHidden().fixedSize()
            }
        }
        .font(.caption)
        .onChange(of: n) { _ in DeliveryCenter.shared.refreshColumns() }
        .help("The delivery chart's orange line (smooth QTY, or whatever the chart's Delivery metric is) today ÷ N trading days ago · 1.00 = unchanged · 1.50 = 50% higher")
    }
}


/// HI_STEPS / HI_CLIMB look-back.
struct HiStepsSetting: View {
    @AppStorage("hi.stepsN") private var n = 22
    @AppStorage("pressure.band") private var band = 2.0
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
        Picker("HI_ / LINE_ STEPS & CLIMB over the last", selection: $n) { ForEach([5, 10, 20, 22, 30, 44, 66, 100], id: \.self) { Text("\($0) days").tag($0) } }
            .font(.caption).fixedSize()
            .onChange(of: n) { _ in DeliveryCenter.shared.refreshColumns() }
            .help("HI_STEPS = how many times the blue highest stepped up in these days · HI_CLIMB = % it changed over them · LINE_STEPS / LINE_CLIMB = the same for the orange line (smooth QTY): days it rose, % change")
        HStack(spacing: 4) {
            Text("PRESSURE: close moving less than")
            TextField("", value: $band, format: .number).frame(width: 40)
            Text("% over those days = sideways (0)")
        }
        .font(.caption)
        .onChange(of: band) { _ in DeliveryCenter.shared.refreshColumns() }
        .help("PRESSURE = correlation of smooth QTY with the close over the same N days: +1 rising together, −1 delivery up while price falls, 0 sideways")
        }
    }
}


/// SHAPE: daily, weekly or monthly closes.
struct ShapeSetting: View {
    @EnvironmentObject var vm: ScreenerViewModel
    @AppStorage("shape.mode") private var mode = "D"
    var body: some View {
        Picker("Shape of the last 24", selection: $mode) { Text("days").tag("D"); Text("weeks").tag("W"); Text("months").tag("M") }
            .pickerStyle(.segmented).font(.caption)
            .onChange(of: mode) { _ in vm.scheduleTableRebuild() }
            .help("A tiny line of the closes; sorting uses the % change over the same stretch")
    }
}
