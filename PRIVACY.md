# Privacy

**In short:** Luar has no server and no tracking. I get nothing: no numbers, no crash reports, no list of who uses it. What Luar notes down stays on your Mac. It goes online only in the ways listed here, mostly through programs you already use: Claude Code, git and GitHub's `gh`.

This page was written from the source code. If something is missing, that is a mistake: please open an issue.

## What goes online

### By itself

| What | When | What is sent | Turn it off |
|---|---|---|---|
| Luar asks Claude Code how much of your plan is used (`claude -p "/usage"`) | At launch, about once an hour while you use Luar, and when you open Usage with an old number | What Claude Code sends to Anthropic for its own `/usage`. No message, nothing from your projects | Settings, Performance, "Keep usage up to date" |
| Luar asks Claude Code whether you are logged in (`claude auth status`) | Once per launch and account, and when something suggests it changed | Claude Code may renew its login with Anthropic | No switch |
| `gh pr view` | For a session you have open in a repository with a remote, when its branch or commit changes and after Claude's turn, if you have `gh` | GitHub gets the question which pull request belongs to the branch, under your own login | No switch. Without `gh` it doesn't happen |
| `gh` for the Pull request page | While that page is open, or checks are still running | The same, plus its checks and comments | Close the page |
| New versions | At most once a day, **only if you said yes** | A plain request to `api.github.com` for the public list of releases. No version, no name, no id. GitHub sees your internet address, as with any web page | Settings, General, "Tell me about new versions". Off until you turn it on |

Sessions you left open start again with Luar (you can turn that off). Each one is Claude Code, and talks to Anthropic as it does in any terminal. Luar also keeps one shell ready so that a new session starts quickly; it runs your own shell start files, and what those do is up to them.

### Only when you ask for it

| You do | Goes to |
|---|---|
| Start or continue a session, send a message | Anthropic, through Claude Code |
| Ask Claude to write a commit message or a pull request (starting a pull request asks for a draft) | Anthropic, through Claude Code on that session's account: the changes, up to 48 KB, and recent commit titles. Files that look secret (`.env`, keys, credentials) and lines that also stand in them are left out |
| Log in | Anthropic, through Claude Code's own login. Luar never sees the password or the token |
| Install Claude Code from the first steps | Anthropic's installer from `claude.ai`. Luar also asks `downloads.claude.ai` how big the file is |
| Push, clone, or take back a commit | Your git server |
| Paste a link to a GitHub issue into search, open or merge a pull request | GitHub, through `gh` |
| Press "Load images" in a document | The servers those pictures are on. Only https, without cookies |
| Press "Report a problem" | Your browser opens a form on GitHub with two lines in it, Luar's version and your macOS version. You see both lines first, and nothing is sent until you send the form |
| Open a link or an account page | Your browser |

## What it reads

**From Claude Code** (`~/.claude`, `~/.claude.json`, and `~/.claude-accounts` if you have several accounts): sessions and their history, which ones are running, your settings, instructions, skills and servers, which folders you told Claude Code you trust, and who is logged in (email, organisation, plan). Luar lets git look by itself only in folders you trust, in folders it made for you, and where you pressed "Look now". `.claude.json` is read as a whole because all of that is in one file; it can also hold keys, which Luar doesn't use, show or keep. If you wrote a secret into the address of an MCP server, that address is shown in Settings as it is.

**Never read:** the keychain, and Claude Code's credentials file.

**From your projects:** files you open, git's state, Claude's settings files in the project. When Claude is asked to write a commit message, secret-looking files are read for a moment so that their lines can be left out.

**From your Mac:** your first name as macOS has it, to suggest it when Luar asks what to call you; which of your programs are running and on which ports they listen (to show servers and background tasks), your shell's start files (to know when they changed), whether Luar has Full Disk Access, and the host names in `gh`'s settings.

## What it writes

In `~/Library/Application Support/Luar`:

| | |
|---|---|
| `tabs.json` | Your open and recently closed sessions: folders, ids, titles, and a first message that wasn't sent yet |
| `activity.sqlite` | For Activity and search: counts per day, project and file names, and each session's title, or the first 80 characters of its first message while it has no title. Both go when Claude Code deletes that session; the counts stay. "Forget it…" in Settings, Advanced removes all of it |
| `earlier.json` | The list behind "Earlier" and "Bring in your sessions": for each session Claude Code has kept, its folder, title, dates, **the beginning of your first message and of Claude's last answer**. Only you can read it. An entry goes when Claude Code deletes that session; "Forget it…" doesn't touch this list |
| `tokens-v1.json` | Token counts per session file |
| `worktrees.json` | Git worktrees Luar made for you |
| `git-folders.json` | Folders in which you told Luar that git may look, and a fingerprint of the filters each project sets |
| `status/` | How much of each plan is used, and when it resets |
| `shell/` | A few lines for zsh, so that Luar knows when a command begins and ends, and a random key that tells its own marks from printed text |
| `launch-….command` | Only when you open a session in Terminal instead: the command for it. It deletes itself |
| `ptyd.log` | When sessions started and ended. No text from them |

In `~/Library/Caches/Luar`:

| | |
|---|---|
| `turns/` | **Copies of project files** from before and after Claude's turns, so that a turn can be undone. Only you can read them; ignored and secret-looking files are never copied; 48 MB at most, and about a week |
| `pasted/`, `dropped/` | Pictures you pasted or dropped into a session, for about a week. Only you can read them |

Beside the first folder lies `Luar.lock`, with the number of the running Luar in it, so that two copies don't get in each other's way.

What is on screen in a session is kept in memory only and never written to disk by Luar. Your settings, the names you give sessions, projects, shells and accounts, your pinned folders, which earlier sessions you hid, and **the name Luar calls you by** are in Luar's preferences, as with any Mac app. That name is only used to greet you. It is never sent, and Claude doesn't get it.

**Activity** counts from Claude Code's own files, on your Mac. The cost it shows is worked out there too, from Anthropic's public API prices written into this version. It is an estimate and has nothing to do with your bill. "Save a picture" writes one where you say, with counts on it and no names of projects or accounts.

**In Claude Code's folders** Luar changes nothing about your settings, sessions or logins. If you add an account it makes a folder in `~/.claude-accounts`; if you remove one it goes to the Trash, after a question. If a look at your usage had to be stopped, Luar removes the note that this one look left behind.

**In your projects** it writes only what you ask for: a new project, a worktree, a commit, a file put back.

## What macOS asks you

- **Your folders** (Desktop, Documents, Downloads): when you choose a project there.
- **Notifications**: when you turn them on. They can show a session's title and what Claude asks.
- **Microphone**: only if you use Claude Code's voice input. Luar itself never records.
- **Opening at login**: only if you turn it on.

Luar doesn't ask for screen recording or control of other apps.

## Removing it

Put Luar into the Trash, and these too if you want no trace: `~/Library/Application Support/Luar`, `~/Library/Caches/Luar` and `~/Library/Preferences/app.luar.mac.plist`. Claude Code and your sessions stay as they are.
