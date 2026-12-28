# Codex Monitor

A read-only, local-only macOS panel that shows your active Codex conversations and signed-in ChatGPT account quota at a glance: what each task is doing right now, how long it has run, and a historical estimate of when it may finish. It lives in its own floating window / menu-bar item, independent of the Codex app and of any browser.

![Codex Monitor panel](docs/preview.png)

## Privacy first

- Everything stays on your machine. The helper service binds only to `127.0.0.1:8765`.
- It opens Codex state read-only (`~/.codex/state_5.sqlite`, `~/.codex/thread_history_1.sqlite`, `~/.codex/.codex-global-state.sqlite`) and tails `~/.codex/sessions/**/*.jsonl` incrementally.
- It surfaces event types, tool start/return, timings and short visible progress. It never displays or uploads reasoning bodies or conversation content.
- No telemetry; the helper service makes no network calls beyond localhost. Only the account quota feature launches the official Codex CLI's `app-server --stdio`; Codex uses your local login to query quota from its backend. Monitor never reads login tokens or another client's account files or cache.

## Features

- With the panel open, press `⌘F` or click the magnifying glass beside the project filter. Search matches conversation titles and project names across all loaded pages, ignoring case. Project and closed-tab filters still apply. Press `Esc` to restore the previous pages.
- One line per task: project, title, current activity, phase timer, elapsed time, estimated finish window.
- Status semantics: running / waiting-on-you / reply-generated / stale / idle, each with its own color and countdown behavior.
- ETA from the distribution of completed historical turns (median + P25/P75 window), per-project when enough samples exist.
- Click a row to hand `codex://threads/<id>` to the official Codex client.
- Expandable per-task detail; project filter; manual refresh; resilient to brief feed hiccups.
- A card at the top of the panel shows the signed-in Codex account's masked email, plan, remaining 5-hour and weekly quota, and reset countdowns. Quota refreshes in the background every 60 seconds, with a manual refresh button beside the account. If a refresh fails, the last successful snapshot stays visible and is marked stale. Signed-out, API-key, unsupported, missing-CLI and other failure states explain the reason without affecting tasks.

Account quota uses the official Codex `account/read` and `account/rateLimits/read` methods. Monitor locates the CLI bundled with the official ChatGPT/Codex app first, then the official standalone CLI and `codex` on `PATH`; use a recent version that exposes both methods. The quota snapshot lives only in the local service's memory. Monitor never switches accounts, consumes reset credits, or treats a high usage percentage as an account ban.

## Following up on completed conversations

The menu shows five recent conversations per project filter, with ten more per click. Flag a conversation to keep it under Pending until you unflag it. Pending shows three rows by default, with flagged items first. A conversation appears only once and moves back to the live list while running.

Finished side chats with closed tabs stay in expanded history and are marked as closed. They are hidden from the default list and automatic unread queue. Running tasks, manually flagged conversations, and chats with unknown tab state remain visible under the usual rules. Side chats follow their parent project. Hover to open the parent or open the side chat as a standalone conversation. This does not restore the split view.

On first use the app looks back seven days for unread results. That starting date stays fixed, so new unread results do not expire. Automatic detection depends on matching local Codex read receipts. Without a match, conversations still appear in history and can be flagged. The app stores flagged conversation IDs and the initial cutoff in local preferences. It never writes to Codex.

## Build and run

Requires macOS 14+ and Xcode Command Line Tools (Swift).

```bash
./app/build.sh          # compiles, assembles CodexMonitorMenu.app, ad-hoc signs
./scripts/run-menu.sh   # opens the app, which starts and recovers its local read-only feed
```

Or double-click `Start.command` or the installed app. The app bundles the feed and uses an installed Python 3 interpreter to start it when the loopback connection is refused. Backend logs are in `~/Library/Logs/Codex Monitor/server.log`.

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
- `server.py`, `live.py`, `activity.py`, `project_map.py`, `notify.py`, `account_quota.py` — local read-only task feed and account quota helpers.
- `index.html` — legacy web dashboard, kept for reference.

## License

MIT. See [LICENSE](LICENSE).
