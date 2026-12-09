import AppKit
import Carbon
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

// MARK: - Notifications

/// System notification when allowed, otherwise the small in-app banner.
@MainActor
enum Notify {
    static var authorized = false

    static func requestAccess() {
        Task {
            authorized = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])) ?? false
        }
    }

    static func post(title: String, body: String) {
        guard authorized else {
            Toast.show(title: title, body: body)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current()
            .add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

// MARK: - Weekly review

/// Writes a recap of each week: on Sunday evening for the current week, or later for a
/// past week that never got one. Claude writes it when set up; otherwise a built-in summary.
@MainActor
final class WeeklyReviewer: ObservableObject {
    @Published private(set) var generating: Set<String> = []
    @Published private(set) var lastProblem: String?

    private unowned let store: Store
    private var timer: Timer?
    private var attempted: Set<String> = []

    private static let system = """
    You write the weekly review inside a personal productivity widget on the user's Mac. You get a \
    day-by-day summary of their week: tasks finished, focus minutes, habits, screen time, workouts, \
    their one-sentence journal entries, deadlines that slipped, check-in ratings, and the mode \
    (School, Work, Study, Gym, Personal) tasks belonged to.

    Write recap as 3 to 5 sentences spoken directly to the user. Mention concrete numbers and name \
    the mode they got the most done in. Note any pattern in the journal or the ratings. Be honest \
    about slipped deadlines without lecturing. No emoji, no headings, no generic praise.

    Write suggestion as one specific, doable change for next week, in one sentence.
    """

    private static let schema: [String: Any] = [
        "type": "object",
        "properties": ["recap": ["type": "string"], "suggestion": ["type": "string"]],
        "required": ["recap", "suggestion"],
        "additionalProperties": false,
    ]

    init(store: Store) { self.store = store }

    func start() {
        let t = Timer(timeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autoCheck() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            MainActor.assumeIsolated { self?.autoCheck() }
        }
    }

    private func autoCheck() {
        let now = Date()
        let cal = Calendar.current
        let thisWeek = Day.week(offset: 0)
        let lastWeek = Day.week(offset: -1)
        if cal.component(.weekday, from: now) == 1, cal.component(.hour, from: now) >= 18,
           store.review(weekStart: thisWeek[0]) == nil {
            generate(days: thisWeek, notify: true)
        } else if store.review(weekStart: lastWeek[0]) == nil, hasData(lastWeek) {
            generate(days: lastWeek, notify: true)
        }
    }

    private func hasData(_ days: [Date]) -> Bool {
        days.contains { d in
            let k = Day.key(d)
            return store.data.appUsage[k] != nil || store.tasksDone(k) > 0 || store.focusMinutes(k) > 0
        }
    }

    func isGenerating(_ days: [Date]) -> Bool { generating.contains(Day.key(days[0])) }

    func generate(days: [Date], notify: Bool = false) {
        let key = Day.key(days[0])
        guard !generating.contains(key) else { return }
        if notify {
            guard !attempted.contains(key) else { return } // automatic runs try once per launch
            attempted.insert(key)
        }
        generating.insert(key)
        let summary = summary(days)
        let fallback = ruleReview(days)
        Task {
            let r = await CheckInAI().structured(system: Self.system, user: summary, schema: Self.schema)
            var review = fallback
            if let json = r.json, let recap = json["recap"] as? String, !recap.isEmpty {
                review = WeeklyReview(created: Date(), text: recap,
                                      suggestion: json["suggestion"] as? String ?? "", source: "ai")
            }
            lastProblem = r.problem
            store.setReview(review, weekStart: days[0])
            generating.remove(key)
            if notify { Notify.post(title: "Your weekly review is ready", body: review.suggestion) }
        }
    }

    // MARK: Data

    struct Stats {
        var done = 0, focus = 0, habitsDone = 0, habitsPossible = 0, slipped = 0, workouts = 0
        var productive: Double = 0
        var byMode: [String: Int] = [:]
        var ratings: [Int] = []
        var bestMode: String? { byMode.filter { $0.key != "none" }.max { $0.value < $1.value }?.key }
    }

    func stats(_ days: [Date]) -> Stats {
        var s = Stats()
        let start = Day.cal.startOfDay(for: days[0])
        let end = Day.cal.date(byAdding: .day, value: 7, to: start)!
        for d in days where !Day.isFuture(d) {
            let k = Day.key(d)
            s.done += store.tasksDone(k)
            s.focus += store.focusMinutes(k)
            s.habitsDone += store.habitsDone(k)
            s.habitsPossible += store.data.habits.count
            s.productive += store.usage(k)[.productive] ?? 0
            s.workouts += store.workouts(k).isEmpty ? 0 : 1
        }
        for t in store.data.tasks {
            if let c = t.completedAt, c >= start, c < end {
                s.byMode[t.mode.flatMap { Mode(rawValue: $0)?.title } ?? "none", default: 0] += 1
            }
            if let due = t.due, due >= start, due < end, (t.reschedules ?? 0) > 0 { s.slipped += 1 }
        }
        s.ratings = store.data.checkIns.filter { $0.date >= start && $0.date < end }.compactMap(\.rating)
        return s
    }

    private func summary(_ days: [Date]) -> String {
        let s = stats(days)
        var lines = ["Week: \(Day.rangeLabel(days))"]
        for d in days where !Day.isFuture(d) {
            let k = Day.key(d)
            let u = store.usage(k)
            let j = store.journal(k)
            let w = store.workouts(k)
            lines.append("\(Day.weekdayFmt.string(from: d)) \(k): tasks done \(store.tasksDone(k)); "
                + "focus \(Fmt.minutes(store.focusMinutes(k))); habits \(store.habitsDone(k))/\(store.data.habits.count); "
                + "productive screen \(Fmt.duration(u[.productive] ?? 0)), distracting \(Fmt.duration(u[.distracting] ?? 0)); "
                + "workout \(w.isEmpty ? "none" : w.joined(separator: ", ")); "
                + "journal: \(j.isEmpty ? "(none)" : "\"\(j)\"")")
        }
        lines.append("Tasks finished by mode: \(s.byMode.isEmpty ? "none" : s.byMode.map { "\($0.key == "none" ? "untagged" : $0.key) \($0.value)" }.joined(separator: ", "))")
        lines.append("Deadlines that slipped (moved at least once): \(s.slipped)")
        if !s.ratings.isEmpty {
            let avg = Double(s.ratings.reduce(0, +)) / Double(s.ratings.count)
            lines.append("Check-in self-ratings (1 not very productive to 5 very): \(s.ratings.count) check-ins, average \(String(format: "%.1f", avg))")
        }
        let goals = store.data.focusGoals.filter { Day.cal.isDate($0.date, equalTo: days[0], toGranularity: .weekOfYear) }
        if !goals.isEmpty {
            lines.append("Focus session goals: " + goals.map { "\"\($0.goal)\" → \($0.result)" }.joined(separator: "; "))
        }
        lines.append("Current streaks: journal \(store.journalStreak) days, habits \(store.habitStreak) days")
        return lines.joined(separator: "\n")
    }

    private func ruleReview(_ days: [Date]) -> WeeklyReview {
        let s = stats(days)
        let habitPct = s.habitsPossible > 0 ? Int(Double(s.habitsDone) / Double(s.habitsPossible) * 100) : 0
        var text = "This week you finished \(s.done) task\(s.done == 1 ? "" : "s"), focused for \(Fmt.minutes(s.focus)) "
            + "and hit \(habitPct)% of your habits."
        if let m = s.bestMode { text += " You got the most done in \(m) mode." }
        if s.slipped > 0 { text += " \(s.slipped) deadline\(s.slipped == 1 ? "" : "s") slipped." }
        let suggestion = s.slipped >= 3 ? "Give new tasks a deadline a little later than feels right, and keep it."
            : s.focus < 180 ? "Do one focus block every weekday, even a short one."
            : habitPct < 50 ? "Pick the one habit you skip most and do it first thing each day."
            : "Keep the same rhythm and add one stretch goal."
        return WeeklyReview(created: Date(), text: text, suggestion: suggestion, source: "rule")
    }
}

// MARK: - Global shortcut (⌥⌘T) and quick add

/// Registers one system-wide hotkey. Carbon hotkeys need no extra permission.
final class HotKey {
    private var ref: EventHotKeyRef?
    nonisolated(unsafe) private static var action: (() -> Void)?

    init(keyCode: Int = kVK_ANSI_T, modifiers: Int = cmdKey | optionKey, action: @escaping () -> Void) {
        HotKey.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { HotKey.action?() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x5757_4B54), id: 1) // "WWKT"
        RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref)
    }
}

@MainActor
enum QuickAdd {
    private static var window: NSWindow?

    static func show(store: Store, modes: ModeManager) {
        if let w = window {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return
        }
        let view = QuickAddView { close() }
            .environmentObject(store).environmentObject(modes)
        let host = NSHostingView(rootView: view)
        let size = NSSize(width: 460, height: 96)
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let w = WidgetWindow(contentRect: NSRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height - 160,
                                                 width: size.width, height: size.height),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = true
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.isReleasedWhenClosed = false
        w.contentView = host
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    static func close() {
        window?.orderOut(nil)
        window = nil
    }
}

struct QuickAddView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var modes: ModeManager
    var done: () -> Void
    @State private var title = ""
    @State private var due = Fmt.defaultDue()
    @State private var mode: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor).font(.title2)
                TextField("New task", text: $title)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit(add)
            }
            HStack(spacing: 10) {
                DeadlineButton(date: due) { due = $0 }.fixedSize()
                ModeTagMenu(selection: $mode)
                Spacer()
                Text("Return to add · Esc to close").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(width: 460)
        .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
        .onAppear {
            mode = modes.active?.rawValue
            focused = true
        }
        .onExitCommand(perform: done)
    }

    private func add() {
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        store.addTask(title, due: max(due, Date().addingTimeInterval(60)), mode: mode.flatMap(Mode.init))
        Toast.show(title: "Task added", body: "\(title) · \(Fmt.due(due))")
        done()
    }
}

// MARK: - Gym log

@MainActor
enum GymLogPanel {
    private static var window: NSWindow?

    static func show(store: Store) {
        guard window == nil else { return }
        let view = GymLogView { close() }.environmentObject(store)
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 16).fill(.regularMaterial))
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let w = WidgetWindow(contentRect: NSRect(x: screen.midX - size.width / 2, y: screen.midY,
                                                 width: size.width, height: size.height),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = true
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.isReleasedWhenClosed = false
        w.contentView = host
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    static func close() {
        window?.orderOut(nil)
        window = nil
    }
}

struct GymLogView: View {
    @EnvironmentObject var store: Store
    var done: () -> Void
    @State private var picked: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What did you train?").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(84), spacing: 6), count: 4), spacing: 6) {
                ForEach(Store.workoutTypes, id: \.self) { t in
                    let on = picked.contains(t)
                    Button {
                        if on { picked.remove(t) } else { picked.insert(t) }
                    } label: {
                        Text(t).font(.callout)
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.orange.opacity(0.3) : Color.primary.opacity(0.06)))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Color.orange : .clear, lineWidth: 1.5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                Spacer()
                Button("Not now", action: done)
                Button("Save") {
                    store.logWorkout(Array(picked))
                    done()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(picked.isEmpty)
            }
        }
        .frame(width: 360)
    }
}

// MARK: - Export

@MainActor
enum WeekExport {
    static func markdown(store: Store, reviewer: WeeklyReviewer, days: [Date]) -> String {
        let s = reviewer.stats(days)
        var out = ["# Week of \(Day.rangeLabel(days))", ""]
        out.append("- Tasks finished: \(s.done)")
        out.append("- Focus: \(Fmt.minutes(s.focus))")
        if s.habitsPossible > 0 {
            out.append("- Habits: \(s.habitsDone)/\(s.habitsPossible) (\(Int(Double(s.habitsDone) / Double(s.habitsPossible) * 100))%)")
        }
        out.append("- Productive screen time: \(Fmt.duration(s.productive))")
        out.append("- Workouts: \(s.workouts) day\(s.workouts == 1 ? "" : "s")")
        out.append("- Deadlines slipped: \(s.slipped)")
        if let m = s.bestMode { out.append("- Most done in: \(m) mode") }
        if let r = store.review(weekStart: days[0]) {
            out += ["", "## Review", "", r.text]
            if !r.suggestion.isEmpty { out += ["", "**Next week:** \(r.suggestion)"] }
        }
        out += ["", "## Days", ""]
        for d in days where !Day.isFuture(d) {
            let k = Day.key(d)
            out.append("### \(d.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))")
            let j = store.journal(k)
            if !j.isEmpty { out.append("> \(j)") }
            let rep = store.dayReport(k)
            if !rep.isEmpty { out.append(rep.joined(separator: " · ")) }
            let done = store.data.tasks.filter { $0.completed == k }
            for t in done { out.append("- [x] \(t.title)") }
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    static func save(markdown text: String, name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(name).md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func savePDF<V: View>(_ view: V, name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(name).pdf"
        panel.allowedContentTypes = [.pdf]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let renderer = ImageRenderer(content: view.frame(width: 540).padding(36).background(Color.white)
            .environment(\.colorScheme, .light))
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
            ctx.beginPDFPage(nil)
            draw(ctx)
            ctx.endPDFPage()
            ctx.closePDF()
        }
    }
}
