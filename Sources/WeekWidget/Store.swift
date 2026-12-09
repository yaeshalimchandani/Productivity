import Foundation
import Combine

@MainActor
final class Store: ObservableObject {
    @Published private(set) var data: AppData
    @Published var weekOffset = 0
    @Published var monthOffset = 0
    @Published var meetingSeconds: [String: Double] = [:]
    @Published var calendarNote = ""

    let folder: URL
    private var fileURL: URL { folder.appendingPathComponent("data.json") }
    private var pendingSave: DispatchWorkItem?

    init() {
        let fm = FileManager.default
        folder = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WeekWidget", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("data.json")

        if let raw = try? Data(contentsOf: file) {
            if let decoded = try? JSONDecoder().decode(AppData.self, from: raw) {
                data = decoded
                return
            }
            // Never silently drop a file we couldn't read: keep a copy.
            let backup = folder.appendingPathComponent("data.unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? fm.moveItem(at: file, to: backup)
        }
        var fresh = AppData()
        fresh.habits = ["Exercise", "Read 20 min", "8h sleep"].map { Habit(name: $0) }
        data = fresh
    }

    // MARK: Persistence

    func scheduleSave(after delay: TimeInterval = 1) {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let out = try? enc.encode(data) {
            try? out.write(to: fileURL, options: .atomic)
        }
    }

    // MARK: Dates

    var weekDays: [Date] { Day.week(offset: weekOffset) }
    var monthDays: [Date] { Day.month(offset: monthOffset) }

    // MARK: App usage

    func addUsage(app: String, seconds: Double) {
        data.appUsage[Day.key(Date()), default: [:]][app, default: 0] += seconds
        data.windowUsage[app, default: 0] += seconds
    }

    func category(_ app: String) -> AppCategory {
        data.appCategories[app] ?? DefaultCategories.guess(app)
    }

    func setCategory(_ c: AppCategory, for app: String) {
        data.appCategories[app] = c
        scheduleSave()
    }

    func usage(_ key: String) -> [AppCategory: Double] {
        var r: [AppCategory: Double] = [:]
        for (app, s) in data.appUsage[key] ?? [:] { r[category(app), default: 0] += s }
        return r
    }

    func usage(_ keys: [String]) -> [AppCategory: Double] {
        keys.map(usage).reduce(into: [:]) { acc, d in d.forEach { acc[$0.key, default: 0] += $0.value } }
    }

    func topApps(_ keys: [String], limit: Int) -> [(app: String, seconds: Double)] {
        var totals: [String: Double] = [:]
        for k in keys { for (app, s) in data.appUsage[k] ?? [:] { totals[app, default: 0] += s } }
        return totals.sorted { $0.value > $1.value }.prefix(limit).map { ($0.key, $0.value) }
    }

    // MARK: Focus

    func addFocus(minutes: Int, completedSession: Bool) {
        let k = Day.key(Date())
        data.focusMinutes[k, default: 0] += minutes
        if completedSession { data.focusSessions[k, default: 0] += 1 }
        scheduleSave()
    }

    func focusMinutes(_ key: String) -> Int { data.focusMinutes[key] ?? 0 }
    func focusSessions(_ key: String) -> Int { data.focusSessions[key] ?? 0 }

    // MARK: Tasks

    @discardableResult
    func addTask(_ title: String, due: Date?, mode: Mode? = nil, parent: UUID? = nil) -> UUID? {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        var item = TaskItem(title: t, created: Day.key(Date()), createdAt: Date())
        item.due = due
        item.mode = mode?.rawValue
        item.parentID = parent
        // Created less than an hour before it's due: no point sending a reminder.
        item.reminded = due.map { $0.addingTimeInterval(-3600) <= Date() }
        data.tasks.append(item)
        scheduleSave()
        return item.id
    }

    func setMode(_ id: UUID, _ mode: Mode?) {
        guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        data.tasks[i].mode = mode?.rawValue
        // Steps follow their parent.
        for j in data.tasks.indices where data.tasks[j].parentID == id { data.tasks[j].mode = mode?.rawValue }
        scheduleSave()
    }

    func steps(of id: UUID) -> [TaskItem] {
        data.tasks.filter { $0.parentID == id }.sorted(by: Self.taskOrder)
    }

    /// Orders tasks so each task's steps sit right under it.
    static func grouped(_ tasks: [TaskItem]) -> [TaskItem] {
        let ids = Set(tasks.map(\.id))
        let tops = tasks.filter { $0.parentID == nil || !ids.contains($0.parentID!) }.sorted(by: taskOrder)
        var out: [TaskItem] = []
        for t in tops {
            out.append(t)
            out += tasks.filter { $0.parentID == t.id }.sorted(by: taskOrder)
        }
        return out
    }

    /// Tasks for the current mode first (untagged tasks count as any mode), then the rest.
    static func modeFirst(_ tasks: [TaskItem], _ mode: Mode?) -> (match: [TaskItem], other: [TaskItem]) {
        guard let mode else { return (grouped(tasks), []) }
        let g = grouped(tasks)
        let match = g.filter { $0.mode == mode.rawValue }
        return match.isEmpty ? (g, []) : (match, g.filter { $0.mode != mode.rawValue })
    }

    func setDue(_ id: UUID, _ date: Date, rescheduled: Bool = false) {
        guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        data.tasks[i].due = date
        data.tasks[i].reminded = date.addingTimeInterval(-3600) <= Date()
        if rescheduled { data.tasks[i].reschedules = (data.tasks[i].reschedules ?? 0) + 1 }
        scheduleSave()
    }

    func markReminded(_ id: UUID) {
        guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        data.tasks[i].reminded = true
        scheduleSave()
    }

    func task(_ id: UUID) -> TaskItem? { data.tasks.first { $0.id == id } }

    /// Open tasks whose expected finish time has passed.
    var overdueTasks: [TaskItem] { openTasks.filter { ($0.due ?? .distantFuture) <= Date() } }

    func toggleTask(_ id: UUID) {
        guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        let finishing = data.tasks[i].completed == nil
        data.tasks[i].completed = finishing ? Day.key(Date()) : nil
        data.tasks[i].completedAt = finishing ? Date() : nil
        scheduleSave()
    }

    func deleteTask(_ id: UUID) {
        data.tasks.removeAll { $0.id == id || $0.parentID == id }
        scheduleSave()
    }

    /// Open tasks, plus anything finished today so you can see it get ticked off.
    var visibleTasks: [TaskItem] {
        let today = Day.key(Date())
        return Self.grouped(data.tasks.filter { $0.completed == nil || $0.completed == today })
    }

    /// Open tasks first, soonest deadline first (no deadline last), then finished ones.
    static func taskOrder(_ a: TaskItem, _ b: TaskItem) -> Bool {
        let ad = a.completed != nil, bd = b.completed != nil
        if ad != bd { return !ad }
        let ax = a.due ?? .distantFuture, bx = b.due ?? .distantFuture
        if ax != bx { return ax < bx }
        return (a.createdAt ?? .distantPast) < (b.createdAt ?? .distantPast)
    }

    /// Today's tasks: finished today, plus open tasks due by the end of today (overdue included).
    var todayTasks: [TaskItem] {
        let todayKey = Day.key(Date())
        let endOfToday = Day.cal.date(byAdding: .day, value: 1, to: Day.cal.startOfDay(for: Date()))!
        return data.tasks.filter {
            $0.completed == todayKey || ($0.completed == nil && ($0.due ?? .distantFuture) < endOfToday)
        }
    }

    func tasksDone(_ key: String) -> Int { data.tasks.filter { $0.completed == key }.count }

    // MARK: Habits

    func addHabit(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        data.habits.append(Habit(name: n))
        scheduleSave()
    }

    func deleteHabit(_ id: UUID) {
        data.habits.removeAll { $0.id == id }
        for k in data.habitChecks.keys { data.habitChecks[k]?.removeAll { $0 == id } }
        scheduleSave()
    }

    func isDone(_ habit: UUID, _ key: String) -> Bool { data.habitChecks[key]?.contains(habit) ?? false }

    func toggleHabit(_ habit: UUID, _ key: String) {
        guard key == Day.key(Date()) else { return } // only today is editable
        if isDone(habit, key) {
            data.habitChecks[key]?.removeAll { $0 == habit }
        } else {
            data.habitChecks[key, default: []].append(habit)
        }
        scheduleSave()
    }

    func habitsDone(_ key: String) -> Int {
        let ids = Set(data.habits.map(\.id))
        return Set(data.habitChecks[key] ?? []).intersection(ids).count
    }

    func habitRate(_ key: String) -> Double? {
        data.habits.isEmpty ? nil : Double(habitsDone(key)) / Double(data.habits.count)
    }

    /// Average completion over the given days, ignoring days still in the future.
    func habitRate(days: [Date]) -> Double? {
        let rates = days.filter { !Day.isFuture($0) }.compactMap { habitRate(Day.key($0)) }
        return rates.isEmpty ? nil : rates.reduce(0, +) / Double(rates.count)
    }

    // MARK: Streaks and consistency

    /// Consecutive days, ending today (or yesterday if today isn't done yet), where `hit` is true.
    func streak(_ hit: (String) -> Bool) -> Int {
        var d = Date()
        if !hit(Day.key(d)) { d = Day.cal.date(byAdding: .day, value: -1, to: d)! }
        var n = 0
        while hit(Day.key(d)) {
            n += 1
            d = Day.cal.date(byAdding: .day, value: -1, to: d)!
        }
        return n
    }

    var journalWrittenToday: Bool { !journal(Day.key(Date())).isEmpty }
    var journalStreak: Int { streak { !journal($0).isEmpty } }
    var habitStreak: Int { streak { habitsDone($0) > 0 } }

    /// First day the widget has any data for.
    var trackingStart: Date {
        let keys = Array(data.appUsage.keys) + Array(data.habitChecks.keys) + Array(data.journal.keys)
        let today = Day.key(Date())
        let first = keys.filter { $0 <= today }.min() ?? today
        let f = DateFormatter()
        f.calendar = Day.cal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: first) ?? Date()
    }

    /// Habit check-offs done out of all possible, over the last `days` days or since tracking began.
    func habitConsistency(days: Int) -> (done: Int, possible: Int, days: Int) {
        let today = Day.cal.startOfDay(for: Date())
        let windowStart = Day.cal.date(byAdding: .day, value: -(days - 1), to: today)!
        let start = max(windowStart, Day.cal.startOfDay(for: trackingStart))
        let n = (Day.cal.dateComponents([.day], from: start, to: today).day ?? 0) + 1
        var done = 0
        for i in 0..<n {
            done += habitsDone(Day.key(Day.cal.date(byAdding: .day, value: i, to: start)!))
        }
        return (done, n * data.habits.count, n)
    }

    // MARK: Journal

    func journal(_ key: String) -> String { data.journal[key] ?? "" }

    func setJournal(_ text: String, for key: String) {
        guard key == Day.key(Date()) else { return } // only today is editable
        let t = text.replacingOccurrences(of: "\n", with: " ")
        data.journal[key] = t.isEmpty ? nil : String(t.prefix(200))
        scheduleSave()
    }

    // MARK: Check-ins

    func setNextCheckIn(_ date: Date) {
        data.nextCheckIn = date
        scheduleSave()
    }

    func tasksCompleted(since: Date) -> [TaskItem] {
        data.tasks.filter { ($0.completedAt ?? .distantPast) >= since }
    }

    func tasksAdded(since: Date) -> [TaskItem] {
        data.tasks.filter { ($0.createdAt ?? .distantPast) >= since }
    }

    var openTasks: [TaskItem] { data.tasks.filter { $0.completed == nil }.sorted(by: Self.taskOrder) }

    func recordCheckIn(_ r: CheckInRecord) {
        data.checkIns.append(r)
        if data.checkIns.count > 300 { data.checkIns.removeFirst(data.checkIns.count - 300) }
        data.lastCheckIn = r.date
        data.nextCheckIn = r.date.addingTimeInterval(TimeInterval(r.nextMinutes * 60))
        data.windowUsage = [:]
        saveNow()
    }

    // MARK: Workouts and focus goals

    static let workoutTypes = ["Push", "Pull", "Legs", "Upper", "Full body", "Cardio", "Sport", "Stretch"]

    func logWorkout(_ types: [String], on key: String = Day.key(Date())) {
        guard !types.isEmpty else { return }
        data.workouts[key] = Array(Set((data.workouts[key] ?? []) + types)).sorted()
        scheduleSave()
    }

    func workouts(_ key: String) -> [String] { data.workouts[key] ?? [] }

    func recordFocusGoal(_ g: FocusGoal) {
        data.focusGoals.append(g)
        if data.focusGoals.count > 500 { data.focusGoals.removeFirst(data.focusGoals.count - 500) }
        scheduleSave()
    }

    // MARK: Weekly reviews

    func review(weekStart: Date) -> WeeklyReview? { data.weeklyReviews[Day.key(weekStart)] }

    func setReview(_ r: WeeklyReview, weekStart: Date) {
        data.weeklyReviews[Day.key(weekStart)] = r
        saveNow()
    }

    // MARK: Day report

    func dayReport(_ key: String) -> [String] {
        var parts: [String] = []
        let u = usage(key)
        if let p = u[.productive], p >= 60 { parts.append("\(Fmt.duration(p)) productive") }
        let f = focusMinutes(key)
        if f > 0 { parts.append("\(Fmt.minutes(f)) focus") }
        if !data.habits.isEmpty { parts.append("\(habitsDone(key))/\(data.habits.count) habits") }
        if let m = meetingSeconds[key], m >= 60 { parts.append("\(Fmt.duration(m)) meetings") }
        let t = tasksDone(key)
        if t > 0 { parts.append("\(t) task\(t == 1 ? "" : "s")") }
        return parts
    }
}
