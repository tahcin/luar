# Security

Luar types into terminals, runs git and opens files that Claude names, so a mistake in it can matter.

**Found something?** Please don't open a public issue. Use [Report a vulnerability](https://github.com/tahcin/luar/security/advisories/new); only I can read it. Say which version, what you did and what happened, without tokens, keys or what is in your sessions. I answer as soon as I can. Only the newest version gets fixes.

**What to expect**
- Luar never opens the keychain or Claude Code's credentials file.
- Its app and helper talk over local sockets that only your user can open.
- Claude asks before it changes files or runs commands, until you switch that off.
- In a folder you haven't told Claude Code to trust, Luar doesn't let git run by itself.
- Any program that runs as your user can also read what Luar keeps and reach its helper. Luar can't protect you from those.
- It isn't sandboxed: the terminals in it can do what a terminal can do.
