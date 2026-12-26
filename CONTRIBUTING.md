# Helping

I work on Luar beside other things, alone. Answers can take a while, sometimes weeks. That isn't a judgement about your idea.

**Most welcome**
- Something broke: open an issue with the version, your macOS version and the steps. Leave out private code, what is in your sessions, keys and tokens.
- It ran, or didn't, on macOS 14, 15 or 26. I can't try those.
- Small fixes, and words that could be clearer.
- Trouble with VoiceOver, the keyboard or low vision.

**Ask first**
- New features and larger changes: open an issue before you write them. Luar is meant to stay small, and I will say no to things I couldn't look after.

**How a change gets in:** this repository holds releases, one commit for each; the work between them happens elsewhere. Pull requests are welcome. I carry them over by hand and close them when the release with them is out, so they don't show as merged.

**Not here**
- Security problems: see [SECURITY.md](SECURITY.md).
- Anything meant to get round usage limits.

## Build and check

A Mac with Apple silicon and Xcode 27.

```sh
swift build                       # a debug build
scripts/check.sh                  # the quick checks, a few minutes
scripts/make-release.sh --app     # the app, in .build/release-out
```

The checks use folders of their own, never your sessions or accounts. [ARCHITECTURE.md](ARCHITECTURE.md) says where things are.

## How it should feel

- Plain, short words.
- Few colours. Orange means "this needs you".
- It works with "Reduce motion" on.
- Colours, sizes and times come from `DesignTokens*.swift`, buttons and rows from `Components*.swift`.
- Luar never types into a session, changes a file or goes online unasked. A new connection has to be written into [PRIVACY.md](PRIVACY.md).

## Names in the code

The app had other names while I made it. "Mochi" (`MochiSettings`, `MOCHI_*`, `mochi-ptyd`, `mochi-status`) and "Akari" (the look) both mean Luar. Comments also point to notes and plans that aren't in this repository.

What you contribute comes under the [MIT licence](LICENSE).
