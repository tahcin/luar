<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/banner-dark.webp">
  <img alt="Luar. Lanterns on a string over a small town in the evening" src="docs/pictures/banner-light.webp">
</picture>
</p>

Luar is a native Mac app for running many coding agents side by side, and seeing at once which one needs you.

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/window-dark.webp">
  <img alt="The Luar window: projects and their sessions on the left, a session at work in the middle, what it changed on the right" src="docs/pictures/window-light.webp">
</picture>
</p>

Today it knows one agent through and through: [Claude Code](https://code.claude.com/docs). For its sessions Luar shows what they are doing, what they changed, how much of your plan is used and what you did before. Any other command line tool runs in Luar's shells as in any terminal, without all that. Codex and others are planned; they aren't there yet.

It is small: 10 MB to download, 22 MB on disk, and next to nothing for the processor while your agents are quiet. After a working day it took about 130 MB of memory here. The agents' own processes come on top. [How that was measured](#how-it-is-built).

I made Luar for my own work and share it in case it is useful to you. It is early (0.0.3) and few people have used it. If something breaks, [tell me](https://github.com/tahcin/luar/issues).

## Several accounts

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/accounts-string-dark.png">
  <img alt="Five cards on one string, each with a crest and a meter" src="docs/pictures/accounts-string-light.png">
</picture>
</p>

This is why Luar exists. It began in October 2026 as a small menu bar app, because I use several Claude Code accounts, for work and for private life, and wanted to see them in one place. Claude Code keeps one login per folder: a second account means setting `CLAUDE_CONFIG_DIR` by hand in every terminal, and its own views show one of them at a time.

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/accounts-dark.webp">
  <img alt="The Accounts window: the Work account as an open card with its crest, 38 percent of its five hours and 29 percent of its week used, and two more accounts beside it" src="docs/pictures/accounts-light.webp" width="816">
</picture>
</p>

- Every account at a glance, each with a name and a crest of its own.
- How much of its five hours and of its week each one has used, and when they start again. The meters turn redder as they fill.
- Add an account and log in, name it, choose its crest and its place in the row.
- A project stays on the account you last used there. If that one can't start, Luar says why and offers another. You can also choose one account for new sessions.
- Sessions of different accounts run beside each other, and earlier sessions of all of them can be found and continued in one place.
- Activity, for all accounts together or for one.

Luar finds the accounts in `~/.claude` and `~/.claude-accounts`. It never reads a login token.

## What it does

Every Claude Code session has a small lantern:

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/lanterns-dark.png">
  <img alt="Four lanterns on a string: working, needs you, finished, stopped" src="docs/pictures/lanterns-light.png">
</picture>
</p>

- Up to four terminals beside each other. The sidebar lists sessions and shells by project, or puts first what needs you.
- Beside a session: its changes, files, a preview, background tasks and the pull request. You can commit and push there, and undo what one turn changed.
- A session can have a git worktree of its own.
- Sessions keep running when you quit Luar, and are there when you open it again.
- Command K finds projects, sessions, earlier sessions and commands.
- Activity shows when you worked and on what, with an estimate, rather too low than too high, of what it would have cost at API prices.
- A switch keeps the Mac awake while something works. With the lid closed that needs one permission from an administrator: run `/Applications/Luar.app/Contents/Resources/allow-keep-awake.sh`.

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/film-dark.gif">
  <img alt="Two sessions at work; one starts to need an answer, and Inbox puts it first" src="docs/pictures/film-light.gif">
</picture>
</p>

## How it is built

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/parts-dark.png">
  <img alt="How the parts fit: Luar talks over a local socket to luar-ptyd, which holds the terminals; in each runs a real program, an agent or a shell. The agents write session files, and Luar only reads them, told by file events. For git it uses your git and your gh." src="docs/pictures/parts-light.png">
</picture>
</p>

- **Native.** Swift and AppKit, about 148,000 lines, a sixth of them checks. No Electron. A web view only draws Markdown in Preview.
- **Real programs in real terminals.** Each session is the agent's own program in a pseudo-terminal of its own, drawn by [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) with its Metal renderer. It isn't a chat window over an API, so what works in your terminal works here.
- **Sessions outlive the app.** A helper of half a megabyte, `luar-ptyd`, holds the terminals and talks to Luar over a local socket that only you can open. Quit, crash or update Luar: the same processes go on.
- **Status from the source.** What a session is doing comes from the signals Claude Code prints into its terminal (OSC 7501) and from the files it keeps about its sessions. Luar follows them with file events and never changes them.
- **Usage without your token.** Claude Code tells its own status line how much of the plan is used, and Luar reads it there. About once an hour it also asks `claude` for `/usage`. Luar itself never calls Anthropic's API.
- **Your git.** Commits, pushes and pull requests go through the `git` and [`gh`](https://cli.github.com) you have, with your logins.
- **Your history stays here.** Activity counts Claude Code's own files into a SQLite file on your Mac.

| Measured | |
|---|---|
| Start to first window, six sessions open | 156 ms |
| From one session to another | 6 ms |
| Memory with six sessions, just started | 54 MB, and 3 MB for the helper |
| Memory after almost seven hours of real work | 132 MB, and 4 MB for the helper |
| Processor over those hours | 1.5 % of one core on average |
| Processor, six quiet sessions, window behind others | about 0.1 % of one core |
| Download | 10 MB |

Medians of several runs of the optimised 0.0.1 with made-up sessions; the two lines about real work are one day with 0.0.2, with one or two sessions open. All on a MacBook Air M1 with 8 GB, 26 December 2026. The agents' own processes come on top, and Luar's memory grows while you work.

[ARCHITECTURE.md](ARCHITECTURE.md) says where everything is.

## How it differs

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/signpost-dark.png">
  <img alt="A signpost with three arms" src="docs/pictures/signpost-light.png" width="200">
</picture>
</p>

Most of this exists somewhere. Luar puts it in one window around the agent's own terminal. Each session starts with the folder of its account, so work and private life run side by side, and a project remembers where it belongs. The usage of all accounts stands in one place. Changes, commit and pull request are beside the terminal. Sessions go on after you quit, with nothing to set up. There is no telemetry.

| | Luar | Claude Code in a terminal | Claude's desktop app | tmux | cmux | Orca |
|---|---|---|---|---|---|---|
| **Claude accounts** | Side by side, remembered per project | By hand, per terminal | Its docs name no way | By hand, per terminal | By hand; a team's in its cloud | Several signed in, one active |
| **Plan usage** | All accounts together | `/usage`, for its account | For your account | What the agent shows | Beside an agent, if switched on | The active account; the others in Settings |
| **Who needs you** | Lantern and Inbox, for Claude Code | `claude agents`, a preview | A notice when one is done | Bell and activity marks | Rings, badges, notices | "Needs You", notices |
| **After quitting** | Goes on | Goes on in the background, if sent there | A local turn stops, the cloud goes on | Goes on | Agents are resumed; live with its tmux mode | Goes on |
| **Changes, commit, pull request** | All three | Ask Claude, or by hand | Changes, pull request | By hand | Changes, link to the pull request | All three |
| **Other agents** | In a shell, without status, usage or history | Is one itself | Is Claude's own | Any | Any | Any |
| **Runs on** | Mac with Apple silicon | Mac, Windows, Linux | The same (Linux beta), SSH, cloud | Mac, Linux, BSD | Mac, SSH, iPhone beta | Mac, Windows, Linux, SSH, phone |

Choose something else if this fits you better:

- **Claude Code alone:** you are happy in a terminal. `claude agents` shows which background session waits for you.
- **Claude's desktop app:** you want Anthropic's own interface, cloud sessions, Windows or Linux.
- **tmux:** you work over SSH, or want no new app.
- **cmux:** you want a native Mac terminal that treats many agents alike and updates itself.
- **Orca:** you use several agents, Windows or Linux, remote machines or your phone.
- **T3 Code:** you prefer an interface of its own to the agent's terminal. It keeps separate Claude accounts too, shows their limits together and works with many agents.

In Luar, support for more agents is planned, and you update it by hand.

This is what the projects' own pages said on 26 December 2026; I didn't try them side by side: [Claude Code](https://code.claude.com/docs/en/agent-view), [desktop app](https://code.claude.com/docs/en/desktop), [tmux](https://github.com/tmux/tmux), [cmux](https://github.com/manaflow-ai/cmux), [Orca](https://github.com/stablyai/orca), [T3 Code](https://github.com/pingdotgg/t3code). A cell may miss something they can do. If it is wrong or has changed, [tell me](https://github.com/tahcin/luar/issues).

## Install

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/door-dark.png">
  <img alt="An open door with a lantern beside it" src="docs/pictures/door-light.png" width="200">
</picture>
</p>

You need a Mac with Apple silicon and macOS 14 or later (I made and tried it on 27; nobody has run it on 14 to 26 yet). For Claude Code sessions you also need an account it can use; if Claude Code itself is missing, Luar can start Anthropic's installer for you.

1. Download `Luar-0.0.3.dmg` from the [releases](https://github.com/tahcin/luar/releases), open it and drag Luar into Applications.
2. Open Luar. **macOS will refuse the first time**, because Apple hasn't checked this app: that takes a paid developer account, which I don't have. macOS can't tell you whether the app is safe.
3. If you want to open it anyway, close the message, open System Settings, Privacy & Security, scroll down to Security and choose **Open Anyway**. The button is there for about an hour.

You do this once per version; Apple describes it [here](https://support.apple.com/guide/mac-help/mh40616/mac). Only do it if you trust where the file came from. `shasum -a 256` on the file should give the checksum on the release page.

### Or build it yourself

With Xcode 27; then macOS doesn't ask:

```sh
git clone https://github.com/tahcin/luar.git
cd luar
scripts/make-release.sh --app
open .build/release-out
```

## What it reads

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/home-dark.png">
  <img alt="A small house at night with a light at the door" src="docs/pictures/home-light.png" width="200">
</picture>
</p>

The files Claude Code keeps on your Mac, and the projects you open. What Luar notes down stays on your Mac. There is no tracking and no server of mine. [PRIVACY.md](PRIVACY.md) lists every file and every connection.

Claude asks before it changes files or runs commands. You can turn that off in Settings.

## What comes next

- Other agents, such as Codex, each with its own status and history.
- A download that Apple has checked, so that macOS opens it at once.
- Updates by itself. Today Luar can only tell you that a new version is out, if you want.

## Licence

[MIT](LICENSE). Parts by other people are in [THIRD-PARTY.md](THIRD-PARTY.md).

Luar is not made or endorsed by Anthropic. Claude and Claude Code are Anthropic's names, used here only to say what Luar works with.
