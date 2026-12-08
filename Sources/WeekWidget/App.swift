import AppKit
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
    lazy var checkIns = CheckInManager(store: store, focus: focus)
    lazy var reminders = Reminders(store: store, focus: focus)

    private var window: WidgetWindow!
    private var statusItem: NSStatusItem!
    private let size = NSSize(width: 380, height: 600)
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
        buildWindow()
        buildStatusItem()
        tracker.start()
        checkIns.start()
        reminders.start()
        Task { await calendar.start() }

        // First launch: start automatically at login so the widget is always there.
        if !UserDefaults.standard.bool(forKey: "didSetupLogin") {
            UserDefaults.standard.set(true, forKey: "didSetupLogin")
            try? SMAppService.mainApp.register()
            updateMenuState()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        focus.stop()
        store.saveNow()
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
        .environmentObject(store).environmentObject(focus).environmentObject(checkIns)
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
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "chart.bar.xaxis", accessibilityDescription: "Week Widget")

        let menu = NSMenu()
        menu.delegate = self
        nextCheckInItem = menu.addItem(withTitle: "Next check-in", action: nil, keyEquivalent: "")
        nextCheckInItem.isEnabled = false
        menu.addItem(withTitle: "Check In Now", action: #selector(checkInNow), keyEquivalent: "")
        menu.addItem(withTitle: "Set Claude API Key…", action: #selector(setAPIKey), keyEquivalent: "")
        menu.addItem(.separator())
        showItem = menu.addItem(withTitle: "Hide Widget", action: #selector(toggleShown), keyEquivalent: "")
        floatItem = menu.addItem(withTitle: "Float Above Windows", action: #selector(toggleFloat), keyEquivalent: "")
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
        loginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        showItem?.title = window.isVisible ? "Hide Widget" : "Show Widget"
    }

    func menuWillOpen(_ menu: NSMenu) {
        if let next = store.data.nextCheckIn {
            nextCheckInItem.title = "Next check-in: \(next.formatted(date: .omitted, time: .shortened))"
        }
        updateMenuState()
    }

    @objc private func checkInNow() { checkIns.show() }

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
            let checkIns = CheckInManager(store: store, focus: focus)
            for tab in Tab.allCases {
                let view = RootView.content(tab).frame(width: 348).padding(16)
                    .environmentObject(store).environmentObject(focus).environmentObject(checkIns)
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
