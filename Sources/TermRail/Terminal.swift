import Foundation

/// One tab of a Terminal.app window, as read through AppleScript.
struct TTab: Identifiable, Hashable {
    let windowID: Int
    let index: Int          // 1-based, AppleScript order
    var selected: Bool
    var busy: Bool
    var process: String     // last process in the tab, e.g. "zsh", "node"
    var title: String       // custom title, if the tab shows one
    var tty: String         // e.g. /dev/ttys004

    var id: String { tty }
    var label: String { title.isEmpty ? (process.isEmpty ? "zsh" : process) : title }
}

/// One Terminal.app window.
struct TWin: Identifiable, Hashable {
    let id: Int
    var name: String
    var minimized: Bool
    var tabs: [TTab]

    var shortName: String {
        name.components(separatedBy: " — ").first ?? name
    }
}

/// Everything TermRail does to Terminal goes through here.
/// No terminal emulation: only AppleScript to the real Terminal.app.
enum Terminal {
    /// All AppleScript runs on this serial queue, never on the main thread.
    static let q = DispatchQueue(label: "termrail.osascript")

    // MARK: - Process helpers

    /// Result of running a helper program.
    struct Run {
        let ok: Bool          // the program started and its output could be read
        let status: Int32     // exit status
        let out: String
    }

    /// Runs a helper program. Every pipe end is closed explicitly and the work is wrapped in an
    /// autorelease pool: before, pipes were only closed "eventually", TermRail ran out of open
    /// files every few minutes, and reads came back empty ("0 tabs", "no process").
    static func run(_ path: String, _ args: [String], stdin: String? = nil) -> Run {
        autoreleasepool {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            let out = Pipe(), err = Pipe()
            let inPipe = stdin != nil ? Pipe() : nil
            p.standardOutput = out
            p.standardError = err
            if let inPipe { p.standardInput = inPipe } else { p.standardInput = FileHandle.nullDevice }
            defer {
                try? out.fileHandleForReading.close(); try? out.fileHandleForWriting.close()
                try? err.fileHandleForReading.close(); try? err.fileHandleForWriting.close()
                try? inPipe?.fileHandleForReading.close(); try? inPipe?.fileHandleForWriting.close()
            }
            do { try p.run() } catch {
                Log.write("helper: couldn't start \(path): \(error.localizedDescription) (open files: \(openFileCount()))")
                return Run(ok: false, status: -1, out: "")
            }
            // Our copies of the child's ends must be closed, or reading never sees end-of-file.
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForWriting.close()
            if let s = stdin, let inPipe {
                try? inPipe.fileHandleForReading.close()
                inPipe.fileHandleForWriting.write(s.data(using: .utf8) ?? Data())
                try? inPipe.fileHandleForWriting.close()
            }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            _ = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return Run(ok: true, status: p.terminationStatus, out: String(data: data, encoding: .utf8) ?? "")
        }
    }

    /// Output of a helper program, or nil if it failed to run or exited with an error.
    @discardableResult
    static func sh(_ path: String, _ args: [String], stdin: String? = nil) -> String? {
        let r = run(path, args, stdin: stdin)
        return r.ok && r.status == 0 ? r.out : nil
    }

    /// Number of files TermRail has open right now (for the debug log).
    static func openFileCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
    }

    /// Runs an AppleScript (passed on stdin so multi-line scripts work).
    @discardableResult
    static func osa(_ script: String) -> String? {
        sh("/usr/bin/osascript", ["-"], stdin: script)
    }

    /// Quotes a Swift string as an AppleScript string literal.
    static func lit(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: - Reading

    /// Returns Terminal's windows front-to-back, [] if Terminal isn't running,
    /// or nil if the script failed (usually: Automation permission not granted).
    enum Read {
        case ok([TWin])      // complete picture of every window and tab
        case partial(String) // something changed mid-read (e.g. a tab closing): ignore it; String says what
        case failed          // script didn't run (usually: Automation permission)
    }

    /// Reads Terminal's windows front-to-back. All-or-nothing: if any window with tabs can't be
    /// read completely, the result is .partial so callers never act on a half-finished list.
    static func read() -> Read {
        let script = """
        if application "Terminal" is not running then return ""
        set TB to character id 9
        set LF to character id 10
        set out to ""
        set failed to false
        set why to ""
        tell application "Terminal"
            repeat with w in windows
                -- Every window with tabs, even when Terminal is hidden (⌘H) or on another desktop.
                -- Windows without tabs (Settings, Inspector) are skipped.
                set n to 0
                try
                    set n to count of tabs of w
                on error errMsg
                    set failed to true
                    set why to "counting tabs: " & errMsg
                end try
                if n > 0 then
                    try
                        set wid to id of w
                        set wout to "W" & TB & wid & TB & (miniaturized of w) & TB & (name of w) & LF
                        set i to 0
                        repeat with t in (tabs of w)
                            set i to i + 1
                            set ps to processes of t
                            set lp to ""
                            if (count of ps) > 0 then set lp to item -1 of ps
                            set ct to ""
                            try
                                if title displays custom title of t then set ct to custom title of t
                            end try
                            set wout to wout & "T" & TB & wid & TB & i & TB & (selected of t) & TB & (busy of t) & TB & lp & TB & (tty of t) & TB & ct & LF
                        end repeat
                        set out to out & wout
                    on error errMsg
                        set failed to true
                        try
                            set why to "window " & (id of w) & " (" & (name of w) & "), tab " & i & ": " & errMsg
                        on error
                            set why to "reading a window: " & errMsg
                        end try
                    end try
                end if
            end repeat
        end tell
        if failed then return "PARTIAL" & TB & why
        return out
        """
        guard let raw = osa(script) else { return .failed }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("PARTIAL") {
            return .partial(trimmed.dropFirst("PARTIAL".count).trimmingCharacters(in: .whitespaces))
        }
        return .ok(parse(raw))
    }

    /// Whether any process is still running on this tty: true / false, or nil if we couldn't tell
    /// (helper failed). Only a definite false may count a tab as closed.
    static func ttyInUse(_ tty: String) -> Bool? {
        let name = tty.replacingOccurrences(of: "/dev/", with: "")
        guard !name.isEmpty else { return nil }
        let r = run("/bin/ps", ["-t", name, "-o", "pid="])
        guard r.ok else { return nil }
        if r.status == 0 { return !r.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        // ps exits 1 with empty output when nothing matches; anything else is unknown.
        return r.status == 1 && r.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? false : nil
    }

    /// Complete read or nil.
    static func snapshot() -> [TWin]? {
        if case .ok(let w) = read() { return w }
        return nil
    }

    static func parse(_ s: String) -> [TWin] {
        var wins: [TWin] = []
        for line in s.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if f.first == "W", f.count >= 4, let id = Int(f[1]) {
                wins.append(TWin(id: id, name: f[3...].joined(separator: " "), minimized: f[2] == "true", tabs: []))
            } else if f.first == "T", f.count >= 8, let wid = Int(f[1]), let i = Int(f[2]),
                      let wi = wins.lastIndex(where: { $0.id == wid }) {
                var proc = f[5]
                if proc.hasPrefix("-") { proc.removeFirst() }
                wins[wi].tabs.append(TTab(windowID: wid, index: i, selected: f[3] == "true", busy: f[4] == "true",
                                          process: proc, title: f[7...].joined(separator: " "), tty: f[6]))
            }
        }
        return wins
    }

    /// Working directory of the shell running on a tab's tty (via ps + lsof).
    static func cwd(tty: String) -> String? {
        let name = tty.replacingOccurrences(of: "/dev/", with: "")
        guard !name.isEmpty, let ps = sh("/bin/ps", ["-t", name, "-o", "pid=,comm="]) else { return nil }
        let shellPID = ps.split(separator: "\n").compactMap { line -> Int? in
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let pid = Int(parts[0]) else { return nil }
            let comm = parts[1].trimmingCharacters(in: .whitespaces)
            return (comm.hasSuffix("zsh") || comm.hasSuffix("bash") || comm.hasSuffix("fish")) ? pid : nil
        }.first
        guard let pid = shellPID,
              let l = sh("/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"]) else { return nil }
        return l.split(separator: "\n").first { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
    }

    // MARK: - Acting

    /// AppleScript that raises a window and (optionally) selects the tab running on `tty`.
    private static func raise(_ win: Int, tty: String?) -> String {
        let select = tty.map {
            """
                try
                    set selected of (first tab of w whose tty is \(lit($0))) to true
                end try
            """
        } ?? ""
        return """
        tell application "Terminal"
            set w to window id \(win)
            if miniaturized of w then set miniaturized of w to false
        \(select)
            set index of w to 1
            activate
        end tell
        """
    }

    static func focus(_ win: Int, tty: String? = nil) {
        osa(raise(win, tty: tty))
    }

    /// Fast path for clicks: focuses the tab and positions its window in one script, run
    /// in-process with NSAppleScript (no osascript launch). Main thread only.
    @discardableResult
    static func focusNow(_ win: Int, tty: String?, bounds b: [Int]) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        var src = raise(win, tty: tty)
        if b.count == 4 {
            src += "\ntell application \"Terminal\" to set bounds of window id \(win) to {\(b[0]), \(b[1]), \(b[2]), \(b[3])}"
        }
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
        return err == nil
    }

    /// bounds = [left, top, right, bottom] in AppleScript (top-left origin) coordinates.
    static func setBounds(_ win: Int, _ b: [Int]) {
        guard b.count == 4 else { return }
        osa("tell application \"Terminal\" to set bounds of window id \(win) to {\(b[0]), \(b[1]), \(b[2]), \(b[3])}")
    }

    /// Opens a new Terminal window in `dir` and returns its window id.
    static func newWindow(dir: String) -> Int? {
        let out = osa("""
        tell application "Terminal"
            activate
            do script "cd " & quoted form of \(lit(dir)) & " && clear"
            delay 0.25
            return id of front window
        end tell
        """)
        return out.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// New tab in a window. Terminal's AppleScript can't make tabs, so this sends ⌘T
    /// through System Events, which needs Accessibility permission for TermRail.
    /// `after`: tab to select first, so Terminal's "same working directory" uses its folder.
    @discardableResult
    static func newTab(_ win: Int, after tty: String? = nil, dir: String?) -> Bool {
        let cd = dir.map {
            "tell application \"Terminal\" to do script \"cd \" & quoted form of \(lit($0)) & \" && clear\" in selected tab of window id \(win)"
        } ?? ""
        return osa("""
        \(raise(win, tty: tty))
        delay 0.15
        tell application "System Events" to keystroke "t" using command down
        delay 0.35
        \(cd)
        """) != nil
    }

    /// Sets (or clears, with nil) a tab's title, the same one as Shell → Edit Title. Main thread.
    @discardableResult
    static func setTitle(_ win: Int, tty: String, _ title: String?) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        let body = title.map {
            "set custom title of t to \(lit($0))\n        set title displays custom title of t to true"
        } ?? "set title displays custom title of t to false"
        let src = """
        tell application "Terminal"
            set t to first tab of window id \(win) whose tty is \(lit(tty))
            \(body)
        end tell
        """
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
        return err == nil
    }

    /// Folders of many tabs at once: one `ps` for all processes and one `lsof` for all shells
    /// (2 programs total, instead of 2 per tab). Used only for tabs without the zsh hook.
    static func cwds(ttys: [String]) -> [String: String] {
        let wanted = Set(ttys.map { $0.replacingOccurrences(of: "/dev/", with: "") })
        guard !wanted.isEmpty, let ps = sh("/bin/ps", ["-axo", "pid=,tty=,comm="]) else { return [:] }
        var shellByTTY: [String: Int] = [:]
        for line in ps.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int(parts[0]) else { continue }
            let tty = String(parts[1]), comm = String(parts[2])
            guard wanted.contains(tty), shellByTTY[tty] == nil,
                  comm.hasSuffix("zsh") || comm.hasSuffix("bash") || comm.hasSuffix("fish") else { continue }
            shellByTTY[tty] = pid
        }
        guard !shellByTTY.isEmpty else { return [:] }
        let pids = shellByTTY.values.map(String.init).joined(separator: ",")
        guard let lsof = sh("/usr/sbin/lsof", ["-a", "-d", "cwd", "-p", pids, "-Fpn"]) else { return [:] }
        var dirByPID: [Int: String] = [:], cur: Int?
        for line in lsof.split(separator: "\n") {
            if line.hasPrefix("p") { cur = Int(line.dropFirst()) }
            else if line.hasPrefix("n"), let c = cur { dirByPID[c] = String(line.dropFirst()) }
        }
        var out: [String: String] = [:]
        for (tty, pid) in shellByTTY { if let d = dirByPID[pid] { out["/dev/" + tty] = d } }
        return out
    }

    /// True if any Mission Control "Switch to Desktop 1–9" shortcut (⌃1–9) is turned on.
    /// Those take priority over TermRail's ⌃1–9.
    static func desktopShortcutsOn() -> Bool {
        // Read the settings file directly (no PlistBuddy processes).
        guard let keys = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
                .dictionary(forKey: "AppleSymbolicHotKeys") else { return false }
        return (118...126).contains { id in
            ((keys[String(id)] as? [String: Any])?["enabled"] as? Bool) == true
        }
    }

    /// macOS "Prefer tabs when opening documents". "always" merges new windows into tabs.
    static func tabbingMode() -> String {
        UserDefaults.standard.string(forKey: "AppleWindowTabbingMode") ?? "fullscreen"
    }
}
