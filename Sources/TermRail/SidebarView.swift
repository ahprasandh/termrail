import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    @EnvironmentObject var s: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Workspaces").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button { s.organizing.toggle() } label: {
                    Image(systemName: "checklist")
                        .foregroundStyle(s.organizing ? Color.blue : Color.primary)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Organize: select tabs, then move them")
                Button { s.newWorkspacePrompt() } label: {
                    Image(systemName: "plus").frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("New workspace")
                Menu {
                    Button("New workspace…") { s.newWorkspacePrompt() }
                    Button("Hide rail   ⌃⌥0") { (NSApp.delegate as? AppDelegate)?.toggle() }
                    Button("Open debug log") { NSWorkspace.shared.open(Log.url) }
                    Divider()
                    Button("Quit TermRail") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More")
            }
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 6)

            if let u = s.undo {
                HStack {
                    Text(u.label).font(.system(size: 11)).foregroundStyle(.orange)
                    Spacer()
                    Button("Undo") { s.undoUngroup() }.buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(.blue)
                    Button { s.undo = nil } label: { Image(systemName: "xmark").font(.system(size: 9)) }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.bottom, 6)
            }
            if let n = s.notice {
                Text(n).font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.bottom, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if s.organizing {
                OrganizeBar()
            } else if s.selection.count > 1 {
                HStack {
                    Text("\(s.selection.count) tabs selected · drag or right-click").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear") { s.selection = [] }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.blue)
                }
                .padding(.horizontal, 12).padding(.bottom, 6)
            }
            if let e = s.error {
                Text(e).font(.system(size: 11)).foregroundStyle(.orange)
                    .padding(.horizontal, 12).padding(.bottom, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if s.movingTTYs == nil { SearchBox() }

            if s.movingTTYs != nil {
                MovePicker()
            } else if s.searching && !s.query.trimmingCharacters(in: .whitespaces).isEmpty {
                SearchResults()
            } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if s.workspaces.isEmpty {
                        Text("No workspaces yet. Right-click a tab under Unsorted → New workspace from this tab.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .padding(8).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Array(s.workspaces.enumerated()), id: \.element.id) { i, ws in
                        WorkspaceRow(ws: ws, number: i + 1)
                    }
                    let free = s.unsorted
                    if !free.isEmpty {
                        UnsortedDrop()
                        ForEach(free) { group in
                            UnsortedWindow(win: group.win, tabs: group.tabs)
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            }

            // Footer appears only when a setting breaks TermRail.
            if s.tabbingAlways || s.desktopKeysClash {
                Divider().opacity(0.4)
                VStack(alignment: .leading, spacing: 4) {
                    if s.tabbingAlways {
                        warning("Set Desktop & Dock → Prefer tabs → Never")
                    }
                    if s.desktopKeysClash {
                        warning("⌃1–9 is taken by Switch to Desktop: turn off in Keyboard Shortcuts → Mission Control")
                    }
                }
                .font(.system(size: 11))
                .padding(12)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func warning(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Circle().fill(Color.orange).frame(width: 7, height: 7).padding(.top, 4)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct WorkspaceRow: View {
    @EnvironmentObject var s: Store
    let ws: Workspace
    let number: Int
    @State private var dropOver = false

    var body: some View {
        let tabs = s.liveTabs(ws)
        let active = s.activeWorkspaceID == ws.id
        let windowCount = Set(tabs.map(\.windowID)).count
        VStack(alignment: .leading, spacing: 1) {
            Button { s.open(ws) } label: {
                HStack(spacing: 8) {
                    Circle().fill(Color(hex: ws.color)).frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(ws.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        if tabs.isEmpty {
                            Text(ws.folders.isEmpty ? "empty · right-click a tab → Move to" : "closed · right-click → Reopen tabs")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if number <= 9 {
                        Text("⌃\(number)").font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                    if !tabs.isEmpty {
                        Text("\(tabs.count)").font(.system(size: 11)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                }
                .padding(.vertical, 6).padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7).fill(
                    dropOver ? Color.blue.opacity(0.35) : (active ? Color.white.opacity(0.13) : .clear)))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(dropOver ? Color.blue : .clear, lineWidth: 1.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Drop tabs on a workspace to move them into it.
            .onDrop(of: [UTType.plainText], isTargeted: $dropOver) { providers in
                readTTYs(providers) { s.assign($0, to: ws) }
            }
            .contextMenu {
                Button("Rename…") { s.rename(ws) }
                Menu("Color") {
                    ForEach(Store.palette.indices, id: \.self) { i in
                        Button(Store.palette[i].0) { s.recolor(ws, Store.palette[i].1) }
                    }
                }
                Button("Move up") { s.move(ws, by: -1) }
                Button("Move down") { s.move(ws, by: 1) }
                Button("New tab in this workspace") { s.newTab(in: ws) }
                if tabs.isEmpty && !ws.folders.isEmpty {
                    Button("Reopen tabs (\(ws.folders.count)) in a new window") { s.rebuild(ws) }
                }
                Divider()
                Button("Delete workspace…") { s.delete(ws) }
            }

            if active || s.organizing {
                ForEach(tabs) { t in
                    TabRow(tab: t, showWindow: windowCount > 1) { s.open(ws, tty: t.tty) }
                }
                Button { s.newTab(in: ws) } label: {
                    HStack(spacing: 6) { Image(systemName: "plus"); Text("New tab") }
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.leading, 26).padding(.vertical, 4)
            }
        }
    }
}

struct TabRow: View {
    @EnvironmentObject var s: Store
    let tab: TTab
    var showWindow = false
    var indent = true
    var badge: String? = nil
    let action: () -> Void
    @State private var dropOver = false

    var body: some View {
        let isFront = s.frontTab?.tty == tab.tty
        let selected = s.selection.contains(tab.tty)
        // A plain view with a tap gesture, not a Button: a Button captures the mouse and
        // prevents dragging from starting.
        HStack(alignment: .top, spacing: 7) {
            if s.organizing {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 12)).foregroundStyle(selected ? Color.blue : Color.secondary)
                    .padding(.top, 1)
            } else {
                Circle().fill(s.isBusy(tab) ? Color.green : Color.gray.opacity(0.6)).frame(width: 6, height: 6)
                    .padding(.top, 5)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(s.label(tab)).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                if let path = s.cwdByTTY[tab.tty] {
                    Text(abbrev(path)).font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer()
            if showWindow, let n = s.windowNumber(tab.windowID) {
                Text("w\(n)").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            if let badge {
                Text(badge).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .padding(.vertical, 4).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(
            selected ? Color.blue.opacity(0.35) : (isFront && !s.organizing ? Color.orange.opacity(0.22) : .clear)))
        .contentShape(Rectangle())
        .padding(.leading, indent ? 18 : 0)
        .onTapGesture {
            if s.organizing || NSEvent.modifierFlags.contains(.command) {
                s.toggleSelect(tab.tty)
            } else {
                s.selection = []
                action()
            }
        }
        // Drop tabs onto a tab to put them just above it (reorder, or move into its workspace).
        .overlay(alignment: .top) {
            if dropOver {
                Rectangle().fill(Color.blue).frame(height: 2).padding(.leading, indent ? 18 : 0)
            }
        }
        .onDrop(of: [UTType.plainText], isTargeted: $dropOver) { providers in
            readTTYs(providers) { s.place($0, before: tab.tty) }
        }
        .onDrag {
            // Dragging a selected tab drags the whole selection.
            NSItemProvider(object: s.targets(tab).joined(separator: "\n") as NSString)
        }
        .contextMenu { TabMenu(tab: tab) }
    }
}

/// Right-click menu for any tab: move it between workspaces.
struct TabMenu: View {
    @EnvironmentObject var s: Store
    let tab: TTab

    var body: some View {
        let ttys = s.targets(tab)
        let many = ttys.count > 1
        let current = s.workspaceIndex(containing: tab.tty)
        if !many {
            Button("Rename tab…") { s.renameTab(tab) }
            if !tab.title.isEmpty && tab.title != "Terminal" {
                Button("Reset tab name") { s.renameTab(tab, reset: true) }
            }
            Divider()
        }
        if !many, let i = current {
            let order = s.workspaces[i].ttys
            let k = order.firstIndex(of: tab.tty) ?? 0
            Button("Move up") { s.moveTab(tab.tty, by: -1) }.disabled(k == 0)
            Button("Move down") { s.moveTab(tab.tty, by: 1) }.disabled(k >= order.count - 1)
            Divider()
        }
        Button(many ? "Move \(ttys.count) tabs to…" : "Move to…") { s.beginMove(ttys) }
        Button(many ? "New workspace from \(ttys.count) tabs…" : "New workspace from this tab…") {
            s.newWorkspace(fromTTYs: ttys, suggested: many ? "" : s.label(tab))
        }
        if many || current != nil {
            Button(many ? "Move \(ttys.count) tabs to Unsorted" : "Move to Unsorted") { s.unassign(ttys) }
        }
    }
}

/// "Unsorted" heading; drop tabs here to take them out of their workspace.
struct UnsortedDrop: View {
    @EnvironmentObject var s: Store
    @State private var over = false

    var body: some View {
        Text(over ? "Drop to move to Unsorted" : "Unsorted")
            .font(.system(size: 11)).foregroundStyle(over ? .primary : .secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(over ? Color.blue.opacity(0.3) : .clear))
            .padding(.top, 8)
            .onDrop(of: [UTType.plainText], isTargeted: $over) { providers in
                readTTYs(providers) { s.unassign($0) }
            }
    }
}

/// Reads the tty list carried by a dragged tab row.
func readTTYs(_ providers: [NSItemProvider], _ done: @escaping ([String]) -> Void) -> Bool {
    guard let p = providers.first, p.canLoadObject(ofClass: NSString.self) else { return false }
    _ = p.loadObject(ofClass: NSString.self) { obj, _ in
        guard let text = obj as? String else { return }
        let ttys = text.split(separator: "\n").map(String.init).filter { $0.hasPrefix("/dev/") }
        guard !ttys.isEmpty else { return }
        DispatchQueue.main.async { done(ttys) }
    }
    return true
}

struct UnsortedWindow: View {
    @EnvironmentObject var s: Store
    let win: TWin
    let tabs: [TTab]

    var body: some View {
        // A window with a single tab is just one row; a header only for windows with several tabs.
        if tabs.count == 1 && win.tabs.count == 1, let t = tabs.first {
            TabRow(tab: t, indent: false) { s.focus(t) }
        } else {
            header
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                Image(systemName: "macwindow").font(.system(size: 10)).foregroundStyle(.secondary)
                Text(win.shortName).font(.system(size: 12)).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(tabs.count)").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.vertical, 5).padding(.horizontal, 8)
            .contentShape(Rectangle())
            .contextMenu {
                Button("New workspace from these \(tabs.count) tabs…") { s.newWorkspace(from: tabs, suggested: win.shortName) }
                Menu("Move all to") {
                    ForEach(s.workspaces) { ws in Button(ws.name) { s.assign(tabs.map(\.tty), to: ws) } }
                }
            }
            ForEach(tabs) { t in
                TabRow(tab: t) { s.focus(t) }
            }
        }
    }
}

func abbrev(_ path: String) -> String {
    let home = NSHomeDirectory()
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}

extension Color {
    init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// Shown in Organize mode: click tabs to tick them, then move them all at once.
struct OrganizeBar: View {
    @EnvironmentObject var s: Store

    var body: some View {
        let ttys = s.allTabs.map(\.tty).filter { s.selection.contains($0) }
        VStack(alignment: .leading, spacing: 6) {
            Text(ttys.isEmpty ? "Click tabs to select them" : "\(ttys.count) selected")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("Move to…") { s.beginMove(ttys) }
                    .disabled(ttys.isEmpty)
                    .buttonStyle(.plain).foregroundStyle(ttys.isEmpty ? Color.secondary : Color.blue)
                Spacer()
                Button("Done") { s.organizing = false }
                    .buttonStyle(.plain).foregroundStyle(.blue)
            }
            .font(.system(size: 12))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.blue.opacity(0.12)))
        .padding(.horizontal, 8).padding(.bottom, 6)
    }
}

/// Search field at the top of the rail. Click it or press ⌃⌥F; Enter opens the first match, Esc closes.
struct SearchBox: View {
    @EnvironmentObject var s: Store
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
            if s.searching {
                TextField("Search tabs", text: $s.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($focused)
                    .onAppear { DispatchQueue.main.async { focused = true } }
                    .onSubmit {
                        if let first = s.searchResults.first { s.openResult(first) } else { s.endSearch() }
                    }
                    .onExitCommand { s.endSearch() }
                Button { s.endSearch() } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            } else {
                Text("Search tabs").font(.system(size: 12)).foregroundStyle(.tertiary)
                Spacer()
                Text("⌃⌥F").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.25)))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(s.searching ? Color.blue.opacity(0.7) : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { if !s.searching { s.beginSearch() } }
        .padding(.horizontal, 10).padding(.bottom, 6)
    }
}

/// Flat list of matching tabs, with the workspace each one is in. Rows work like the normal
/// list: click opens, ⌘-click or Organize mode ticks, right-click → Move to…, drag.
struct SearchResults: View {
    @EnvironmentObject var s: Store

    var body: some View {
        let results = s.searchResults
        VStack(alignment: .leading, spacing: 4) {
            if s.organizing && !results.isEmpty {
                let all = results.allSatisfy { s.selection.contains($0.tty) }
                Button(all ? "Unselect these \(results.count)" : "Select all \(results.count) results") {
                    if all { results.forEach { s.selection.remove($0.tty) } }
                    else { results.forEach { s.selection.insert($0.tty) } }
                }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.blue)
                .padding(.horizontal, 14)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if results.isEmpty {
                        Text("No tabs match").font(.system(size: 11)).foregroundStyle(.secondary).padding(8)
                    }
                    ForEach(results) { t in
                        TabRow(tab: t, indent: false,
                               badge: s.workspaceIndex(containing: t.tty).map { s.workspaces[$0].name } ?? "Unsorted") {
                            s.openResult(t)
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
        }
    }
}

/// "Move to…" picker: type to filter workspaces, Enter picks the top one (or creates a new
/// workspace with that name), Esc cancels.
struct MovePicker: View {
    @EnvironmentObject var s: Store
    @FocusState private var focused: Bool

    var body: some View {
        let n = s.movingTTYs?.count ?? 0
        let q = s.pickerQuery.trimmingCharacters(in: .whitespaces)
        let matches = s.workspaces.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) }
        let exact = s.workspaces.contains { $0.name.caseInsensitiveCompare(q) == .orderedSame }
        VStack(alignment: .leading, spacing: 6) {
            Text("Move \(n) tab\(n == 1 ? "" : "s") to…").font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.horizontal, 12)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Workspace", text: $s.pickerQuery)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .focused($focused)
                    .onAppear { DispatchQueue.main.async { focused = true } }
                    .onSubmit {
                        if let first = matches.first { s.moveSelected(to: first) }
                        else if !q.isEmpty { s.moveToNew(q) }
                    }
                    .onExitCommand { s.endMove() }
                Button { s.endMove() } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.25)))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.blue.opacity(0.7), lineWidth: 1))
            .padding(.horizontal, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(matches.enumerated()), id: \.element.id) { i, ws in
                        pickRow(dot: Color(hex: ws.color), name: ws.name, count: s.liveTabs(ws).count, top: i == 0)
                            .onTapGesture { s.moveSelected(to: ws) }
                    }
                    if !q.isEmpty && !exact {
                        pickRow(icon: "plus", name: "New workspace “\(q)”", top: matches.isEmpty)
                            .onTapGesture { s.moveToNew(q) }
                    }
                    Divider().opacity(0.4).padding(.vertical, 4)
                    pickRow(icon: "tray", name: "Unsorted", top: false)
                        .onTapGesture { s.moveToUnsorted() }
                }
                .padding(.horizontal, 6)
            }
        }
    }

    private func pickRow(dot: Color? = nil, icon: String? = nil, name: String, count: Int? = nil, top: Bool) -> some View {
        HStack(spacing: 8) {
            if let dot { Circle().fill(dot).frame(width: 9, height: 9) }
            if let icon { Image(systemName: icon).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 9) }
            Text(name).font(.system(size: 13)).lineLimit(1)
            Spacer()
            if let count, count > 0 { Text("\(count)").font(.system(size: 11)).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 6).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 7).fill(top ? Color.blue.opacity(0.25) : .clear))
        .contentShape(Rectangle())
    }
}
