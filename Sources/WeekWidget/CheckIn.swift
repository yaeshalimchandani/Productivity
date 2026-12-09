import AppKit
import Security
import SwiftUI

// MARK: - Scheduling and the check-in panel

/// Shows a full-screen check-in when one is due: on the hourly schedule, when a task's
/// expected finish time passes, or on unlock if either happened while you were away.
/// Everything waits while a focus session is running.
@MainActor
final class CheckInManager: ObservableObject {
    enum Phase: Equatable {
        case form
        case thinking
        case result(message: String, next: Date, note: String?)
    }

    @Published var phase: Phase = .form
    @Published var note = ""
    @Published private(set) var isShowing = false
    @Published private(set) var isTest = false
    /// Overdue tasks being moved: new finish time and the reason for the delay.
    @Published var newDue: [UUID: Date] = [:]
    @Published var delayReason: [UUID: String] = [:]
    /// Tasks that were past due when this check-in opened.
    @Published private(set) var overdueAtOpen: [UUID] = []
    /// How productive the window was, 1 (not very) to 5 (very). Required.
    @Published var rating: Int?
    /// Set while the 2-minute reset after a low rating is running.
    @Published private(set) var resetEnds: Date?
    @Published private(set) var resetFinished = false

    private unowned let store: Store
    private unowned let focus: FocusTimer
    private unowned let modes: ModeManager
    private let ai = CheckInAI()
    private let launchedAt = Date()
    private var window: NSWindow?
    private var timer: Timer?
    private var reopenedTasks: Set<UUID> = []
    private var doneAtOpen: Set<UUID> = []
    private var blurView: NSVisualEffectView?
    private var coverWindows: [NSWindow] = []
    private var resetTimer: Timer?
    /// Set by the app: true while a Calendar event is happening.
    var inMeeting: () -> Bool = { false }

    static let defaultMinutes = 60
    static let ratings = ["Not very productive", "Not productive", "Somewhat productive", "Productive", "Very productive"]
    /// Ratings at or below this start the 2-minute reset.
    static let resetThreshold = 2
    static let resetSeconds: TimeInterval = 120

    var needsReset: Bool { (rating ?? 5) <= Self.resetThreshold }

    init(store: Store, focus: FocusTimer, modes: ModeManager) {
        self.store = store
        self.focus = focus
        self.modes = modes
    }

    func start() {
        if store.data.nextCheckIn == nil {
            store.setNextCheckIn(Date().addingTimeInterval(TimeInterval(Self.defaultMinutes * 60)))
        }
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkDue() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        DistributedNotificationCenter.default().addObserver(
            forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { self?.checkDue() }
            }
        }
    }

    /// The start of the window this check-in covers.
    var since: Date { store.data.lastCheckIn ?? launchedAt }

    private func checkDue() {
        guard !isShowing, focus.state != .running, !modes.checkInsPaused,
              !ActivityTracker.screenLocked() else { return }
        if UserDefaults.standard.object(forKey: "skipDuringEvents") as? Bool ?? true, inMeeting() { return }
        let hourlyDue = (store.data.nextCheckIn ?? .distantFuture) <= Date()
        let deadlinePassed = !store.overdueTasks.isEmpty
        if hourlyDue || deadlinePassed { show() }
    }

    func show(test: Bool = false) {
        guard !isShowing else { return }
        isTest = test
        note = ""
        phase = .form
        reopenedTasks = []
        doneAtOpen = Set(store.data.tasks.filter { $0.completed != nil }.map(\.id))
        overdueAtOpen = store.overdueTasks.map(\.id)
        newDue = Dictionary(uniqueKeysWithValues: overdueAtOpen.map { ($0, Fmt.defaultDue()) })
        delayReason = [:]
        rating = nil
        resetEnds = nil
        resetFinished = false
        isShowing = true

        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = WidgetWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.level = .modalPanel
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.isReleasedWhenClosed = false

        // A blur layer under the panel, switched on for the reset.
        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        let blur = Self.makeBlur(frame: container.bounds)
        blur.isHidden = true
        let host = NSHostingView(rootView: CheckInView().environmentObject(self).environmentObject(store)
            .environmentObject(modes))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(blur)
        container.addSubview(host)
        w.contentView = container
        blurView = blur

        w.setFrame(frame, display: true)
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// Opens the reset screen on its own, from Settings. Has a Skip button.
    func showResetTest() {
        guard !isShowing else { return }
        show(test: true)
        rating = 1
        phase = .result(message: "This is what you'll see after rating a check-in as not productive: "
                            + "two minutes away from the work, then back to it.",
                        next: Date().addingTimeInterval(30 * 60),
                        note: "Test only: nothing was saved and your check-in schedule wasn't changed.")
        startReset()
    }

    func close() {
        resetTimer?.invalidate()
        resetTimer = nil
        coverWindows.forEach { $0.orderOut(nil) }
        coverWindows = []
        blurView = nil
        window?.orderOut(nil)
        window = nil
        resetEnds = nil
        isShowing = false
    }

    // MARK: 2-minute reset

    private static func makeBlur(frame: NSRect) -> NSVisualEffectView {
        let v = NSVisualEffectView(frame: frame)
        v.autoresizingMask = [.width, .height]
        v.material = .fullScreenUI
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    /// Blurs every screen and counts down two minutes before "Back to work" unlocks.
    func startReset() {
        resetEnds = Date().addingTimeInterval(Self.resetSeconds)
        resetFinished = false
        blurView?.isHidden = false

        // Cover the other displays too, so nothing is readable while the reset runs.
        let mainFrame = window?.frame
        for screen in NSScreen.screens where screen.frame != mainFrame {
            let c = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            c.isOpaque = false
            c.backgroundColor = .clear
            c.level = .modalPanel
            c.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            c.isReleasedWhenClosed = false
            c.contentView = Self.makeBlur(frame: NSRect(origin: .zero, size: screen.frame.size))
            c.setFrame(screen.frame, display: true)
            c.orderFrontRegardless()
            coverWindows.append(c)
        }
        window?.makeKeyAndOrderFront(nil)

        resetTimer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickReset() }
        }
        RunLoop.main.add(t, forMode: .common)
        resetTimer = t
    }

    private func tickReset() {
        guard let end = resetEnds, !resetFinished else { return }
        if Date() >= end {
            resetFinished = true
            resetTimer?.invalidate()
            resetTimer = nil
            NSSound(named: "Glass")?.play()
        } else if !NSApp.isActive {
            // Keep the reset in front if you switch away.
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: Requirements

    func toggle(_ task: TaskItem) {
        if task.completed != nil, doneAtOpen.contains(task.id) { reopenedTasks.insert(task.id) }
        store.toggleTask(task.id)
    }

    /// Tasks added or finished since the last check-in (here or in the widget), plus any reopened here.
    var changeCount: Int {
        let ids = Set(store.tasksCompleted(since: since).map(\.id))
            .union(store.tasksAdded(since: since).map(\.id))
            .union(reopenedTasks)
        return ids.count
    }

    var hasReason: Bool { note.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 }

    /// A past-due task is resolved once it's done, or moved to a future time with a reason.
    func isResolved(_ id: UUID) -> Bool {
        if store.task(id)?.completed != nil { return true }
        let movedLater = (newDue[id] ?? .distantPast) > Date()
        let explained = (delayReason[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count >= 3
        return movedLater && explained
    }

    var unresolvedCount: Int { overdueAtOpen.filter { !isResolved($0) }.count }

    var canSubmit: Bool {
        unresolvedCount == 0 && rating != nil && (changeCount > 0 || hasReason || !overdueAtOpen.isEmpty)
    }

    var statusText: String {
        if unresolvedCount > 0 {
            return "Finish or reschedule \(unresolvedCount) past-due task\(unresolvedCount == 1 ? "" : "s") to continue"
        }
        if rating == nil { return "Rate how productive you've been to continue" }
        if changeCount > 0 || !overdueAtOpen.isEmpty {
            let n = changeCount + overdueAtOpen.filter { store.task($0)?.completed == nil }.count
            return "\(n) task update\(n == 1 ? "" : "s") this check-in"
        }
        return "Update a task or give a reason to continue"
    }

    /// Other tasks to show: everything open, plus anything finished during this window.
    var panelTasks: [TaskItem] {
        let recent = Set(store.tasksCompleted(since: since).map(\.id))
        let overdue = Set(overdueAtOpen)
        return Store.grouped(store.data.tasks
            .filter { !overdue.contains($0.id) && ($0.completed == nil || recent.contains($0.id)) })
    }

    /// The current mode's tasks, and everything else (shown folded).
    var panelSplit: (match: [TaskItem], other: [TaskItem]) { Store.modeFirst(panelTasks, modes.active) }
    var activeMode: Mode? { modes.active }

    var windowSummary: String {
        var byCat: [AppCategory: Double] = [:]
        for (app, s) in store.data.windowUsage { byCat[store.category(app), default: 0] += s }
        let done = store.tasksCompleted(since: since).count
        var parts = ["\(Fmt.duration(byCat[.productive] ?? 0)) productive"]
        if let d = byCat[.distracting], d >= 60 { parts.append("\(Fmt.duration(d)) distracting") }
        parts.append("\(done) task\(done == 1 ? "" : "s") done")
        return "Since \(Self.time(since)): " + parts.joined(separator: " · ")
    }

    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    // MARK: Submit

    func submit() {
        guard canSubmit, phase == .form else { return }
        phase = .thinking
        let report = buildReport()
        let changes = changeCount + overdueAtOpen.count
        let noteText = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let moved = overdueAtOpen.filter { store.task($0)?.completed == nil }
        let fallback = ruleDecision(changes: changes, rescheduled: moved.count)

        // Moving deadlines is real even in a test: you asked for the new time.
        for id in moved {
            if let d = newDue[id] { store.setDue(id, d, rescheduled: true) }
        }
        let recordNote = ([noteText] + moved.compactMap { id in
            store.task(id).map { "Moved \"\($0.title)\": \(delayReason[id] ?? "")" }
        }).filter { !$0.isEmpty }.joined(separator: " | ")

        Task {
            let outcome = await ai.decide(report: report)
            let decision = outcome.decision ?? fallback
            let now = Date()
            if !isTest {
                store.recordCheckIn(CheckInRecord(date: now, note: recordNote, changes: changes,
                                                  nextMinutes: decision.minutes, message: decision.message,
                                                  source: decision.source, rating: rating,
                                                  mode: modes.active?.rawValue))
            }
            let notes = [isTest ? "Test only: your check-in schedule wasn't changed." : nil, outcome.problem]
                .compactMap { $0 }
            phase = .result(message: decision.message,
                            next: now.addingTimeInterval(TimeInterval(decision.minutes * 60)),
                            note: notes.isEmpty ? nil : notes.joined(separator: " "))
            if needsReset { startReset() }
        }
    }

    /// Used when Claude isn't set up or the request fails.
    private func ruleDecision(changes: Int, rescheduled: Int) -> CheckInDecision {
        var byCat: [AppCategory: Double] = [:]
        for (app, s) in store.data.windowUsage { byCat[store.category(app), default: 0] += s }
        let total = byCat.values.reduce(0, +)
        let productiveShare = total > 0 ? (byCat[.productive] ?? 0) / total : 0
        let finished = store.tasksCompleted(since: since).count

        if needsReset {
            return CheckInDecision(minutes: 30, message: "Not a productive stretch. Take the two minutes, pick one small next step, and I'll check back in 30 minutes.", source: "rule")
        }
        if rescheduled > 0 {
            return CheckInDecision(minutes: 30, message: "Deadline moved. I'll check back in 30 minutes to see how it's going.", source: "rule")
        }
        if finished > 0 && productiveShare >= 0.5 {
            return CheckInDecision(minutes: 90, message: "You're on track: \(finished) task\(finished == 1 ? "" : "s") done. See you in 90 minutes.", source: "rule")
        }
        if changes == 0 {
            return CheckInDecision(minutes: 30, message: "No task progress this time. I'll check back in 30 minutes.", source: "rule")
        }
        return CheckInDecision(minutes: 60, message: "Progress logged. Next check-in in an hour.", source: "rule")
    }

    private func describe(_ t: TaskItem) -> String {
        t.due.map { "\(t.title) (due \(Fmt.due($0)))" } ?? "\(t.title) (no deadline)"
    }

    private func buildReport() -> String {
        let now = Date()
        let mins = Int(now.timeIntervalSince(since) / 60)
        var byCat: [AppCategory: Double] = [:]
        for (app, s) in store.data.windowUsage { byCat[store.category(app), default: 0] += s }
        let topApps = store.data.windowUsage.sorted { $0.value > $1.value }.prefix(6)
            .map { "\($0.key) (\(store.category($0.key).rawValue), \(Fmt.duration($0.value)))" }
        let finished = store.tasksCompleted(since: since).map(\.title)
        let added = store.tasksAdded(since: since).map(describe)
        let overdue = Set(overdueAtOpen)
        let open = store.openTasks.filter { !overdue.contains($0.id) }.prefix(15).map(describe)
        let today = Day.key(now)

        var lines: [String] = []
        lines.append("Current time: \(now.formatted(date: .abbreviated, time: .shortened))")
        lines.append("Triggered by: \(overdueAtOpen.isEmpty ? "the regular check-in schedule" : "a missed deadline")")
        lines.append("Minutes since the last check-in: \(mins)")
        lines.append("Current mode: \(modes.active?.title ?? "none")")
        if let r = rating {
            lines.append("User's own rating of this stretch: \(r)/5 (\(Self.ratings[r - 1]))\(needsReset ? "; they now take a 2-minute screen-free reset" : "")")
        }
        lines.append("Screen time since then: productive \(Fmt.duration(byCat[.productive] ?? 0)), neutral \(Fmt.duration(byCat[.neutral] ?? 0)), distracting \(Fmt.duration(byCat[.distracting] ?? 0))")
        lines.append("Top apps since then: \(topApps.isEmpty ? "none tracked" : topApps.joined(separator: "; "))")
        lines.append("Focus timer minutes today: \(store.focusMinutes(today))")
        lines.append("Tasks finished since then: \(finished.isEmpty ? "none" : finished.joined(separator: "; "))")
        lines.append("Tasks added since then: \(added.isEmpty ? "none" : added.joined(separator: "; "))")
        for id in overdueAtOpen {
            guard let t = store.task(id) else { continue }
            let was = t.due.map(Fmt.due) ?? "?"
            if t.completed != nil {
                lines.append("Past-due task \"\(t.title)\" (was due \(was)): marked done at this check-in")
            } else {
                let to = newDue[id].map(Fmt.due) ?? "?"
                let times = (t.reschedules ?? 0) + 1
                lines.append("Past-due task \"\(t.title)\" (was due \(was)): moved to \(to); reason: \"\(delayReason[id] ?? "")\"; deadline moved \(times) time\(times == 1 ? "" : "s") so far")
            }
        }
        lines.append("Other open tasks: \(open.isEmpty ? "none" : open.joined(separator: "; "))")
        lines.append("Habits done today: \(store.habitsDone(today))/\(store.data.habits.count)")
        let noteText = note.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append("What the user wrote at this check-in: \(noteText.isEmpty ? "(nothing)" : noteText)")
        if let prev = store.data.checkIns.last {
            lines.append("Previous check-in at \(Self.time(prev.date)): user wrote \"\(prev.note.isEmpty ? "(nothing)" : prev.note)\"; you replied \"\(prev.message)\"")
        }
        return lines.joined(separator: "\n")
    }
}

struct CheckInView: View {
    @EnvironmentObject var manager: CheckInManager
    @EnvironmentObject var store: Store

    var body: some View {
        ZStack {
            Color.black.opacity(manager.resetEnds == nil ? 0.5 : 0.25).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                switch manager.phase {
                case .form: form
                case .thinking:
                    HStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text("Looking at your last hour…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 120)
                case let .result(message, next, note):
                    result(message: message, next: next, note: note)
                }
            }
            .padding(28)
            .frame(width: 520)
            .background(RoundedRectangle(cornerRadius: 22).fill(.regularMaterial))
            .shadow(radius: 30)
        }
    }

    private func reasonBinding(_ id: UUID) -> Binding<String> {
        Binding(get: { manager.delayReason[id] ?? "" }, set: { manager.delayReason[id] = $0 })
    }

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(manager.isTest ? "Check-in (test)" : manager.overdueAtOpen.isEmpty ? "Check-in" : "Deadline check-in")
                .font(.largeTitle.bold())
            Text(manager.windowSummary).foregroundStyle(.secondary)
        }

        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "How productive have you been?")
            RatingPicker(rating: $manager.rating)
        }

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !manager.overdueAtOpen.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionTitle(text: "Past due · mark done or set a new finish time")
                        ForEach(manager.overdueAtOpen, id: \.self) { id in
                            if let task = store.task(id) {
                                VStack(alignment: .leading, spacing: 6) {
                                    TaskRow(task: task, onToggle: { manager.toggle(task) }, showDelete: false)
                                    if task.completed == nil {
                                        HStack(spacing: 6) {
                                            Text("New finish").font(.caption).foregroundStyle(.secondary)
                                            DeadlineButton(date: manager.newDue[id]) { manager.newDue[id] = $0 }
                                        }
                                        TextField("Why the delay?", text: reasonBinding(id))
                                            .textFieldStyle(.roundedBorder)
                                    }
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 10)
                                    .fill((manager.isResolved(id) ? Color.green : Color.red).opacity(0.08)))
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    let split = manager.panelSplit
                    SectionTitle(text: (manager.overdueAtOpen.isEmpty ? "Update your tasks" : "Other tasks")
                                 + (split.other.isEmpty ? "" : manager.activeMode.map { " · \($0.title)" } ?? ""))
                    if manager.panelTasks.isEmpty {
                        Text("No other open tasks.").foregroundStyle(.secondary)
                    }
                    ForEach(split.match) { task in
                        TaskRow(task: task, onToggle: { manager.toggle(task) }, showDelete: false)
                    }
                    if !split.other.isEmpty {
                        DisclosureGroup("\(split.other.count) task\(split.other.count == 1 ? "" : "s") from other modes") {
                            ForEach(split.other) { task in
                                TaskRow(task: task, onToggle: { manager.toggle(task) }, showDelete: false)
                            }
                        }
                        .font(.callout)
                    }
                    AddTaskRow()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 380)

        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(text: manager.changeCount > 0 || !manager.overdueAtOpen.isEmpty
                         ? "Anything to add? (optional)" : "Nothing changed? Say why")
            TextField("e.g. \"Starting the report now\" or \"Stuck on the API bug\"",
                      text: $manager.note, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
        }

        HStack {
            Text(manager.statusText)
                .font(.caption).foregroundStyle(manager.unresolvedCount > 0 ? Color.red : Color.secondary)
            Spacer()
            if manager.isTest {
                Button("Skip (test)") { manager.close() }
                    .controlSize(.large)
            }
            Button("Done") { manager.submit() }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .disabled(!manager.canSubmit)
        }
    }

    @ViewBuilder private func result(message: String, next: Date, note: String?) -> some View {
        Text(manager.resetEnds == nil ? "Checked in" : "Take two minutes").font(.largeTitle.bold())
        Text(message).font(.title3).fixedSize(horizontal: false, vertical: true)
        if let end = manager.resetEnds {
            ResetCountdown(end: end, finished: manager.resetFinished)
        }
        Text(manager.isTest
             ? "A real check-in would come back at \(CheckInManager.time(next))."
             : "Next check-in at \(CheckInManager.time(next)).")
            .foregroundStyle(.secondary)
        if let note {
            Text(note).font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            if manager.isTest && manager.resetEnds != nil && !manager.resetFinished {
                Button("Skip (test)") { manager.close() }
                    .controlSize(.large)
            }
            Spacer()
            Button("Back to work") { manager.close() }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .disabled(manager.resetEnds != nil && !manager.resetFinished)
        }
    }
}

/// Five steps from "Not very productive" to "Very productive".
struct RatingPicker: View {
    @Binding var rating: Int?
    private let colors: [Color] = [.red, .orange, .yellow, .mint, .green]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...5, id: \.self) { r in
                let selected = rating == r
                Button { rating = r } label: {
                    Text(CheckInManager.ratings[r - 1])
                        .font(.caption.weight(selected ? .semibold : .regular))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 9)
                            .fill(colors[r - 1].opacity(selected ? 0.35 : 0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 9)
                            .stroke(selected ? colors[r - 1] : Color.secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        if let rating, rating <= CheckInManager.resetThreshold {
            Text("After this check-in you'll take a 2-minute reset away from the screen.")
                .font(.caption).foregroundStyle(.orange)
        }
    }
}

/// A ring counting down the reset. "Back to work" unlocks when it reaches zero.
struct ResetCountdown: View {
    let end: Date
    let finished: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = max(0, end.timeIntervalSince(ctx.date))
            let total = CheckInManager.resetSeconds
            VStack(spacing: 12) {
                ZStack {
                    Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 10)
                    Circle()
                        .trim(from: 0, to: finished ? 1 : 1 - left / total)
                        .stroke(finished ? Color.green : Color.accentColor,
                                style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 1), value: left)
                    Text(finished ? "Done" : String(format: "%d:%02d", Int(left.rounded(.up)) / 60, Int(left.rounded(.up)) % 60))
                        .font(.system(size: 40, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .frame(width: 170, height: 170)
                Text(finished
                     ? "Pick the one thing you'll do next, then get back to it."
                     : "Step away: stand up, stretch, get some water. Decide the one next step.")
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}

// MARK: - Claude

struct CheckInDecision: Equatable {
    var minutes: Int
    var message: String
    var source: String
}

/// Asks Claude when the next check-in should be, based on the last window of activity.
/// Raw HTTP, since there's no official Anthropic SDK for Swift.
final class CheckInAI: Sendable {
    static let model = "claude-opus-5-5"
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    struct Outcome: Sendable {
        var decision: CheckInDecision?
        var problem: String? // shown small under the result when the AI couldn't be used
    }

    private static let system = """
    You are the check-in coach inside a personal productivity widget on the user's Mac. \
    At each check-in the user updates their task list or explains why nothing changed. \
    You get a summary of what happened since the previous check-in, and you decide when \
    the next one should be and write a short follow-up.

    Choose next_check_in_minutes:
    - 30 when they haven't made progress: they say they're about to start or are doing it now, \
    they give a reason for not working, or their screen time since the last check-in was mostly distracting. \
    A sooner check-in helps them follow through.
    - 90 when they're on track: they finished tasks since the last check-in and most of their screen time was productive.
    - 60 otherwise.

    Tasks have expected finish times. A check-in can be triggered by a missed deadline: then each \
    past-due task was either marked done or moved to a new time with a reason. Weigh that reason and how \
    many times the deadline has slipped; a deadline that keeps moving deserves a sooner check-in. \
    If another deadline is coming up within the next couple of hours, mention it.

    The user rates each stretch from 1 (not very productive) to 5 (very productive). Trust a low \
    rating even if the numbers look fine. A rating of 1 or 2 sends them into a 2-minute reset away \
    from the screen right after your message: choose 30, and make the message about the one small \
    thing to start on when the reset ends. A rating of 5 with finished tasks points to 90.

    Write message as one or two sentences spoken directly to the user. Refer to what they actually did \
    or said. Be warm but direct; no emoji and no generic praise. If they committed to something at the \
    previous check-in, say whether it seems to have happened.
    """

    private static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "next_check_in_minutes": ["type": "integer", "enum": [30, 60, 90]],
            "message": ["type": "string"],
        ],
        "required": ["next_check_in_minutes", "message"],
        "additionalProperties": false,
    ]

    func decide(report: String) async -> Outcome {
        let r = await structured(system: Self.system, user: report, schema: Self.schema)
        guard let json = r.json else {
            return Outcome(problem: (r.problem ?? "Claude couldn't be used") + ", so a simple rule picked the time.")
        }
        guard let minutes = json["next_check_in_minutes"] as? Int, [30, 60, 90].contains(minutes),
              let message = json["message"] as? String, !message.isEmpty else {
            return Outcome(problem: "Claude's reply couldn't be read, so a simple rule picked the time.")
        }
        return Outcome(decision: CheckInDecision(minutes: minutes, message: message, source: "ai"))
    }

    /// One request with a JSON-schema answer. Returns the parsed object, or a short reason it failed.
    func structured(system: String, user: String, schema: [String: Any],
                    effort: String = "low") async -> (json: [String: Any]?, problem: String?) {
        guard let (header, value) = Self.credential() else {
            return (nil, "AI is off (add a Claude API key in Settings)")
        }
        let body: [String: Any] = [
            "model": Self.model,
            "max_tokens": 16000,
            "fallbacks": "default",
            "output_config": [
                "effort": effort,
                "format": ["type": "json_schema", "schema": schema],
            ],
            "system": system,
            "messages": [["role": "user", "content": user]],
        ]
        var req = URLRequest(url: Self.endpoint, timeoutInterval: 90)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        req.setValue(value, forHTTPHeaderField: header)

        do {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: req)
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                let msg = ((obj["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(status)"
                return (nil, "Claude couldn't be reached (\(msg))")
            }
            if obj["stop_reason"] as? String == "refusal" { return (nil, "Claude declined this one") }
            let text = (obj["content"] as? [[String: Any]] ?? [])
                .filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }
                .joined()
            guard let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
                return (nil, "Claude's reply couldn't be read")
            }
            return (json, nil)
        } catch {
            return (nil, "Claude couldn't be reached (\(error.localizedDescription))")
        }
    }

    /// Sends a tiny request to confirm the credentials work.
    func testConnection() async -> String {
        guard let (header, value) = Self.credential() else {
            return "No credentials found. Set an API key first."
        }
        let body: [String: Any] = [
            "model": Self.model,
            "max_tokens": 1024,
            "output_config": ["effort": "low"],
            "messages": [["role": "user", "content": "Reply with the single word OK."]],
        ]
        var req = URLRequest(url: Self.endpoint, timeoutInterval: 60)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.setValue(value, forHTTPHeaderField: header)
        do {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return "Connected. Claude (\(Self.model)) is answering check-ins." }
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let msg = ((obj["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(status)"
            return "Failed: \(msg)"
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    static var hasCredential: Bool {
        Keychain.get()?.isEmpty == false
            || ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"]?.isEmpty == false
            || antPath != nil
    }

    static func credentialDescription() -> String {
        if Keychain.get()?.isEmpty == false { return "API key saved in Keychain" }
        if ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"]?.isEmpty == false { return "Using ANTHROPIC_API_KEY" }
        if antPath != nil { return "Using your `ant auth login` sign-in" }
        return "Not set up: follow-ups use a simple rule"
    }

    private static var antPath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/ant", "/usr/local/bin/ant", "\(home)/.local/bin/ant", "\(home)/go/bin/ant"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Key saved from the menu, then ANTHROPIC_API_KEY, then an `ant auth login` sign-in.
    static func credential() -> (String, String)? {
        if let k = Keychain.get(), !k.isEmpty { return ("x-api-key", k) }
        if let k = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !k.isEmpty { return ("x-api-key", k) }
        if let t = antAccessToken() { return ("authorization", "Bearer \(t)") }
        return nil
    }

    private static func antAccessToken() -> String? {
        guard let path = antPath else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["auth", "print-credentials", "--access-token"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let token = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return token?.isEmpty == false ? token : nil
    }
}

enum Keychain {
    private static let service = "local.weekwidget.anthropic"
    private static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
    }

    static func get() -> String? {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func set(_ value: String?) {
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// The "Set API key" dialog, shared by the menu bar and the Settings tab.
@MainActor
enum APIKeyPrompt {
    static func run() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Claude API key"
        alert.informativeText = "Used to personalise check-in follow-ups and timing. It's stored in your macOS Keychain. "
            + "Each check-in sends a summary of the last hour (app names, task titles, what you wrote) to the Claude API."
            + (Keychain.get() == nil ? "" : "\n\nA key is already saved.")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "sk-ant-…"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove Key")
        alert.window.initialFirstResponder = field
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { Keychain.set(key) }
        case .alertThirdButtonReturn:
            Keychain.set(nil)
        default: break
        }
    }
}
