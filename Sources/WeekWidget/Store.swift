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

    func addTask(_ title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        data.tasks.append(TaskItem(title: t, created: Day.key(Date())))
        scheduleSave()
    }

    func toggleTask(_ id: UUID) {
        guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        data.tasks[i].completed = data.tasks[i].completed == nil ? Day.key(Date()) : nil
        scheduleSave()
    }

    func deleteTask(_ id: UUID) {
        data.tasks.removeAll { $0.id == id }
        scheduleSave()
    }

    /// Open tasks, plus anything finished today so you can see it get ticked off.
    var visibleTasks: [TaskItem] {
        let today = Day.key(Date())
        return data.tasks.filter { $0.completed == nil || $0.completed == today }
            .sorted { ($0.completed != nil ? 1 : 0, $0.created) < ($1.completed != nil ? 1 : 0, $1.created) }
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

    // MARK: Journal

    func journal(_ key: String) -> String { data.journal[key] ?? "" }

    func setJournal(_ text: String, for key: String) {
        guard key == Day.key(Date()) else { return } // only today is editable
        let t = text.replacingOccurrences(of: "\n", with: " ")
        data.journal[key] = t.isEmpty ? nil : String(t.prefix(200))
        scheduleSave()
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
