#!/usr/bin/env python3
# scripts/status-line-test.py <path to mochi-status>: the helper with made-up status line input, and status lines of several kinds. Everything in a temporary folder.
import json, os, subprocess, sys, tempfile, time, shutil, signal, stat
H = sys.argv[1]
T = os.path.realpath(tempfile.mkdtemp(prefix="status-"))
ok = True
def check(name, cond, seen=""):
    global ok
    print(("PASS  " if cond else "FAIL  ") + name + ("" if cond else f"   {seen!r}")); ok = ok and bool(cond)
home = T + "/home"; conf = home + "/.claude"; proj = T + "/work/My 'odd' project"; out = T + "/limits dir"
for d in (conf, proj, out): os.makedirs(d)
now = int(time.time())
def inp(session="s1", five=(23.5, now + 7200), week=(41.2, now + 300000), worked=2300, project=None, **more):
    r = {}
    if five: r["five_hour"] = {"used_percentage": five[0], "resets_at": five[1]}
    if week: r["seven_day"] = {"used_percentage": week[0], "resets_at": week[1]}
    d = {"cwd": project or proj, "session_id": session, "session_name": "SECRET name \"q\" \\ \u00e9 \U0001F3EE", "transcript_path": "/SECRET/path.jsonl",
         "model": {"id": "claude-opus-5-6", "display_name": "Opus"}, "workspace": {"current_dir": project or proj, "project_dir": project or proj, "added_dirs": []},
         "cost": {"total_cost_usd": 0.01, "total_api_duration_ms": worked}, "context_window": {"used_percentage": 8, "current_usage": None}}
    if r: d["rate_limits"] = r
    d.update(more); return d
def run(d, env=None, raw=None, args=None, cwd=None):
    e = {"HOME": home, "PATH": "/usr/bin:/bin:/opt/homebrew/bin", "COLUMNS": "97", "LINES": "31"}; e.update(env or {})
    return subprocess.run([H] + ([out] if args is None else args), input=raw if raw is not None else json.dumps(d).encode(), capture_output=True, env=e, cwd=cwd or T)
def files(): return sorted(f for f in os.listdir(out))
def clear():
    for f in files(): os.unlink(out + "/" + f)
def settings(path, command, **k):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f: json.dump({"permissions": {"allow": ["Bash(ls:*)"]}, "statusLine": {"type": "command", "command": command, **k}}, f, indent=2)
user = conf + "/settings.json"

# nothing of their own
r = run(inp()); fs = files()
check("without a status line: only a colour reset, exit 0", (r.stdout, r.stderr, r.returncode) == (b"\033[0m", b"", 0), r)
rec = json.load(open(out + "/" + fs[0])) if fs else {}
check("the numbers are noted", len(fs) == 1 and rec.get("five") == {"used": 23.5, "resets": now + 7200} and rec["week"]["used"] == 41.2 and rec["account"] == conf and abs(rec["at"] - now) < 5, rec)
text = open(out + "/" + fs[0]).read()
# with their quotes: the name of a temporary folder can hold any two letters
check("nothing else of the input is kept", "SECRET" not in text and '"s1"' not in text and "'odd'" not in text and set(rec) == {"v", "account", "at", "claude", "worked", "five", "week"} and rec["claude"] == os.getpid(), text)
check("only the owner can read it", stat.S_IMODE(os.stat(out + "/" + fs[0]).st_mode) == 0o600)

# when numbers are new
f = out + "/" + fs[0]; os.utime(f, (1, 1))
run(inp()); check("the same again writes nothing", os.stat(f).st_mtime == 1)
run(inp(five=None)); check("a window that has only gone writes nothing", os.stat(f).st_mtime == 1)
run(inp(five=None, week=None)); check("no numbers write nothing", os.stat(f).st_mtime == 1)
run(inp(worked=2900)); check("worked since: new", os.stat(f).st_mtime != 1)
os.utime(f, (1, 1)); run(inp(worked=2900, five=(24, now + 7200))); check("another number: new", os.stat(f).st_mtime != 1 and json.load(open(f))["five"]["used"] == 24)
run(inp(session="after-clear", worked=0, five=(24, now + 7200))); check("after /clear: numbers from the session before are no news", len(files()) == 1)
subprocess.run(["/bin/sh", "-c", f"'{H}' '{out}'; true"], input=json.dumps(inp(session="after-clear", worked=0, five=(24, now + 7200))).encode(), env={"HOME": home, "PATH": "/usr/bin:/bin"}, capture_output=True); check("also through a shell", len(files()) == 1)
one = "import subprocess,sys; subprocess.run([sys.argv[1], sys.argv[2]], input=sys.stdin.buffer.read())"
subprocess.run([sys.executable, "-c", one, H, out], input=json.dumps(inp(session="fresh", worked=0, five=(24, now + 7200))).encode(), env={"HOME": home, "PATH": "/usr/bin:/bin"}, capture_output=True); check("a Claude that has just started brings new ones", len(files()) == 2)
os.unlink(out + "/" + [x for x in files() if out + "/" + x != f][0])
os.utime(f, (1, 1)); subprocess.run([sys.executable, "-c", one, H, out], input=json.dumps(inp(worked=2900, five=(24, now + 7200))).encode(), env={"HOME": home, "PATH": "/usr/bin:/bin"}, capture_output=True); check("a resumed session too", os.stat(f).st_mtime != 1)
run(inp(session="s2")); check("each session has its own file", len(files()) == 2)
clear()
run(inp(), env={"CLAUDE_CONFIG_DIR": T + "/acc/zwei \"x\""}); check("another account by its configuration folder", json.load(open(out + "/" + files()[0]))["account"] == T + "/acc/zwei \"x\"")
clear()

# their status lines
settings(user, r"""printf '\033[32mgreen\033[0m é 🏮\n\033]8;;https://example.com\a two\033]8;;\a\n\n  last without newline'""")
r = run(inp()); check("colours, several lines, links, no newline at the end", r.stdout == "\033[32mgreen\033[0m é 🏮\n\033]8;;https://example.com\a two\033]8;;\a\n\n  last without newline".encode() and r.returncode == 0, r)
settings(user, "cat"); d = inp(); raw = json.dumps(d, ensure_ascii=False, indent=1).encode() + b"\n"
r = run(d, raw=raw); check("the same input, byte for byte", r.stdout == raw)
big = json.dumps(inp(workspace={"project_dir": proj, "added_dirs": ["/x" * 100] * 3000})).encode()
r = run(None, raw=big); check(f"also {len(big)//1024} KB of it", r.stdout == big, len(r.stdout))
settings(user, "true"); r = run(None, raw=big); check("a line that doesn't read its input", r.returncode == 0)
settings(user, "echo out; echo err >&2; exit 3"); r = run(inp()); check("its exit code and stderr", (r.stdout, r.stderr, r.returncode) == (b"out\n", b"err\n", 3), r)
settings(user, 'echo "$COLUMNS $LINES $HOME $PWD"'); r = run(inp(), cwd=proj); check("its surroundings", r.stdout.decode() == f"97 31 {home} {proj}\n", r)
settings(user, "jq -r '\"[\\(.model.display_name)] \\(.context_window.used_percentage // 0)% context\"'"); r = run(inp()); check("the example from the documentation", r.stdout == b"[Opus] 8% context\n", r)
os.makedirs(home + "/bin", exist_ok=True); open(home + "/bin/line.sh", "w").write("#!/bin/bash\ninput=$(cat)\necho \"script ${#input}\"\n"); os.chmod(home + "/bin/line.sh", 0o755)
settings(user, "~/bin/line.sh"); r = run(inp()); check("a script by ~", r.stdout == f"script {len(json.dumps(inp()))}\n".encode(), r)
settings(user, "/nowhere/line.sh"); r = run(inp()); check("one that isn't there fails as it would", r.returncode == 127 and r.stdout == b"", r)
settings(user, "sleep 0.4; echo slow"); t = time.time(); r = run(inp()); check("a slow one takes its own time", r.stdout == b"slow\n" and 0.4 <= time.time() - t < 0.7, time.time() - t)
settings(user, "exec sleep 30"); p = subprocess.Popen([H, out], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env={"HOME": home, "PATH": "/usr/bin:/bin"}); p.stdin.write(json.dumps(inp()).encode()); p.stdin.close(); time.sleep(0.3)
name = subprocess.run(["ps", "-o", "comm=", "-p", str(p.pid)], capture_output=True, text=True).stdout.strip(); p.terminate(); check("cancelled: the process is theirs and ends at once", "sleep" in name and p.wait(2) == -signal.SIGTERM, name)
settings(user, f"'{H}' '{out}'"); t = time.time(); r = run(inp()); check("a line that is this helper itself ends", r.stdout == b"\033[0m" and r.returncode == 0 and time.time() - t < 1)

# whose line
settings(user, "echo user"); check("their own", run(inp()).stdout == b"user\n")
settings(proj + "/.claude/settings.json", "echo shared"); check("the project's shared one before it", run(inp()).stdout == b"shared\n")
settings(proj + "/.claude/settings.local.json", "echo local"); check("the project's local one first", run(inp()).stdout == b"local\n")
open(proj + "/.claude/settings.local.json", "w").write('{"statusLine": {"type": "command", "command": "echo broken",}}'); check("a broken file counts for nothing", run(inp()).stdout == b"shared\n")
open(proj + "/.claude/settings.local.json", "w").write('{"statusLine": {"padding": 3}}'); check("nor one without a command", run(inp()).stdout == b"shared\n")
os.unlink(proj + "/.claude/settings.local.json"); os.mkfifo(proj + "/.claude/settings.local.json"); t = time.time(); check("a pipe in a file's place doesn't hold it up", run(inp()).stdout == b"shared\n" and time.time() - t < 1)
shutil.rmtree(proj + "/.claude")
other = T + "/acc/two"; settings(other + "/settings.json", "echo two"); check("another account's own", run(inp(), env={"CLAUDE_CONFIG_DIR": other}).stdout == b"two\n")
repo = T + "/repo"; os.makedirs(repo + "/sub/deep"); git = lambda *a: subprocess.run(["git", "-c", "user.name=x", "-c", "user.email=x@x", *a], cwd=repo, capture_output=True, check=True)
git("init", "-q"); git("commit", "-q", "--allow-empty", "-m", "x"); git("worktree", "add", "-q", T + "/tree")
settings(repo + "/.claude/settings.local.json", "echo root")
check("in a folder of a repository: the local one at its root", run(inp(project=repo + "/sub/deep")).stdout == b"root\n")
check("in a worktree: the main checkout's", run(inp(project=T + "/tree")).stdout == b"root\n", run(inp(project=T + "/tree")))
open(user, "w").write('\ufeff{"a":"\\ud83c\\udfee","statusLine":{"command":"printf \'%s\' \\"\\u00e9\\ud83c\\udfee\\\\t|\\"","type":"command"}}'); check("escapes in the settings", run(inp()).stdout.decode().startswith("é🏮"), run(inp()).stdout)

# odd input and places
settings(user, "cat | wc -c")
for name, raw in [("empty", b""), ("cut off", json.dumps(inp()).encode()[:200]), ("not JSON", b"hello"), ("deep", b"[" * 100000), ("a list", b"[1,2]")]:
    n = len(files()); r = run(None, raw=raw, cwd=proj); check(f"input that is {name}: nothing noted, their line still runs", int(r.stdout or b"-1") == len(raw) and len(files()) == n, r)
r = run(inp(), args=[T + "/gone"]); check("a folder that is gone: their line still runs", r.returncode == 0 and r.stdout.strip() != b"" and not os.path.exists(T + "/gone"))
os.chmod(out, 0o500); r = run(inp(session="ro")); check("a folder it may not write: the same, quietly", r.returncode == 0 and r.stderr == b""); os.chmod(out, 0o700)
r = run(inp(session="odd", five=("23", "x"), week=None)); check("numbers that aren't numbers are left out", r.returncode == 0)
clear(); ps = [subprocess.Popen([H, out], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, env={"HOME": home, "PATH": "/usr/bin:/bin"}) for _ in range(40)]
for i, p in enumerate(ps): p.stdin.write(json.dumps(inp(session=f"p{i % 4}", worked=100 + i)).encode()); p.stdin.close()
for p in ps: p.wait()
check("forty at once: whole files, no drafts left", len(files()) == 4 and all(json.load(open(out + "/" + f))["v"] == 1 for f in files()), files())

# how long
os.unlink(user); raw = json.dumps(inp()).encode()
def times(cmd, n=200):
    a = []
    for _ in range(n):
        t = time.perf_counter(); subprocess.run(cmd, input=raw, stdout=subprocess.DEVNULL, env={"HOME": home, "PATH": "/usr/bin:/bin"}); a.append((time.perf_counter() - t) * 1000)
    a.sort(); return a[n // 2], a[int(n * .95)]
print("time, median and 95%%: /usr/bin/true %.1f/%.1f ms, helper alone %.1f/%.1f ms" % (*times(["/usr/bin/true"]), *times([H, out])))
settings(user, "true"); print("  their line `true` through sh %.1f/%.1f ms, through the helper %.1f/%.1f ms" % (*times(["/bin/sh", "-c", "true"]), *times([H, out])))
shutil.rmtree(T); print("ALL PASS" if ok else "SOME FAILED"); sys.exit(0 if ok else 1)
