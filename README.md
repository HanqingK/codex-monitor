# Codex Monitor

A read-only, local-only macOS panel that shows your active Codex conversations at a glance: what each task is doing right now, how long it has run, and a historical estimate of when it may finish. It lives in its own floating window / menu-bar item, independent of the Codex app and of any browser.

![Codex Monitor panel](docs/preview.png)

## Privacy first

- Everything stays on your machine. The helper service binds only to `127.0.0.1:8765`.
- It opens Codex state read-only (`~/.codex/state_5.sqlite`, `~/.codex/thread_history_1.sqlite`, `~/.codex-global-state.sqlite`) and tails `~/.codex/sessions/**/*.jsonl` incrementally.
- It surfaces event types, tool start/return, timings and short visible progress. It never displays or uploads reasoning bodies or conversation content.
- No telemetry, no network calls beyond localhost.

## Features

- One line per task: project, title, current activity, phase timer, elapsed time, estimated finish window.
- Status semantics: running / waiting-on-you / reply-generated / stale / idle, each with its own color and countdown behavior.
- ETA from the distribution of completed historical turns (median + P25/P75 window), per-project when enough samples exist.
- Click a row to hand `codex://threads/<id>` to the official Codex client.
- Expandable per-task detail; project filter; manual refresh; resilient to brief feed hiccups.

## Following up on completed conversations

The menu shows five recent conversations per project filter, with ten more per click. Flag a conversation to keep it under Pending until you unflag it. Pending shows three rows by default, with flagged items first. A conversation appears only once and moves back to the live list while running.

On first use the app looks back seven days for unread results. That starting date stays fixed, so new unread results do not expire. Automatic detection depends on matching local Codex read receipts. Without a match, conversations still appear in history and can be flagged. The app stores flagged conversation IDs and the initial cutoff in local preferences. It never writes to Codex.

## Build and run

Requires macOS 14+ and Xcode Command Line Tools (Swift).

```bash
./app/build.sh          # compiles, assembles CodexMonitorMenu.app, ad-hoc signs
./scripts/run-menu.sh   # starts the local read-only feed if needed, then opens the app
```

Or double-click `Start.command`.

## Tests

```bash
python3 -B -m unittest discover -s . -p 'test_*.py'
./app/test.sh
```

Offscreen UI renders for empty / single / multi / expanded / waiting / offline states:

```bash
app/.build/release/CodexMonitorMenu.app/Contents/MacOS/CodexMonitorMenu   --render out.png --fixture app/Tests/MonitorTests/fixtures/three-running.json
```

## Layout

- `app/Core` — pure rules (parsing, status, ETA), no UI.
- `app/MenuBar` — AppKit/SwiftUI panel + menu-bar item.
- `server.py`, `live.py`, `activity.py`, `project_map.py`, `notify.py` — local read-only feed and helpers.
- `index.html` — legacy web dashboard, kept for reference.

## License

MIT. See [LICENSE](LICENSE).
