import AppKit
import Carbon
import SwiftUI

/// The sidebar normally never becomes key, so keystrokes (⌘T, ⌘N, typing) keep going to Terminal.
/// Only while searching may it take keys, so you can type in the search box.
final class RailPanel: NSPanel {
    var allowKey = false
    override var canBecomeKey: Bool { allowKey }
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = Store()
    var panel: RailPanel!
    var userHidden = false

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = RailPanel(contentRect: store.sidebarRect(), styleMask: [.nonactivatingPanel, .borderless],
                          backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let glass = NSVisualEffectView()
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 12
        glass.layer?.masksToBounds = true
        glass.layer?.borderWidth = 1
        glass.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        let host = NSHostingView(rootView: SidebarView().environmentObject(store))
        host.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            host.topAnchor.constraint(equalTo: glass.topAnchor),
            host.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        panel.contentView = glass
        place()

        NotificationCenter.default.addObserver(self, selector: #selector(place),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appChanged(_:)),
                                                          name: NSWorkspace.didActivateApplicationNotification, object: nil)
        store.searchKeyHook = { [weak self] on in self?.setSearchKey(on) }
        setUpHotKeys()
        updateVisibility(NSWorkspace.shared.frontmostApplication)
    }

    // Only active while Terminal (or TermRail) is in front, so other apps keep these keys.
    // ⌃1–9 workspaces; ⌃⌥ arrows / 0 for the rest (⌃←/→ alone switch desktops in macOS).
    private func setUpHotKeys() {
        let ctrl = UInt32(controlKey), ctrlOpt = UInt32(controlKey | optionKey)
        let digits: [UInt32] = [18, 19, 20, 21, 23, 22, 26, 28, 25]   // 1…9
        for (i, key) in digits.enumerated() {
            HotKeys.add(key: key, mods: ctrl) { [weak self] in self?.store.jump(to: i) }
        }
        HotKeys.add(key: 126, mods: ctrlOpt) { [weak self] in self?.store.cycleWorkspace(-1) }  // ↑
        HotKeys.add(key: 125, mods: ctrlOpt) { [weak self] in self?.store.cycleWorkspace(1) }   // ↓
        HotKeys.add(key: 123, mods: ctrlOpt) { [weak self] in self?.store.cycleTab(-1) }        // ←
        HotKeys.add(key: 124, mods: ctrlOpt) { [weak self] in self?.store.cycleTab(1) }         // →
        HotKeys.add(key: 29, mods: ctrlOpt) { [weak self] in self?.toggle() }                   // 0
        HotKeys.add(key: 3, mods: ctrlOpt) { [weak self] in self?.store.beginSearch() }         // F
        HotKeys.install()
    }

    /// Lets the rail take the keyboard while searching, then hands it back to Terminal.
    func setSearchKey(_ on: Bool) {
        if on {
            userHidden = false
            panel.allowKey = true
            panel.orderFrontRegardless()
            panel.makeKey()
        } else {
            panel.allowKey = false
            panel.resignKey()
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").first?.activate()
        }
    }

    @objc func place() {
        panel.setFrame(store.sidebarRect(), display: true)
    }

    @objc func appChanged(_ n: Notification) {
        updateVisibility(n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
    }

    /// Show the rail (and enable hotkeys) only while Terminal or TermRail is the frontmost app.
    func updateVisibility(_ app: NSRunningApplication?) {
        let id = app?.bundleIdentifier
        let inTerminal = id == "com.apple.Terminal" || id == Bundle.main.bundleIdentifier
        HotKeys.setEnabled(inTerminal)
        if inTerminal && !userHidden { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
    }

    func toggle() {
        userHidden.toggle()
        updateVisibility(NSWorkspace.shared.frontmostApplication)
    }

    // Opening TermRail again from Spotlight while it's running brings the rail back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        userHidden = false
        panel.orderFrontRegardless()
        return false
    }
}

/// Global hotkeys via Carbon (no Accessibility permission needed).
enum HotKeys {
    private struct Binding { let key: UInt32; let mods: UInt32; let action: () -> Void }
    private static var bindings: [Binding] = []
    private static var refs: [EventHotKeyRef] = []

    static func add(key: UInt32, mods: UInt32, _ action: @escaping () -> Void) {
        bindings.append(Binding(key: key, mods: mods, action: action))
    }

    static func install() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let i = Int(hk.id)
            DispatchQueue.main.async { HotKeys.fire(i) }
            return noErr
        }, 1, &spec, nil, nil)
    }

    static func fire(_ i: Int) {
        guard bindings.indices.contains(i) else { return }
        bindings[i].action()
    }

    static func setEnabled(_ on: Bool) {
        if on {
            guard refs.isEmpty else { return }
            for (i, b) in bindings.enumerated() {
                var ref: EventHotKeyRef?
                RegisterEventHotKey(b.key, b.mods, EventHotKeyID(signature: OSType(0x5452_4C31), id: UInt32(i)),
                                    GetApplicationEventTarget(), 0, &ref)
                if let ref { refs.append(ref) }
            }
        } else {
            refs.forEach { UnregisterEventHotKey($0) }
            refs.removeAll()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
