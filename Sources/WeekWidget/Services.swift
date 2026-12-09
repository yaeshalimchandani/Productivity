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

    /// True while a timed, busy Calendar event is happening.
    func busyNow() -> Bool {
        guard granted else { return false }
        let now = Date()
        return ek.events(matching: ek.predicateForEvents(withStart: now.addingTimeInterval(-60), end: now.addingTimeInterval(60), calendars: nil))
            .contains { !$0.isAllDay && $0.availability != .free && $0.startDate <= now && $0.endDate > now }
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
    enum Phase { case focus, rest }

    @Published private(set) var state: State = .idle
    @Published private(set) var phase: Phase = .focus
    @Published private(set) var remaining: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    /// Focus blocks finished in the current session (a session lasts until you press Stop or End).
    @Published private(set) var blocksDone = 0
    /// Tasks dragged onto the timer for this session.
    @Published private(set) var focusTaskIDs: [UUID] = []
    /// One sentence about what this session should finish. Asked about when the session ends.
    @Published var goal = ""
    struct GoalCheck: Equatable { var goal: String; var minutes: Int }
    @Published var pendingGoalCheck: GoalCheck?
    private var sessionGoal = ""
    private var sessionSeconds: TimeInterval = 0

    @Published var focusLength: Int {
        didSet { UserDefaults.standard.set(focusLength, forKey: "focusLength") }
    }
    @Published var breakLength: Int {
        didSet { UserDefaults.standard.set(breakLength, forKey: "breakLength") }
    }

    private unowned let store: Store
    private var endDate: Date?
    private var ticker: Timer?
    private var saver: AnyCancellable?

    init(store: Store) {
        self.store = store
        let d = UserDefaults.standard
        focusLength = d.integer(forKey: "focusLength") > 0 ? d.integer(forKey: "focusLength") : 25
        breakLength = d.integer(forKey: "breakLength") > 0 ? d.integer(forKey: "breakLength") : 5
        restore()
        // Save the session on every change, so even a hard quit loses at most a second.
        saver = objectWillChange
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.persist() } }
    }

    // MARK: Surviving a quit

    private struct Saved: Codable {
        var state: String          // "idle" (between blocks) or "paused"
        var phase: String
        var remaining: TimeInterval
        var duration: TimeInterval
        var blocksDone: Int
        var tasks: [UUID]
        var goal: String
        var sessionGoal: String
        var sessionSeconds: TimeInterval
    }

    private static let savedKey = "focusSession"

    /// Writes the session so it can come back after the app quits. A running block is saved
    /// as paused with the time it had left; time while the app was closed doesn't count.
    func persist() {
        let d = UserDefaults.standard
        guard state != .idle || blocksDone > 0 || !focusTaskIDs.isEmpty || !goal.isEmpty else {
            d.removeObject(forKey: Self.savedKey)
            return
        }
        refreshRemaining()
        let saved = Saved(state: state == .idle ? "idle" : "paused", phase: phase == .focus ? "focus" : "rest",
                          remaining: remaining, duration: duration, blocksDone: blocksDone, tasks: focusTaskIDs,
                          goal: goal, sessionGoal: sessionGoal, sessionSeconds: sessionSeconds)
        if let data = try? JSONEncoder().encode(saved) { d.set(data, forKey: Self.savedKey) }
    }

    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: Self.savedKey),
              let s = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        blocksDone = s.blocksDone
        focusTaskIDs = s.tasks.filter { store.task($0) != nil }
        goal = s.goal
        sessionGoal = s.sessionGoal
        sessionSeconds = s.sessionSeconds
        if s.state == "paused", s.remaining > 0, s.duration > 0 {
            phase = s.phase == "rest" ? .rest : .focus
            duration = s.duration
            remaining = s.remaining
            state = .paused
        }
    }

    /// Called when the app is quitting: pause a running block and save everything.
    func suspendForQuit() {
        pause()
        persist()
    }

    var progress: Double { duration > 0 ? 1 - remaining / duration : 0 }
    /// Between blocks of a session that's still going (after a break ends).
    var betweenBlocks: Bool { state == .idle && blocksDone > 0 }

    func addFocusTask(_ id: UUID) {
        if !focusTaskIDs.contains(id) { focusTaskIDs.append(id) }
    }

    func removeFocusTask(_ id: UUID) { focusTaskIDs.removeAll { $0 == id } }
    func clearFocusTasks() { focusTaskIDs = [] }

    // MARK: Controls

    /// Starts a focus block (the first of a session, or the next one after a break).
    func start() {
        if blocksDone == 0 {
            sessionGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
            sessionSeconds = 0
            pendingGoalCheck = nil
        }
        begin(.focus)
    }

    func pause() {
        guard state == .running else { return }
        refreshRemaining()
        state = .paused
        ticker?.invalidate()
    }

    func resume() {
        guard state == .paused else { return }
        endDate = Date().addingTimeInterval(remaining)
        state = .running
        startTicker()
    }

    /// Focus → break, or break → next focus block, without waiting for the clock.
    func skip() {
        guard state != .idle else { return }
        refreshRemaining()
        if phase == .focus {
            finishFocusBlock()
            begin(.rest)
        } else {
            begin(.focus)
        }
    }

    /// Ends the session. Whole minutes of an unfinished focus block still count as focus time.
    func stop() {
        if state != .idle {
            refreshRemaining()
            if phase == .focus {
                let minutes = Int((duration - remaining) / 60)
                if minutes >= 1 { store.addFocus(minutes: minutes, completedSession: false) }
                sessionSeconds += duration - remaining
            }
        }
        if !sessionGoal.isEmpty && sessionSeconds >= 60 {
            pendingGoalCheck = GoalCheck(goal: sessionGoal, minutes: Int(sessionSeconds / 60))
            goal = ""
        }
        sessionGoal = ""
        sessionSeconds = 0
        reset()
        blocksDone = 0
    }

    /// Answer "did you finish your goal?" after a session.
    func answerGoal(_ result: String) {
        guard let g = pendingGoalCheck else { return }
        store.recordFocusGoal(FocusGoal(date: Date(), goal: g.goal, minutes: g.minutes, result: result))
        pendingGoalCheck = nil
    }

    // MARK: Internals

    private func begin(_ p: Phase) {
        phase = p
        duration = TimeInterval(max(1, p == .focus ? focusLength : breakLength) * 60)
        remaining = duration
        endDate = Date().addingTimeInterval(duration)
        state = .running
        startTicker()
    }

    private func refreshRemaining() {
        if state == .running, let end = endDate { remaining = max(0, end.timeIntervalSinceNow) }
    }

    private func finishFocusBlock() {
        let minutes = Int((duration - remaining) / 60)
        if minutes >= 1 { store.addFocus(minutes: minutes, completedSession: true) }
        sessionSeconds += duration - remaining
        blocksDone += 1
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
        guard remaining <= 0 else { return }
        if phase == .focus {
            NSSound(named: "Glass")?.play()
            finishFocusBlock()
            begin(.rest)          // break starts on its own
        } else {
            NSSound(named: "Hero")?.play()
            reset()               // wait for you to start the next block
        }
    }

    private func reset() {
        ticker?.invalidate()
        ticker = nil
        endDate = nil
        state = .idle
        phase = .focus
        remaining = 0
        duration = 0
    }
}
