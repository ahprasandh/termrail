import AppKit
import ApplicationServices
import CoreServices

/// Listens to Terminal through macOS accessibility notifications (windows/tabs created, closed,
/// focused, retitled) and calls `onChange`. Needs the Accessibility permission TermRail already
/// uses for New tab. No polling.
final class TerminalWatcher {
    private var observer: AXObserver?
    private(set) var pid: pid_t = 0
    private(set) var active = false
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) { self.onChange = onChange }

    /// Attaches to the running Terminal (call again when Terminal restarts).
    func attach(pid: pid_t) {
        guard pid != self.pid || !active else { return }
        detach()
        self.pid = pid
        guard AXIsProcessTrusted() else {
            Log.write("watch: Accessibility not granted, falling back to timed checks")
            return
        }
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            Unmanaged<TerminalWatcher>.fromOpaque(refcon).takeUnretainedValue().onChange()
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else {
            Log.write("watch: couldn't observe Terminal (pid \(pid))")
            return
        }
        let app = AXUIElementCreateApplication(pid)
        let me = Unmanaged.passUnretained(self).toOpaque()
        let names = [kAXWindowCreatedNotification, kAXUIElementDestroyedNotification,
                     kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                     kAXTitleChangedNotification, kAXWindowMiniaturizedNotification,
                     kAXWindowDeminiaturizedNotification, kAXFocusedUIElementChangedNotification]
        var added = 0
        for n in names where AXObserverAddNotification(obs, app, n as CFString, me) == .success { added += 1 }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        active = added > 0
        Log.write("watch: observing Terminal pid \(pid) (\(added)/\(names.count) notifications)")
    }

    func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        active = false
    }
}

/// What the zsh hook reports for one tab (file ~/.termrail/tabs/<tty>).
struct HookState: Equatable {
    var busy: Bool
    var folder: String
    var command: String          // full command line while busy, "" when idle

    /// First word of the command, e.g. "npm" for "npm run dev".
    var program: String { command.split(separator: " ").first.map(String.init) ?? "" }
}

/// Watches ~/.termrail/tabs, where the zsh hook writes each tab's folder and running command,
/// using FSEvents (no polling). Calls `onChange` with the full state on any change.
final class HookWatcher {
    static let dir = NSHomeDirectory() + "/.termrail/tabs"
    private var stream: FSEventStreamRef?
    private let onChange: ([String: HookState]) -> Void

    init(onChange: @escaping ([String: HookState]) -> Void) { self.onChange = onChange }

    func start() {
        try? FileManager.default.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let me = Unmanaged<HookWatcher>.fromOpaque(info).takeUnretainedValue()
            me.onChange(HookWatcher.readAll())
        }
        guard let s = FSEventStreamCreate(nil, callback, &ctx, [Self.dir] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        else { Log.write("watch: couldn't watch \(Self.dir)"); return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
        onChange(Self.readAll())
    }

    /// Reads every tab file. Format (one line, tab-separated): busy|idle, folder, command.
    static func readAll() -> [String: HookState] {
        var out: [String: HookState] = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        for name in names where name.hasPrefix("tty") {
            guard let text = try? String(contentsOfFile: dir + "/" + name, encoding: .utf8) else { continue }
            let f = text.trimmingCharacters(in: .newlines).components(separatedBy: "\t")
            guard f.count >= 2 else { continue }
            out["/dev/" + name] = HookState(busy: f[0] == "busy", folder: f[1], command: f.count > 2 ? f[2] : "")
        }
        return out
    }
}
