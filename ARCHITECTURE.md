# How Luar is put together

Swift and AppKit, built with SwiftPM. One app and two small helpers, no server.

| Part | What it does |
|---|---|
| `Sources/Luar` | The app: window, sidebar, terminals, pages, settings, menu bar |
| `Sources/luar-ptyd` | Owns the terminals. Sessions live in here, so they go on when the app quits. It ends when it has no sessions left |
| `Sources/luar-status` | A status line command for the sessions Luar starts. It notes how much of the plan is used, then becomes your own status line |
| `Sources/PtydProto` | What the app and `luar-ptyd` say to each other, over a local socket only you can open |
| `Vendor/SwiftTerm` | The terminal, by Miguel de Icaza and others, with patches (`UPSTREAM.md` there lists them) |
| `Resources/Markdown` | Draws Markdown, code and formulas in Preview, offline |
| `Resources/Art` | Luar's own drawings |
| `scripts` | Building, packing and checking |

## Where to look in `Sources/Luar`

| Files | |
|---|---|
| `App`, `MainWindow*`, `WindowDesk`, `SheetFrame`, `StagePages` | Start, the window and how it is laid out |
| `Pane*`, `Terminal*`, `SwiftTermCore`, `Pty*` | Terminals, split view, the helper |
| `Session*`, `Transcript*`, `DataSpine`, `ActivityIndex` | What is known about sessions; reads Claude Code's files, never writes them |
| `Changes*`, `Git*`, `Turn*` | Changes, commits, pull requests, undoing a turn |
| `Preview*`, `Markdown*`, `Files*`, `Panel*` | The pages beside a session |
| `Palette*`, `Command*` | Command K, and every command with its key |
| `Account*`, `Usage*`, `StatusLine`, `ClaudeAuth` | Accounts and how much of a plan is used |
| `Activity*` | Counts per day in a local SQLite file; `ActivityFacts` reads them, `ActivityPrices` holds the price list |
| `Earlier*`, `BringIn*` | Earlier sessions: finding, naming and continuing them |
| `SideColumn`, `SideTopRow`, `SideList`, `SideRows`, `SideShelf`, `SideShells` | The sidebar; shells are lines under their project |
| `GitTrust`, `SafeOpen`, `OneCopy` | Where git may run by itself, what may be opened, one copy at a time |
| `Onboarding*`, `Tour*`, `Welcome*`, `Hints` | First steps and the tour |
| `Components*`, `DesignTokens*` | Everything that is drawn, in one style |
| `Launcher*`, `Sidebar*`, `MenuPanel`, `Views`, `Mascot` | Mostly the earlier look (`Look.paper` is false there). It will go |
| `*Checks`, `*Live`, `*Preview`, `*Films`, `Bench*` | Checks, pictures, films and timings, started with arguments |

## Rules the code keeps

- Claude's files are read. Its settings, sessions and logins are never changed.
- Luar never reads a login token. Usage comes from Claude Code itself.
- Nothing is typed into a session that you didn't type or press.
- A test copy (`--debug-control`) has its own folders and sockets and never touches those of the installed app.

## Other agents

The code knows two kinds of session, `claude` and `shell`. The terminals, the helper, git, files and Preview don't mind what runs. What is particular to Claude Code (status, transcripts, usage, accounts, what a turn changed) is read directly in `SessionStore`, `SessionFeed`, `Transcript*`, `StatusLine`, `Account*` and `Turn*`. There is no interface between yet: a second agent needs that first.
