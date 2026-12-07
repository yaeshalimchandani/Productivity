import Charts
import SwiftUI

enum Tab: String, CaseIterable, Identifiable {
    case home = "Home", habits = "Habits", journal = "Journal", screen = "Screen", focus = "Focus"
    var id: String { rawValue }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @AppStorage("tab") private var tab: Tab = .home

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HeaderView()
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ScrollView(showsIndicators: false) {
                Self.content(tab)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .padding(16)
        .frame(width: 380, height: 600, alignment: .top)
    }

    @ViewBuilder static func content(_ tab: Tab) -> some View {
        switch tab {
        case .home: HomeTab()
        case .habits: HabitsTab()
        case .journal: JournalTab()
        case .screen: ScreenTab()
        case .focus: FocusTab()
        }
    }
}

// MARK: - Header

struct HeaderView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let days = store.weekDays
        let rate = store.habitRate(days: days) ?? 0
        let tasks = days.map { store.tasksDone(Day.key($0)) }.reduce(0, +)

        HStack(spacing: 12) {
            ScoreRing(value: rate)
                .frame(width: 56, height: 56)
                .help("Average share of your habits done each day this week")
            VStack(alignment: .leading, spacing: 2) {
                Text(store.weekOffset == 0 ? "THIS WEEK" : "WEEK")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text(Day.rangeLabel(days)).font(.headline)
                Text("\(Int((rate * 100).rounded()))% of habits done · \(tasks) task\(tasks == 1 ? "" : "s") finished")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 0) {
                Button { store.weekOffset -= 1 } label: { Image(systemName: "chevron.left") }
                if store.weekOffset != 0 {
                    Button("Now") { store.weekOffset = 0 }.font(.caption)
                }
                Button { store.weekOffset += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(store.weekOffset >= 0)
            }
            .buttonStyle(.borderless)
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
    @State private var newTask = ""

    private struct Point: Identifiable {
        let id = UUID()
        let day: String
        let pct: Double
    }

    var body: some View {
        let days = store.weekDays
        let labels = days.map { Day.weekdayFmt.string(from: $0) }
        let points = days.filter { !Day.isFuture($0) }.map {
            Point(day: Day.weekdayFmt.string(from: $0), pct: (store.habitRate(Day.key($0)) ?? 0) * 100)
        }

        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Habits done per day")
                Chart(points) { p in
                    AreaMark(x: .value("Day", p.day), y: .value("Done", p.pct))
                        .foregroundStyle(Color.green.opacity(0.12).gradient)
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Day", p.day), y: .value("Done", p.pct))
                        .foregroundStyle(Color.green)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Day", p.day), y: .value("Done", p.pct))
                        .foregroundStyle(Color.green)
                        .symbolSize(30)
                }
                .chartXScale(domain: labels)
                .chartYScale(domain: 0...100)
                .chartYAxis { AxisMarks(position: .leading, values: [0, 50, 100]) { v in
                    AxisGridLine()
                    AxisValueLabel { if let n = v.as(Int.self) { Text("\(n)%") } }
                } }
                .frame(height: 160)
            }

            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Tasks")
                TextField("Add a task and press Return", text: $newTask)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { store.addTask(newTask); newTask = "" }
                if store.visibleTasks.isEmpty {
                    Text("No open tasks.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(store.visibleTasks) { task in
                    HStack(spacing: 8) {
                        Button { store.toggleTask(task.id) } label: {
                            Image(systemName: task.completed == nil ? "circle" : "checkmark.circle.fill")
                                .foregroundStyle(task.completed == nil ? Color.secondary : Color.green)
                        }
                        .buttonStyle(.plain)
                        Text(task.title)
                            .strikethrough(task.completed != nil)
                            .foregroundStyle(task.completed == nil ? .primary : .secondary)
                        Spacer()
                        Button { store.deleteTask(task.id) } label: {
                            Image(systemName: "xmark").font(.caption2).foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    .font(.callout)
                }
            }
        }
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

    var body: some View {
        let days = store.weekDays
        let today = Day.key(Date())

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                ZStack {
                    Circle().stroke(.primary.opacity(0.1), lineWidth: 8)
                    Circle().trim(from: 0, to: timer.progress)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(timer.state == .idle ? "Ready" : clock(timer.remaining))
                        .font(.system(.title3, design: .rounded).weight(.semibold)).monospacedDigit()
                }
                .frame(width: 92, height: 92)

                VStack(alignment: .leading, spacing: 8) {
                    switch timer.state {
                    case .idle:
                        HStack {
                            Button("25 min") { timer.start(minutes: 25) }
                            Button("50 min") { timer.start(minutes: 50) }
                        }
                    case .running:
                        HStack {
                            Button("Pause") { timer.pause() }
                            Button("Stop") { timer.stop() }
                        }
                    case .paused:
                        HStack {
                            Button("Resume") { timer.resume() }
                            Button("Stop") { timer.stop() }
                        }
                    }
                    Text("Today: \(Fmt.minutes(store.focusMinutes(today))) · \(store.focusSessions(today)) sessions")
                        .font(.caption).foregroundStyle(.secondary)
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
                .frame(height: 110)
            }
        }
    }

    private func clock(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
