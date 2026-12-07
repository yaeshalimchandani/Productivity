import AppKit
import Combine
import EventKit
import IOKit

/// Samples the frontmost app every few seconds and adds the time to today's usage,
/// skipping time when you're idle, the screen is locked or the display is asleep.
@MainActor
final class ActivityTracker {
    private unowned let store: Store
    private var timer: Timer?
    private var screensAsleep = false
    private var lastSave = Date()
    private let interval: TimeInterval = 5
    private let idleThreshold: TimeInterval = 120

    init(store: Store) { self.store = store }

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = true }
        }
        nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = false }
        }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        defer {
            if Date().timeIntervalSince(lastSave) > 60 {
                store.saveNow()
                lastSave = Date()
            }
        }
        guard !screensAsleep, !Self.screenLocked(), Self.idleSeconds() < idleThreshold,
              let app = NSWorkspace.shared.frontmostApplication else { return }
        let name = app.localizedName ?? app.bundleIdentifier ?? "Unknown"
        if name == "loginwindow" || name == "ScreenSaverEngine" { return }
        store.addUsage(app: name, seconds: interval)
    }

    static func screenLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) == true
    }

    /// Seconds since the last keyboard/mouse input (no special permission needed).
    static func idleSeconds() -> TimeInterval {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"), &iterator) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iterator) }
        let entry = IOIteratorNext(iterator)
        guard entry != 0 else { return 0 }
        defer { IOObjectRelease(entry) }
        guard let prop = IORegistryEntryCreateCFProperty(entry, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber else { return 0 }
        return TimeInterval(prop.uint64Value) / 1_000_000_000
    }
}

/// Reads meeting hours per day from the Calendar app (any account synced to macOS Calendar).
@MainActor
final class CalendarService {
    private let ek = EKEventStore()
    private unowned let store: Store
    private var granted = false
    private var bag = Set<AnyCancellable>()
    private var timer: Timer?

    init(store: Store) { self.store = store }

    func start() async {
        do { granted = try await ek.requestFullAccessToEvents() } catch { granted = false }
        store.calendarNote = granted ? "" : "Calendar access is off. Turn it on in System Settings › Privacy & Security › Calendars."
        refresh()

        store.$weekOffset
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &bag)
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: ek, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        let t = Timer(timeInterval: 900, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func refresh() {
        guard granted else { return }
        var result = store.meetingSeconds
        for day in store.weekDays {
            let start = Day.cal.startOfDay(for: day)
            let end = Day.cal.date(byAdding: .day, value: 1, to: start)!
            let events = ek.events(matching: ek.predicateForEvents(withStart: start, end: end, calendars: nil))
            let spans = events
                .filter { !$0.isAllDay && $0.availability != .free }
                .map { (max($0.startDate, start), min($0.endDate, end)) }
                .filter { $0.0 < $0.1 }
                .sorted { $0.0 < $1.0 }
            // Merge overlaps so double-booked time isn't counted twice.
            var total: TimeInterval = 0
            var cur: (Date, Date)?
            for s in spans {
                if let c = cur, s.0 <= c.1 {
                    cur = (c.0, max(c.1, s.1))
                } else {
                    if let c = cur { total += c.1.timeIntervalSince(c.0) }
                    cur = s
                }
            }
            if let c = cur { total += c.1.timeIntervalSince(c.0) }
            result[Day.key(day)] = total
        }
        store.meetingSeconds = result
    }
}

@MainActor
final class FocusTimer: ObservableObject {
    enum State { case idle, running, paused }

    @Published private(set) var state: State = .idle
    @Published private(set) var remaining: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0

    private unowned let store: Store
    private var endDate: Date?
    private var ticker: Timer?

    init(store: Store) { self.store = store }

    var progress: Double { duration > 0 ? 1 - remaining / duration : 0 }

    func start(minutes: Int) {
        duration = TimeInterval(minutes * 60)
        remaining = duration
        endDate = Date().addingTimeInterval(duration)
        state = .running
        startTicker()
    }

    func pause() {
        guard state == .running, let end = endDate else { return }
        remaining = max(0, end.timeIntervalSinceNow)
        state = .paused
        ticker?.invalidate()
    }

    func resume() {
        guard state == .paused else { return }
        endDate = Date().addingTimeInterval(remaining)
        state = .running
        startTicker()
    }

    /// Stopping early still credits the whole minutes you focused, but not a full session.
    func stop() {
        if state == .running, let end = endDate { remaining = max(0, end.timeIntervalSinceNow) }
        let minutes = Int((duration - remaining) / 60)
        if minutes >= 1 { store.addFocus(minutes: minutes, completedSession: false) }
        reset()
    }

    private func startTicker() {
        ticker?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func tick() {
        guard let end = endDate else { return }
        remaining = max(0, end.timeIntervalSinceNow)
        if remaining <= 0 {
            store.addFocus(minutes: Int(duration / 60), completedSession: true)
            NSSound(named: "Glass")?.play()
            reset()
        }
    }

    private func reset() {
        ticker?.invalidate()
        ticker = nil
        endDate = nil
        state = .idle
        remaining = 0
        duration = 0
    }
}
