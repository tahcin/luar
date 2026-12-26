# Changelog

While the first number is 0, anything may still change.

## 0.0.3

A bad fault mended, a calmer sidebar, and one name everywhere.

### Added

- New session is lit in the sidebar while you are on Home

### Changed

- A project keeps its place in the sidebar when you close everything in it
- The accounts move and shrink with the sidebar as it folds, like everything above them
- On the folded sidebar, Activity and Settings stand above the accounts
- Closing a shell asks if anything still runs in it, also inside a script or over ssh
- Settings, the tour and the first steps move without stutters
- Wide buttons shrink a little less when you press them

### Fixed

- A click in a session gives it the keyboard again after you clicked in a file or searched
- Rows in the sidebar slide to their places when the pointer leaves it, instead of jumping
- Luar notices that Claude has ended in a shell for people whose shell isn’t zsh
- Shells open properly with strict options in your zsh settings

What comes next is in the [readme](README.md#what-comes-next).

## 0.0.2 (26 December 2026)

The first version anybody else can use.

- Claude Code sessions beside each other in real terminals, by project or by what needs you
- Shells in the sidebar, under their projects
- Changes, files, preview, background tasks and pull requests beside a session
- Sessions keep running when Luar quits, and come back after a restart
- Bring in earlier sessions and continue them
- Activity: when you worked and on what, with an estimated cost
- Several accounts
- First steps, with a tour; Claude asks before it changes files or runs commands
- "Report a problem", and a note when a new version is out, if you ask for it

### Added

- A page in Settings with every version and what it changed
- After an update, one short note that leads to it
- A way back when one window opened another, as from Settings to Accounts
- New session and Search as rows with words, above your projects
- Where new sessions start: the project’s last account, or the one with most usage left

### Changed

- Usage turns redder as it fills up, and an account that is logged out is a dashed ring
- The sidebar folds and opens in one movement
- Pull the sidebar’s edge in far enough and it folds
- Activity’s arrows say where they go, and step through 7, 30 or 90 days too
- Activity’s first year begins with your first month, and Messages says whose they are

### Fixed

- Pull request says what it waits for instead of staying blank
- A second click on the menu bar lantern closes its card instead of opening it again
- Home, Finder, Copy path and Pin act on the project whose page is open
- Undo turn says what it can’t undo
- Split and Close no longer lie on top of a long session name
- The side panel’s empty pages always stand in its middle

## 0.0.1 (26 December 2026)

Tested through the night, then installed as the app to work in.

### Added

- First steps, and a tour in which you press the real things
- Sessions you had elsewhere can be brought in and continued
- Each account’s five hours and week: how much is used, and when they start again
- New sessions can start on the account with the most usage left
- Home greets you by your name, if you tell it
- Shells have a line of their own under their project
- Activity grew: hours, projects, models, tools and an estimated cost
- A drawing for every page that has nothing on it yet
- In a folder you haven’t trusted, Git waits until you say so

### Changed

- Every window grows out of the button you pressed, and goes back into it
- Menus open as you press
- Settings turns its pages like a painted scroll
- What you write on Home is sent at once
- Splitting a pane asks what to put there
- The number on the Dock icon counts only sessions that need you
- Pinning a project is one click beside its name

### Fixed

- Create project did nothing when the project had no name
- New shell on a project’s page opened in the home folder
- Files made in a session couldn’t be read by other people on the Mac
- Removing a worktree or discarding changes could lose work
- Opening the app twice could end running sessions
- About thirty buttons that did nothing, or didn’t say why
- Switching between account cards flashed

## It is called Luar (25 December 2026)

For one evening it was Akari. That name was taken, the paper lantern stayed.

### Changed

- The new name, everywhere you see it

## Drawn again from nothing (25 December 2026)

Paper, ink, and a lantern for every session.

### Added

- A lantern shows how a session is: lit while Claude works, orange when it needs you
- Home, with a place to write what Claude should do next
- Inbox: what needs you first, across all projects
- New project: a name, a place and the first task in one go
- Painted backdrops

### Changed

- Every page and every icon is drawn for this app
- Few colours: orange is kept for what needs you
- The browser inside the app is gone: links open in yours

## Answers you can read (5 November 2026)

Long answers open as a page, and pictures show in the terminal.

### Added

- Answers with tables, math or diagrams can be read as a page beside the session
- Pictures in the terminal
- Pinned projects stay on top, also with nothing open

### Fixed

- Wide characters at the end of a line left traces behind

## A page for every project (23 October 2026)

Start, continue and look back in one place.

### Added

- A project’s own page: what is running, and earlier sessions from all accounts
- Continue the last session in one press

### Changed

- The sidebar shows Claude’s helpers only while they work
- At rest it needs almost no power: 0.02 percent of the processor instead of 0.7

### Fixed

- Hindi and other Indian scripts left broken letters behind

## Sessions that keep going (22 October 2026)

Quit the app, or let it crash: Claude works on.

### Added

- Sessions run on when the app quits, crashes or is updated, and are there again when it opens

### Changed

- With its window closed and ten sessions running, it uses half the memory it did
- In a narrow window the side panel steps aside for the terminal

### Fixed

- Preview shows a file’s changes as they happen
- A session that has ended keeps its name and can be resumed
- Most of the 48 faults found in the first round of testing

## From change to pull request (21 October 2026)

Git beside every session, and things that move instead of jump.

### Added

- Commit, push and open a pull request without leaving, each step on your click
- A pull request’s checks, reviews and failed logs beside the session
- Everything Claude changed in one turn, with Undo
- A session in its own worktree, or started from a GitHub issue
- Claude Code’s voice input

### Changed

- Panels, lists and choices slide to their new place
- Only what can be clicked lights up under the pointer

## A terminal for Claude Code (20 October 2026)

The menu bar app, by now called Mochi, gets a window of its own.

### Added

- Claude Code in real terminals, up to four beside each other
- A sidebar with your projects and what runs in them
- ⌘K to go anywhere or resume a session
- Files, changes, preview and background tasks beside the session
- A notice when Claude needs you or is done
- Sessions come back after a restart
- A switch that keeps the Mac awake, also with its lid closed
- A year of your work at a glance

## A lantern in the menu bar (17 October 2026)

It began as a small menu bar app for several Claude Code accounts.

### Added

- What each account has used of its five hours and its week
- Which sessions are running, and the tokens they used
- Numbers that couldn’t be refreshed are greyed, with the time they are from
