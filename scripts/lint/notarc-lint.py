#!/usr/bin/env python3
"""NotArc's own lint rules: product rules a generic linter can't know.

Each rule has an id, a one-line WHY and a FIX an agent can follow word for word. Existing violations are counted in
scripts/lint/baseline.json as {"<rule>|<file>": count}; a count may only go down.

  scripts/lint/notarc-lint.py                    # check the tree
  scripts/lint/notarc-lint.py --update           # after paying debt down: lower the baseline (never raises it)
  scripts/lint/notarc-lint.py --verify-base REF  # fail if the baseline grew compared with REF (CI: the PR's base)
  scripts/lint/notarc-lint.py --prove            # canaries: every rule blocks a planted violation
  scripts/lint/notarc-lint.py --seed             # one time, when the baseline is first made
"""
import json
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BASELINE = "scripts/lint/baseline.json"
CODE_EXT = (".mm", ".m", ".h", ".cc", ".cpp", ".c", ".swift")

# file-length: one file, one area. main.mm and main_window.mm grew to 9,000 and 20,000 lines; every change there can
# break something far away. Files already past the limit are in the baseline and may only shrink.
MAX_LINES = 1500

# keychain-scope: the only files reviewed to read or write the user's Keychain. arc_cookies.mm reads Arc's "Arc Safe
# Storage" item for the one-time import; password_store.mm keeps NotArc's own "NotArc Safe Storage" key;
# arc_import.mm drives the import. Test runs never touch the Keychain (--use-mock-keychain, in-memory keys).
KEYCHAIN_FILES = {"app/arc_cookies.mm", "app/arc_cookies.h", "app/arc_import.mm", "app/arc_import.h",
                  "app/password_store.mm", "app/password_store.h"}
KEYCHAIN_CALL = re.compile(r"\b(SecItem\w+|SecKeychain\w+|SecAccessControl\w+)\s*\(")

# broad-kill: test and build scripts share the Mac with the person's own NotArc and Arc, and with other test runs.
BROAD_KILL = re.compile(r"(^|[\s;&|(`])(pkill|killall)\b|kill[^\n#]*\$\(\s*pgrep\s+-f")
SCRIPT_DIRS = ("scripts/", ".github/", ".githooks/")

# silent-tests: every test launch is silent and off the real camera and microphone (main.mm adds the switches itself).
SILENT_SWITCHES = ("args.push_back(muteAudio);", "args.push_back(fakeDevices);")
SOUND_CMD = re.compile(r"(^|[\s;&|(`])(afplay|say)\s")

RULES = {
    "file-length": (
        f"a file in app/ stays under {MAX_LINES} lines; one file per area keeps a change from breaking something far "
        "away.",
        "put the new code in a new file for its area (e.g. app/<area>.mm, or a category such as "
        "app/main_window_<area>.mm with its declarations in a header), add it to CMakeLists.txt, and keep the old file "
        "at or under its count in scripts/lint/baseline.json. After a file shrinks, run "
        "`scripts/lint/notarc-lint.py --update`.",
    ),
    "keychain-scope": (
        "only the reviewed files read or write the user's Keychain (SecItem*, SecKeychain*, SecAccessControl*).",
        "move the call into app/password_store.mm (NotArc's own items) or app/arc_cookies.mm (Arc's import) and call "
        "their helpers. A new file that truly needs it goes into KEYCHAIN_FILES in scripts/lint/notarc-lint.py, with "
        "the reason, in its own reviewed pull request.",
    ),
    "broad-kill": (
        "scripts never kill by name or pattern (pkill, killall, kill $(pgrep -f ...)): that can kill the person's own "
        "NotArc in /Applications, their Arc, or another test run.",
        "keep the pid you started (`\"$BIN\" ... & pid=$!`), then `kids=$(pgrep -P \"$pid\"); kill -9 \"$pid\" $kids`.",
    ),
    "silent-tests": (
        "test runs never play sound or open the real camera or microphone.",
        "keep `args.push_back(muteAudio);` and `args.push_back(fakeDevices);` in app/main.mm's test-run switches, and "
        "never play sound from a script (afplay, say).",
    ),
}


def tracked_files(root):
    out = subprocess.run(["git", "ls-files", "-z"], cwd=root, capture_output=True, text=True, check=True).stdout
    return [p for p in out.split("\0") if p and os.path.isfile(os.path.join(root, p))]


def read(root, path):
    with open(os.path.join(root, path), encoding="utf-8", errors="replace") as f:
        return f.read()


def scan(root, files=None):
    """{"rule|file": count} for every violation in the tree, plus [(rule, file, line, text)] for messages."""
    files = files if files is not None else tracked_files(root)
    counts, hits = {}, []

    def hit(rule, path, line, text, n=1):
        counts[f"{rule}|{path}"] = counts.get(f"{rule}|{path}", 0) + n
        hits.append((rule, path, line, text))

    for path in files:
        is_code = path.startswith("app/") and path.endswith(CODE_EXT)
        is_script = path.startswith(SCRIPT_DIRS) or path == "Makefile"
        if not (is_code or is_script):
            continue
        text = read(root, path)
        lines = text.splitlines()
        if is_code and len(lines) > MAX_LINES:
            # Counted as the number of lines, so the baseline is the file's size and it may only shrink.
            hit("file-length", path, len(lines), f"{len(lines)} lines (limit {MAX_LINES})", n=len(lines))
        if is_code and path not in KEYCHAIN_FILES:
            for i, l in enumerate(lines, 1):
                m = KEYCHAIN_CALL.search(l)
                if m and not l.lstrip().startswith("//"):
                    hit("keychain-scope", path, i, m.group(1))
        if is_script and not path.startswith("scripts/lint/"):
            for i, l in enumerate(lines, 1):
                code = l.split("#", 1)[0] if not path.endswith((".py",)) else l
                if BROAD_KILL.search(code):
                    hit("broad-kill", path, i, l.strip())
                if SOUND_CMD.search(code):
                    hit("silent-tests", path, i, l.strip())
    main = "app/main.mm"
    if main in files:
        text = read(root, main)
        for s in SILENT_SWITCHES:
            if s not in text:
                hit("silent-tests", main, 0, f"missing {s}")
    return counts, hits


def load_baseline(root):
    p = os.path.join(root, BASELINE)
    if not os.path.exists(p):
        return {}
    with open(p) as f:
        return json.load(f)


def save_baseline(root, data):
    with open(os.path.join(root, BASELINE), "w") as f:
        json.dump(dict(sorted(data.items())), f, indent=2)
        f.write("\n")


def check(root, files=None, quiet=False):
    counts, hits = scan(root, files)
    baseline = load_baseline(root)
    over = {k: v for k, v in counts.items() if v > baseline.get(k, 0)}
    if not over:
        if not quiet:
            debt = sum(1 for k in baseline)
            print(f"notarc-lint: ok ({len(RULES)} rules; {debt} baselined item(s) may only shrink)")
        return 0
    if quiet:
        return 1
    for key, n in sorted(over.items()):
        rule, path = key.split("|", 1)
        was = baseline.get(key, 0)
        lines = [h for h in hits if h[0] == rule and h[1] == path]
        where = ", ".join(f"line {h[2]}: {h[3]}" for h in lines[:5]) if rule != "file-length" else lines[0][3]
        print(f"LINT {rule}: {path}: {where}" + (f" (baseline {was})" if was else ""), file=sys.stderr)
        why, fix = RULES[rule]
        print(f"  WHY: {why}", file=sys.stderr)
        print(f"  FIX: {fix}", file=sys.stderr)
    return 1


def update(root):
    counts, _ = scan(root)
    baseline = load_baseline(root)
    new = {k: min(v, counts[k]) for k, v in baseline.items() if k in counts}
    save_baseline(root, new)
    print(f"notarc-lint --update: {len(baseline)} -> {len(new)} item(s); nothing raised")
    return 0


def seed(root):
    """One time only: write today's violations as the starting baseline."""
    if os.path.exists(os.path.join(root, BASELINE)):
        print(f"notarc-lint --seed: {BASELINE} exists; use --update (it only lowers counts)", file=sys.stderr)
        return 1
    counts, _ = scan(root)
    save_baseline(root, counts)
    print(f"notarc-lint --seed: wrote {len(counts)} item(s) to {BASELINE}")
    return 0


def verify_base(root, ref):
    try:
        old = json.loads(subprocess.run(["git", "show", f"{ref}:{BASELINE}"], cwd=root, capture_output=True,
                                        text=True, check=True).stdout)
    except subprocess.CalledProcessError:
        print(f"notarc-lint --verify-base: no {BASELINE} at {ref} yet, nothing to compare")
        return 0
    grew = {k: v for k, v in load_baseline(root).items() if v > old.get(k, 0)}
    if grew:
        for k, v in sorted(grew.items()):
            print(f"LINT baseline-grew: {k}: {old.get(k, 0)} at {ref}, {v} now", file=sys.stderr)
        print("  WHY: the baseline only goes down; raising it hides new debt instead of fixing it.", file=sys.stderr)
        print("  FIX: revert the baseline change and fix the code (see the rule's FIX).", file=sys.stderr)
        return 1
    print(f"notarc-lint --verify-base: ok (baseline did not grow compared with {ref})")
    return 0


def prove():
    """Plant one violation per rule in a throwaway tree; each must block, and the clean tree must pass."""
    failures = []
    with tempfile.TemporaryDirectory() as tmp:
        os.makedirs(os.path.join(tmp, "app"))
        os.makedirs(os.path.join(tmp, "scripts", "lint"))
        clean = {
            "app/main.mm": "static char muteAudio[] = \"--mute-audio\";\nargs.push_back(muteAudio);\n"
                           "args.push_back(fakeDevices);\n",
            "app/password_store.mm": "OSStatus st = SecItemAdd(q, NULL);\n",
            "app/big.mm": "x\n" * (MAX_LINES + 10),
            "scripts/run.sh": "\"$BIN\" --selftest & pid=$!\nkids=$(pgrep -P \"$pid\"); kill -9 \"$pid\" $kids\n",
        }
        planted = {
            "file-length": ("app/big.mm", "x\n" * (MAX_LINES + 11)),
            "keychain-scope": ("app/settings.mm", "SecItemCopyMatching(q, &r);\n"),
            "broad-kill": ("scripts/run.sh", "pkill -9 -f \"NotArc Helper\"\n"),
            "silent-tests": ("app/main.mm", "args.push_back(fakeDevices);\n"),
        }

        def write(files):
            for p, t in files.items():
                with open(os.path.join(tmp, p), "w") as f:
                    f.write(t)

        write(clean)
        files = sorted(clean)
        save_baseline(tmp, {"file-length|app/big.mm": MAX_LINES + 10})
        if check(tmp, files, quiet=True) != 0:
            failures.append("the clean tree (with a baselined long file) did not pass")
        for rule, (path, text) in planted.items():
            write(clean)
            write({path: text})
            if check(tmp, sorted(set(files) | {path}), quiet=True) == 0:
                failures.append(f"{rule}: a planted violation did not block")
        write(clean)
        for text in ("killall NotArc\n", "kill $(pgrep -f Arc)\n"):
            write({"scripts/run.sh": text})
            if check(tmp, files, quiet=True) == 0:
                failures.append(f"broad-kill: {text.strip()!r} did not block")
    if failures:
        for f in failures:
            print(f"PROVE FAILED: {f}", file=sys.stderr)
        return 1
    print(f"notarc-lint --prove: ok (each of the {len(RULES)} rules blocked its canary)")
    return 0


def main(argv):
    if "--prove" in argv:
        return prove()
    if "--seed" in argv:
        return seed(ROOT)
    if "--update" in argv:
        return update(ROOT)
    if "--verify-base" in argv:
        return verify_base(ROOT, argv[argv.index("--verify-base") + 1])
    return check(ROOT)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
