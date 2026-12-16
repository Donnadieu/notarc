#!/usr/bin/env python3
"""Runs a ci run's dropped halves again when GitHub never gave them a Mac (.github/workflows/runner-retry.yml).

GitHub's macOS arm64 pool is short (Dec 2026). A half can wait 15 minutes and then be dropped: "The job was not
acquired by Runner of type hosted even after multiple attempts", conclusion cancelled, 0 steps, no runner. No test ran,
yet the `selftest` job then fails ("a half failed", and the dropped half's checks are missing), and main turns red
(main's runs 49761572991 and 49766518078, Dec 16 2026). This runs such a run's failed jobs again (the same run, a new
attempt), at most twice (attempt 3 is the last). The `selftest` job is run again with them, as it needs every half.

A run where any half really ran and ended badly (a red check, the 3-minute guard, a timeout) is never run again: that
is a real red, for a person to read. So is a `selftest` job that failed while every half got a runner.

    scripts/runner-retry.py <run id> [--dry-run]   (GH_REPO=owner/name; uses gh, each call capped at 60 s)
    scripts/runner-retry.py --check                (the rule's own checks, no network)
"""
import json
import os
import subprocess
import sys

MAX_ATTEMPTS = 3  # the first run plus two more
BAD = ("failure", "cancelled", "timed_out")
SUMMARY = "selftest"  # the job that needs every half (ci.yml)


def never_acquired(job):
    """A job GitHub never gave a runner: no runner name and no steps."""
    return not (job.get("runner_name") or "") and not job.get("steps")


def decide(run, jobs):
    """(run it again?, why) for one completed run and its jobs as the GitHub API gives them."""
    if run.get("conclusion") != "failure":
        return False, "the run is %s, not failed" % run.get("conclusion")
    bad = [j for j in jobs if j.get("conclusion") in BAD]
    dropped = [j for j in bad if never_acquired(j)]
    # The summary job fails whenever a half was dropped; it is judged again in the new attempt.
    real = [j for j in bad if not never_acquired(j) and not (dropped and j.get("name") == SUMMARY)]
    if real:
        return False, "a job ran and ended badly: " + ", ".join("%s (%s)" % (j["name"], j["conclusion"]) for j in real)
    if not dropped:
        return False, "no job was dropped"
    attempt = int(run.get("run_attempt") or 1)
    if attempt >= MAX_ATTEMPTS:
        return False, "attempt %d of %d was dropped too: left red" % (attempt, MAX_ATTEMPTS)
    names = ", ".join(j["name"] for j in dropped)
    return True, "never got a runner: %s (attempt %d of %d next)" % (names, attempt + 1, MAX_ATTEMPTS)


def check():
    """The rule on the shapes GitHub gave on Dec 16 2026."""
    ran = lambda name, c: {"name": name, "conclusion": c, "runner_name": "GitHub Actions 1", "steps": [{}] * 16}
    gone = lambda name: {"name": name, "conclusion": "cancelled", "runner_name": "", "steps": []}
    failed = {"conclusion": "failure", "run_attempt": 1}
    cases = [
        # 49761572991: two halves dropped, parity green, the summary failed for them -> again
        (failed, [gone("selftest (parts 1 and 2)"), gone("selftest (parts 3 and 4)"),
                  ran("selftest (Arc parity)", "success"), ran(SUMMARY, "failure")], True),
        # 49798935216 attempt 2: one half dropped but another ran and failed (3-minute guard) -> real red
        (failed, [gone("selftest (Arc parity)"), gone("selftest (parts 1 and 2)"),
                  ran("selftest (parts 3 and 4)", "failure"), ran(SUMMARY, "failure")], False),
        # 49788541725: every half ran, one failed a check -> real red
        (failed, [ran("selftest (parts 1 and 2)", "failure"), ran("selftest (parts 3 and 4)", "success"),
                  ran("selftest (Arc parity)", "success"), ran(SUMMARY, "failure")], False),
        # every half green, the summary failed (a check didn't run anywhere) -> real red
        (failed, [ran("selftest (parts 1 and 2)", "success"), ran("selftest (parts 3 and 4)", "success"),
                  ran("selftest (Arc parity)", "success"), ran(SUMMARY, "failure")], False),
        # dropped again on the last attempt -> left red
        ({"conclusion": "failure", "run_attempt": 3}, [gone("selftest (parts 1 and 2)"), ran(SUMMARY, "failure")], False),
        # a green run -> nothing
        ({"conclusion": "success", "run_attempt": 1}, [ran(SUMMARY, "success")], False),
    ]
    bad = 0
    for i, (run, jobs, want) in enumerate(cases, 1):
        got, why = decide(run, jobs)
        print("%s case %d: %s (%s)" % ("ok  " if got == want else "FAIL", i, "again" if got else "left", why))
        bad += got != want
    return 1 if bad else 0


def gh(*args):
    out = subprocess.run(["gh", "api", *args], capture_output=True, text=True, timeout=60, check=True)
    return json.loads(out.stdout) if out.stdout.strip() else None


def main(argv):
    if argv[:1] == ["--check"]:
        return check()
    if not argv or not argv[0].isdigit():
        print(__doc__)
        return 2
    run_id, dry = argv[0], "--dry-run" in argv
    repo = os.environ["GH_REPO"]
    run = gh("repos/%s/actions/runs/%s" % (repo, run_id))
    attempt = run.get("run_attempt") or 1
    jobs = gh("repos/%s/actions/runs/%s/attempts/%s/jobs?per_page=100" % (repo, run_id, attempt))
    again, why = decide(run, jobs.get("jobs", []))
    print("%s run %s (%s): %s" % ("run again:" if again else "left alone:", run_id, run.get("name"), why))
    if again and not dry:
        gh("-X", "POST", "repos/%s/actions/runs/%s/rerun-failed-jobs" % (repo, run_id))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
