# NotArc: notes for coding agents

NotArc is a free, MIT-licensed macOS browser that keeps the way Arc works: sidebar, Spaces, command bar, split view,
Little Window, auto-archive. It is Objective-C++ (AppKit) on top of CEF (Chromium), built with CMake and Ninja.
[README.md](README.md) is for users, [CONTRIBUTING.md](CONTRIBUTING.md) for people. This file is the map and the rules
for a coding agent (Claude Code reads it through [CLAUDE.md](CLAUDE.md)).

## Commands

| Command | What it does |
|---|---|
| `make hooks` | One time per clone: turns on `.githooks/pre-commit` (the same checks as `make check`, on what you commit) |
| `make check` | Fast guardrails, no build: formatting of changed lines, NotArc's lint rules, their canaries, the baseline ratchet. CI runs it as the `lint` job |
| `make format` | Formats exactly the lines you changed since `origin/main` (never whole files) |
| `make build` | `cmake -G Ninja -DCMAKE_BUILD_TYPE=Release -S . -B build && ninja -C build` (needs `third_party/cef`, see CONTRIBUTING.md) |
| `make test` | The hidden self-test suite, 4 parts side by side, under 3 minutes: `scripts/selftest.sh build/Release/NotArc.app` |
| `make test-relaunch` | Quit or crash with tabs open, start again, one window comes back (`scripts/test-relaunch.sh`, about 40 s) |
| `NOTARC_SELFTEST_ONLY=<name>` | Runs one check alone (e.g. `pagefit`, `pagelock`, `favdrag`, `relaunch`); see `app/main.mm` |
| `scripts/test-session-restore.sh` | Crash and session restore end to end (when you change saving, launching or quitting) |
| `scripts/test-update.sh` | Updater end to end on a throwaway copy (when you change `app/updater.mm`) |

## Map

| Where | What |
|---|---|
| `app/main.mm` | Startup, menus, shortcuts, test-run switches and the self-test driver |
| `app/main_window.mm`, `app/main_window.h` | The browser window: sidebar, Spaces, tabs, command bar, split view, Peek, toolbar, themes |
| `app/browser_client.mm` | CEF callbacks: titles, loading, links and popups, downloads, media, permissions, crashes |
| `app/chrome_page.mm` | Chrome-style pages (each page its own CEF window); `ForgetChromeSessions` keeps restore NotArc's own |
| `app/*_store.mm` | Saving: sidebar, archive, history, Boost, passwords (`password_store.mm`) |
| `app/arc_import.mm`, `app/arc_cookies.mm`, `app/arc_*.mm` | One-time import of a user's Arc data (reads only) |
| `app/updater.mm` | Update check, download, SHA-256 check, install |
| `app/test_isolation.mm` | Keeps test runs off the real profile; `SELFTEST-REALPROFILE` fails if real data changed |
| `app/*_selftests.mm` | Self-test checks by area (tabs, menus, history, downloads, split, command bar, window and sidebar) |
| `app/visual_shots.mm` | `--visual-shots=<plan>`: renders the window off screen to PNGs |
| `scripts/selftest.sh`, `scripts/check-selftest.py`, `scripts/selftest-checks.txt` | Test runner, line checker, the list of checks that must run |
| `scripts/lint/` | `check-format.py` (changed lines only), `notarc-lint.py` (NotArc's rules), `baseline.json` (debt that may only shrink) |
| `scripts/package.sh` | Builds the signed, notarized app and dmg for a release |
| `.github/workflows/ci.yml` | CI: `lint`, then the self-test parts on macOS, then `selftest` checks they all passed |
| `docs/feature-parity.md`, `docs/visual-parity.md` | Arc parity checklists; `docs/decisions.md` for past choices |

## Rules that bite

### One pull request in CI at a time
- Only one PR runs CI at a time. macOS runners are scarce and parallel runs queue for an hour. Finish one (green and
  merged, or closed) before pushing the next. If you must push a fix to another PR, cancel the other run first.
- `main` is protected: a PR merges only when it is up to date with `main` and all five required checks pass on that
  head: `selftest`, `selftest (parts 1 and 2)`, `selftest (parts 3 and 4)`, `selftest (Arc parity 1 and 2)`,
  `selftest (Arc parity 3 and 4)`. No admin override, linear history, squash merges.
- Re-run a job only when GitHub dropped it ("The job was not acquired by Runner"). A real test failure gets a fix,
  never a re-run until green.
- Renaming a CI job that is a required check means updating the branch protection in the same change.

### Tests
- Every behaviour change starts with a test that fails without it (red, then green). Put the check in the area's
  `*_selftests.mm` file and its name in `scripts/selftest-checks.txt`.
- Never skip, loosen, move or delete a check to get green. A flaky check gets its cause fixed, in its own small PR.
- Tests are silent and hidden: test runs always get `--mute-audio` and `--use-fake-device-for-media-stream` from
  `app/main.mm` (the `silent-tests` rule checks it), and `NOTARC_FAKE_MEDIA_UI=1` adds
  `--use-fake-ui-for-media-stream` where a check doesn't test NotArc's own permission card. Never play sound, never use
  the real camera or microphone, never show a window: the self-test window is hidden at 1% opacity.
- Test runs need a throwaway home: `CFFIXED_USER_HOME=<dir>` from `scripts/make-test-home.py` (the scripts do it).
  They refuse the real home.
- The suite must stay under 3 minutes locally and in CI. A slow check is a bug.

### The person's own apps
- Never kill, replace, open or quit `/Applications/NotArc.app` (the person's own browser) or Arc. Never launch Arc.
- Kill only the processes your script started: keep `pid=$!` and kill it with its `pgrep -P` children. Never `pkill`,
  `killall` or `kill $(pgrep -f ...)` (the `broad-kill` rule checks it).
- Build and test from `build/` in your own clone or worktree, never from `/Applications`.

### Code
- New and changed lines follow `.clang-format`; `make format` fixes them. Never reformat whole files in `app/`.
- No file in `app/` grows past 1,500 lines. `main.mm`, `main_window.mm` and the other big files are in
  `scripts/lint/baseline.json` and may only shrink: new code goes in a new file for its area (add it to
  `CMakeLists.txt`). After shrinking one, run `scripts/lint/notarc-lint.py --update`; never raise a count.
- Keychain calls (`SecItem*`, `SecKeychain*`, `SecAccessControl*`) only in `app/password_store.mm` and
  `app/arc_cookies.mm` / `app/arc_import.mm` (the `keychain-scope` rule). Test runs never touch the Keychain.
- With Chrome-style pages, any Chromium feature that saves per-window state can bring pages back as windows of their
  own after a crash. NotArc owns restore.

## Releasing

1. Branch `release-X.Y.Z` from green `main`: bump `VERSION` in `CMakeLists.txt` and add `## X.Y.Z` to `CHANGELOG.md`
   with the user-visible changes since the last tag.
2. Build, then run the suite (`make test`, 2 or more passes), `scripts/test-session-restore.sh` and
   `scripts/test-relaunch.sh` on that build.
3. `scripts/package.sh dist` with `NOTARC_SIGN_ID` (Developer ID Application) and `NOTARC_NOTARY_PROFILE`: signs with
   the hardened runtime, notarizes and staples the app and the dmg. Never publish an unsigned build. Check
   `(cd dist && shasum -a 256 -c *.sha256)`, `spctl -a -vv -t exec` and `xcrun stapler validate`.
4. Open the release PR, wait for the five checks, squash-merge. If `main` moved, update the branch and rebuild.
5. `gh release create vX.Y.Z dist/*.dmg dist/*.sha256 --target <full merge sha> --notes-file <the CHANGELOG section>`,
   then download it again and compare it with `dist/`. NotArc updates itself from the latest release.

## Before you open a pull request

- `make check` passes, the build is clean, the self-test passes, and you ran the scripts for what you touched.
- The PR says what changed, how it matches Arc, how it was tested, and what wasn't tested.
- A lesson worth keeping goes here or in CONTRIBUTING.md; a mistake made twice becomes a rule in
  `scripts/lint/notarc-lint.py` (an id, a one-line WHY, a FIX, and a canary in `--prove`).
