# Changelog

While the first number is 0, anything may still change.

## 0.0.4

Projects can be renamed, and they no longer move around in the sidebar.

### Added

- Rename a project: double-click it in the sidebar, or choose Rename in its menu
- Rename it from its own page with ⇧⌘R

### Changed

- Projects stay where you put them in the sidebar
- Inside a project, the latest session is on top
- To sort projects by latest activity again, choose Most recent under Sort projects
- What’s new and the changelog are shorter and easier to read

What comes next is in the [readme](README.md#what-comes-next).

## 0.0.3 (27 December 2026)

Fixes typing that went nowhere after you clicked into a session.

### Added

- New session is highlighted in the sidebar while you are on Home

### Changed

- A project stays in the sidebar when you close everything in it
- Accounts resize smoothly when the sidebar folds
- Activity and Settings are above the accounts when the sidebar is folded
- Closing a shell warns you if something is still running, also in a script or over ssh
- Settings, the tour and the first steps run more smoothly
- Wide buttons shrink less when you press them

### Fixed

- Clicking into a session lets you type again after using a file or search
- Sidebar rows slide into place instead of jumping
- Luar notices when Claude ends, also if your shell isn’t zsh
- Shells open correctly with strict zsh settings

## 0.0.2 (26 December 2026)

The first public version.

- Run several Claude Code sessions side by side in real terminals
- See sessions by project, or by what needs you
- Open shells under their projects in the sidebar
- See changes, files, previews, background tasks and pull requests beside a session
- Sessions keep running when Luar quits, and come back after a restart
- Bring in earlier sessions and continue them
- Use several accounts
- See when you worked, on what, and an estimated cost in Activity
- Learn the app with first steps and a tour
- Claude asks before it changes files or runs commands
- Report a problem from the app, and get told about new versions if you want

### Added

- What’s new: a page in Settings that lists every version
- A short note after each update
- A Back button when one window opens another
- New session and Search at the top of the sidebar
- Choose which account new sessions use: the project’s last one, or the one with most usage left

### Changed

- Usage turns redder as it fills up
- A logged-out account has a dashed ring
- The sidebar folds and opens in one movement
- Drag the sidebar’s edge inwards to fold it
- Activity’s arrows show where they go, and move by 7, 30 or 90 days too
- Activity starts with your first month
- Messages in Activity shows who wrote them

### Fixed

- Pull request says what it is waiting for instead of staying blank
- A second click on the menu bar icon closes its window
- Home, Finder, Copy path and Pin use the project whose page is open
- Undo turn says what it can’t undo
- Split and Close no longer cover long session names
- Empty pages in the side panel are centered

## 0.0.1 (26 December 2026)

The first version ready for daily work.

### Added

- First steps and an interactive tour
- Bring in sessions from other apps and continue them
- See each account’s 5-hour and weekly usage, and when it resets
- Start new sessions on the account with the most usage left
- Home greets you by name, if you enter one
- Shells appear under their project
- Activity shows hours, projects, models, tools and an estimated cost
- Empty pages have a drawing
- Git waits until you trust a folder

### Changed

- Windows open from the button you pressed
- Menus open as soon as you press
- Settings pages turn with an animation
- Messages you write on Home are sent right away
- Splitting a pane asks what to open in it
- The Dock number counts only sessions that need you
- Pin a project with one click beside its name

### Fixed

- Create project did nothing without a name
- New shell on a project’s page opened in the home folder
- Other people on the Mac couldn’t read files made in a session
- Removing a worktree or discarding changes could lose work
- Opening the app twice could end running sessions
- About 30 buttons did nothing, or didn’t say why
- Switching between accounts flickered

## Renamed to Luar (25 December 2026)

The previous name, Akari, was already taken.

### Changed

- The app is called Luar everywhere

## New design (25 December 2026)

A complete redesign of the app.

### Added

- Each session has a lantern: lit while Claude works, orange when it needs you
- Home: write what Claude should do next
- Inbox: see what needs you first, across all projects
- New project: set the name, location and first task in one place
- Painted backgrounds

### Changed

- Every page and icon is redrawn
- Orange is used only for what needs you
- Links open in your own browser; the built-in one is gone

## Readable answers (5 November 2026)

Long answers open as a page, and the terminal shows pictures.

### Added

- Open answers with tables, math or diagrams as a page beside the session
- See pictures in the terminal
- Pin projects to the top, even with nothing open

### Fixed

- Wide characters at the end of a line left marks behind

## Project pages (23 October 2026)

Each project has its own page.

### Added

- See what is running and earlier sessions from all accounts
- Continue the last session with one click

### Changed

- The sidebar shows Claude’s subagents only while they work
- Uses almost no power when idle: 0.02% of the processor instead of 0.7%

### Fixed

- Hindi and other Indian scripts left broken letters behind

## Sessions keep running (22 October 2026)

Claude keeps working when the app quits or crashes.

### Added

- Sessions continue when the app quits, crashes or updates, and are there when it opens again

### Changed

- Uses half the memory with the window closed and ten sessions running
- In a narrow window, the side panel hides to make room for the terminal

### Fixed

- Preview shows changes to a file as they happen
- Ended sessions keep their name and can be resumed
- Most of the 48 bugs found in the first round of testing

## Git and pull requests (21 October 2026)

Commit, push and open pull requests beside a session.

### Added

- Commit, push and open a pull request without leaving the app
- See a pull request’s checks, reviews and failed logs
- See everything Claude changed in one turn, and undo it
- Run a session in its own worktree, or start one from a GitHub issue
- Use Claude Code’s voice input

### Changed

- Panels and lists slide into place
- Only things you can click light up under the pointer

## Terminals for Claude Code (20 October 2026)

The menu bar app, then called Mochi, gets its own window.

### Added

- Run Claude Code in real terminals, up to four side by side
- See your projects and what is running in the sidebar
- Press ⌘K to go anywhere or resume a session
- See files, changes, previews and background tasks beside a session
- Get a notification when Claude needs you or is done
- Sessions come back after a restart
- Keep the Mac awake, even with the lid closed
- See a year of your work

## Menu bar app (17 October 2026)

The first version: a menu bar app for several Claude Code accounts.

### Added

- See how much of its 5-hour and weekly usage each account has used
- See which sessions are running and how many tokens they used
- Numbers that couldn’t be updated are gray, with the time they are from
