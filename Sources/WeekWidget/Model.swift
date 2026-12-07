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
