#!/usr/bin/env python3
"""Formatting check for the lines you changed, never the whole file.

WHY: app/ was written before NotArc had a formatter. Reformatting it all at once (about 12,000 lines) would bury every
real change in style churn and break every open branch, so .clang-format applies to new and changed lines only. Old
code gets formatted when someone edits it.

  scripts/lint/check-format.py                 # changes since the merge base with origin/main (what CI checks)
  scripts/lint/check-format.py --base <ref>    # changes since <ref>
  scripts/lint/check-format.py --staged        # staged changes (the pre-commit hook)
  scripts/lint/check-format.py --fix [...]     # format exactly those lines in place (nothing else moves)
  scripts/lint/check-format.py --prove         # canary: an unformatted changed line blocks, old lines don't

Needs clang-format (CI pins the version in .github/workflows/ci.yml; `pip install clang-format==<that version>` or
`brew install clang-format`). FIX: run the same command with --fix, review the diff, re-add the files.
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

EXTENSIONS = (".mm", ".m", ".h", ".cc", ".cpp", ".c")
ROOTS = ("app/",)  # only NotArc's own code; third_party/ is someone else's style
PINNED = "23.1.5"  # keep in step with .github/workflows/ci.yml


def git(*args, cwd=None):
    return subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, check=True).stdout


def clang_format():
    exe = os.environ.get("CLANG_FORMAT") or shutil.which("clang-format")
    if not exe:
        print("check-format: clang-format is not installed.", file=sys.stderr)
        print(f"FIX: pip install clang-format=={PINNED} (or brew install clang-format), then run this again.",
              file=sys.stderr)
        sys.exit(2)
    return exe


def changed_ranges(diff_args, cwd=None):
    """{path: [(first, last), ...]} for added or changed lines, from `git diff -U0`."""
    out = git("diff", "-U0", "--no-color", "--no-ext-diff", "--diff-filter=ACMR", *diff_args, cwd=cwd)
    ranges, path = {}, None
    for line in out.splitlines():
        if line.startswith("+++ "):
            name = line[4:]
            path = name[2:] if name.startswith("b/") else None
            if path and not (path.startswith(ROOTS) and path.endswith(EXTENSIONS)):
                path = None
        elif path and line.startswith("@@"):
            m = re.match(r"@@ -\S+ \+(\d+)(?:,(\d+))? @@", line)
            if not m:
                continue
            first, count = int(m.group(1)), int(m.group(2) or "1")
            if count:
                ranges.setdefault(path, []).append((first, first + count - 1))
    return ranges


def file_text(path, staged, cwd=None):
    if staged:
        return git("show", f":{path}", cwd=cwd)
    with open(os.path.join(cwd or ".", path), encoding="utf-8", errors="surrogateescape") as f:
        return f.read()


def check(ranges, staged=False, fix=False, cwd=None, quiet=False):
    exe, bad = clang_format(), []
    style = os.path.join(cwd or git("rev-parse", "--show-toplevel").strip(), ".clang-format")
    for path, spans in sorted(ranges.items()):
        lines = [f"--lines={a}:{b}" for a, b in spans]
        if fix:
            subprocess.run([exe, f"--style=file:{style}", "-i", *lines, path], cwd=cwd, check=True)
            continue
        src = file_text(path, staged, cwd)
        out = subprocess.run([exe, f"--style=file:{style}", f"--assume-filename={path}", *lines], input=src,
                             capture_output=True, text=True, cwd=cwd, errors="surrogateescape")
        if out.returncode != 0:
            print(out.stderr, file=sys.stderr)
            return 2
        if out.stdout != src:
            bad.append(path)
    if fix:
        if not quiet:
            print(f"check-format: formatted the changed lines of {len(ranges)} file(s)")
        return 0
    if bad:
        if quiet:
            return 1
        for path in bad:
            print(f"FORMAT: {path}: changed lines don't follow .clang-format", file=sys.stderr)
        print("WHY: new and changed lines follow .clang-format, so reviews show logic, not style.", file=sys.stderr)
        print("FIX: run the same command with --fix (it formats only the lines you changed), check the diff, "
              "and re-add the files.", file=sys.stderr)
        return 1
    if not quiet:
        print(f"check-format: ok ({sum(len(s) for s in ranges.values())} changed range(s) in {len(ranges)} file(s))")
    return 0


def default_base():
    for ref in ("origin/main", "main"):
        try:
            return git("merge-base", "HEAD", ref).strip()
        except subprocess.CalledProcessError:
            continue
    sys.exit("check-format: no origin/main or main to compare with; pass --base <ref>")


def prove():
    """Canary: in a throwaway repo, an unformatted NEW line blocks; the same style in OLD lines doesn't."""
    root = git("rev-parse", "--show-toplevel").strip()
    with tempfile.TemporaryDirectory() as tmp:
        run = lambda *a: subprocess.run(["git", *a], cwd=tmp, check=True, capture_output=True)
        run("init", "-q", "-b", "main")
        run("config", "user.email", "canary@example.invalid")
        run("config", "user.name", "canary")
        run("config", "commit.gpgsign", "false")
        shutil.copy(os.path.join(root, ".clang-format"), tmp)
        os.makedirs(os.path.join(tmp, "app"))
        old = "int  old_style( int a ){return a;}\n"  # badly formatted, but already on main
        with open(os.path.join(tmp, "app", "canary.mm"), "w") as f:
            f.write(old)
        run("add", ".")
        run("commit", "-q", "-m", "base")
        base = git("rev-parse", "HEAD", cwd=tmp).strip()
        with open(os.path.join(tmp, "app", "canary.mm"), "a") as f:
            f.write("int new_ok(int a) { return a; }\n")
        if check(changed_ranges([base], cwd=tmp), cwd=tmp, quiet=True) != 0:
            print("PROVE FAILED: old unformatted lines were checked; only changed lines may be", file=sys.stderr)
            return 1
        with open(os.path.join(tmp, "app", "canary.mm"), "a") as f:
            f.write("int  new_bad( int a ){return a;}\n")
        if check(changed_ranges([base], cwd=tmp), cwd=tmp, quiet=True) != 1:
            print("PROVE FAILED: an unformatted new line did not block", file=sys.stderr)
            return 1
        check(changed_ranges([base], cwd=tmp), fix=True, cwd=tmp, quiet=True)
        with open(os.path.join(tmp, "app", "canary.mm")) as f:
            text = f.read()
        if not text.startswith(old) or "int  new_bad" in text:
            print("PROVE FAILED: --fix must format only the changed lines", file=sys.stderr)
            return 1
        run("add", ".")  # staged mode reads the index
        with open(os.path.join(tmp, "app", "canary.mm"), "a") as f:
            f.write("int  unstaged( int a ){return a;}\n")
        if check(changed_ranges(["--cached", base], cwd=tmp), staged=True, cwd=tmp, quiet=True) != 0:
            print("PROVE FAILED: --staged must read the staged copy, not the working file", file=sys.stderr)
            return 1
    print("check-format --prove: ok (a new unformatted line blocks; old lines and unstaged edits don't)")
    return 0


def main(argv):
    if "--prove" in argv:
        return prove()
    fix, staged = "--fix" in argv, "--staged" in argv
    if staged:
        diff_args = ["--cached"]
    elif "--base" in argv:
        diff_args = [git("merge-base", "HEAD", argv[argv.index("--base") + 1]).strip()]
    else:
        diff_args = [default_base()]
    os.chdir(git("rev-parse", "--show-toplevel").strip())
    return check(changed_ranges(diff_args), staged=staged and not fix, fix=fix)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
