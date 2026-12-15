#!/usr/bin/env python3
"""Check the logs of one self-test pass (one log per half, or one for the whole suite).

  scripts/check-selftest.py [--expect|--expect-some scripts/selftest-checks.txt] <log>...

Fails (exit 1) when a SELFTEST-* field is 0 and 0 isn't its right answer, when a log has no SELFTEST-REALPROFILE line
(the run crashed, hung or timed out), or when a check named in the --expect file printed in none of the logs (so
splitting the suite can never drop a check without anyone noticing). A check that ran but isn't in the file fails too:
add its name to scripts/selftest-checks.txt.
"""
import os
import re
import sys

# Fields that are 0 on a clean pass.
EXPECTED_ZERO = {
    "LITTLE.left", "PEEK.pinnedSameSite", "PEEK.todayOther", "PEEK.afterPromote", "PEEK.afterClose",
    "PEEK.discardedInSidebar", "ARCHIVE.stillFreshArchived", "ARCHIVE.github", "ARCHIVE.nomatch",
    "MOTION.reduceMotion", "HISTORY.matchNone", "HISTORY.afterClear", "CLEARDATA.siteAfter",
    "CLEARDATA.recentLeft", "CLEARDATA.otherAfter", "DOWNLOADS.inProgress", "DOWNLOADS.filterNone",
    "PINNED.resetCount", "PINNED.unpinCleared",
    "REALPROFILE.blockedWrites",  # nothing tried to write a preference
    "MENUBAR.leftOver",  # no command fell out of the menu bar when it was laid out like Arc's
}

# CI links the stock CEF build, which has no H.264/AAC (release builds use scripts/build-cef-codecs.sh), so there the
# codec fields may be 0. The fixtures field must still be 1: the check itself ran. Never set on the Mac.
STOCK_CEF_ZERO = {
    f"VIDEOCODECS.{k}" for k in ("mp4Type", "mseType", "mp4Played", "mp4Frames", "mp4Sound", "msePlayed",
                                  "mseFrames", "mseSound", "noError")
}
if os.environ.get("NOTARC_STOCK_CEF") == "1":
    EXPECTED_ZERO |= STOCK_CEF_ZERO

# CI's virtual Macs can't measure THUMBNAIL's main-thread budgets (5 ms to start a copy, 1 ms of a tab switch; they
# took 1.2 to 18 ms to start one where a real Mac takes under 1, Dec 2 2026): there `fast` and `switchFast` are printed
# and not judged. Every other THUMBNAIL field still counts. Never set on a Mac.
if os.environ.get("NOTARC_CI_VM") == "1":
    EXPECTED_ZERO |= {"THUMBNAIL.fast", "THUMBNAIL.switchFast"}
    # Their NSVisualEffectView has no backdrop layer (no live blur on a virtual GPU, Dec 8 2026), so the blur
    # material's share reads 0 there. The frame's own layers (frameDark, frameLight, frameThemed) are still judged.
    EXPECTED_ZERO |= {"SEETHROUGH.blurClear", "SEETHROUGH.desktopShare"}


def main(argv):
    expect, some = None, False
    if len(argv) >= 2 and argv[0] in ("--expect", "--expect-some"):
        # --expect-some: one half's logs only, so a listed check may be missing (the other half runs it).
        expect, some, argv = argv[1], argv[0] == "--expect-some", argv[2:]
    bad = 0
    seen = set()
    for path in argv:
        name = path.split("/")[-1]
        lines = [l.rstrip("\n") for l in open(path, errors="replace") if l.startswith("SELFTEST-")]
        tags = set()
        for l in lines:
            tag = l.split()[0][len("SELFTEST-"):]
            tags.add(tag)
            if tag.endswith("-DEBUG"):
                continue
            for k, v in re.findall(r"(\w+)=(\S+)", l):
                if v == "0" and f"{tag}.{k}" not in EXPECTED_ZERO:
                    print(f"FAIL {name}: {tag}.{k}=0  | {l[:200]}")
                    bad += 1
        if "REALPROFILE" not in tags:
            print(f"FAIL {name}: no SELFTEST-REALPROFILE line (the run ended early: crash, hang or timeout)")
            bad += 1
        seen |= {t for t in tags if not t.endswith("-DEBUG")}
        print(f"{name}: {len(lines)} lines, {len(tags)} checks")
    if expect:
        wanted = {l.strip() for l in open(expect) if l.strip() and not l.startswith("#")}
        for t in sorted(set() if some else wanted - seen):
            print(f"FAIL SELFTEST-{t} didn't run in any half")
            bad += 1
        for t in sorted(seen - wanted):
            print(f"FAIL SELFTEST-{t} ran but isn't in {expect.split('/')[-1]}: add it there")
            bad += 1
        print(f"{len(seen & wanted)} of {len(wanted)} checks ran")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
