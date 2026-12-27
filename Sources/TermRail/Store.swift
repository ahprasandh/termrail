import AppKit
import SwiftUI

/// A workspace is a named group of Terminal tabs. Its tabs can share a window with other
/// workspaces' tabs, or span several windows. Tabs are identified by their tty, which stays
/// the same for as long as the tab is open.
struct Workspace: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var color: String
    var ttys: [String] = []      // member tabs, in the order shown in the rail
    var folders: [String] = []   // last known folder of each tab, used to rebuild a closed workspace
    var lastTTY: String?         // tab you were last on in this workspace

    init(name: String, color: String, ttys: [String] = [], folders: [String] = []) {
        self.name = name
        self.color = color
        self.ttys = ttys
        self.folders = folders
    }

    // Tolerant decoding, so files from older versions still load.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Workspace"
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "#8D929D"
        ttys = try c.decodeIfPresent([String].self, forKey: .ttys) ?? []
        folders = try c.decodeIfPresent([String].self, forKey: .folders) ?? []
        lastTTY = try c.decodeIfPresent(String.self, forKey: .lastTTY)
    }
}

private struct SaveFile: Codable {
    var terminalPID: Int32?      // ttys only mean anything for this Terminal process
    var workspaces: [Workspace]
}

struct Undo {
    let label: String
    let groups: [UUID: [String]]
}

/// Plain-text trace of everything that changes tab membership, for debugging.
/// Written to ~/workspace/personal/termrail/debug.log (or ~/Library/Logs/TermRail.log).
enum Log {
    static let url: URL = {
        let proj = NSHomeDirectory() + "/workspace/personal/termrail"
        return FileManager.default.fileExists(atPath: proj)
            ? URL(fileURLWithPath: proj + "/debug.log")
            : URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/TermRail.log")
    }()
    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f
    }()

    static func write(_ msg: String) {
        let line = "\(fmt.string(from: Date()))  \(msg)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else if !FileManager.default.fileExists(atPath: url.path) {
            try? data.write(to: url)   // only create; never overwrite an existing log
        }
        // Keep it small: trim to the last ~1 MB when it passes 2 MB.
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil,
           size > 2_000_000, let all = try? Data(contentsOf: url) {
            try? all.suffix(1_000_000).write(to: url)
        }
    }
}

final class Store: ObservableObject {
    @Published var workspaces: [Workspace] = []
    @Published var windows: [TWin] = []          // front-to-back
    @Published var error: String?
    @Published var notice: String?                    // short info line, clears itself
    @Published var selection: Set<String> = []        // selected tabs (by tty)
    @Published var undo: Undo?                         // offered after several tabs leave workspaces at once
    @Published var movingTTYs: [String]?               // tabs waiting in the Move to… picker
    @Published var pickerQuery = ""
    @Published var searching = false
    @Published var query = ""
    var searchKeyHook: ((Bool) -> Void)?
    @Published var organizing = false { didSet { if !organizing { selection = [] } } }
    @Published var hookByTTY: [String: HookState] = [:]   // from the zsh hook (folder, command)
    @Published var cwdByTTY: [String: String] = [:]   // each tab's current folder, refreshed every few seconds
    @Published var tabbingAlways = false
    @Published var desktopKeysClash = false

    let width: CGFloat = 260
    static let palette: [(String, String)] = [
        ("Orange", "#FF7A1A"), ("Blue", "#2F7BFF"), ("Green", "#3DDC84"), ("Purple", "#B02BD6"),
        ("Yellow", "#FFC53D"), ("Red", "#FF4D6D"), ("Teal", "#2EC4B6"), ("Grey", "#8D929D"),
    ]

    private var timer: Timer?
    private var reading = false
    private var actionGen = 0
    private var missingCount: [String: Int] = [:]          // tty → reads in a row it was absent
    private var lastTerminalPID: Int32?
    private var partialStreak = 0
    private var lastRead = Date.distantPast
    private var readAgain = false
    private var refreshScheduled = false
    private lazy var terminalWatcher = TerminalWatcher { [weak self] in self?.scheduleRefresh() }
    private lazy var hookWatcher = HookWatcher { [weak self] state in self?.applyHook(state) }
    private var seenProcess: [String: String] = [:]    // tty → program seen on the last read
    private var shownProcess: [String: String] = [:]   // tty → program shown (seen twice in a row)
    private var lastTabList = ""
    private var lastPartialWhy = ""
    private var restorePending = false                    // Terminal restarted: put tabs back by folder
    private var restoreKey = ""
    private var ticks = 0
    private var knownTTYs: Set<String> = []
    private var selectedByWindow: [Int: String] = [:]   // window id → selected tab tty, last snapshot
    private let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TermRail", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("workspaces.json")
    }()

    init() {
        Log.write("──── TermRail started (pid \(ProcessInfo.processInfo.processIdentifier)), Terminal pid \(terminalPID().map(String.init) ?? "none"), open files \(Terminal.openFileCount())")
        load()
        checkHealth()
        if let pid = terminalPID() { terminalWatcher.attach(pid: pid) }
        hookWatcher.start()
        refresh()
        // Mostly event-driven: Terminal notifications and the zsh hook trigger reads. This timer
        // only runs a slow safety check, plus a fast one if notifications aren't available.
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.ticks += 1
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.Terminal"
            let every: TimeInterval = self.terminalWatcher.active ? (front ? 15 : 60) : (front ? 1 : 5)
            if Date().timeIntervalSince(self.lastRead) >= every { self.refresh() }
            if self.ticks % 30 == 0 {
                self.refreshFolders()
                self.checkHealth()
                self.captureFolders()
            }
            if self.ticks % 300 == 0 { Log.write("health: open files \(Terminal.openFileCount())") }
        }
    }

    /// Coalesces bursts of notifications into one read of Terminal.
    func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.refreshScheduled = false
            self?.refresh()
        }
    }

    /// The zsh hook reported a change: update folders and programs, and re-read the tab list
    /// (the change may be a tab opening or closing).
    private func applyHook(_ state: [String: HookState]) {
        if hookByTTY != state { hookByTTY = state }
        var map = cwdByTTY
        for (tty, h) in state where !h.folder.isEmpty { map[tty] = h.folder }
        if cwdByTTY != map { cwdByTTY = map }
        if restorePending { tryRestore(ttys: allTabs.map(\.tty), map: cwdByTTY) }
        scheduleRefresh()
    }

    // MARK: - Debug helpers

    private func groupsSnapshot() -> [UUID: [String]] {
        Dictionary(workspaces.map { ($0.id, $0.ttys) }, uniquingKeysWith: { a, _ in a })
    }

    private func describe() -> String {
        workspaces.map { "\($0.name)=[\($0.ttys.map { $0.replacingOccurrences(of: "/dev/", with: "") }.joined(separator: ","))]" }
            .joined(separator: " ")
    }

    private func name(_ i: Int) -> String { workspaces.indices.contains(i) ? workspaces[i].name : "?" }

    /// Puts back the memberships from before the last automatic ungrouping (tabs still open only).
    func undoUngroup() {
        guard let u = undo else { return }
        let live = Set(allTabs.map(\.tty))
        for (id, ttys) in u.groups {
            let back = ttys.filter { live.contains($0) }
            for t in back { for j in workspaces.indices { workspaces[j].ttys.removeAll { $0 == t } } }
            if let i = workspaces.firstIndex(where: { $0.id == id }) {
                workspaces[i].ttys = back + workspaces[i].ttys.filter { !back.contains($0) }
            }
        }
        undo = nil
        save()
        Log.write("undo: restored memberships → \(describe())")
    }

    // MARK: - Persistence

    private func terminalPID() -> Int32? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").first?.processIdentifier
    }

    private func load() {
        guard let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(SaveFile.self, from: d) else {
            Log.write("load: no saved workspaces")
            return
        }
        workspaces = s.workspaces
        Log.write("load: saved Terminal pid \(s.terminalPID.map(String.init) ?? "none"), memberships \(describe())")
        // A restarted Terminal reuses tty names for unrelated tabs, so forget memberships.
        if s.terminalPID == nil || s.terminalPID != terminalPID() {
            for i in workspaces.indices { workspaces[i].ttys = []; workspaces[i].lastTTY = nil }
            restorePending = true
            Log.write("load: CLEARED all memberships (Terminal pid now \(terminalPID().map(String.init) ?? "none")); will restore by folder")
        }
    }

    func save() {
        let s = SaveFile(terminalPID: terminalPID(), workspaces: workspaces)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: file, options: .atomic) }
    }

    // MARK: - Live state

    var allTabs: [TTab] { windows.flatMap(\.tabs) }

    var tabsByTTY: [String: TTab] {
        Dictionary(allTabs.map { ($0.tty, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func liveTabs(_ ws: Workspace) -> [TTab] {
        let map = tabsByTTY
        return ws.ttys.compactMap { map[$0] }
    }

    func workspaceIndex(containing tty: String) -> Int? {
        workspaces.firstIndex { $0.ttys.contains(tty) }
    }

    /// The selected tab of the frontmost Terminal window.
    var frontTab: TTab? {
        windows.first?.tabs.first { $0.selected }
    }

    var activeWorkspaceID: UUID? {
        guard let t = frontTab, let i = workspaceIndex(containing: t.tty) else { return nil }
        return workspaces[i].id
    }

    struct UnsortedGroup: Identifiable {
        let win: TWin
        let tabs: [TTab]
        var id: Int { win.id }
    }

    /// Reads every tab's current folder in the background (ps + lsof per tab).
    /// Folder lookup for tabs the zsh hook doesn't cover (bash, tabs opened before the hook was
    /// added). One batched ps + lsof, every 30 s.
    func refreshFolders() {
        let ttys = allTabs.map(\.tty).filter { hookByTTY[$0] == nil }
        guard !ttys.isEmpty else {
            if restorePending { tryRestore(ttys: allTabs.map(\.tty), map: cwdByTTY) }
            return
        }
        Terminal.q.async {
            let found = Terminal.cwds(ttys: ttys)
            DispatchQueue.main.async {
                // Keep the last known folder when a lookup fails, so paths don't blink;
                // drop only tabs that are gone.
                let live = Set(self.allTabs.map(\.tty))
                var map = self.cwdByTTY.filter { live.contains($0.key) }
                map.merge(found) { _, new in new }
                if self.cwdByTTY != map { self.cwdByTTY = map }
                if self.restorePending { self.tryRestore(ttys: self.allTabs.map(\.tty), map: map) }
            }
        }
    }

    /// After a Terminal restart, waits until the restored tabs have settled (same set on two folder
    /// reads, every folder known), then puts tabs back by folder once.
    private func tryRestore(ttys: [String], map: [String: String]) {
        guard map.count == ttys.count else { return }
        let key = ttys.sorted().joined(separator: ",")
        guard key == restoreKey else { restoreKey = key; return }
        restorePending = false
        restoreByFolder(map)
    }

    /// A free tab goes back to a workspace only when its folder is unambiguous: exactly one workspace
    /// remembers that folder, and no more tabs are open there than the workspace had. Otherwise all
    /// tabs in that folder stay in Unsorted.
    func restoreByFolder(_ map: [String: String]) {
        let assigned = Set(workspaces.flatMap(\.ttys))
        var groups: [String: [String]] = [:]
        for t in allTabs where !assigned.contains(t.tty) {
            if let p = map[t.tty] { groups[p, default: []].append(t.tty) }
        }
        var restored = 0, left = 0
        var touched = Set<Int>()
        for (path, ttys) in groups {
            let owners = workspaces.indices.filter { workspaces[$0].folders.contains(path) }
            guard owners.count == 1, let i = owners.first else {
                if owners.count > 1 { left += ttys.count }
                continue
            }
            let already = workspaces[i].ttys.filter { map[$0] == path }.count
            let room = workspaces[i].folders.filter { $0 == path }.count - already
            guard ttys.count <= room else { left += ttys.count; continue }
            workspaces[i].ttys.append(contentsOf: ttys)
            restored += ttys.count
            touched.insert(i)
        }
        // Keep each workspace's tabs in the order its folders were saved.
        for i in touched {
            let order = workspaces[i].folders
            workspaces[i].ttys.sort {
                (map[$0].flatMap { order.firstIndex(of: $0) } ?? .max) < (map[$1].flatMap { order.firstIndex(of: $0) } ?? .max)
            }
        }
        Log.write("restore by folder: \(restored) restored, \(left) left in Unsorted → \(describe())")
        guard restored + left > 0 else { return }
        save()
        var msg = "Restored \(restored) tab\(restored == 1 ? "" : "s") to workspaces by folder."
        if left > 0 { msg += " \(left) left in Unsorted (folder matched more than one place)." }
        show(msg)
    }

    func show(_ msg: String) {
        notice = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            if self?.notice == msg { self?.notice = nil }
        }
    }

    // MARK: - Selection (⌘-click)

    func toggleSelect(_ tty: String) {
        if selection.contains(tty) { selection.remove(tty) } else { selection.insert(tty) }
    }

    /// The tabs an action on `tab` applies to: the whole selection if `tab` is part of it.
    func targets(_ tab: TTab) -> [String] {
        guard selection.contains(tab.tty), selection.count > 1 else { return [tab.tty] }
        let order = allTabs.map(\.tty)
        return order.filter { selection.contains($0) }
    }

    func unassign(_ ttys: [String]) {
        Log.write("user: unassign \(ttys.count) tab(s)")
        for t in ttys { for j in workspaces.indices { workspaces[j].ttys.removeAll { $0 == t } } }
        selection = []
        save()
    }

    // MARK: - Search

    func beginSearch() {
        searching = true
        searchKeyHook?(true)
    }

    func endSearch() {
        searching = false
        query = ""
        searchKeyHook?(false)
    }

    /// Tabs matching every word of the query, in name, folder, program, title or workspace.
    var searchResults: [TTab] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        return allTabs.filter { t in
            let ws = workspaceIndex(containing: t.tty).map { workspaces[$0].name } ?? "unsorted"
            let hay = [label(t), cwdByTTY[t.tty] ?? "", t.process, t.title, ws, hookByTTY[t.tty]?.command ?? ""].joined(separator: " ").lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    // MARK: - Move to… picker

    func beginMove(_ ttys: [String]) {
        guard !ttys.isEmpty else { return }
        movingTTYs = ttys
        pickerQuery = ""
        searchKeyHook?(true)
    }

    func endMove() {
        movingTTYs = nil
        pickerQuery = ""
        // If you came from a search, go back to it (same filter) so you can move the next batch.
        if !searching { searchKeyHook?(false) }
    }

    func moveSelected(to ws: Workspace) {
        if let t = movingTTYs { assign(t, to: ws) }
        endMove()
    }

    func moveToUnsorted() {
        if let t = movingTTYs { unassign(t) }
        endMove()
    }

    /// Creates a workspace with the typed name and moves the tabs into it.
    func moveToNew(_ name: String) {
        if let t = movingTTYs {
            for x in t { for j in workspaces.indices { workspaces[j].ttys.removeAll { $0 == x } } }
            var ws = Workspace(name: name, color: Store.palette[workspaces.count % Store.palette.count].1)
            ws.ttys = t
            workspaces.append(ws)
            selection = []
            save()
            captureFolders()
            Log.write("user: new workspace \(name) with \(t.count) tab(s)")
        }
        endMove()
    }

    /// Opens a search result and gives the keyboard back to Terminal.
    func openResult(_ t: TTab) {
        endSearch()
        focus(t)
    }

    /// Whether a command is running in the tab (from the hook when available).
    func isBusy(_ t: TTab) -> Bool { hookByTTY[t.tty]?.busy ?? t.busy }

    /// What to call a tab in the rail: your own title, else its folder, plus any running program.
    func label(_ t: TTab) -> String {
        let title = t.title == "Terminal" ? "" : t.title
        if !title.isEmpty { return title }
        let folder = cwdByTTY[t.tty].map { $0 == NSHomeDirectory() ? "~" : ($0 as NSString).lastPathComponent }
        let shells: Set<String> = ["zsh", "bash", "fish", "sh", "login", ""]
        var proc = shownProcess[t.tty] ?? t.process
        if let h = hookByTTY[t.tty] {
            // From the hook: exact command, no guessing. ssh/mosh show the host too.
            let words = h.command.split(separator: " ").map(String.init)
            proc = !h.busy ? "" : (["ssh", "mosh"].contains(h.program) && words.count > 1
                                   ? "\(h.program) \(words.last!)" : h.program)
        }
        guard let folder else { return shells.contains(proc) ? "zsh" : proc }
        return shells.contains(proc) ? folder : "\(folder) · \(proc)"
    }

    /// Window number (w1, w2…) by creation order, so it doesn't change when you switch windows.
    func windowNumber(_ id: Int) -> Int? {
        windows.map(\.id).sorted().firstIndex(of: id).map { $0 + 1 }
    }

    /// Windows with the tabs that belong to no workspace, in a stable order (oldest window first).
    var unsorted: [UnsortedGroup] {
        let assigned = Set(workspaces.flatMap(\.ttys))
        return windows.sorted { $0.id < $1.id }.compactMap { w in
            let free = w.tabs.filter { !assigned.contains($0.tty) }
            return free.isEmpty ? nil : UnsortedGroup(win: w, tabs: free)
        }
    }

    // MARK: - Reading Terminal

    func refresh() {
        guard !reading else { readAgain = true; return }
        reading = true
        lastRead = Date()
        let gen = actionGen
        let tracked = Set(workspaces.flatMap(\.ttys)).union(knownTTYs)
        Terminal.q.async {
            let result = Terminal.read()
            // A tab missing from the read counts as closed only if its tty has no processes left.
            // Otherwise Terminal just didn't report it this time and it's still there.
            var closed: Set<String> = [], unreported: Set<String> = []
            if case .ok(let snap) = result {
                let live = Set(snap.flatMap(\.tabs).map(\.tty))
                for t in tracked.subtracting(live) {
                    switch Terminal.ttyInUse(t) {
                    case .some(false): closed.insert(t)
                    default: unreported.insert(t)          // still running, or couldn't tell
                    }
                }
            }
            DispatchQueue.main.async {
                self.reading = false
                // A click or notification arrived while this read was running: read again.
                if gen != self.actionGen { self.readAgain = false; return self.refresh() }
                if self.readAgain { self.readAgain = false; self.scheduleRefresh() }
                var result = result
                if case .ok(let snap) = result, snap.isEmpty, !self.windows.isEmpty, self.terminalPID() != nil {
                    result = .partial("Terminal reported no windows while running")
                }
                switch result {
                case .ok(let snap):
                    if self.partialStreak >= 5 { Log.write("read: OK again after \(self.partialStreak) partial reads") }
                    self.partialStreak = 0
                    self.error = nil
                    self.apply(snap, closed: closed, unreported: unreported)
                case .partial(let why):
                    // Terminal changed mid-read; the next read (≤1 s) is normally complete.
                    // Repeated failures for the same reason mean one tab can't be read at all.
                    self.partialStreak += 1
                    if why != self.lastPartialWhy || self.partialStreak == 5 {
                        Log.write("read: PARTIAL (\(self.partialStreak) in a row): \(why)")
                        self.lastPartialWhy = why
                    }
                    if self.partialStreak >= 5 {
                        self.error = "Terminal isn't fully readable right now (\(why)). The rail may be out of date."
                    }
                case .failed:
                    if self.error == nil { Log.write("read: FAILED (osascript error)") }
                    self.error = "Can't read Terminal. Allow TermRail in System Settings → Privacy & Security → Automation."
                }
            }
        }
    }

    private func apply(_ snap: [TWin], closed: Set<String>, unreported: Set<String>) {
        if let pid = terminalPID() {
            if let last = lastTerminalPID, last != pid {
                restorePending = true; restoreKey = ""
                Log.write("Terminal restarted: pid \(last) → \(pid)")
            }
            if terminalWatcher.pid != pid || !terminalWatcher.active { terminalWatcher.attach(pid: pid) }
            lastTerminalPID = pid
        }
        let prevCount = windows.flatMap(\.tabs).count
        let newList = snap.map { w in "w\(w.id):" + w.tabs.map { "\($0.tty.replacingOccurrences(of: "/dev/", with: ""))(\($0.process))" }.joined(separator: ",") }.joined(separator: " ")
        if newList != lastTabList { Log.write("tabs: \(newList)"); lastTabList = newList }
        // A program is shown only once it's been seen on two reads in a row, so quick commands a
        // prompt runs (git, etc.) don't make names flicker.
        for t in snap.flatMap(\.tabs) {
            if seenProcess[t.tty] == t.process || shownProcess[t.tty] == nil { shownProcess[t.tty] = t.process }
            seenProcess[t.tty] = t.process
        }
        let liveNow = Set(snap.flatMap(\.tabs).map(\.tty))
        shownProcess = shownProcess.filter { liveNow.contains($0.key) }
        seenProcess = seenProcess.filter { liveNow.contains($0.key) }
        windows = snap
        var changed = false
        let live = Set(snap.flatMap(\.tabs).map(\.tty))
        let groupsBefore = groupsSnapshot()
        if prevCount > 0 && live.count < prevCount / 2 {
            Log.write("read: tab count dropped \(prevCount) → \(live.count) (unreported but open: \(unreported.count), closed: \(closed.count))")
        }

        // New tabs (⌘T or the rail's New tab) join the workspace of the tab you were on.
        // A brand-new tab can reuse the tty of a tab closed moments ago that is still listed in some
        // workspace; it's a different tab, so it's taken out of that workspace first.
        for w in snap where !knownTTYs.isEmpty {
            for t in w.tabs where !knownTTYs.contains(t.tty) {
                if let j = workspaceIndex(containing: t.tty) {
                    guard (missingCount[t.tty] ?? 0) > 0 else { continue }
                    workspaces[j].ttys.removeAll { $0 == t.tty }
                    changed = true
                    Log.write("reuse: \(t.tty) came back as a new tab → removed from \(name(j))")
                }
                if let prev = selectedByWindow[w.id], let i = workspaceIndex(containing: prev) {
                    workspaces[i].ttys.append(t.tty)
                    changed = true
                    Log.write("new tab: \(t.tty) → \(name(i)) (next to \(prev))")
                }
            }
        }

        // A tab leaves its workspace only when it's really closed: missing from Terminal's list AND
        // nothing running on its tty, on two reads in a row. Folders are kept for rebuilding.
        for t in live { missingCount[t] = nil }
        for i in workspaces.indices {
            let before = workspaces[i].ttys.count
            let wsName = workspaces[i].name   // read before mutating (no overlapping access)
            workspaces[i].ttys.removeAll { t in
                guard !live.contains(t) else { return false }
                guard closed.contains(t) else { missingCount[t] = nil; return false }
                missingCount[t, default: 0] += 1
                let gone = missingCount[t]! >= 2
                if gone { Log.write("closed: \(t) no longer in Terminal and no process on it → removed from \(wsName)") }
                return gone
            }
            if workspaces[i].ttys.count != before { changed = true }
        }

        // Several tabs left their workspaces in one go: offer Undo and note it in the log.
        let lost = groupsBefore.values.reduce(0) { $0 + $1.count } - workspaces.reduce(0) { $0 + $1.ttys.count }
        if lost >= 2 {
            undo = Undo(label: "\(lost) tabs were ungrouped", groups: groupsBefore)
            Log.write("BULK: \(lost) memberships removed in one read. live tabs \(live.count), closed \(closed.count), unreported \(unreported.count). before: \(groupsBefore.map { k, v in "\(workspaces.first { $0.id == k }?.name ?? "?")=\(v.count)" }.joined(separator: " ")) after: \(describe())")
        }

        // Forget a workspace's last-used tab once that tab has left it.
        for i in workspaces.indices {
            if let l = workspaces[i].lastTTY, !workspaces[i].ttys.contains(l) {
                workspaces[i].lastTTY = nil
                changed = true
            }
        }

        // Remember the last tab used in each workspace.
        if let t = frontTab, let i = workspaceIndex(containing: t.tty), workspaces[i].lastTTY != t.tty {
            workspaces[i].lastTTY = t.tty
            changed = true
        }

        // Tabs confirmed closed: remove their hook files so a future tab that reuses the same
        // tty doesn't inherit an old folder/command.
        for t in closed {
            try? FileManager.default.removeItem(atPath: HookWatcher.dir + "/" + t.replacingOccurrences(of: "/dev/", with: ""))
        }

        // Tabs Terminal skipped this time are still known, so they aren't mistaken for new tabs later.
        knownTTYs = live.union(unreported)
        selectedByWindow = Dictionary(snap.compactMap { w in w.tabs.first { $0.selected }.map { (w.id, $0.tty) } },
                                      uniquingKeysWith: { a, _ in a })
        if changed { save() }
    }

    func checkHealth() {
        let always = Terminal.tabbingMode() == "always"
        let desktops = Terminal.desktopShortcutsOn()
        if tabbingAlways != always { tabbingAlways = always }
        if desktopKeysClash != desktops { desktopKeysClash = desktops }
    }

    /// Records each open workspace tab's folder, so a closed workspace reopens where it was.
    func captureFolders() {
        var changed = false
        for i in workspaces.indices {
            let folders = liveTabs(workspaces[i]).compactMap { cwdByTTY[$0.tty] }
            if !folders.isEmpty && workspaces[i].folders != folders {
                workspaces[i].folders = folders
                changed = true
            }
        }
        if changed { save() }
    }

    // MARK: - Geometry

    private func screen() -> (NSRect, CGFloat) {
        let sc = NSScreen.main ?? NSScreen.screens[0]
        return (sc.visibleFrame, NSScreen.screens[0].frame.height)
    }

    func sidebarRect() -> NSRect {
        let (vf, _) = screen()
        return NSRect(x: vf.minX + 6, y: vf.minY + 6, width: width, height: vf.height - 12)
    }

    /// Area right of the sidebar, in AppleScript (top-left origin) coordinates.
    func terminalBounds() -> [Int] {
        let (vf, primaryH) = screen()
        return [Int(vf.minX + width + 12), Int(primaryH - vf.maxY + 6), Int(vf.maxX - 6), Int(primaryH - vf.minY - 6)]
    }

    // MARK: - Navigation

    /// Goes to a workspace: its last-used tab, or a specific one. Rebuilds it if all its tabs are closed.
    func open(_ ws: Workspace, tty: String? = nil) {
        let map = tabsByTTY
        let tabs = liveTabs(ws)
        guard let first = tabs.first else { return }   // empty or closed: never opens windows on click
        // Last-used tab only if it still belongs to this workspace.
        let last = ws.lastTTY.flatMap { ws.ttys.contains($0) ? map[$0] : nil }
        let target = tty.flatMap { map[$0] } ?? last ?? first
        focus(target)
    }

    func focus(_ tab: TTab) {
        // Update the rail right away instead of waiting for the next read of Terminal.
        actionGen += 1
        if let wi = windows.firstIndex(where: { $0.id == tab.windowID }) {
            var w = windows.remove(at: wi)
            for k in w.tabs.indices { w.tabs[k].selected = (w.tabs[k].tty == tab.tty) }
            windows.insert(w, at: 0)
        }
        if !Terminal.focusNow(tab.windowID, tty: tab.tty, bounds: terminalBounds()) {
            error = "Couldn't switch tabs. Check Automation permission for TermRail."
        }
        refresh()
    }

    func jump(to n: Int) {
        guard workspaces.indices.contains(n) else { return }
        open(workspaces[n])
    }

    func cycleWorkspace(_ delta: Int) {
        guard !workspaces.isEmpty else { return }
        let cur = workspaces.firstIndex { $0.id == activeWorkspaceID } ?? (delta > 0 ? -1 : 0)
        let n = workspaces.count
        open(workspaces[((cur + delta) % n + n) % n])
    }

    /// Next / previous tab inside the current workspace only.
    func cycleTab(_ delta: Int) {
        guard let id = activeWorkspaceID, let ws = workspaces.first(where: { $0.id == id }),
              let cur = frontTab else { return }
        let tabs = liveTabs(ws)
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0.tty == cur.tty }) else { return }
        let n = tabs.count
        focus(tabs[((i + delta) % n + n) % n])
    }

    // MARK: - Tabs and workspaces

    func newTab(in ws: Workspace) {
        let map = tabsByTTY
        // Empty workspace: add the tab to the Terminal window you're in.
        let last = ws.lastTTY.flatMap { ws.ttys.contains($0) ? map[$0] : nil }
        guard let anchor = last ?? liveTabs(ws).last ?? frontTab else {
            error = "Open a Terminal window first."
            return
        }
        let wsID = ws.id
        let ttysNow: () -> Set<String>? = { Terminal.snapshot().map { Set($0.flatMap(\.tabs).map(\.tty)) } }
        Terminal.q.async {
            // Compare the tabs right before and right after ⌘T; whatever is new goes into the workspace.
            let before = ttysNow()
            let ok = Terminal.newTab(anchor.windowID, after: anchor.tty, dir: nil)
            var added: [String] = []
            if ok, let before {
                for _ in 0..<4 {
                    if let after = ttysNow() { added = after.subtracting(before).sorted() }
                    if !added.isEmpty { break }
                    Thread.sleep(forTimeInterval: 0.25)
                }
            }
            DispatchQueue.main.async {
                if !ok { self.error = "New tab needs Accessibility permission for TermRail." }
                if let ws = self.workspaces.first(where: { $0.id == wsID }), !added.isEmpty {
                    self.assign(added, to: ws)
                    if let i = self.workspaces.firstIndex(where: { $0.id == wsID }) {
                        self.workspaces[i].lastTTY = added.last
                        self.save()
                    }
                }
                self.refresh()
            }
        }
    }

    /// Opens a closed workspace in a new window, one tab per saved folder.
    func rebuild(_ ws: Workspace) {
        let folders = ws.folders.isEmpty ? [NSHomeDirectory()] : ws.folders
        let rect = terminalBounds()
        let wsID = ws.id
        Terminal.q.async {
            guard let wid = Terminal.newWindow(dir: folders[0]) else {
                DispatchQueue.main.async { self.error = "Couldn't open a Terminal window." }
                return
            }
            var tabsOK = true
            for f in folders.dropFirst() where !Terminal.newTab(wid, dir: f) { tabsOK = false }
            Terminal.setBounds(wid, rect)
            let ttys = Terminal.snapshot()?.first { $0.id == wid }?.tabs.map(\.tty) ?? []
            DispatchQueue.main.async {
                if let i = self.workspaces.firstIndex(where: { $0.id == wsID }) {
                    for t in ttys {
                        if let j = self.workspaceIndex(containing: t) { self.workspaces[j].ttys.removeAll { $0 == t } }
                    }
                    self.workspaces[i].ttys = ttys
                    self.save()
                }
                if !tabsOK { self.error = "Extra tabs need Accessibility permission for TermRail." }
                self.refresh()
            }
        }
    }

    /// Moves tabs into a workspace (out of any other).
    func assign(_ ttys: [String], to ws: Workspace) {
        Log.write("user: assign \(ttys.count) tab(s) → \(ws.name)")
        for t in ttys {
            for j in workspaces.indices { workspaces[j].ttys.removeAll { $0 == t } }
        }
        guard let i = workspaces.firstIndex(where: { $0.id == ws.id }) else { return }
        workspaces[i].ttys.append(contentsOf: ttys)
        selection = []
        save()
        captureFolders()
    }

    /// Moves a tab up or down within its workspace (rail order; also the ⌃⌥←/→ order).
    func moveTab(_ tty: String, by delta: Int) {
        guard let i = workspaceIndex(containing: tty), let k = workspaces[i].ttys.firstIndex(of: tty) else { return }
        let j = k + delta
        guard workspaces[i].ttys.indices.contains(j) else { return }
        workspaces[i].ttys.swapAt(k, j)
        save()
    }

    /// Drops tabs right before `target`: reorders within a workspace, or moves them into
    /// target's workspace at that spot. Dropping on an Unsorted tab moves them to Unsorted.
    func place(_ ttys: [String], before target: String) {
        let moving = ttys.filter { $0 != target }
        guard !moving.isEmpty else { return }
        guard let wi = workspaceIndex(containing: target) else { return unassign(moving) }
        let wsID = workspaces[wi].id
        for t in moving { for j in workspaces.indices { workspaces[j].ttys.removeAll { $0 == t } } }
        guard let i = workspaces.firstIndex(where: { $0.id == wsID }),
              let at = workspaces[i].ttys.firstIndex(of: target) else { return }
        workspaces[i].ttys.insert(contentsOf: moving, at: at)
        selection = []
        save()
    }

    func unassign(_ tty: String) {
        for j in workspaces.indices { workspaces[j].ttys.removeAll { $0 == tty } }
        save()
    }

    func newWorkspace(from tabs: [TTab], suggested: String = "") {
        guard let name = UI.ask("Name this workspace", suggested) else { return }
        var ws = Workspace(name: name, color: nextColor())
        for t in tabs {
            for j in workspaces.indices { workspaces[j].ttys.removeAll { $0 == t.tty } }
        }
        ws.ttys = tabs.map(\.tty)
        workspaces.append(ws)
        selection = []
        save()
        captureFolders()
    }

    func newWorkspace(fromTTYs ttys: [String], suggested: String = "") {
        let map = tabsByTTY
        newWorkspace(from: ttys.compactMap { map[$0] }, suggested: suggested)
    }

    /// Renames a tab in Terminal itself (shows in Terminal's tab bar and the rail). nil resets it.
    func renameTab(_ tab: TTab, reset: Bool = false) {
        let current = tab.title == "Terminal" ? "" : tab.title
        let newTitle: String?
        if reset {
            newTitle = nil
        } else {
            guard let t = UI.ask("Rename tab", current.isEmpty ? label(tab) : current) else { return }
            newTitle = t
        }
        if !Terminal.setTitle(tab.windowID, tty: tab.tty, newTitle) {
            error = "Couldn't rename the tab. Check Automation permission for TermRail."
            return
        }
        actionGen += 1
        for w in windows.indices {
            if let k = windows[w].tabs.firstIndex(where: { $0.tty == tab.tty }) {
                windows[w].tabs[k].title = newTitle ?? ""
            }
        }
        refresh()
    }

    /// Creates an empty group. Fill it by moving tabs in or with its New tab button.
    func newWorkspacePrompt() {
        guard let name = UI.ask("New workspace name") else { return }
        workspaces.append(Workspace(name: name, color: nextColor()))
        save()
    }

    func rename(_ ws: Workspace) {
        guard let i = workspaces.firstIndex(where: { $0.id == ws.id }),
              let name = UI.ask("Rename workspace", ws.name) else { return }
        workspaces[i].name = name
        save()
    }

    func recolor(_ ws: Workspace, _ hex: String) {
        guard let i = workspaces.firstIndex(where: { $0.id == ws.id }) else { return }
        workspaces[i].color = hex
        save()
    }

    func delete(_ ws: Workspace) {
        Log.write("user: delete workspace \(ws.name)")
        guard UI.confirm("Delete workspace “\(ws.name)”?", "Its tabs stay open and move to Unsorted.") else { return }
        workspaces.removeAll { $0.id == ws.id }
        save()
    }

    func move(_ ws: Workspace, by delta: Int) {
        guard let i = workspaces.firstIndex(where: { $0.id == ws.id }) else { return }
        let j = i + delta
        guard workspaces.indices.contains(j) else { return }
        workspaces.swapAt(i, j)
        save()
    }

    private func nextColor() -> String {
        Store.palette[workspaces.count % Store.palette.count].1
    }
}

/// Small modal helpers. TermRail activates itself briefly so the dialog can take typing.
enum UI {
    static func ask(_ title: String, _ value: String = "") -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        f.stringValue = value
        a.accessoryView = f
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        let ok = a.runModal() == .alertFirstButtonReturn
        let v = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return ok && !v.isEmpty ? v : nil
    }

    static func confirm(_ title: String, _ info: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
}
