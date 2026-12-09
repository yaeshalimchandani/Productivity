import Charts
import ServiceManagement
import SwiftUI

enum Tab: String, CaseIterable, Identifiable {
    case home = "Home", habits = "Habits", journal = "Journal", screen = "Screen", focus = "Focus"
    case insights = "Insights", settings = "Settings"
    var id: String { rawValue }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct TotalHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @AppStorage("tab") private var tab: Tab = .home
    @AppStorage("compact") private var compact = false
    @AppStorage("accent") private var accent: AccentChoice = .system
    @State private var contentHeight: CGFloat = 200
    /// Called with the height the widget needs, so the window can fit the open tab.
    var onHeightChange: (CGFloat) -> Void = { _ in }

    /// Tallest the tab area gets before it scrolls: fits the screen with room to spare.
    private var maxContentHeight: CGFloat {
        min(680, (NSScreen.main?.visibleFrame.height ?? 800) - 220)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HeaderView()
            ModeBar()
            if compact {
                CompactView()
            } else {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { t in
                    if t == .settings {
                        Image(systemName: "gearshape").tag(t).help("Settings")
                    } else if t == .insights {
                        Image(systemName: "chart.line.uptrend.xyaxis").tag(t).help("Insights")
                    } else {
                        Text(t.rawValue).tag(t)
                    }
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ScrollView(showsIndicators: false) {
                Self.content(tab)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: ContentHeightKey.self, value: g.size.height)
                    })
            }
            .frame(height: min(contentHeight, maxContentHeight))
            .scrollDisabled(contentHeight <= maxContentHeight)
            }
        }
        .tint(accent.color ?? .accentColor)
        .accentColor(accent.color)
        .padding(16)
        .frame(width: 392)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { g in
            Color.clear.preference(key: TotalHeightKey.self, value: g.size.height)
        })
        .frame(maxHeight: .infinity, alignment: .top)
        .onPreferenceChange(ContentHeightKey.self) { h in
            if h > 0 { contentHeight = h }
        }
        .onPreferenceChange(TotalHeightKey.self) { h in
            if h > 0 { onHeightChange(h) }
        }
    }

    @ViewBuilder static func content(_ tab: Tab) -> some View {
        switch tab {
        case .home: HomeTab()
        case .habits: HabitsTab()
        case .journal: JournalTab()
        case .screen: ScreenTab()
        case .focus: FocusTab()
        case .insights: InsightsTab()
        case .settings: SettingsTab()
        }
    }
}

// MARK: - Header

struct HeaderView: View {
    @EnvironmentObject var store: Store
    @AppStorage("compact") private var compact = false

    var body: some View {
        let days = store.weekDays
        let today = store.todayTasks
        let done = today.filter { $0.completed != nil }.count

        HStack(spacing: 12) {
            TaskPie(done: done, total: today.count)
                .frame(width: 56, height: 56)
                .help("Today's tasks: finished today, plus open tasks due today or overdue")
            VStack(alignment: .leading, spacing: 2) {
                Text(store.weekOffset == 0 ? "THIS WEEK" : "WEEK")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text(Day.rangeLabel(days)).font(.headline)
                Text(today.isEmpty ? "No tasks due today" : "\(done) of \(today.count) tasks done today")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 6) {
                    StreakBadge(symbol: "book.closed", days: store.journalStreak, today: store.journalWrittenToday,
                                help: "Journal streak: days in a row with a sentence written")
                    StreakBadge(symbol: "flame", days: store.habitStreak,
                                today: store.habitsDone(Day.key(Date())) > 0,
                                help: "Habit streak: days in a row with at least one habit checked off")
                }
                HStack(spacing: 0) {
                    Button { store.weekOffset -= 1 } label: { Image(systemName: "chevron.left") }
                    if store.weekOffset != 0 {
                        Button("Now") { store.weekOffset = 0 }.font(.caption)
                    }
                    Button { store.weekOffset += 1 } label: { Image(systemName: "chevron.right") }
                        .disabled(store.weekOffset >= 0)
                    Button { compact.toggle() } label: {
                        Image(systemName: compact ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                    }
                    .help(compact ? "Show everything" : "Compact widget")
                }
                .buttonStyle(.borderless)
            }
        }
    }
}

/// Pie of today's tasks: done vs. still open.
struct TaskPie: View {
    let done: Int
    let total: Int

    var body: some View {
        let slices: [(String, Double, Color)] = total == 0
            ? [("None", 1, Color.primary.opacity(0.1))]
            : [("Done", Double(done), Color.accentColor), ("Open", Double(total - done), Color.primary.opacity(0.12))]
        ZStack {
            Chart(slices, id: \.0) { s in
                SectorMark(angle: .value("Tasks", s.1), innerRadius: .ratio(0.62), angularInset: 1.5)
                    .foregroundStyle(s.2)
                    .cornerRadius(2)
            }
            .chartLegend(.hidden)
            Text(total == 0 ? "–" : "\(done)/\(total)")
                .font(.system(.callout, design: .rounded).weight(.bold))
                .monospacedDigit()
        }
    }
}

struct ScoreRing: View {
    var value: Double
    var color: Color = .green
    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.1), lineWidth: 7)
            Circle()
                .trim(from: 0, to: value)
                .stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(Int((value * 100).rounded()))%")
                .font(.system(.callout, design: .rounded).weight(.bold))
        }
    }
}

struct StatTile: View {
    var title: String
    var value: String
    var symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.system(.title3, design: .rounded).weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.06)))
    }
}

struct SectionTitle: View {
    var text: String
    var body: some View {
        Text(text.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
    }
}

// MARK: - Home: habit line chart + tasks

struct HomeTab: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var modes: ModeManager
    @AppStorage("homeChart") private var chart: HomeChart = .habits

    enum HomeChart: String, CaseIterable, Identifiable {
        case habits = "Habits", focus = "Focus"
        var id: String { rawValue }
    }

    private struct Point: Identifiable {
        let id = UUID()
        let day: String
        let value: Double
    }

    var body: some View {
        let days = store.weekDays
        let labels = days.map { Day.weekdayFmt.string(from: $0) }
        let past = days.filter { !Day.isFuture($0) }
        let points: [Point] = past.map { d in
            let key = Day.key(d)
            let v = chart == .habits ? (store.habitRate(key) ?? 0) * 100 : Double(store.focusMinutes(key)) / 60
            return Point(day: Day.weekdayFmt.string(from: d), value: v)
        }
        let color: Color = chart == .habits ? .green : .accentColor
        let maxFocus = max(1, (points.map(\.value).max() ?? 0).rounded(.up))

        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SectionTitle(text: chart == .habits ? "Habits done per day" : "Focus hours per day")
                    Spacer()
                    Picker("", selection: $chart) {
                        ForEach(HomeChart.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .controlSize(.small)
                }
                Chart(points) { p in
                    AreaMark(x: .value("Day", p.day), y: .value("Value", p.value))
                        .foregroundStyle(color.opacity(0.12).gradient)
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Day", p.day), y: .value("Value", p.value))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Day", p.day), y: .value("Value", p.value))
                        .foregroundStyle(color)
                        .symbolSize(30)
                }
                .chartXScale(domain: labels)
                .chartYScale(domain: 0...(chart == .habits ? 100 : maxFocus))
                .chartYAxis {
                    if chart == .habits {
                        AxisMarks(position: .leading, values: [0, 50, 100]) { v in
                            AxisGridLine()
                            AxisValueLabel { if let n = v.as(Int.self) { Text("\(n)%") } }
                        }
                    } else {
                        AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                            AxisGridLine()
                            AxisValueLabel { if let h = v.as(Double.self) { Text(h == h.rounded() ? "\(Int(h))h" : String(format: "%.1fh", h)) } }
                        }
                    }
                }
                .frame(height: 150)
            }

            NextTaskButton()

            VStack(alignment: .leading, spacing: 8) {
                let split = Store.modeFirst(store.visibleTasks, modes.active)
                SectionTitle(text: split.other.isEmpty ? "Tasks" : "Tasks · \(modes.active?.title ?? "")")
                AddTaskRow()
                if store.visibleTasks.isEmpty {
                    Text("No open tasks.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(split.match) { task in
                    TaskRow(task: task)
                }
                if !split.other.isEmpty {
                    SectionTitle(text: "Other tasks").padding(.top, 4)
                    ForEach(split.other) { task in
                        TaskRow(task: task).opacity(0.75)
                    }
                }
            }
        }
    }
}

/// Days in a row with input, as a small pill. A streak stays alive until the end of today;
/// the pill is dimmed while today's input is still missing.
struct StreakBadge: View {
    let symbol: String
    let days: Int
    let today: Bool
    let help: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: today ? symbol + ".fill" : symbol)
            Text("\(days)").monospacedDigit()
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(days > 0 ? (today ? Color.orange : Color.orange.opacity(0.6)) : Color.secondary)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(.primary.opacity(0.08)))
        .help(help + (today ? "" : ". Not done yet today."))
    }
}

/// Average share of habits done per day this week (the ring that used to be in the header).
struct WeekHabitsCard: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let rate = store.habitRate(days: store.weekDays) ?? 0
        VStack(spacing: 6) {
            ScoreRing(value: rate)
                .frame(width: 64, height: 64)
            Text(store.weekOffset == 0 ? "This week" : "That week").font(.subheadline.weight(.semibold))
            Text("Avg. habits per day").font(.caption2).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.06)))
        .help("Average share of your habits done each day this week")
    }
}

/// Habit check-offs done vs. missed over the last 30 days (or since you started).
struct ConsistencyCard: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let c = store.habitConsistency(days: 30)
        let pct = c.possible > 0 ? Double(c.done) / Double(c.possible) : 0
        let slices = [("Done", Double(c.done), Color.green), ("Missed", Double(max(0, c.possible - c.done)), Color.primary.opacity(0.12))]

        VStack(spacing: 6) {
            ZStack {
                Chart(slices, id: \.0) { s in
                    SectorMark(angle: .value("Count", c.possible > 0 ? s.1 : (s.0 == "Missed" ? 1 : 0)),
                               innerRadius: .ratio(0.68), angularInset: 1.5)
                        .foregroundStyle(s.2)
                        .cornerRadius(3)
                }
                .chartLegend(.hidden)
                Text("\(Int((pct * 100).rounded()))%")
                    .font(.system(.callout, design: .rounded).weight(.bold))
            }
            .frame(width: 64, height: 64)
            Text("Consistency").font(.subheadline.weight(.semibold))
            Text("\(c.done) of \(c.possible) check-offs · \(c.days == 1 ? "today" : "\(c.days) days")")
                .font(.caption2).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.06)))
        .help("Share of habit check-offs done out of all possible, per habit per day, over the last 30 days")
    }
}

// MARK: - Habits: today's checklist, today's journal line, month view (read-only)

struct HabitsTab: View {
    @EnvironmentObject var store: Store
    @State private var newHabit = ""

    var body: some View {
        let today = Day.key(Date())
        let month = store.monthDays
        let monthRate = store.habitRate(days: month)

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Today · \(store.habitsDone(today))/\(store.data.habits.count)")
                ForEach(store.data.habits) { habit in
                    let done = store.isDone(habit.id, today)
                    HStack(spacing: 8) {
                        Button { store.toggleHabit(habit.id, today) } label: {
                            Image(systemName: done ? "checkmark.square.fill" : "square")
                                .foregroundStyle(done ? Color.green : Color.secondary)
                            Text(habit.name).foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .font(.callout)
                    .contextMenu {
                        Button("Delete “\(habit.name)”", role: .destructive) { store.deleteHabit(habit.id) }
                    }
                }
                TextField("Add a habit and press Return", text: $newHabit)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { store.addHabit(newHabit); newHabit = "" }
            }

            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Today in one sentence")
                TextField("How did today go?",
                          text: Binding(get: { store.journal(today) },
                                        set: { store.setJournal($0, for: today) }),
                          axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...3)
                    .font(.callout)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.06)))
            }

            HStack(spacing: 10) {
                WeekHabitsCard()
                ConsistencyCard()
            }
            .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack {
                Button { store.monthOffset -= 1 } label: { Image(systemName: "chevron.left") }
                Text(Day.monthFmt.string(from: month[0])).font(.headline)
                Button { store.monthOffset += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(store.monthOffset >= 0)
                Spacer()
                if let r = monthRate {
                    Text("\(Int((r * 100).rounded()))% this month").font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.borderless)

            Chart(month, id: \.self) { d in
                let pct = Day.isFuture(d) ? 0 : (store.habitRate(Day.key(d)) ?? 0) * 100
                BarMark(x: .value("Day", Day.cal.component(.day, from: d)), y: .value("Done %", pct),
                        width: .fixed(6))
                    .foregroundStyle(Color.green.opacity(0.35 + 0.65 * pct / 100))
                    .cornerRadius(2)
            }
            .chartXScale(domain: 0.5...(Double(month.count) + 0.5))
            .chartXAxis { AxisMarks(values: [1, 5, 10, 15, 20, 25]) }
            .chartYScale(domain: 0...100)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in
                AxisGridLine()
                AxisValueLabel { if let n = v.as(Int.self) { Text("\(n)%") } }
            } }
            .frame(height: 100)

            HabitGrid(month: month)

            WorkoutsCard(month: month)

            Text("You can only check off habits for today. Right-click a habit to delete it.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }
}

/// Read-only month grid: one row per habit, one square per day.
struct HabitGrid: View {
    @EnvironmentObject var store: Store
    let month: [Date]
    private let cell: CGFloat = 6
    private let gap: CGFloat = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(store.data.habits) { habit in
                let count = month.filter { store.isDone(habit.id, Day.key($0)) }.count
                HStack(spacing: 6) {
                    Text(habit.name).font(.caption2).lineLimit(1).frame(width: 54, alignment: .leading)
                        .help("\(habit.name): \(count) days this month")
                    HStack(spacing: gap) {
                        ForEach(month, id: \.self) { d in
                            let future = Day.isFuture(d)
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(store.isDone(habit.id, Day.key(d)) ? Color.green
                                      : .primary.opacity(future ? 0.03 : 0.1))
                                .overlay(RoundedRectangle(cornerRadius: 1.5)
                                    .stroke(Day.isToday(d) ? Color.primary.opacity(0.6) : .clear, lineWidth: 1))
                                .frame(width: cell, height: cell * 1.6)
                        }
                    }
                    Text("\(count)").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Journal: the week's sentences (read-only)

struct JournalTab: View {
    @EnvironmentObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WeeklyReviewCard()
            ForEach(store.weekDays, id: \.self) { d in
                DayCard(date: d)
            }
            Text("Write today's sentence on the Habits tab.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }
}

struct DayCard: View {
    @EnvironmentObject var store: Store
    let date: Date

    var body: some View {
        let key = Day.key(date)
        let future = Day.isFuture(date)
        let today = Day.isToday(date)
        let entry = store.journal(key)
        let report = store.dayReport(key)

        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(Day.weekdayFmt.string(from: date)) \(Day.dayNumFmt.string(from: date))")
                    .font(.subheadline.weight(.semibold))
                if today { Text("Today").font(.caption2.weight(.semibold)).foregroundStyle(Color.accentColor) }
                Spacer()
                if let r = store.habitRate(key), !future {
                    Image(systemName: r >= 1 ? "flame.fill" : "flame")
                        .font(.caption).foregroundStyle(r >= 1 ? Color.orange : Color.secondary)
                }
            }
            if !future {
                Text(entry.isEmpty ? "No entry" : entry)
                    .font(.callout)
                    .foregroundStyle(entry.isEmpty ? .tertiary : .primary)
                    .italic(entry.isEmpty)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if !future && !report.isEmpty {
                Text(report.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(today ? 0.09 : 0.05)))
        .opacity(future ? 0.45 : 1)
    }
}

// MARK: - Screen time

struct ScreenTab: View {
    @EnvironmentObject var store: Store

    private struct Point: Identifiable {
        let id = UUID()
        let day: String
        let category: String
        let hours: Double
    }

    var body: some View {
        let days = store.weekDays
        let keys = days.map(Day.key)
        let labels = days.map { Day.weekdayFmt.string(from: $0) }
        let points = zip(keys, labels).flatMap { key, label in
            let u = store.usage(key)
            return AppCategory.allCases.map { Point(day: label, category: $0.label, hours: (u[$0] ?? 0) / 3600) }
        }
        let u = store.usage(keys)
        let total = u.values.reduce(0, +)
        let productive = u[.productive] ?? 0
        let focus = keys.map(store.focusMinutes).reduce(0, +)
        let meetings = keys.compactMap { store.meetingSeconds[$0] }.reduce(0, +)

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ScoreRing(value: total > 0 ? productive / total : 0)
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Fmt.duration(productive)) productive").font(.headline)
                    Text("of \(Fmt.duration(total)) active screen time").font(.caption).foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Screen time per day")
                Chart(points) { p in
                    BarMark(x: .value("Day", p.day), y: .value("Hours", p.hours))
                        .foregroundStyle(by: .value("Type", p.category))
                        .cornerRadius(3)
                }
                .chartXScale(domain: labels)
                .chartForegroundStyleScale(domain: AppCategory.allCases.map(\.label),
                                           range: AppCategory.allCases.map(\.color))
                .chartYAxis { AxisMarks(position: .leading) { v in
                    AxisGridLine()
                    AxisValueLabel { if let h = v.as(Double.self) { Text("\(Int(h))h") } }
                } }
                .chartLegend(position: .bottom, spacing: 6)
                .frame(height: 150)
            }

            HStack(spacing: 8) {
                StatTile(title: "Focus", value: Fmt.minutes(focus), symbol: "timer")
                StatTile(title: "Meetings", value: Fmt.duration(meetings), symbol: "calendar")
            }

            if !store.calendarNote.isEmpty {
                Text(store.calendarNote).font(.caption2).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Top apps · click a label to re-categorise")
                let top = store.topApps(keys, limit: 7)
                if top.isEmpty {
                    Text("Nothing tracked yet. Use your Mac and this fills in.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(top, id: \.app) { item in
                    let cat = store.category(item.app)
                    HStack(spacing: 8) {
                        Circle().fill(cat.color).frame(width: 7, height: 7)
                        Text(item.app).lineLimit(1)
                        Spacer()
                        Text(Fmt.duration(item.seconds)).monospacedDigit().foregroundStyle(.secondary)
                        Menu(cat.label) {
                            ForEach(AppCategory.allCases) { c in
                                Button(c.label) { store.setCategory(c, for: item.app) }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .font(.caption)
                        .fixedSize()
                    }
                    .font(.callout)
                }
            }
        }
    }
}

// MARK: - Focus timer

struct FocusTab: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var timer: FocusTimer
    @State private var dropTargeted = false

    var body: some View {
        let days = store.weekDays
        let today = Day.key(Date())
        let focused = timer.focusTaskIDs.compactMap(store.task)
        let available = store.openTasks.filter { !timer.focusTaskIDs.contains($0.id) }

        VStack(alignment: .leading, spacing: 14) {
            FocusGoalCheckCard()
            // The timer is a drop zone: drag tasks onto it to focus on them.
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 16) {
                    let ringColor: Color = timer.phase == .rest ? .green : .accentColor
                    ZStack {
                        Circle().stroke(.primary.opacity(0.1), lineWidth: 8)
                        Circle().trim(from: 0, to: timer.progress)
                            .stroke(ringColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 1) {
                            if timer.state != .idle {
                                Text(timer.phase == .rest ? "Break" : "Focus \(timer.blocksDone + 1)")
                                    .font(.caption2.weight(.semibold)).foregroundStyle(ringColor)
                            }
                            Text(timer.state == .idle ? (timer.betweenBlocks ? "Break over" : "Ready") : clock(timer.remaining))
                                .font(.system(timer.betweenBlocks ? .callout : .title3, design: .rounded).weight(.semibold))
                                .monospacedDigit()
                            if timer.state == .paused {
                                Text("Paused").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(width: 88, height: 88)

                    VStack(alignment: .leading, spacing: 8) {
                        switch timer.state {
                        case .idle:
                            HStack {
                                Button(timer.betweenBlocks ? "Start focus \(timer.blocksDone + 1)" : "Start") { timer.start() }
                                if timer.betweenBlocks {
                                    Button("End") { timer.stop() }
                                }
                            }
                            MinutesField(label: "Focus", value: $timer.focusLength, range: 1...240)
                            MinutesField(label: "Break", value: $timer.breakLength, range: 1...120)
                        case .running, .paused:
                            HStack(spacing: 6) {
                                if timer.state == .running {
                                    Button("Pause") { timer.pause() }
                                } else {
                                    Button("Resume") { timer.resume() }
                                }
                                Button("Stop") { timer.stop() }
                            }
                            Button(timer.phase == .focus ? "Finish focus" : "Finish break") { timer.skip() }
                                .help(timer.phase == .focus ? "End this focus block now and start your break"
                                                            : "End the break now and start the next focus block")
                        }
                        Text("Today: \(Fmt.minutes(store.focusMinutes(today))) · \(store.focusSessions(today)) block\(store.focusSessions(today) == 1 ? "" : "s")")
                            .font(.caption).foregroundStyle(.secondary)
                        if timer.state == .running {
                            Label("Check-ins paused during this session", systemImage: "bell.slash")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .controlSize(.small)
                }

                if timer.state == .idle && !timer.betweenBlocks {
                    TextField("Goal for this session (optional)", text: $timer.goal)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                } else if !timer.goal.isEmpty {
                    Label(timer.goal, systemImage: "target").font(.caption).foregroundStyle(.secondary)
                }

                if focused.isEmpty {
                    Text("Drag tasks here to focus on them")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(.tertiary))
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            SectionTitle(text: "Focusing on")
                            Spacer()
                            Button("Clear") { timer.clearFocusTasks() }
                                .buttonStyle(.borderless).font(.caption)
                        }
                        ForEach(focused) { task in
                            HStack {
                                TaskRow(task: task, showDelete: false)
                                Button { timer.removeFocusTask(task.id) } label: {
                                    Image(systemName: "minus.circle").foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                                .help("Take off the timer")
                            }
                        }
                    }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12)
                .fill(dropTargeted ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke(dropTargeted ? Color.accentColor : .clear, lineWidth: 2))
            .dropDestination(for: String.self) { items, _ in
                let ids = items.compactMap(UUID.init(uuidString:))
                ids.forEach(timer.addFocusTask)
                return !ids.isEmpty
            } isTargeted: { dropTargeted = $0 }

            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Open tasks · drag onto the timer")
                if available.isEmpty {
                    Text(store.openTasks.isEmpty ? "No open tasks. Add some on the Home tab." : "Every open task is on the timer.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(available) { task in
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal").font(.caption).foregroundStyle(.tertiary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(task.title).font(.callout)
                            if task.due != nil { DueText(due: task.due) }
                        }
                        Spacer()
                        Button { timer.addFocusTask(task.id) } label: {
                            Image(systemName: "plus.circle").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Add to the timer")
                    }
                    .padding(.vertical, 4).padding(.horizontal, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.05)))
                    .contentShape(Rectangle())
                    .draggable(task.id.uuidString) {
                        Text(task.title).padding(6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(.regularMaterial))
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Focus minutes this week")
                Chart(days, id: \.self) { d in
                    BarMark(x: .value("Day", Day.weekdayFmt.string(from: d)),
                            y: .value("Minutes", store.focusMinutes(Day.key(d))))
                        .foregroundStyle(Color.accentColor.gradient)
                        .cornerRadius(3)
                }
                .chartXScale(domain: days.map { Day.weekdayFmt.string(from: $0) })
                .frame(height: 90)
            }
        }
    }

    private func clock(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// "Focus [25] min" with a typable number and a stepper.
struct MinutesField: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
            TextField("", value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }),
                      format: .number)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 44)
            Stepper("", value: $value, in: range).labelsHidden()
            Text("min").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Settings

struct SettingsTab: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var checkIns: CheckInManager
    @EnvironmentObject var modes: ModeManager
    @State private var connection: String?
    @State private var testing = false
    @State private var credential = CheckInAI.credentialDescription()
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(text: "Check-ins")
                if let m = modes.active, modes.checkInsPaused {
                    Text("Check-ins paused: \(m.title) mode").font(.callout)
                } else if let next = store.data.nextCheckIn {
                    Text("Next check-in at \(CheckInManager.time(next))").font(.callout)
                }
                HStack {
                    Button("Test check-in") { checkIns.show(test: true) }
                    Button("Check in now") { checkIns.show() }
                    Button("Test 2-min reset") { checkIns.showResetTest() }
                }
                Text("A test runs the full panel and AI follow-up but doesn't change your schedule, and has a Skip button. Task updates you make in it are kept. Rating a check-in \"Not productive\" or lower starts a 2-minute reset with the screen blurred.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ModeSettings()

            MoreSettings()

            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(text: "Claude")
                Label(credential, systemImage: CheckInAI.hasCredential ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(CheckInAI.hasCredential ? Color.primary : Color.orange)
                HStack {
                    Button("Set API key…") {
                        APIKeyPrompt.run()
                        credential = CheckInAI.credentialDescription()
                        connection = nil
                    }
                    Button(testing ? "Testing…" : "Test connection") {
                        testing = true
                        connection = nil
                        Task {
                            connection = await CheckInAI().testConnection()
                            testing = false
                        }
                    }
                    .disabled(testing)
                }
                if let connection {
                    Text(connection).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(text: "App")
                Toggle("Open at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, on in
                        if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                        openAtLogin = SMAppService.mainApp.status == .enabled
                    }
                Button("Show data folder") {
                    store.saveNow()
                    NSWorkspace.shared.activateFileViewerSelecting([store.folder.appendingPathComponent("data.json")])
                }
            }
        }
    }
}
