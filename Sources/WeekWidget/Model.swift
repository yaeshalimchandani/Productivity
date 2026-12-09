import Foundation
import SwiftUI

enum AppCategory: String, Codable, CaseIterable, Identifiable {
    case productive, neutral, distracting

    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var color: Color {
        switch self {
        case .productive: return .green
        case .neutral: return .gray.opacity(0.55)
        case .distracting: return .orange
        }
    }
}

struct TaskItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var created: String          // day key
    var completed: String? = nil // day key when checked off
    var createdAt: Date? = nil
    var completedAt: Date? = nil
    var due: Date? = nil          // expected finish time
    var reminded: Bool? = nil     // 1-hour reminder already sent
    var reschedules: Int? = nil   // times the deadline was moved at a check-in
    var mode: String? = nil       // Mode raw value this task belongs to (School, Work…)
    var parentID: UUID? = nil     // set on the steps of a bigger task
}

/// A focus session's one-sentence goal and whether you reached it.
struct FocusGoal: Codable, Hashable {
    var date: Date
    var goal: String
    var minutes: Int
    var result: String // "yes", "partly", "no"
}

/// Claude's (or the built-in) recap of one week, keyed by the week's Monday.
struct WeeklyReview: Codable, Hashable {
    var created: Date
    var text: String
    var suggestion: String
    var source: String // "ai" or "rule"
}

/// One answered check-in, kept so the AI can follow up on what you said last time.
struct CheckInRecord: Codable, Hashable {
    var date: Date
    var note: String
    var changes: Int
    var nextMinutes: Int
    var message: String
    var source: String // "ai" or "rule"
    /// How productive you said the window was, 1 (not very) to 5 (very).
    var rating: Int? = nil
    var mode: String? = nil
}

struct Habit: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
}

/// Everything the widget stores, persisted as one JSON file.
struct AppData: Codable {
    var appUsage: [String: [String: Double]] = [:]   // day -> app name -> seconds
    var appCategories: [String: AppCategory] = [:]   // user overrides
    var focusMinutes: [String: Int] = [:]            // day -> minutes
    var focusSessions: [String: Int] = [:]           // day -> completed sessions
    var tasks: [TaskItem] = []
    var habits: [Habit] = []
    var habitChecks: [String: [UUID]] = [:]          // day -> habit ids done
    var journal: [String: String] = [:]              // day -> one sentence
    var nextCheckIn: Date? = nil
    var lastCheckIn: Date? = nil
    var windowUsage: [String: Double] = [:]          // app -> seconds since last check-in
    var checkIns: [CheckInRecord] = []
    var workouts: [String: [String]] = [:]           // day -> workout types
    var focusGoals: [FocusGoal] = []
    var weeklyReviews: [String: WeeklyReview] = [:]  // Monday's day key -> review
}

extension AppData {
    // Tolerant decoding so older/partial files still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        appUsage = try c.decodeIfPresent([String: [String: Double]].self, forKey: .appUsage) ?? [:]
        appCategories = try c.decodeIfPresent([String: AppCategory].self, forKey: .appCategories) ?? [:]
        focusMinutes = try c.decodeIfPresent([String: Int].self, forKey: .focusMinutes) ?? [:]
        focusSessions = try c.decodeIfPresent([String: Int].self, forKey: .focusSessions) ?? [:]
        tasks = try c.decodeIfPresent([TaskItem].self, forKey: .tasks) ?? []
        habits = try c.decodeIfPresent([Habit].self, forKey: .habits) ?? []
        habitChecks = try c.decodeIfPresent([String: [UUID]].self, forKey: .habitChecks) ?? [:]
        journal = try c.decodeIfPresent([String: String].self, forKey: .journal) ?? [:]
        nextCheckIn = try c.decodeIfPresent(Date.self, forKey: .nextCheckIn)
        lastCheckIn = try c.decodeIfPresent(Date.self, forKey: .lastCheckIn)
        windowUsage = try c.decodeIfPresent([String: Double].self, forKey: .windowUsage) ?? [:]
        checkIns = try c.decodeIfPresent([CheckInRecord].self, forKey: .checkIns) ?? []
        workouts = try c.decodeIfPresent([String: [String]].self, forKey: .workouts) ?? [:]
        focusGoals = try c.decodeIfPresent([FocusGoal].self, forKey: .focusGoals) ?? []
        weeklyReviews = try c.decodeIfPresent([String: WeeklyReview].self, forKey: .weeklyReviews) ?? [:]
    }
}

enum Day {
    static let cal: Calendar = {
        var c = Calendar.current
        c.firstWeekday = 2 // weeks start on Monday
        c.minimumDaysInFirstWeek = 4
        return c
    }()

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = cal
        f.dateFormat = format
        return f
    }
    private static let keyFmt: DateFormatter = {
        let f = formatter("yyyy-MM-dd")
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    static let weekdayFmt = formatter("EEE")
    static let dayNumFmt = formatter("d")
    static let monthFmt = formatter("MMMM yyyy")
    static let shortFmt = formatter("MMM d")

    static func key(_ d: Date) -> String { keyFmt.string(from: d) }

    static func week(offset: Int, from now: Date = Date()) -> [Date] {
        let start = cal.dateInterval(of: .weekOfYear, for: now)!.start
        let s = cal.date(byAdding: .weekOfYear, value: offset, to: start)!
        return (0..<7).map { cal.date(byAdding: .day, value: $0, to: s)! }
    }

    static func month(offset: Int, from now: Date = Date()) -> [Date] {
        let start = cal.dateInterval(of: .month, for: now)!.start
        let s = cal.date(byAdding: .month, value: offset, to: start)!
        let n = cal.range(of: .day, in: .month, for: s)!.count
        return (0..<n).map { cal.date(byAdding: .day, value: $0, to: s)! }
    }

    static func isFuture(_ d: Date) -> Bool { cal.startOfDay(for: d) > cal.startOfDay(for: Date()) }
    static func isToday(_ d: Date) -> Bool { cal.isDateInToday(d) }

    static func rangeLabel(_ days: [Date]) -> String {
        guard let a = days.first, let b = days.last else { return "" }
        return "\(shortFmt.string(from: a)) – \(shortFmt.string(from: b))"
    }
}

enum Fmt {
    static func duration(_ seconds: Double) -> String {
        let m = Int(seconds / 60)
        if m >= 60 { return m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m" }
        return "\(m)m"
    }
    static func minutes(_ m: Int) -> String { duration(Double(m * 60)) }

    /// "Today 3:00 PM", "Tomorrow 9:30 AM", "Thu Dec 10, 5:00 PM"
    static func due(_ d: Date) -> String {
        let time = d.formatted(date: .omitted, time: .shortened)
        if Day.cal.isDateInToday(d) { return "Today \(time)" }
        if Day.cal.isDateInTomorrow(d) { return "Tomorrow \(time)" }
        if Day.cal.isDateInYesterday(d) { return "Yesterday \(time)" }
        return "\(d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())), \(time)"
    }

    /// A sensible starting deadline: two hours out, rounded up to the next quarter hour.
    static func defaultDue(from now: Date = Date()) -> Date {
        let t = now.addingTimeInterval(2 * 3600)
        let q: TimeInterval = 15 * 60
        return Date(timeIntervalSinceReferenceDate: (t.timeIntervalSinceReferenceDate / q).rounded(.up) * q)
    }
}

/// Starting guesses for app categories. Anything can be re-categorised from the widget.
enum DefaultCategories {
    static let productive = [
        "code", "visual studio", "cursor", "xcode", "terminal", "iterm", "warp", "ghostty",
        "notion", "obsidian", "pages", "numbers", "keynote", "microsoft word", "microsoft excel", "microsoft powerpoint",
        "figma", "linear", "notes", "reminders", "calendar", "claude", "chatgpt", "preview",
        "pycharm", "intellij", "webstorm", "android studio", "sublime", "zed", "nova", "anki",
        "goodnotes", "zotero", "postman", "docker", "tableplus", "github desktop", "things", "todoist",
    ]
    static let distracting = [
        "discord", "steam", "music", "spotify", "tv", "netflix", "whatsapp", "instagram",
        "tiktok", "youtube", "twitter", "reddit", "photo booth", "chess", "games", "facetime",
        "telegram", "messenger",
    ]

    static func guess(_ app: String) -> AppCategory {
        let a = app.lowercased()
        if productive.contains(where: { a == $0 || a.hasPrefix($0 + " ") || a.contains($0) && $0.count > 4 }) {
            return .productive
        }
        if distracting.contains(where: { a == $0 || a.hasPrefix($0 + " ") || a.contains($0) && $0.count > 4 }) {
            return .distracting
        }
        return .neutral
    }
}
