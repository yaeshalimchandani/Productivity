# Week Widget

A desktop widget for macOS that shows how your week is going. It sits on the
desktop behind your windows, like a native widget, and adds a menu bar icon.

| Tab | What it shows |
| --- | --- |
| **Home** | A line chart of the share of habits done each day this week, plus your task list. |
| **Habits** | Today's habit checklist, today's one-sentence journal, and a read-only month view (daily completion chart and a habit-by-day grid). |
| **Journal** | Each day's sentence for the week, read-only, with that day's report underneath. |
| **Screen** | Screen time per day (productive / neutral / distracting), focus and meeting totals, and top apps; click an app's label to re-categorise it. |
| **Focus** | A 25 or 50 minute focus timer and focus minutes per day. |

Habits and the journal can only be edited for **today**; past days are a record.
The ring in the header shows the average share of habits done each day this week.
Use the arrows to look at earlier weeks.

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
