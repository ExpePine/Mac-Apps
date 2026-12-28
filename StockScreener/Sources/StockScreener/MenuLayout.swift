import SwiftUI
import AppKit

/// Your own arrangement of the window menus (Open menu + Tools menu): groups, order, removed windows,
/// templates, and which windows you haven't opened for 30+ days (shown with ✕ so you can remove them).
enum MenuLayout {
    struct Group: Codable, Equatable, Identifiable { var name: String; var ids: [String]; var id: String { name } }
    static let layoutKey = "menu.layout", hiddenKey = "menu.hidden", usedKey = "menu.lastUsed", sinceKey = "menu.since"
    static let unusedDays = 30.0

    static var all: [AppWindow] { AppWindows.groups.flatMap(\.windows) }
    static func window(_ id: String) -> AppWindow? { all.first { $0.id == id } }
    static var defaultLayout: [Group] { AppWindows.groups.map { Group(name: $0.name, ids: $0.windows.map(\.id)) } }

    static var saved: [Group]? {
        guard let s = UserDefaults.standard.string(forKey: layoutKey), let d = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([Group].self, from: d)
    }
    static var hidden: Set<String> { Set((UserDefaults.standard.string(forKey: hiddenKey) ?? "").split(separator: "|").map(String.init)) }

    static func save(_ g: [Group], hidden h: Set<String>) {
        if let d = try? JSONEncoder().encode(g), let s = String(data: d, encoding: .utf8) { UserDefaults.standard.set(s, forKey: layoutKey) }
        UserDefaults.standard.set(Array(h).sorted().joined(separator: "|"), forKey: hiddenKey)
    }

    /// The groups as you arranged them; windows added in later versions go to their usual group (or "More").
    static var layout: [Group] {
        var g = saved ?? defaultLayout
        let known = Set(g.flatMap(\.ids))
        let valid = Set(all.map(\.id))
        for i in g.indices { g[i].ids = g[i].ids.filter { valid.contains($0) } }
        for dg in AppWindows.groups {
            for w in dg.windows where !known.contains(w.id) {
                if let i = g.firstIndex(where: { $0.name == dg.name }) { g[i].ids.append(w.id) }
                else if let i = g.firstIndex(where: { $0.name == "More" }) { g[i].ids.append(w.id) }
                else { g.append(Group(name: "More", ids: [w.id])) }
            }
        }
        return g
    }

    /// What the menus show: your groups, without removed windows, empty groups left out.
    static var groups: [AppWindowGroup] {
        let h = hidden
        return layout.compactMap { g in
            let ws = g.ids.filter { !h.contains($0) }.compactMap(window)
            guard !ws.isEmpty else { return nil }
            let icon = AppWindows.groups.first { $0.name == g.name }?.icon ?? "folder"
            return AppWindowGroup(name: g.name, icon: icon, windows: ws)
        }
    }

    // MARK: use

    static func markUsed(_ id: String) {
        guard window(id) != nil else { return }
        var u = UserDefaults.standard.dictionary(forKey: usedKey) as? [String: Double] ?? [:]
        u[id] = Date().timeIntervalSince1970
        UserDefaults.standard.set(u, forKey: usedKey)
    }
    /// Days since you last opened it (counted from when tracking began, for windows never opened since).
    static func idleDays(_ id: String) -> Double {
        let d = UserDefaults.standard
        if d.object(forKey: sinceKey) == nil { d.set(Date().timeIntervalSince1970, forKey: sinceKey) }
        let u = d.dictionary(forKey: usedKey) as? [String: Double] ?? [:]
        let last = u[id] ?? d.double(forKey: sinceKey)
        return (Date().timeIntervalSince1970 - last) / 86_400
    }
    static func unused(_ id: String) -> Bool { idleDays(id) >= unusedDays }

    static func remove(_ id: String) {
        var h = hidden; h.insert(id); save(layout, hidden: h)
    }

    /// Notices windows you open any way (buttons inside other windows too), not only from the menus.
    @MainActor private static var tracking = false
    @MainActor static func startTracking() {
        guard !tracking else { return }
        tracking = true
        _ = idleDays("")                                             // sets the start date once
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { n in
            guard let w = n.object as? NSWindow else { return }
            let ident = w.identifier?.rawValue ?? ""
            if let m = all.first(where: { ident == $0.id || ident.hasPrefix($0.id + "-") || w.title == $0.title }) { markUsed(m.id) }
        }
    }

    // MARK: templates

    struct Template: Identifiable { let name: String; let note: String; let groups: [Group]; var id: String { name } }
    static var templates: [Template] {
        [
            Template(name: "Everything (as shipped)", note: "every window in its usual group", groups: defaultLayout),
            Template(name: "Daily trading", note: "gainers, charts and alerts up top; the rest under More", groups: [
                Group(name: "Today", ids: ["gainers", "quick", "filter", "changes", "picks", "watch", "sectors", "delchart"]),
                Group(name: "Charts", ids: ["chart", "gainerCharts", "reel", "newschart", "earnsum"]),
                Group(name: "Alerts", ids: ["alertlog", "tracker", "alerts"]),
            ]),
            Template(name: "Research & tests", note: "studies and back-tests first", groups: [
                Group(name: "Studies", ids: ["fdays", "timecheck", "purecounts", "expepine", "mbcombos", "leadtime", "patterns"]),
                Group(name: "Multibaggers", ids: ["multibaggers", "mbcompare", "killchain"]),
                Group(name: "Delivery & models", ids: ["delivery", "eventscan", "perf", "hmm", "weights", "pine"]),
                Group(name: "Charts", ids: ["chart", "gainerCharts", "reel"]),
            ]),
            Template(name: "Minimal", note: "five windows; everything else under More", groups: [
                Group(name: "Main", ids: ["gainers", "filter", "chart", "delivery", "fdays"]),
            ]),
        ]
    }
    /// A template's groups, with every window it doesn't name collected under More.
    static func apply(_ t: Template) {
        var g = t.groups
        let named = Set(g.flatMap(\.ids))
        let rest = all.map(\.id).filter { !named.contains($0) }
        if !rest.isEmpty { g.append(Group(name: "More", ids: rest)) }
        save(g, hidden: hidden)
    }
}

/// Organise the window menus: drag order, move between groups, rename / add groups, remove windows, templates.
struct MenuOrganizerView: View {
    @AppStorage(MenuLayout.layoutKey) private var layoutRaw = ""            // redraw on change
    @AppStorage(MenuLayout.hiddenKey) private var hiddenRaw = ""
    @State private var groups: [MenuLayout.Group] = MenuLayout.layout
    @State private var hidden: Set<String> = MenuLayout.hidden
    @State private var newGroup = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Organise the menu").font(.title2.bold())
                Spacer()
                Menu("Templates") {
                    ForEach(MenuLayout.templates) { t in
                        Button("\(t.name) — \(t.note)") { MenuLayout.apply(t); reload() }
                    }
                }.fixedSize()
            }
            Text("Drag windows to reorder within a group; use ▸ to move one to another group. ✕ removes a window from the menus (Removed, below, brings it back). Grey “30+ days” = you haven't opened it for a month.")
                .font(.caption).foregroundStyle(.secondary)
            List {
                ForEach($groups) { $g in
                    Section {
                        ForEach(g.ids.filter { !hidden.contains($0) }, id: \.self) { id in row(id, in: g.name) }
                            .onMove { from, to in move(in: g.name, from: from, to: to) }
                    } header: {
                        HStack {
                            TextField("Group", text: $g.name, onCommit: commit).textFieldStyle(.plain).font(.headline)
                            Spacer()
                            Button { moveGroup(g.name, -1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless)
                            Button { moveGroup(g.name, 1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless)
                            if g.ids.allSatisfy({ hidden.contains($0) }) {
                                Button { groups.removeAll { $0.name == g.name }; commit() } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless).help("Delete this empty group")
                            }
                        }
                    }
                }
                if !hidden.isEmpty {
                    Section("Removed") {
                        ForEach(Array(hidden).sorted(), id: \.self) { id in
                            HStack {
                                Label(MenuLayout.window(id)?.title ?? id, systemImage: MenuLayout.window(id)?.icon ?? "questionmark").foregroundStyle(.secondary)
                                Spacer()
                                Button("Bring back") { hidden.remove(id); commit() }.controlSize(.small)
                            }
                        }
                    }
                }
            }
            HStack {
                TextField("New group name", text: $newGroup).frame(width: 200)
                Button("Add group") {
                    let n = newGroup.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty, !groups.contains(where: { $0.name == n }) else { return }
                    groups.append(.init(name: n, ids: [])); newGroup = ""; commit()
                }
                Spacer()
                Button("Reset to as shipped") { groups = MenuLayout.defaultLayout; hidden = []; commit() }
            }
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 560)
    }

    private func row(_ id: String, in group: String) -> some View {
        let w = MenuLayout.window(id)
        let idle = MenuLayout.idleDays(id)
        return HStack {
            Label(w?.title ?? id, systemImage: w?.icon ?? "questionmark")
            if idle >= MenuLayout.unusedDays { Text("\(Int(idle))+ days unused").font(.caption2).foregroundStyle(.secondary) }
            Spacer()
            Menu {
                ForEach(groups.filter { $0.name != group }) { g in Button(g.name) { moveTo(id, from: group, to: g.name) } }
            } label: { Image(systemName: "arrowshape.turn.up.right") }
                .menuStyle(.borderlessButton).fixedSize().help("Move to another group")
            Button { hidden.insert(id); commit() } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless).foregroundStyle(idle >= MenuLayout.unusedDays ? Color.red : Color.secondary)
                .help("Remove from the menus")
        }
    }

    private func move(in group: String, from: IndexSet, to: Int) {
        guard let gi = groups.firstIndex(where: { $0.name == group }) else { return }
        var shown = groups[gi].ids.filter { !hidden.contains($0) }
        shown.move(fromOffsets: from, toOffset: to)
        groups[gi].ids = shown + groups[gi].ids.filter { hidden.contains($0) }
        commit()
    }
    private func moveTo(_ id: String, from: String, to: String) {
        guard let a = groups.firstIndex(where: { $0.name == from }), let b = groups.firstIndex(where: { $0.name == to }) else { return }
        groups[a].ids.removeAll { $0 == id }; groups[b].ids.append(id); commit()
    }
    private func moveGroup(_ name: String, _ d: Int) {
        guard let i = groups.firstIndex(where: { $0.name == name }), groups.indices.contains(i + d) else { return }
        groups.swapAt(i, i + d); commit()
    }
    private func commit() { MenuLayout.save(groups, hidden: hidden) }
    private func reload() { groups = MenuLayout.layout; hidden = MenuLayout.hidden }
}
