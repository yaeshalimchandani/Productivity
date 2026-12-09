import AppKit
import SwiftUI

/// What you're doing right now, like a macOS Focus. Some modes pause check-ins.
enum Mode: String, CaseIterable, Identifiable {
    case school, work, study, gym, personal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .school: "School"
        case .work: "Work"
        case .study: "Study"
        case .gym: "Gym"
        case .personal: "Personal"
        }
    }

    var symbol: String {
        switch self {
        case .school: "graduationcap.fill"
        case .work: "briefcase.fill"
        case .study: "book.fill"
        case .gym: "dumbbell.fill"
        case .personal: "person.fill"
        }
    }

    var color: Color {
        switch self {
        case .school: .blue
        case .work: .indigo
        case .study: .teal
        case .gym: .orange
        case .personal: .pink
        }
    }

    /// Out of the box, School and Gym pause check-ins. Changeable in Settings.
    var pausesByDefault: Bool { self == .school || self == .gym }
}

/// Tracks the active mode: School on its weekday schedule, or one you picked by hand.
/// A hand-picked mode (or Off) lasts until the schedule next starts or ends, like Focus.
@MainActor
final class ModeManager: ObservableObject {
    @Published private(set) var active: Mode?
    /// True when the active mode is the one the schedule chose.
    @Published private(set) var fromSchedule = false
    @Published private(set) var overridden = false

    /// School hours, in minutes after midnight, Monday to Friday.
    @Published var schoolStart: Int { didSet { save() } }
    @Published var schoolEnd: Int { didSet { save() } }
    @Published var schoolScheduleOn: Bool { didSet { save() } }
    @Published private var pauses: [String: Bool] { didSet { save() } }

    private let defaults = UserDefaults.standard
    private var timer: Timer?

    init() {
        let d = UserDefaults.standard
        schoolStart = d.object(forKey: "schoolStart") as? Int ?? 8 * 60 + 30
        schoolEnd = d.object(forKey: "schoolEnd") as? Int ?? 15 * 60 + 30
        schoolScheduleOn = d.object(forKey: "schoolScheduleOn") as? Bool ?? true
        pauses = d.dictionary(forKey: "modePauses") as? [String: Bool] ?? [:]
        refresh()
    }

    func start() {
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Choosing

    /// Pick a mode by hand, or nil for Off.
    func select(_ mode: Mode?) {
        defaults.set(mode?.rawValue ?? "off", forKey: "modeManual")
        defaults.set(Date(), forKey: "modeManualAt")
        refresh()
    }

    /// Drop the hand-picked mode and go back to what the schedule says.
    func followSchedule() {
        defaults.removeObject(forKey: "modeManual")
        defaults.removeObject(forKey: "modeManualAt")
        refresh()
    }

    func pausesCheckIns(_ mode: Mode) -> Bool { pauses[mode.rawValue] ?? mode.pausesByDefault }

    func setPauses(_ mode: Mode, _ on: Bool) {
        pauses[mode.rawValue] = on
        objectWillChange.send()
    }

    /// Check-ins wait while this is true.
    var checkInsPaused: Bool { active.map(pausesCheckIns) ?? false }

    // MARK: Schedule

    func scheduledMode(at date: Date) -> Mode? {
        guard schoolScheduleOn, schoolEnd > schoolStart else { return nil }
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: date) // 1 = Sunday
        guard (2...6).contains(weekday) else { return nil }
        let c = cal.dateComponents([.hour, .minute], from: date)
        let minute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return (schoolStart..<schoolEnd).contains(minute) ? .school : nil
    }

    /// When today's school block ends, if it's running now.
    var scheduleEnds: Date? {
        guard fromSchedule else { return nil }
        return Calendar.current.date(bySettingHour: schoolEnd / 60, minute: schoolEnd % 60, second: 0, of: Date())
    }

    static func timeLabel(_ minutes: Int) -> String {
        let d = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        return d.formatted(date: .omitted, time: .shortened)
    }

    var scheduleLabel: String { "Mon–Fri \(Self.timeLabel(schoolStart))–\(Self.timeLabel(schoolEnd))" }

    func refresh() {
        let now = Date()
        let scheduled = scheduledMode(at: now)
        var manual: Mode?? = nil // nil: none picked; .some(nil): Off
        if let raw = defaults.string(forKey: "modeManual"),
           let at = defaults.object(forKey: "modeManualAt") as? Date {
            // A hand-picked choice ends when the schedule starts or ends, or on a new day.
            if scheduledMode(at: at) != scheduled || !Calendar.current.isDate(at, inSameDayAs: now) {
                defaults.removeObject(forKey: "modeManual")
                defaults.removeObject(forKey: "modeManualAt")
            } else {
                manual = .some(Mode(rawValue: raw))
            }
        }
        let next: Mode? = manual ?? scheduled
        if active != next { active = next }
        fromSchedule = manual == nil && scheduled != nil
        overridden = manual != nil && manual! != scheduled
    }

    private func save() {
        defaults.set(schoolStart, forKey: "schoolStart")
        defaults.set(schoolEnd, forKey: "schoolEnd")
        defaults.set(schoolScheduleOn, forKey: "schoolScheduleOn")
        defaults.set(pauses, forKey: "modePauses")
        refresh()
    }
}

// MARK: - Views

/// The mode switch under the header, like the Focus tile in Control Center.
struct ModeBar: View {
    @EnvironmentObject var modes: ModeManager
    @State private var open = false

    var body: some View {
        let m = modes.active
        Button { open = true } label: {
            HStack(spacing: 8) {
                Image(systemName: m?.symbol ?? "moon.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(m == nil ? Color.secondary : Color.white)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(m?.color ?? Color.primary.opacity(0.1)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(m?.title ?? "No mode").font(.callout.weight(.semibold))
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10)
                .fill((m?.color ?? Color.primary).opacity(m == nil ? 0.05 : 0.14)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Pick what you're doing. Some modes pause check-ins.")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ModePicker { open = false }.environmentObject(modes)
        }
    }

    private var subtitle: String {
        guard let m = modes.active else { return "Check-ins on" }
        var parts: [String] = []
        if let end = modes.scheduleEnds { parts.append("Until \(end.formatted(date: .omitted, time: .shortened))") }
        parts.append(modes.pausesCheckIns(m) ? "Check-ins paused" : "Check-ins on")
        return parts.joined(separator: " · ")
    }
}

struct ModePicker: View {
    @EnvironmentObject var modes: ModeManager
    var done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Mode").font(.headline).padding(.bottom, 4)
            ForEach(Mode.allCases) { m in
                row(symbol: m.symbol, color: m.color, title: m.title,
                    detail: detail(m), selected: modes.active == m) { modes.select(m) }
            }
            Divider().padding(.vertical, 4)
            row(symbol: "moon", color: .secondary, title: "Off", detail: "Check-ins on",
                selected: modes.active == nil) { modes.select(nil) }
            if modes.overridden {
                Button("Back to schedule") {
                    modes.followSchedule()
                    done()
                }
                .buttonStyle(.link)
                .font(.caption)
                .padding(.top, 4)
            }
        }
        .padding(12)
        .frame(width: 250)
    }

    private func detail(_ m: Mode) -> String {
        let pause = modes.pausesCheckIns(m) ? "Check-ins paused" : "Check-ins on"
        return m == .school && modes.schoolScheduleOn ? "\(modes.scheduleLabel) · \(pause)" : pause
    }

    private func row(symbol: String, color: Color, title: String, detail: String,
                     selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            done()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : color)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(selected ? color : color.opacity(0.15)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.callout)
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if selected { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(color) }
            }
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? color.opacity(0.12) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Settings section: which modes pause check-ins, and the school schedule.
struct ModeSettings: View {
    @EnvironmentObject var modes: ModeManager

    private func minutesBinding(_ kp: ReferenceWritableKeyPath<ModeManager, Int>) -> Binding<Date> {
        Binding(
            get: {
                let m = modes[keyPath: kp]
                return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
            },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                modes[keyPath: kp] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Modes")
            Toggle("School turns on by itself, Mon–Fri", isOn: $modes.schoolScheduleOn)
            if modes.schoolScheduleOn {
                HStack(spacing: 6) {
                    DatePicker("", selection: minutesBinding(\.schoolStart), displayedComponents: .hourAndMinute)
                        .labelsHidden().datePickerStyle(.field).fixedSize()
                    Text("to").foregroundStyle(.secondary)
                    DatePicker("", selection: minutesBinding(\.schoolEnd), displayedComponents: .hourAndMinute)
                        .labelsHidden().datePickerStyle(.field).fixedSize()
                }
                .padding(.leading, 20)
            }
            Text("Pause check-ins during:").font(.caption).foregroundStyle(.secondary).padding(.top, 2)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                      alignment: .leading, spacing: 6) {
                ForEach(Mode.allCases) { m in
                    Toggle(isOn: Binding(get: { modes.pausesCheckIns(m) }, set: { modes.setPauses(m, $0) })) {
                        Label(m.title, systemImage: m.symbol)
                    }
                }
            }
            Text("Deadline reminders still arrive in every mode. A check-in that came due during a paused mode shows up when it ends.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
