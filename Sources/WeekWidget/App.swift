import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// Borderless window that can still take keyboard input (for tasks/journal).
final class WidgetWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
            makeKey()
        }
        super.sendEvent(event)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let store = Store()
    lazy var tracker = ActivityTracker(store: store)
    lazy var calendar = CalendarService(store: store)
    lazy var focus = FocusTimer(store: store)
    let modes = ModeManager()
    lazy var checkIns = CheckInManager(store: store, focus: focus, modes: modes)
    lazy var reminders = Reminders(store: store, focus: focus)
    lazy var reviewer = WeeklyReviewer(store: store)
    private var hotKey: HotKey?
    private var bag = Set<AnyCancellable>()
    private var lastMode: Mode?
    private var statusTimer: Timer?
    private var compactItem: NSMenuItem!

    private var window: WidgetWindow!
    private var statusItem: NSStatusItem!
    private let size = NSSize(width: 392, height: 600)
    private let frameName = "WeekWidgetFrame"
    private var floatItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var showItem: NSMenuItem!
    private var nextCheckInItem: NSMenuItem!

    private var floating: Bool {
        get { UserDefaults.standard.bool(forKey: "floating") }
        set { UserDefaults.standard.set(newValue, forKey: "floating") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        handleQuitSignals()
        buildWindow()
        buildStatusItem()
        tracker.start()
        modes.start()
        checkIns.inMeeting = { [weak self] in self?.calendar.busyNow() ?? false }
        checkIns.start()
        reminders.start()
        reviewer.start()
        hotKey = HotKey { [weak self] in
            MainActor.assumeIsolated { self?.quickAdd() }
        }

        // Leaving Gym mode asks what you trained.
        lastMode = modes.active
        modes.$active
            .receive(on: DispatchQueue.main)
            .sink { [weak self] new in
                guard let self else { return }
                if self.lastMode == .gym && new != .gym { GymLogPanel.show(store: self.store) }
                self.lastMode = new
            }
            .store(in: &bag)

        // Appearance changes from Settings.
        applyAppearance()
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyAppearance() }
            .store(in: &bag)

        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStatusTitle() }
        }
        RunLoop.main.add(t, forMode: .common)
        statusTimer = t
        Task { await calendar.start() }

        // First launch: start automatically at login so the widget is always there.
        if !UserDefaults.standard.bool(forKey: "didSetupLogin") {
            UserDefaults.standard.set(true, forKey: "didSetupLogin")
            try? SMAppService.mainApp.register()
            updateMenuState()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        focus.suspendForQuit() // keep the session, paused, for next launch
        store.saveNow()
    }

    /// Quit signals (from `pkill`, logout, or a reinstall) go through the normal quit path,
    /// so the focus session and data are saved instead of lost.
    private var signalSources: [DispatchSourceSignal] = []

    private func handleQuitSignals() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { NSApp.terminate(nil) }
            src.resume()
            signalSources.append(src)
        }
    }

    // MARK: Window

    private func buildWindow() {
        window = WidgetWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        applyLevel()

        let fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        fx.material = .popover
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.maskImage = Self.roundedMask(radius: 22)

        let root = RootView(onHeightChange: { [weak self] h in
            DispatchQueue.main.async { self?.fitHeight(h) }
        })
        .environmentObject(store).environmentObject(focus).environmentObject(checkIns).environmentObject(modes)
        .environmentObject(reviewer)
        let host = NSHostingView(rootView: root)
        host.frame = fx.bounds
        host.autoresizingMask = [.width, .height]
        fx.addSubview(host)
        window.contentView = fx

        if !window.setFrameUsingName(frameName) { placeDefault() }
        window.setFrameAutosaveName(frameName)
        window.setContentSize(size)
        window.orderFront(nil)
    }

    /// Resize to fit the open tab, keeping the top edge where it is.
    private func fitHeight(_ height: CGFloat) {
        let h = ceil(height)
        guard let window, abs(window.frame.height - h) > 0.5 else { return }
        var f = window.frame
        let top = f.maxY
        f.size.height = h
        f.origin.y = top - h
        window.setFrame(f, display: true)
    }

    private func placeDefault() {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        window.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 24, y: screen.maxY - size.height - 24))
    }

    private var appliedAppearance: String?

    private func applyAppearance() {
        let raw = UserDefaults.standard.string(forKey: "appearance") ?? AppearanceChoice.system.rawValue
        guard raw != appliedAppearance else { return }
        appliedAppearance = raw
        window?.appearance = (AppearanceChoice(rawValue: raw) ?? .system).nsAppearance
    }

    private var shownStatus = ""

    /// Menu bar: the focus countdown, or time left in a scheduled mode.
    private func updateStatusTitle() {
        guard let button = statusItem?.button else { return }
        var symbol = "chart.bar.xaxis"
        var title = ""
        if UserDefaults.standard.object(forKey: "menuBarTimer") as? Bool ?? true {
            if focus.state != .idle {
                let s = Int(focus.remaining.rounded(.up))
                symbol = focus.phase == .rest ? "cup.and.saucer.fill" : "timer"
                title = String(format: " %d:%02d", s / 60, s % 60) + (focus.state == .paused ? " ⏸" : "")
            } else if let m = modes.active, let end = modes.scheduleEnds {
                symbol = m.symbol
                title = " " + Fmt.duration(max(60, end.timeIntervalSinceNow))
            } else if let m = modes.active {
                symbol = m.symbol
            }
        }
        let key = symbol + title
        guard key != shownStatus else { return }
        shownStatus = key
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Week Widget")
        button.imagePosition = .imageLeading
        button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        button.title = title
    }

    private func quickAdd() { QuickAdd.show(store: store, modes: modes) }

    private func applyLevel() {
        // Pinned: sits on the desktop just above the icons, behind normal windows.
        window.level = floating ? .floating
            : NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    }

    private static func roundedMask(radius r: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: r * 2 + 1, height: r * 2 + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        img.resizingMode = .stretch
        return img
    }

    // MARK: Menu bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "chart.bar.xaxis", accessibilityDescription: "Week Widget")

        let menu = NSMenu()
        menu.delegate = self
        nextCheckInItem = menu.addItem(withTitle: "Next check-in", action: nil, keyEquivalent: "")
        nextCheckInItem.isEnabled = false
        menu.addItem(withTitle: "Check In Now", action: #selector(checkInNow), keyEquivalent: "")
        let qa = menu.addItem(withTitle: "Quick Add Task", action: #selector(quickAddAction), keyEquivalent: "t")
        qa.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(withTitle: "Set Claude API Key…", action: #selector(setAPIKey), keyEquivalent: "")
        menu.addItem(.separator())
        showItem = menu.addItem(withTitle: "Hide Widget", action: #selector(toggleShown), keyEquivalent: "")
        floatItem = menu.addItem(withTitle: "Float Above Windows", action: #selector(toggleFloat), keyEquivalent: "")
        compactItem = menu.addItem(withTitle: "Compact Widget", action: #selector(toggleCompact), keyEquivalent: "")
        menu.addItem(withTitle: "Reset Position", action: #selector(resetPosition), keyEquivalent: "")
        menu.addItem(.separator())
        loginItem = menu.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        menu.addItem(withTitle: "Show Data Folder", action: #selector(openData), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Week Widget", action: #selector(quit), keyEquivalent: "q")
        menu.items.filter { $0.action != nil }.forEach { $0.target = self }
        statusItem.menu = menu
        updateMenuState()
    }

    private func updateMenuState() {
        floatItem?.state = floating ? .on : .off
        compactItem?.state = UserDefaults.standard.bool(forKey: "compact") ? .on : .off
        loginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        showItem?.title = window.isVisible ? "Hide Widget" : "Show Widget"
    }

    func menuWillOpen(_ menu: NSMenu) {
        if let m = modes.active, modes.checkInsPaused {
            nextCheckInItem.title = "Check-ins paused: \(m.title) mode"
        } else if let next = store.data.nextCheckIn {
            nextCheckInItem.title = "Next check-in: \(next.formatted(date: .omitted, time: .shortened))"
        }
        updateMenuState()
    }

    @objc private func checkInNow() { checkIns.show() }

    @objc private func quickAddAction() { quickAdd() }

    @objc private func toggleCompact() {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "compact"), forKey: "compact")
        updateMenuState()
    }

    @objc private func setAPIKey() { APIKeyPrompt.run() }

    @objc private func toggleShown() {
        if window.isVisible { window.orderOut(nil) } else { window.orderFront(nil) }
        updateMenuState()
    }

    @objc private func toggleFloat() {
        floating.toggle()
        applyLevel()
        window.orderFront(nil)
        updateMenuState()
    }

    @objc private func resetPosition() {
        placeDefault()
        window.orderFront(nil)
    }

    @objc private func toggleLogin() {
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled { try svc.unregister() } else { try svc.register() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change the login setting"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        updateMenuState()
    }

    @objc private func openData() {
        store.saveNow()
        NSWorkspace.shared.activateFileViewerSelecting([store.folder.appendingPathComponent("data.json")])
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

@main
enum Main {
    @MainActor static func main() {
        // Dev aid: `WeekWidget --snapshot <folder>` renders each tab to PNG and exits.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let store = Store()
            let focus = FocusTimer(store: store)
            let modes = ModeManager()
            let checkIns = CheckInManager(store: store, focus: focus, modes: modes)
            for tab in Tab.allCases {
                let view = RootView.content(tab).frame(width: 360).padding(16)
                    .environmentObject(store).environmentObject(focus).environmentObject(checkIns)
                    .environmentObject(modes).environmentObject(WeeklyReviewer(store: store))
                    .background(Color(nsColor: .windowBackgroundColor))
                let r = ImageRenderer(content: view)
                r.scale = 2
                if let img = r.nsImage, let tiff = img.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: args[i + 1]).appendingPathComponent("\(tab.rawValue).png"))
                }
            }
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
