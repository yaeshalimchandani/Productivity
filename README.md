# Week Widget

A desktop widget for macOS that shows how your week is going. It sits on the
desktop behind your windows, like a native widget, and adds a menu bar icon.

| Tab | What it shows |
| --- | --- |
| **Home** | A line chart of the share of habits done each day this week, plus your task list. |
| **Habits** | Today's habit checklist, today's one-sentence journal, and a read-only month view (daily completion chart and a habit-by-day grid). |
| **Journal** | Each day's sentence for the week, read-only, with that day's report underneath. |
| **Screen** | Screen time per day (productive / neutral / distracting), focus and meeting totals, and top apps; click an app's label to re-categorise it. |
| **Focus** | A focus/break timer with your own lengths: Start, Pause/Resume, Stop, and Finish focus / Finish break to end the current block early. A break starts automatically after each focus block. Drag tasks onto it. Shows focus minutes per day. |
| **⚙ Settings** | Test check-in (full panel and AI follow-up without changing your schedule), test the 2-minute reset, check in now, Claude key status and a connection test, open at login, data folder. |

Habits and the journal can only be edited for **today**; past days are a record.
The ring in the header shows the average share of habits done each day this week.
Use the arrows to look at earlier weeks. The widget resizes to fit the open tab, keeping its top edge in place.

## Deadlines and reminders

Every new task needs an expected finish time (date, hour and minute). Click a
task's deadline to change it; older tasks without one show **Set finish time…**.

- **1 hour before** a task is due you get a reminder: a macOS notification, or a
  small banner if notifications aren't allowed.
- **When the deadline passes** and the task isn't done, the check-in panel
  opens. Each past-due task must be marked done, or moved to a new finish time
  with a reason. Claude takes into account how often a deadline has slipped.

## Focus sessions pause check-ins

On the Focus tab, drag tasks (or click **+**) onto the timer to focus on them.
While a session is running, hourly and deadline check-ins wait until it ends,
and reminders for the tasks on the timer are held back.

## Planning and insights

- **What should I do now?** (Home) picks your next task from deadlines, the
  current mode, how long tasks have waited and how often they've slipped. Then
  it can start a focus session on it.
- **Mode tags.** Tag tasks School, Work, Study, Gym or Personal when you add
  them, or right-click → Mode. The current mode's tasks come first on Home, and
  check-ins ask about them with the rest folded away.
- **Steps.** Right-click a task → **Break into steps…** Type steps or let Claude
  suggest them; deadlines are spread evenly up to the task's own deadline.
- **Focus goals.** Write what a session should finish before you start. When
  you stop, it asks whether you did (Yes / Partly / No).
- **Weekly review** (Journal tab). Written on Sunday evening, or any time with
  **Write review**: a recap of the week and one suggestion for next week. Claude
  writes it when set up; otherwise a built-in summary.
- **Insights tab** (chart icon). Your check-in ratings by hour of day, deadline
  slips, focus-goal hit rate, and **Export** of the week as Markdown or PDF.
- **Gym log.** Leaving Gym mode asks what you trained; the month shows on the
  Habits tab, where you can also log a workout yourself.
- **Calendar.** Check-ins skip timed, busy Calendar events.
- **Quick add** from anywhere with **⌥⌘T**.
- **Focus sessions survive quitting.** Quitting (or reinstalling) pauses a
  running block and saves it; it's there, paused, the next time the app opens.
- **Menu bar** shows the focus countdown, or time left in School.
- **Appearance** (Settings): light/dark, accent colour, and a compact widget
  with only the header and today's tasks (also the button next to the week arrows).

## Modes

Under the header is a mode switch, like a macOS Focus: **School, Work, Study,
Gym, Personal** or Off. Click it to pick one.

- **School** turns on by itself Monday–Friday, 8:30 AM–3:30 PM (change the
  hours in Settings). Picking a different mode by hand lasts until the
  schedule next starts or ends.
- **School** and **Gym** pause check-ins; choose which modes pause them in
  Settings › Modes. Deadline reminders still arrive. A check-in that came due
  during a paused mode appears when the mode ends.

## Check-ins

Every hour a check-in panel covers the screen with your task list. If one
comes due while your Mac is locked, it appears right after you unlock. It
waits while a focus session is running.

- **Done** stays disabled until you've updated at least one task since the last
  check-in (added, finished or reopened, here or in the widget) **or** written
  a reason why nothing changed, **and** rated how productive you've been
  (Not very productive → Very productive).
- Rating **Not productive** or **Not very productive** starts a **2-minute
  reset**: every screen is blurred and a countdown runs. **Back to work**
  unlocks when it reaches zero. Only test versions have a Skip button.
- After you submit, Claude reads a summary of the last window (screen time by
  category, top apps, tasks finished/added, open tasks, what you wrote, and what
  you said last time). It picks the next check-in time and writes a short
  follow-up:
  - **30 min** if you're stalling or said you're "doing it now"
  - **90 min** if you're on track and finishing tasks
  - **60 min** otherwise
- Without Claude credentials, or if the request fails, a simple built-in rule
  makes the same choice.

**Credentials** (checked in this order): a key saved via the menu bar icon →
**Set Claude API Key…** (stored in the Keychain), the `ANTHROPIC_API_KEY`
environment variable, or an `ant auth login` sign-in if the `ant` CLI is
installed. The model is `claude-opus-5-5`.

The menu bar icon also shows the next check-in time and has **Check In Now**.

## Build and install

Needs macOS 14+ and the Xcode Command Line Tools (full Xcode isn't required).

```sh
./build.sh install   # builds, copies to ~/Applications, launches
```

On first launch it registers itself to open at login and asks for Calendar
access. Meeting hours come from any account synced to the macOS Calendar app.

## Using it

- **Move it:** drag any empty area of the widget.
- **Menu bar icon:** hide/show, float it above windows, reset its position,
  toggle "Open at Login", show the data folder, quit.
- **Screen time** is sampled every 5 seconds from the frontmost app. It skips
  time when you've been idle for 2+ minutes, when the screen is locked, and
  when the display is asleep. Browsers count as neutral by default because the
  widget can't see which site is open.

## Data

Everything stays local in
`~/Library/Application Support/WeekWidget/data.json`.
