import Charts
import SwiftUI

// MARK: - Theme

enum AccentChoice: String, CaseIterable, Identifiable {
    case system, blue, purple, pink, red, orange, green, teal
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var color: Color? {
        switch self {
        case .system: nil
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .red: .red
        case .orange: .orange
        case .green: .green
        case .teal: .teal
        }
    }
}

enum AppearanceChoice: String, CaseIterable, Identifiable {
    case system = "System", light = "Light", dark = "Dark"
    var id: String { rawValue }
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

// MARK: - Mode tag on tasks

/// A small menu for tagging a task with a mode. `selection` is a Mode raw value, or nil for none.
struct ModeTagMenu: View {
    @Binding var selection: String?

    var body: some View {
        let mode = selection.flatMap(Mode.init)
        Menu {
            ForEach(Mode.allCases) { m in
                Button { selection = m.rawValue } label: { Label(m.title, systemImage: m.symbol) }
            }
            Divider()
            Button("No mode") { selection = nil }
        } label: {
            Label(mode?.title ?? "Mode", systemImage: mode?.symbol ?? "tag")
                .font(.caption2)
                .foregroundStyle(mode?.color ?? .secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Which mode this task belongs to")
    }
}

// MARK: - Breaking a task into steps

struct StepsPlanner: View {
    @EnvironmentObject var store: Store
    let task: TaskItem
    var done: () -> Void

    private struct Draft: Identifiable { let id = UUID(); var title = "" }
    @State private var drafts: [Draft] = [Draft(), Draft(), Draft()]
    @State private var thinking = false
    @State private var problem: String?

    private static let system = """
    You help a student or worker split one task into small, concrete steps they can each finish \
    in one sitting. Return 3 to 6 steps in order. Each step is a short imperative phrase of at most \
    eight words, e.g. "Outline the main argument". No numbering, no emoji.
    """
    private static let schema: [String: Any] = [
        "type": "object",
        "properties": ["steps": ["type": "array", "items": ["type": "string"]]],
        "required": ["steps"],
        "additionalProperties": false,
    ]

    private var titles: [String] {
        drafts.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private var end: Date { max(task.due ?? Fmt.defaultDue(), Date().addingTimeInterval(30 * 60)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Break “\(task.title)” into steps").font(.headline).lineLimit(2)
            ForEach($drafts) { $d in
                HStack(spacing: 6) {
                    Image(systemName: "circle").font(.caption2).foregroundStyle(.tertiary)
                    TextField("Step", text: $d.title).textFieldStyle(.roundedBorder)
                }
            }
            HStack {
                Button { drafts.append(Draft()) } label: { Label("Add step", systemImage: "plus") }
                    .buttonStyle(.borderless).font(.caption)
                Spacer()
                Button(thinking ? "Thinking…" : "Suggest steps", action: suggest)
                    .disabled(thinking)
                    .help("Ask Claude to suggest steps")
            }
            if let problem { Text(problem).font(.caption2).foregroundStyle(.orange) }
            Text("Deadlines are spread evenly from now until \(Fmt.due(end)).")
                .font(.caption2).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: done)
                Button("Add \(titles.count) step\(titles.count == 1 ? "" : "s")", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(titles.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private func suggest() {
        thinking = true
        problem = nil
        let prompt = "Task: \(task.title)\nDue: \(task.due.map(Fmt.due) ?? "no deadline")"
            + (task.mode.flatMap(Mode.init).map { "\nMode: \($0.title)" } ?? "")
        Task {
            let r = await CheckInAI().structured(system: Self.system, user: prompt, schema: Self.schema)
            thinking = false
            if let steps = r.json?["steps"] as? [String], !steps.isEmpty {
                drafts = steps.prefix(8).map { Draft(title: $0) }
            } else {
                problem = r.problem ?? "No suggestions came back."
            }
        }
    }

    private func save() {
        let list = titles
        let start = Date()
        let span = end.timeIntervalSince(start)
        let q: TimeInterval = 5 * 60
        for (i, t) in list.enumerated() {
            let raw = start.addingTimeInterval(span * Double(i + 1) / Double(list.count))
            let due = i == list.count - 1 ? end
                : Date(timeIntervalSinceReferenceDate: (raw.timeIntervalSinceReferenceDate / q).rounded() * q)
            store.addTask(t, due: due, mode: task.mode.flatMap(Mode.init), parent: task.id)
        }
        done()
    }
}

// MARK: - What should I do now?

enum NextTask {
    struct Pick { var task: TaskItem; var reasons: [String] }

    /// Scores open tasks by deadline, mode, how long they've waited and how often they've slipped.
    @MainActor
    static func pick(store: Store, mode: Mode?) -> Pick? {
        let open = store.openTasks
        // A task with open steps is done through its steps: suggest those instead.
        let candidates = open.filter { t in !open.contains { $0.parentID == t.id } }
        let now = Date()
        func score(_ t: TaskItem) -> (Double, [String]) {
            var s = 0.0
            var why: [String] = []
            if let due = t.due {
                let h = due.timeIntervalSince(now) / 3600
                if h <= 0 { s += 100; why.append("it's past due") }
                else if h <= 3 { s += 70; why.append("it's due \(Fmt.due(due))") }
                else if h <= 24 { s += 45; why.append("it's due \(Fmt.due(due))") }
                else { s += max(0, 30 - h / 4) }
            }
            if let mode, let tm = t.mode {
                if tm == mode.rawValue { s += 20; why.append("it fits \(mode.title) mode") } else { s -= 15 }
            }
            let ageDays = now.timeIntervalSince(t.createdAt ?? now) / 86400
            s += min(15, ageDays * 2)
            if ageDays >= 3 { why.append("it's been waiting \(Int(ageDays)) days") }
            if let r = t.reschedules, r > 0 { s += Double(r * 5); why.append("its deadline has moved \(r)×") }
            if t.parentID != nil { s += 5 }
            return (s, why)
        }
        guard let best = candidates.map({ ($0, score($0)) }).max(by: { $0.1.0 < $1.1.0 }) else { return nil }
        return Pick(task: best.0, reasons: best.1.1)
    }
}

struct NextTaskButton: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var modes: ModeManager
    @EnvironmentObject var timer: FocusTimer
    @AppStorage("tab") private var tab: Tab = .home
    @State private var pick: NextTask.Pick?
    @State private var open = false

    var body: some View {
        Button {
            pick = NextTask.pick(store: store, mode: modes.active)
            open = true
        } label: {
            Label("What should I do now?", systemImage: "sparkles")
                .font(.callout.weight(.medium))
                .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                if let pick {
                    Text("Do this next").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(pick.task.title).font(.title3.weight(.semibold))
                    if let p = pick.task.parentID, let parent = store.task(p) {
                        Text("Step of “\(parent.title)”").font(.caption).foregroundStyle(.secondary)
                    }
                    if !pick.reasons.isEmpty {
                        Text("Because " + pick.reasons.joined(separator: ", ") + ".")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Spacer()
                        Button("Not now") { open = false }
                        Button("Start focus on it") {
                            timer.addFocusTask(pick.task.id)
                            if timer.state == .idle { timer.start() }
                            tab = .focus
                            open = false
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                } else {
                    Text("No open tasks. Add one first.").foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(width: 280)
        }
    }
}

// MARK: - Weekly review card (Journal tab)

struct WeeklyReviewCard: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var reviewer: WeeklyReviewer

    var body: some View {
        let days = store.weekDays
        let review = store.review(weekStart: days[0])
        let busy = reviewer.isGenerating(days)

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle(text: "Weekly review")
                Spacer()
                Button(busy ? "Writing…" : review == nil ? "Write review" : "Rewrite") {
                    reviewer.generate(days: days)
                }
                .buttonStyle(.borderless).font(.caption)
                .disabled(busy)
            }
            if let review {
                Text(review.text).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if !review.suggestion.isEmpty {
                    Label(review.suggestion, systemImage: "arrow.forward.circle.fill")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(review.source == "ai" ? "Written by Claude" : "Built-in summary")
                    .font(.caption2).foregroundStyle(.tertiary)
            } else {
                Text(store.weekOffset == 0 ? "Writes itself on Sunday evening, or tap Write review any time."
                                           : "No review for this week yet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let p = reviewer.lastProblem, review?.source == "rule" {
                Text(p + ", so this is the built-in summary.").font(.caption2).foregroundStyle(.orange)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.08)))
    }
}

// MARK: - Workouts (Habits tab)

struct WorkoutsCard: View {
    @EnvironmentObject var store: Store
    let month: [Date]
    @State private var logging = false

    var body: some View {
        let today = Day.key(Date())
        let daysTrained = month.filter { !store.workouts(Day.key($0)).isEmpty }.count
        var counts: [String: Int] = [:]
        for d in month { for w in store.workouts(Day.key(d)) { counts[w, default: 0] += 1 } }

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionTitle(text: "Workouts · \(daysTrained) day\(daysTrained == 1 ? "" : "s")")
                Spacer()
                Button(store.workouts(today).isEmpty ? "Log today" : "Today: \(store.workouts(today).joined(separator: ", "))") {
                    logging = true
                }
                .buttonStyle(.borderless).font(.caption)
                .popover(isPresented: $logging) {
                    GymLogView { logging = false }.padding(14)
                }
            }
            HStack(spacing: 2) {
                ForEach(month, id: \.self) { d in
                    let w = store.workouts(Day.key(d))
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(w.isEmpty ? Color.primary.opacity(Day.isFuture(d) ? 0.03 : 0.1) : Color.orange)
                        .overlay(RoundedRectangle(cornerRadius: 1.5)
                            .stroke(Day.isToday(d) ? Color.primary.opacity(0.6) : .clear, lineWidth: 1))
                        .frame(width: 8, height: 12)
                        .help(w.isEmpty ? Day.shortFmt.string(from: d) : "\(Day.shortFmt.string(from: d)): \(w.joined(separator: ", "))")
                }
            }
            if !counts.isEmpty {
                Text(counts.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Focus goal

/// "Did you finish what you set out to?" after a session with a goal.
struct FocusGoalCheckCard: View {
    @EnvironmentObject var timer: FocusTimer

    var body: some View {
        if let g = timer.pendingGoalCheck {
            VStack(alignment: .leading, spacing: 8) {
                Text("Did you finish this?").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text("“\(g.goal)”").font(.callout.weight(.medium))
                Text("\(Fmt.minutes(g.minutes)) of focus").font(.caption2).foregroundStyle(.secondary)
                HStack {
                    Button("Yes") { timer.answerGoal("yes") }
                    Button("Partly") { timer.answerGoal("partly") }
                    Button("No") { timer.answerGoal("no") }
                }
                .controlSize(.small)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.1)))
        }
    }
}

// MARK: - Insights tab

struct InsightsTab: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var reviewer: WeeklyReviewer

    private struct HourPoint: Identifiable {
        var id: Int { hour }
        let hour: Int
        let avg: Double
        let count: Int
    }

    private static func hourLabel(_ h: Int) -> String {
        let d = Calendar.current.date(bySettingHour: h, minute: 0, second: 0, of: Date()) ?? Date()
        return d.formatted(.dateTime.hour())
    }

    var body: some View {
        let days = store.weekDays
        let s = reviewer.stats(days)
        let monthAgo = Date().addingTimeInterval(-30 * 86400)

        // Ratings by hour of day.
        let rated = store.data.checkIns.filter { $0.date >= monthAgo && $0.rating != nil }
        let byHour = Dictionary(grouping: rated) { Calendar.current.component(.hour, from: $0.date) }
        let points = byHour.map { h, recs in
            HourPoint(hour: h, avg: Double(recs.compactMap(\.rating).reduce(0, +)) / Double(recs.count), count: recs.count)
        }.sorted { $0.hour < $1.hour }
        let best = points.filter { $0.count >= 1 }.max { $0.avg < $1.avg }
        let worst = points.filter { $0.count >= 1 }.min { $0.avg < $1.avg }

        // Deadline slips.
        let withDue = store.data.tasks.filter { $0.due != nil && ($0.createdAt ?? .distantPast) >= monthAgo }
        let slipped = withDue.filter { ($0.reschedules ?? 0) > 0 }
        let slipPct = withDue.isEmpty ? 0 : Double(slipped.count) / Double(withDue.count)
        let modeSlips: [(String, Int, Int)] = Mode.allCases.compactMap { m in
            let all = withDue.filter { $0.mode == m.rawValue }
            return all.isEmpty ? nil : (m.title, all.filter { ($0.reschedules ?? 0) > 0 }.count, all.count)
        }
        let mostMoved = slipped.sorted { ($0.reschedules ?? 0) > ($1.reschedules ?? 0) }.prefix(3)

        // Focus goals.
        let goals = store.data.focusGoals.filter { $0.date >= monthAgo }
        let yes = goals.filter { $0.result == "yes" }.count
        let partly = goals.filter { $0.result == "partly" }.count

        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: store.weekOffset == 0 ? "This week" : "That week")
                HStack(spacing: 8) {
                    StatTile(title: "Done", value: "\(s.done)", symbol: "checkmark.circle")
                    StatTile(title: "Focus", value: Fmt.minutes(s.focus), symbol: "timer")
                    StatTile(title: "Slipped", value: "\(s.slipped)", symbol: "clock.arrow.circlepath")
                }
                if let m = s.bestMode {
                    Text("Most done in \(m) mode.").font(.caption).foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "How productive you feel, by hour")
                if points.isEmpty {
                    Text("Rate a few check-ins to see your best and worst hours.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Chart(points) { p in
                        BarMark(x: .value("Hour", Self.hourLabel(p.hour)), y: .value("Rating", p.avg))
                            .foregroundStyle(p.avg >= 3.5 ? Color.green : p.avg <= 2 ? Color.red : Color.orange)
                            .cornerRadius(3)
                    }
                    .chartXScale(domain: points.map { Self.hourLabel($0.hour) })
                    .chartYScale(domain: 0...5)
                    .chartYAxis { AxisMarks(position: .leading, values: [1, 3, 5]) }
                    .frame(height: 110)
                    if let best, let worst, best.hour != worst.hour {
                        Text("Best around \(Self.hourLabel(best.hour)) (\(String(format: "%.1f", best.avg))), lowest around \(Self.hourLabel(worst.hour)) (\(String(format: "%.1f", worst.avg))). Last 30 days.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Deadline slips · last 30 days")
                if withDue.isEmpty {
                    Text("No tasks with deadlines yet.").font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 12) {
                        ScoreRing(value: slipPct, color: slipPct > 0.4 ? .red : slipPct > 0.2 ? .orange : .green)
                            .frame(width: 54, height: 54)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(slipped.count) of \(withDue.count) tasks had their deadline moved")
                                .font(.callout)
                            ForEach(modeSlips, id: \.0) { m in
                                Text("\(m.0): \(m.1) of \(m.2)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    ForEach(Array(mostMoved)) { t in
                        Text("“\(t.title)” moved \(t.reschedules ?? 0)×").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Focus goals · last 30 days")
                if goals.isEmpty {
                    Text("Set a goal before a focus session to track it here.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Finished \(yes) of \(goals.count) · partly \(partly)").font(.callout)
                    ProgressView(value: Double(yes) + Double(partly) * 0.5, total: Double(goals.count))
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(text: "Export \(store.weekOffset == 0 ? "this week" : "that week")")
                HStack {
                    Button("Markdown…") {
                        WeekExport.save(markdown: WeekExport.markdown(store: store, reviewer: reviewer, days: days),
                                        name: "Week of \(Day.key(days[0]))")
                    }
                    Button("PDF…") {
                        WeekExport.savePDF(WeekReportView(days: days).environmentObject(store).environmentObject(reviewer),
                                           name: "Week of \(Day.key(days[0]))")
                    }
                }
            }
        }
    }
}

/// The printable week summary used for PDF export.
struct WeekReportView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var reviewer: WeeklyReviewer
    let days: [Date]

    var body: some View {
        let s = reviewer.stats(days)
        VStack(alignment: .leading, spacing: 14) {
            Text("Week of \(Day.rangeLabel(days))").font(.largeTitle.bold())
            HStack(spacing: 8) {
                StatTile(title: "Tasks done", value: "\(s.done)", symbol: "checkmark.circle")
                StatTile(title: "Focus", value: Fmt.minutes(s.focus), symbol: "timer")
                StatTile(title: "Habits", value: s.habitsPossible > 0 ? "\(Int(Double(s.habitsDone) / Double(s.habitsPossible) * 100))%" : "–", symbol: "flame")
                StatTile(title: "Workouts", value: "\(s.workouts)", symbol: "dumbbell")
            }
            if let r = store.review(weekStart: days[0]) {
                Text(r.text).font(.body)
                if !r.suggestion.isEmpty { Text("Next week: \(r.suggestion)").font(.body.weight(.semibold)) }
            }
            Divider()
            ForEach(days.filter { !Day.isFuture($0) }, id: \.self) { d in
                let k = Day.key(d)
                VStack(alignment: .leading, spacing: 3) {
                    Text(d.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())).font(.headline)
                    let j = store.journal(k)
                    if !j.isEmpty { Text(j).italic() }
                    let rep = store.dayReport(k)
                    if !rep.isEmpty { Text(rep.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
                    ForEach(store.data.tasks.filter { $0.completed == k }) { t in
                        Label(t.title, systemImage: "checkmark").font(.callout)
                    }
                }
            }
        }
    }
}

// MARK: - Compact mode

struct CompactView: View {
    @EnvironmentObject var store: Store
    @AppStorage("compact") private var compact = false

    var body: some View {
        let today = Store.grouped(store.todayTasks)
        VStack(alignment: .leading, spacing: 8) {
            AddTaskRow()
            if today.isEmpty {
                Text("Nothing due today.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(today.prefix(6)) { TaskRow(task: $0) }
            if today.count > 6 {
                Text("+\(today.count - 6) more").font(.caption).foregroundStyle(.secondary)
            }
            Button { compact = false } label: {
                Label("Show everything", systemImage: "rectangle.expand.vertical").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderless).font(.caption)
        }
    }
}

// MARK: - More settings

struct MoreSettings: View {
    @AppStorage("accent") private var accent: AccentChoice = .system
    @AppStorage("appearance") private var appearance: AppearanceChoice = .system
    @AppStorage("compact") private var compact = false
    @AppStorage("menuBarTimer") private var menuBarTimer = true
    @AppStorage("skipDuringEvents") private var skipDuringEvents = true

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(text: "Alerts")
                Toggle("Skip check-ins during Calendar events", isOn: $skipDuringEvents)
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(text: "Appearance")
                Picker("Look", selection: $appearance) {
                    ForEach(AppearanceChoice.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack(spacing: 6) {
                    Text("Accent").font(.callout)
                    ForEach(AccentChoice.allCases) { a in
                        Button { accent = a } label: {
                            Circle()
                                .fill(a.color ?? Color(nsColor: .controlAccentColor))
                                .overlay(a == .system ? Image(systemName: "gearshape.fill").font(.system(size: 8)).foregroundStyle(.white) : nil)
                                .frame(width: 18, height: 18)
                                .overlay(Circle().stroke(Color.primary, lineWidth: accent == a ? 2 : 0).padding(-3))
                        }
                        .buttonStyle(.plain)
                        .help(a.label)
                    }
                }
                Toggle("Compact widget (header and today's tasks)", isOn: $compact)
                Toggle("Show the timer and time left in the menu bar", isOn: $menuBarTimer)
                Text("Quick-add a task from anywhere: ⌥⌘T")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
