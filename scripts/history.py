#!/usr/bin/env python3
"""history.py: Resources/History.json is the one place that says what each version changed. The page What's new in Settings
reads it; from it this writes the changelog and the release notes.

  history.py --check [--dated] [--in FILE]   the version in VERSION has an entry that says something, and no line is off.
                                    --dated: it also has its day (a release needs it; an installation writes it itself)
  history.py --write [--check]      writes the changelog; with --check only says whether it is up to date
  history.py --notes                what changed in the version in VERSION, for its release page
  history.py --stamp                gives the entry of the version in VERSION its build, and, if it has none yet, day, time and size
  history.py --public               only in the public copy: what is said differently there takes its place
  history.py --plist Info.plist     writes version and build from VERSION into an app's Info.plist
"""
import datetime, glob, json, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ELSE = "line elsewhere"
FILE = os.path.join(ROOT, "Resources/History.json")
LOG = next((p for p in (os.path.join(ROOT, "public/CHANGELOG.md"),) if os.path.isdir(os.path.dirname(p))), os.path.join(ROOT, "CHANGELOG.md"))
PARTS = ("added", "changed", "fixed")
KEYS = ("version", "build", "at", "lines", "name", "line", ELSE, "public", *PARTS)
MOST = 96   # letters: two lines on the page at its narrowest

def fail(*a): print("STOPPED:", *a, file=sys.stderr); sys.exit(1)

def version():
    """The whole version, its numbers alone, and the build."""
    lines = open(os.path.join(ROOT, "VERSION")).read().split()
    if len(lines) != 2 or not re.fullmatch(r"\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?", lines[0]) or not lines[1].isdigit(): fail("VERSION should be a version and, on its second line, a number")
    return lines[0], lines[0].split("-")[0], int(lines[1])

def read(path=FILE):
    try: return json.load(open(path, encoding="utf-8"))
    except FileNotFoundError: fail(os.path.relpath(path, ROOT), "is missing")
    except ValueError as e: fail(os.path.relpath(path, ROOT), "can't be read:", e)

def entry(h, number): return next((v for v in h["versions"] if v.get("version") == number), None)
def lines(v): return [l for k in PARTS for l in v.get(k, [])]
def when(v): return datetime.datetime.strptime(v["at"][:10], "%Y-%m-%d") if v.get("at") else None
def day(v): d = when(v); return f"{d.day} {d:%B %Y}" if d else None

def troubles(h, dated=False):
    whole, number, build = version()
    out, all = [], h.get("versions") or []
    mine = entry(h, number)
    if not mine: return [f"version {number} has no entry in Resources/History.json. Write what it added, changed and fixed, then run this again"]
    if not lines(mine): out.append(f"the entry of version {number} says nothing: added, changed and fixed are empty")
    if all[0] is not mine: out.append(f"{number} is in VERSION, but {all[0].get('version') or all[0].get('name')} is the newest entry")
    if dated and not mine.get("at"): out.append(f"version {number} has no day yet: scripts/history.py --stamp")
    seen, last = set(), None
    for i, v in enumerate(all):
        who = v.get("version") or v.get("name") or f"entry {i + 1}"
        if not v.get("name") or not v.get("line"): out.append(f"{who}: a name and one sentence are needed")
        if set(v) - set(KEYS): out.append(f"{who}: unknown: {', '.join(sorted(set(v) - set(KEYS)))}")
        if who in seen: out.append(f"{who} stands there twice")
        seen.add(who)
        try: d = when(v)
        except ValueError: out.append(f"{who}: its day should be written 2026-10-17"); d = None
        if not d and i: out.append(f"{who} has no day")
        if d and last and d > last: out.append(f"{who} is newer than the one above it")
        last = d or last
        if i and not lines(v): out.append(f"{who} says nothing")
        for l in lines(v):
            if len(l) > MOST: out.append(f"{who}: {len(l)} letters, more than {MOST}: {l}")
            if l != l.strip() or l.endswith(".") or not re.match(r"[A-Z0-9⌘⌥⇧“\"]", l): out.append(f"{who}: a line begins with a capital and has no full stop: {l}")
        for l in lines(v) + [v.get("name", ""), v.get("line", ""), v.get(ELSE, "")] + (v.get("public") or {}).get("points", []):
            if re.search(r"\b\w+\.(swift|sh|py|json|md)\b|[/~]\w+/|@\w|https?:|\bowner\b|—|'", l): out.append(f"{who}: not for the people who use it (a file, a path, an address, a dash or a straight quote): {l}")
    numbers = [tuple(map(int, v["version"].split("."))) for v in all if v.get("version")]
    if numbers != sorted(numbers, reverse=True): out.append("the versions don't go down")
    return out

def one(v, head):
    out = [head, ""]
    if v.get("public"): out += [v["public"]["line"], ""] + [f"- {p}" for p in v["public"]["points"]] + [""]
    else: out += [v.get(ELSE, v["line"]), ""]
    for k in PARTS:
        if v.get(k): out += [f"### {k.capitalize()}", ""] + [f"- {l}" for l in v[k]] + [""]
    return out
NEXT = "What comes next is in the [readme](README.md#what-comes-next)."

def changelog(h):
    whole, number, _ = version()
    out = ["# Changelog", "", "While the first number is 0, anything may still change.", ""]
    for i, v in enumerate(h["versions"]):
        n = v.get("version")
        head = f"## {whole if n == number else n}" if n else f"## {v['name']}"
        if day(v) and n != number: head += f" ({day(v)})"
        body = one(v, head)
        if i == 0: body += [NEXT, ""]
        out += body
    return "\n".join(out).rstrip("\n") + "\n"

def save(h):
    s = json.dumps(h, ensure_ascii=False, indent=2) + "\n"
    s = re.sub(r"\[\s*(\"[^\"\\]*\")\s*\]", r"[\1]", s)   # a list of one on one line, as it is written by hand
    open(FILE + ".new", "w", encoding="utf-8").write(s); os.replace(FILE + ".new", FILE)

def main(a):
    if "--stamp" in a:
        h = read(); whole, number, build = version(); v = entry(h, number)
        if not v: fail(f"version {number} has no entry in Resources/History.json")
        v["build"] = build
        if not v.get("at"):
            v["at"] = f"{datetime.datetime.now():%Y-%m-%d}"
            v["lines"] = sum(len(open(f, encoding="utf-8").read().splitlines()) for f in glob.glob(ROOT + "/Sources/**/*.swift", recursive=True))
        order = ["version", "build", "at", "lines"]
        i = h["versions"].index(v); h["versions"][i] = {k: v[k] for k in order + [k for k in v if k not in order] if k in v}
        save(h); print(f"{number}: {v['at']}, {v.get('lines', 0):,} lines, build {build}")
    if "--public" in a:
        if os.path.exists(os.path.join(ROOT, "public")): fail("this is not the public copy")
        h = read()
        for v in h["versions"]:
            if ELSE in v: v["line"] = v.pop(ELSE)
        h["about"] = re.sub(r" 'line elsewhere'[^.]*\.", "", h["about"])
        save(h)
    if "--plist" in a:
        whole, number, build = version(); p = a[a.index("--plist") + 1]
        for k, v in (("CFBundleShortVersionString", number), ("CFBundleVersion", str(build)), ("LuarRelease", whole)):
            if subprocess.run(["/usr/libexec/PlistBuddy", "-c", f"Set :{k} {v}", p], capture_output=True).returncode: subprocess.run(["/usr/libexec/PlistBuddy", "-c", f"Add :{k} string {v}", p], check=True)
        return
    if "--write" in a:
        s = changelog(read())
        if "--check" in a:
            if not os.path.exists(LOG) or open(LOG, encoding="utf-8").read() != s: fail(os.path.relpath(LOG, ROOT), "isn't what Resources/History.json says: run scripts/history.py --write")
        else: open(LOG, "w", encoding="utf-8").write(s); print("wrote", os.path.relpath(LOG, ROOT))
    if "--notes" in a:
        h = read(); v = entry(h, version()[1])
        if not v: fail("no entry for this version")
        print("\n".join(one(v, "")[2:] + [NEXT])); return
    if "--check" in a:
        t = troubles(read(a[a.index("--in") + 1] if "--in" in a else FILE), "--dated" in a)
        if t: fail("\n  ".join(["the history of the versions isn't ready:"] + t))
        print(f"history: {version()[1]} says what it changed ({len(lines(entry(read(), version()[1])))} lines)")
    if len(a) < 1 or not a[0].startswith("--"): print(__doc__); sys.exit(2)
main(sys.argv[1:])
