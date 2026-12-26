# Headless Basecamp UI: test it, then film it

How we test Basecamp UI changes without touching anyone's screen, and how the same runs become narrated
walkthrough videos for PRs (like the film on [LEZ wallet PR #65](https://github.com/logos-blockchain/logos-execution-zone-wallet-ui/pull/65)).

- **`SKILL.md`**: the full reference. It's written for a coding agent (Claude Code loads it as a skill), but
  it reads fine as a manual: every rule in it cost us a debugging cycle once.
- **`GUIDE.md`**: the short version, with the script-writing rules.
- **`scripts/`**: the tools.

## What it does

1. **Runs a real Basecamp headlessly.** An inspector build of Basecamp on a private, headless Wayland
   compositor (sway), with its own profile per run, so several can run in parallel and none of them is your
   desktop Basecamp.
2. **Drives it through the QML inspector**: click by `objectName`, type, call methods, resize to phone /
   tablet / desktop widths, screenshot, audit overflow and touch-target sizes (`ui.mjs`, `app-audit.mjs`).
3. **Films it** (`demo.sh`): a small script of steps (`open`, `tap`, `type`, `point`, `cap`, `say` …) is
   played while frames are grabbed; afterwards a cursor that glides between targets, tap rings, captions
   and an offline voice (Kokoro) are added, and app restarts are cut out.

## What you need

- Linux with Wayland tooling: `sway` (headless), `grim`, `ffmpeg`, `node`, `python3`, `fc-match`.
- Basecamp **with the inspector**: `nix build "path:<logos-basecamp>#bin-bundle-dir-inspector" -o <dir>/res-bundle`
  (the release AppImage has no inspector, so it can't be driven).
- The inspector's JS client: `nix build "path:<logos-basecamp>#logos-qt-mcp" -o <dir>/result-mcp`, then
  `export LOGOS_INSPECTOR_FRAMEWORK=<dir>/result-mcp/test-framework/framework.mjs`.
- For narration only: the Kokoro model (`kokoro-v1.0.onnx`, `voices-v1.0.bin`) and a Python venv with
  `kokoro-onnx` and `numpy`; point `DEMO_TTS_DIR` at the folder and `DEMO_PYTHON` at the venv's python.
- `HEADLESS_ROOT=<a scratch dir>`: runs and the compositor live there (default `$TMPDIR/basecamp-headless`). Runs copy
  whole Basecamp profiles, so point it at a disk with room.
- Optional: put any of these settings in `~/.config/basecamp-headless-kit/env` as `KEY=VALUE` lines (the environment
  still wins), so agents and you get the same setup without exporting anything:
  ```
  HEADLESS_ROOT=/data/tmp
  LOGOS_INSPECTOR_FRAMEWORK=/data/tmp/result-mcp/test-framework/framework.mjs
  DEMO_TTS_DIR=/data/kokoro
  DEMO_PYTHON=/data/kokoro/.venv/bin/python
  ```

## First run

```bash
S=./scripts
export RUN=try PORT=3780 QML_INSPECTOR_PORT=3780 BIN=<dir>/res-bundle/bin/LogosBasecamp
export PROFILE=<a Basecamp user dir with the modules/plugins you want>   # copied fresh each start
$S/bc-run.sh start && $S/resize.sh $RUN 1280 800
node $S/ui.mjs list                                        # the objectNames you can click
node $S/ui.mjs "eval:backend.loadUiModule('lez_wallet_ui')" wait:5000 shot:app.png
$S/bc-run.sh stop
```

## First film

```bash
export DEMO_OUT=<dir>; DEMO_NARRATE=1 $S/demo.sh $S/example-lez-first-run-narrated.demo first
# → $DEMO_OUT/first.final.mp4
```

A script is one step a line, e.g.:

```
cap 2 · Open another wallet          # a caption: a signpost, read not heard
tap lezSetUpWalletButton             # the cursor glides there and clicks
say Nothing is filled in for you, and the password field is back.   # spoken
type lezOpenStorageField /path/storage.json
```

The rules we film by (captions vs narration, show each behaviour once, cut waits, never a real secret in a
script, check frames against the narration) are in `SKILL.md` under "Writing the demo script".

## macOS

On macOS there is no headless sway: the test Basecamp opens as a **normal desktop window** next to your
real Basecamp. The macOS scripts live in `scripts/mac/` and run on stock `/bin/bash` (3.2), Homebrew `node`
and `ffmpeg`, `clang` (Xcode Command Line Tools), and `python3` (no extra Python packages or GNU coreutils needed).

What differs from Linux:

- **Isolation, the QSettings leak, and the shim**: on macOS, `--user-dir` alone does not isolate
  `~/Library/Preferences/Logos/design-system.ini`, `~/Library/Preferences/{com,co}.logos.*.plist`
  (native `QSettings`), QML `OfflineStorage/Databases`, or the `basecamp://` LaunchServices handler.
  `HOME=$R/home` + `CFFIXED_USER_HOME=$R/home` isolate file-based paths like QML `LocalStorage`, **but
  macOS `QSettings` goes through `CFPreferences` / `cfprefsd`, which ignores `HOME` and `CFFIXED_USER_HOME`**
  — without a shim, writes to `com.logos.LogosBasecamp` (including `LogosDesignSystem.theme`) and
  `com.logos.<app>` leak into the real `~/Library/Preferences/` and affect your real Basecamp.
  - `scripts/mac/bc-run-mac.sh` builds `scripts/mac/prefs-shim.c` into `$HEADLESS_ROOT/prefs-shim.dylib`
    (when missing or older than the `.c`) and launches Basecamp with `DYLD_INSERT_LIBRARIES` and
    `BHK_PREFS_SUFFIX=$RUN`. The shim interposes `CFPreferences*` calls and rewrites any `com.logos.*` /
    `co.logos.*` domain to `<domain>.bhk-$RUN` (leaving Apple / `NSGlobalDomain` /
    `kCFPreferencesAnyApplication` untouched; pass `ENV="BHK_PREFS_DEBUG=1"` to log each rewrite once to
    stderr).
  - **Hardened-runtime limit**: macOS strips `DYLD_INSERT_LIBRARIES` from binaries with hardened runtime.
    `BIN` must be an ad-hoc build without hardened runtime (`codesign -dv "$BIN"` shows `flags=0x2(adhoc)`,
    not `runtime`); `bc-run-mac.sh` checks `codesign -dv` and refuses to start if `runtime` is set.
  - **Where test domains live**: shimmed preferences live in the real `~/Library/Preferences/` as
    `{com,co}.logos.*.bhk-$RUN.plist`. `bc-run-mac.sh stop` / `term` leaves them in place (so `restart` keeps
    them and you can inspect them); the next fresh `bc-run-mac.sh start` for that `RUN` deletes only
    `.bhk-$RUN` domains via `defaults delete` before launching.
  - **Verify with `scripts/mac/check-isolation.sh`**: strictly read-only on your real `~`; compares both
    on-disk files and live `cfprefsd` content of real `com.logos.*` / `co.logos.*` domains via
    `defaults export <domain> -` (catching writes held in `cfprefsd` before reaching disk), ignores `.bhk-*`
    test domains (listing them separately), lists what landed under `$R/home/Library`, and exits 1 on any
    change.
- **Resize needs Accessibility (and uses points)**: `scripts/mac/resize-mac.sh RUN W H` moves the window
  to `{20, 40}` and sets its size to `W × H` in **points** (on a 2× Retina display, `1280 800` produces
  `2560×1600` pixel screenshots) via `osascript` / System Events. Grant Accessibility permission to the
  terminal/app running it in **System Settings → Privacy & Security → Accessibility**.
- **No `NOTIFY=1`**: the fake D-Bus notification daemon is Linux-only; `bc-run-mac.sh` refuses `NOTIFY=1`.
- **Filming (`demo.sh`)**: on macOS, `demo.sh` automatically uses `scripts/mac/demo_rec_mac.sh` (`rec.mjs`),
  which grabs frames from the inspector's `screenshot()` (~10 fps, whole window, geometry argument ignored,
  works even when the window is covered), converts `mapToGlobal` screen points to window pixels via
  `scripts/mac/coords.mjs`, and defaults the caption font to
  `/System/Library/Fonts/Supplemental/Arial Bold.ttf` when `fc-match` is not installed.

Run order:

```bash
S=./scripts
export RUN=try PORT=3780 QML_INSPECTOR_PORT=3780 BIN=<dir>/res-bundle/bin/LogosBasecamp
export PROFILE=<a Basecamp user dir with the modules/plugins you want>
$S/mac/check-isolation.sh snapshot             # baseline real ~/Library + cfprefsd + LaunchServices
$S/mac/bc-run-mac.sh start                     # clears .bhk-$RUN domains, builds prefs-shim.dylib, launches
$S/mac/resize-mac.sh $RUN 1280 800             # size is in points
node $S/ui.mjs list
node $S/ui.mjs "eval:backend.loadUiModule('lez_wallet_ui')" wait:5000 shot:app.png
$S/mac/bc-run-mac.sh stop                      # leaves .bhk-$RUN test domains (next start clears them)
$S/mac/check-isolation.sh check                # exit 1 on any CHANGED; lists test domains + $R/home/Library
```

**No window at all:** `OFFSCREEN=1 bc-run-mac.sh start` uses Qt's offscreen platform. Clicks, `list`, screenshots and `app-audit.mjs` work, but icons (`LogosIcon`, which tints through `MultiEffect`) draw blank and the Mac title-bar strip is wrong, so use the normal window for films and anything about how icons look.

## Journeys: fixed pass/fail checks of a user flow

`scripts/journey.mjs` plays a journey (one command a line) against a running app and checks real outcomes after each step,
so the same flow can be rerun every round to catch regressions. `scripts/mac/run-journeys.sh <dir> [out]` runs every
`*.journey` in a folder, each in a fresh isolated copy, and prints a PASS/FAIL table (QML errors in the run count as a fail).

```
# profile: fresh            # or a user dir to copy; # size: 1280 800
step Quick setup finishes onboarding
click onboardingQuickSetupButton
expectgone onboardingView                    # the outcome, not just the click
expecteval backend.currentActiveSectionIndex === 0
shot home
```

Commands: `step`, `click <sel>`, `clicktext`, `xy <x> <y>`, `set <sel> <text>`, `on <sel> :: <js>`, `eval <js>`,
`expect <sel> :: <js>`, `expectvisible`, `expectgone`, `expecteval`, `expectstays <ms> <sel> :: <js>`,
`expectstaysgone <ms> <sel>`, `settle [ms]`, `scrollto <sel>`, `timeout <ms>`, `wait`, `shot`,
`resize <W> <H>` (selectors: `name`, `name@N`, `name%Exact text`). The first failure stops the journey, saves
`<journey>.FAIL.png` and names the step. Examples: `examples/journeys/`.

Rules that keep journeys honest: every action is followed by a check that would fail if the action did nothing; wait for
outcomes, not fixed sleeps; give network steps an explicit `timeout`; and if a journey fails because the app is broken,
keep the journey and report the bug.

**Once, or all the time?** `expect`, `expectvisible` and `expectgone` pass at the first look that fits, so an error that flashes
up a second later goes unseen. `expectstays 3000 status :: text === "Connected"` and `expectstaysgone 3000 errorBanner` look
about ten times a second for that long and fail at the first look that doesn't fit. A selector that matches nothing also
"stays gone", so check with `expectvisible` first that the right page is up.

**`settle` before `shot`:** it waits until two screenshots in a row are identical, so a list that is still filling or a page
that is still sliding in isn't what gets saved. A view with an endless animation never settles; use `expect` there.

**Runner options** (`run-journeys.sh`; it also takes a single `.journey` file):

- `REPEAT=5` runs each journey five times, each in a fresh copy. One that passes only sometimes is `FLAKY` and counts as a failure.
- `JOURNEY_LIMIT=300` stops a journey after 300 seconds and reports `TIMEOUT` instead of `FAIL`: it says nothing about the app
  yet, the computer may be overloaded or something hangs.
- `EXPECT_FAIL=1` proves that a new journey can fail: run it with `BIN` / `PROFILE` at the version **without** the change. It
  exits 0 only if every journey fails there in a check. A journey that passes on both versions doesn't test the change.

**"Visible" means on screen.** `ui.mjs` and `journey.mjs` count an item as visible only if QML says so, its window is shown
(a hidden Basecamp section keeps `visible: true`; only its window's visibility drops to 0) and its centre is inside the
window and every clipping parent (a scrolled-out list row is not on screen). Use `scrollto` for rows below the fold.

## Use it from Claude Code

`SKILL.md` is a Claude Code skill. Link the kit into your skills folder and the agent loads it when you ask it
to test or film Basecamp:

```bash
git clone https://github.com/xAlisher/basecamp-headless-kit ~/basecamp-headless-kit
ln -s ~/basecamp-headless-kit ~/.claude/skills/headless-basecamp-ui
```

## Who uses it

- **Names Wallet** ran its RFP-017 test rounds on the kit, on a Mac mini with parallel testers and a reviewer
  checking screenshots against source. Their write-up is the best tour of the workflow:
  https://nameswallet.app/basecamp-headless-kit/ (jef also wrote the macOS port, journeys and the isolation check).
- **Field Wallet** uses it in its dev setup.

Using it too? Open a PR adding a line here.

## License

MIT, see `LICENSE`.
