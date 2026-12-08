import AppKit
import SwiftUI
import UserNotifications

// MARK: - 1-hour-before reminders

/// Sends a reminder one hour before each task's expected finish time. Checked on a timer
/// (not pre-scheduled) so reminders for tasks you're focusing on can be held back.
@MainActor
final class Reminders {
    private unowned let store: Store
    private unowned let focus: FocusTimer
    private var timer: Timer?
    private var authorized = false

    init(store: Store, focus: FocusTimer) {
        self.store = store
        self.focus = focus
    }

    func start() {
        Task {
            authorized = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])) ?? false
        }
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func check() {
        let now = Date()
        for task in store.openTasks {
            guard let due = task.due, task.reminded != true,
                  now >= due.addingTimeInterval(-3600) else { continue }
            if due <= now {
                store.markReminded(task.id) // already overdue: the check-in handles it
                continue
            }
            if focus.state == .running && focus.focusTaskIDs.contains(task.id) { continue }
            let mins = max(1, Int(due.timeIntervalSince(now) / 60))
            post(title: "Due in \(Fmt.duration(Double(mins * 60))): \(task.title)",
                 body: "Expected finish: \(Fmt.due(due)).")
            store.markReminded(task.id)
        }
    }

    private func post(title: String, body: String) {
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

/// Fallback when notifications aren't allowed: a small banner in the top-right corner.
@MainActor
enum Toast {
    private static var window: NSWindow?

    static func show(title: String, body: String) {
        window?.orderOut(nil)
        let view = VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(body).font(.callout).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
        .onTapGesture { Toast.dismiss() }

        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let w = NSWindow(contentRect: NSRect(x: screen.maxX - size.width - 16, y: screen.maxY - size.height - 16,
                                             width: size.width, height: size.height),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = true
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.isReleasedWhenClosed = false
        w.contentView = host
        w.orderFrontRegardless()
        window = w
        NSSound(named: "Glass")?.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            MainActor.assumeIsolated { if window === w { dismiss() } }
        }
    }

    static func dismiss() {
        window?.orderOut(nil)
        window = nil
    }
}

// MARK: - Shared task views

/// Combines the day from one date with the hour and minute from another.
private func combine(day: Date, time: Date) -> Date {
    let cal = Day.cal
    var c = cal.dateComponents([.year, .month, .day], from: day)
    let t = cal.dateComponents([.hour, .minute], from: time)
    c.hour = t.hour
    c.minute = t.minute
    return cal.date(from: c) ?? day
}

/// A small clock button showing the deadline. Click it for a calendar and a typable time.
struct DeadlineButton: View {
    let date: Date?
    var onSave: (Date) -> Void
    @State private var open = false
    @State private var day = Date()
    @State private var time = Date()

    private var combined: Date { combine(day: day, time: time) }

    var body: some View {
        Button {
            let start = date ?? Fmt.defaultDue()
            day = start
            time = start
            open = true
        } label: {
            label
        }
        .buttonStyle(.plain)
        .help("Set the expected finish time")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Expected finish").font(.headline)
                DatePicker("", selection: $day, in: Day.cal.startOfDay(for: Date())..., displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.graphical)
                HStack(spacing: 8) {
                    Image(systemName: "clock").foregroundStyle(.secondary)
                    DatePicker("", selection: $time, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .datePickerStyle(.field)
                        .fixedSize()
                    Spacer()
                    Text(Fmt.due(combined)).font(.caption).foregroundStyle(.secondary)
                }
                if combined <= Date() {
                    Text("Pick a time in the future.").font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { open = false }
                    Button("Save") {
                        onSave(combined)
                        open = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(combined <= Date())
                }
            }
            .padding(14)
            .frame(width: 250)
        }
    }

    @ViewBuilder private var label: some View {
        if let date {
            let left = date.timeIntervalSinceNow
            let color: Color = left <= 0 ? .red : left <= 3600 ? .orange : .secondary
            Label(left <= 0 ? "Overdue · \(Fmt.due(date))" : Fmt.due(date), systemImage: "clock")
                .font(.caption2)
                .foregroundStyle(color)
        } else {
            Label("Set finish time…", systemImage: "clock")
                .font(.caption2)
                .foregroundStyle(Color.accentColor)
        }
    }
}

/// Title field plus a required finish time.
struct AddTaskRow: View {
    @EnvironmentObject var store: Store
    @State private var title = ""
    @State private var due = Fmt.defaultDue()

    var body: some View {
        HStack(spacing: 8) {
            TextField("Add a task", text: $title)
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
            DeadlineButton(date: due) { due = $0 }
                .fixedSize()
            Button("Add", action: add)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func add() {
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        store.addTask(title, due: max(due, Date().addingTimeInterval(60)))
        title = ""
        due = Fmt.defaultDue()
    }
}

/// Coloured "due" text: red when overdue, orange within the hour.
struct DueText: View {
    let due: Date?
    var body: some View {
        if let due {
            let left = due.timeIntervalSinceNow
            Label(left <= 0 ? "Overdue · \(Fmt.due(due))" : Fmt.due(due), systemImage: "clock")
                .font(.caption2)
                .foregroundStyle(left <= 0 ? Color.red : left <= 3600 ? Color.orange : Color.secondary)
        }
    }
}

/// A task with a checkbox and its deadline; click the deadline to change it.
struct TaskRow: View {
    @EnvironmentObject var store: Store
    let task: TaskItem
    var onToggle: (() -> Void)? = nil
    var showDelete = true

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button { onToggle?() ?? store.toggleTask(task.id) } label: {
                Image(systemName: task.completed == nil ? "circle" : "checkmark.circle.fill")
                    .foregroundStyle(task.completed == nil ? Color.secondary : Color.green)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title)
                    .strikethrough(task.completed != nil)
                    .foregroundStyle(task.completed == nil ? .primary : .secondary)
                if task.completed == nil {
                    DeadlineButton(date: task.due) { store.setDue(task.id, $0) }
                }
            }
            Spacer()
            if showDelete {
                Button { store.deleteTask(task.id) } label: {
                    Image(systemName: "xmark").font(.caption2).foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .font(.callout)
    }
}
