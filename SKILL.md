---
name: headless-basecamp-ui
description: Run, drive and screenshot Logos Basecamp (or any Qt/QML app with the Logos QML inspector) headlessly — on a private headless Wayland compositor, never the user's screen. Use to verify a UI change, reproduce a UI bug, test a layout at a given window size (phone 390 / tablet 700 / desktop 1280), click through screens, audit overflow and touch-target sizes, simulate touch / long-press, test desktop notifications, or run several isolated instances in parallel (multi-agent), or FILM a narrated walkthrough / demo video of a flow (cursor, captions, tap rings, offline Kokoro narration, restarts cut). Triggers: "test it headless", "screenshot Basecamp", "check it at 390", "click through", "verify the UI", "reproduce the freeze", "QML inspector", "record a demo", "film a walkthrough", "demo video", "narrated video".
---

# Headless Basecamp UI

Everything here runs on a **private headless sway**, with its own Basecamp profile per run. It
never touches the user's display (:0 / wayland-0) or their Basecamp instances. Proven on
2026-10-22 across notifications, the phone layout, Settings, Applications and Package Manager;
used since by multi-agent workflows (builders, reviewers and testers in parallel, each with its own run).

Scripts: `scripts/` in this kit (for Claude Code, link the kit as `~/.claude/skills/headless-basecamp-ui`).

| Script | What |
|---|---|
| `sway-up.sh [DIR]` | start (or reuse) a headless sway, 1600×900, no input devices; prints the env |
| `bc-run.sh start\|restart\|stop\|term` | an isolated Basecamp on it: `RUN=` (required), `PORT=`, `BIN=`, `PROFILE=`, `SHELL_SO=`, `SHELL=`, `NOTIFY=1`, `ENV=` |
| `resize.sh RUN W H` | float + resize only that run's window (sway matches by pid) |
| `ui.mjs <steps…>` | drive it: `list`, `obj:<name>`, `props:<name>`, `eval:<js>`, `on:<name>::<js>`, `keys:<text>`, `typefile:<name>:<file>`, `touch:<name>:<ms>`, `xy:x,y`, `settle:<ms>`, `shot:<png>`, `wait:<ms>` |
| `app-audit.mjs W H <rootObjectName>` | overflow past the right edge + tap targets < 44, in scene coordinates |
| `montage.py out.png a.png b.png …` | side by side at real relative widths |
| `state-strip.sh film.mp4 x y w h` | one crop per second of a state element (chip, banner), tiled: every frame must pass the acceptance check (GUIDE rule 6) |
| `demo.sh <script.demo> <name>` | film a walkthrough: record, drive, burn in captions + tap rings (`DEMO_OUT`) |
| `fake_notifyd.py` | a stand-in `org.freedesktop.Notifications` (used by `NOTIFY=1`) |

**Paths** (set in the environment or as `KEY=VALUE` lines in `~/.config/basecamp-headless-kit/env`; the
environment wins): `HEADLESS_ROOT` (compositor + runs, default `$TMPDIR/basecamp-headless`; runs copy whole
profiles, so give it room), `LOGOS_INSPECTOR_FRAMEWORK` (logos-qt-mcp's `framework.mjs`, default
`$HEADLESS_ROOT/result-mcp/test-framework/framework.mjs`), `DEMO_TTS_DIR` (the Kokoro model files, default
`~/.local/share/kokoro`) and `DEMO_PYTHON` (a python with `kokoro_onnx`), `DEMO_FONT` (captions; default: the
system's bold sans), `DEMO_CAPTIONS=top-right` (captions top right instead of bottom left, for flows whose
toasts or sheet buttons sit at the bottom). Long films are fine: the cursor path is burned in chunks of 15
moves, because one expression for a whole film overflows ffmpeg's evaluator.

## Recipe

The drivers need the inspector's JS client (logos-qt-mcp's `test-framework/framework.mjs`):
`nix build "path:<basecamp>#logos-qt-mcp" -o $HEADLESS_ROOT/result-mcp` and
`export LOGOS_INSPECTOR_FRAMEWORK=$HEADLESS_ROOT/result-mcp/test-framework/framework.mjs`
(default: `$HEADLESS_ROOT/result-mcp/…`).

```bash
S=<kit>/scripts
export RUN=mytest PORT=3780 QML_INSPECTOR_PORT=3780 SHOTS=$HEADLESS_ROOT/my-shots; mkdir -p $SHOTS
# 1. a build WITH the inspector (and your DS / module overrides):
#    nix build "path:<basecamp>#bin-bundle-dir-inspector" --override-input logos-design-system "<ds>" -o $HEADLESS_ROOT/res-bundle
#    nix build "path:<basecamp>#main-ui-plugin"           --override-input logos-design-system "<ds>" -o $HEADLESS_ROOT/res-mainui
env BIN=$HEADLESS_ROOT/res-bundle/bin/LogosBasecamp PROFILE=<a user dir with modules/plugins> \
    SHELL_SO=$HEADLESS_ROOT/res-mainui/shell-packages/basecampium/main_ui.so SHELL=basecampium \
    $S/bc-run.sh start
$S/resize.sh $RUN 390 844
node $S/ui.mjs list                                   # find objectNames
node $S/ui.mjs obj:newTab.sys:settings wait:2000 shot:settings-390.png
node $S/app-audit.mjs 390 844 settings.sectionsCompact
$S/bc-run.sh stop
```
Then **Read the PNGs**. A report with empty lists is not a look.

Many shots fit on one sheet with `montage.py --cols 3 sheet.png *.png`; it prints the scale they ended up at. Small text
and edges can't be judged on a scaled sheet: `montage.py --crop X,Y,W,H --zoom 4 close.png *.png` shows the same spot of
every shot enlarged.

## Rules (each one cost a debugging cycle)

**Isolation**
- One `RUN` + `PORT` per agent/instance. `bc-run.sh` refuses to start without `RUN`; `stop`
  only kills processes whose command line has that run's exact `--user-dir`.
- **Never `pkill -f <pattern>`** where the pattern appears in your own command: it kills your
  shell (exit 144). Match the binary path / exact user dir with `ps … | awk`.
- Never run tests on the user's display or kill their instances; they're on `wayland-0` /
  `~/.local/share/Logos` / their own `--user-dir`.

**Rendering**
- Use the Wayland compositor, not `QT_QPA_PLATFORM=offscreen`: the software backend draws every
  `LogosIcon` blank (it tints through `MultiEffect`). The Basecamp bundle brings mesa; for bare
  apps (e.g. the DS responsive lab) pass mesa's llvmpipe (`__EGL_VENDOR_LIBRARY_FILENAMES`,
  `LIBGL_DRIVERS_PATH`, `GALLIUM_DRIVER=llvmpipe`, see the lab's `shot.sh`).
- sway tiles windows to the full output: `resize.sh` floats them. Several runs share one
  compositor, so always resize by run (pid), never `[app_id=…]`.
- `QT_FORCE_STDERR_LOGGING=1` (set by `bc-run.sh`): without a tty Qt logs to journald and QML
  errors vanish.

**Driving**
- Input from outside (wtype, wlrctl virtual pointer, `swaymsg seat cursor`) does **not** reach
  the app reliably on a headless seat. Drive everything through the inspector.
- **Click by objectName** (`obj:`), never by visible text: text matches silently hit another
  item ("Notifications" in the shell vs. in Settings).
- QML errors: `grep -E "Failed to (compile|load)|\.qml:[0-9]+.*(Error|TypeError|ReferenceError)|unavailable" $HEADLESS_ROOT/headless-ui-runs/$RUN/run.log`.
  "Failed to load module canberra-gtk-module" is GTK noise, not a QML error.
- `findByProperty` returns hidden duplicates (a screen can be instantiated twice); `ui.mjs`
  takes the first *visible* match. `list` geometry is **parent-relative**: use `app-audit.mjs`
  for anything about the window edge.
- Hosted screens (Package Manager, `ui_qml` apps) run in **their own QML engine** with their own
  `Theme`: `eval:` runs in the first engine; use `on:<objectName>::<js>` to reach another.
- `on:` wraps the JS as `return (<js>)`, so it takes ONE expression. For several statements use
  an IIFE: `on:basecampHome.root::(function(){ var m = shell.search('ada', {}); return m.count })()`.
- **Open a sideloaded `ui_qml` app with `eval:backend.loadUiModule('<name>')`.**
  `backend.openApp` goes through the catalog and does nothing for an app copied into `plugins/`.
- `keys:` types text only. For Esc / Back call the handler through `on:` and say so.
- Touch: `touch:<name>:<ms>` uses QtTest's `TestCase.touchEvent` (real touch events through
  the window system). Start the app with QtTest importable:
  `ENV="QML_IMPORT_PATH=<dir containing a QtTest symlink to the nix qtdeclarative qml/QtTest>"`.
  It still isn't a finger on glass; list what the user should try on a touchscreen.

**State**
- **QML `LocalStorage` is NOT isolated by `--user-dir`.** `QtQuick.LocalStorage` writes to
  `~/.local/share/Logos/LogosBasecamp/QML/OfflineStorage/` (the user's real Basecamp data), shared by
  every run AND the user's own Basecamp. A test that queues data there (e.g. feedback_ui's unsent
  queue) can be picked up and SENT by the user's real Basecamp later. After such a test, stop the run
  and delete your test rows from that sqlite (found 2026-11-11 testing feedback_ui).
- The Basecampium shell may already be **installed in the profile** (`plugins/basecampium`)
  and that copy wins over the bundle's: pass `SHELL_SO` or you're testing the old shell.
- Theme density is saved in settings: every run gets a fresh config dir (`bc-run.sh` does it);
  set density inside the right engine (`on:<name>::Theme.setDensity("touch")`).
- Rebuilt but nothing changed? nix may serve a cached result: check the bundle's out path
  changed or `strings` the plugin for a new symbol before shooting.

- **Keep a base profile and never test in it.** `cp -a <base> $HEADLESS_ROOT/<run>-profile` per run,
  then install your test apps into the copy (`plugins/<name>/`). A run writes to its profile, and a
  shared base that drifts makes every later result suspect.
- **Two `ui_qml` apps that ship a QML file with the same name collide:** the second app picks up
  the first app's file, the sandbox blocks it ("Blocked QML file import … [plugin=<other>]") and
  the view fails with "Type X unavailable". It looks like a broken app but is a host bug; give
  shared files per-app names (`WalletStubApp.qml`).
- **nix only sees git-tracked files**: in a dirty tree run `git add -A` before every build, and
  always build with `--no-eval-cache`, or nix can hand back the previous result with your edit
  missing. Then check the out path changed.
- A role app (Settings, home, search) gets the host's `shell` object only while it claims or holds
  the role; evaluate role APIs `on:` that app's root, not with `eval:` in the shell's engine.

**Debugging a freeze**
- Every inspector command timing out = the UI thread is blocked. Check the process CPU (`top`):
  ~90 % = an infinite loop (often a layout / binding ping-pong across a width threshold); ~0 % =
  a modal dialog or a deadlock. `gdb -p` is blocked by `ptrace_scope`, so **bisect builds**:
  run the same steps on the previous build to find the commit.

**Notifications**
- `NOTIFY=1` runs a fake notification daemon on a private D-Bus. Its log is
  `$HEADLESS_ROOT/headless-ui-runs/$RUN/notifyd.log`. Click a desktop notification with
  `gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications --method org.test.Control.Click <id> default`
  (with `DBUS_SESSION_BUS_ADDRESS` from `$R/bus`). App focus on Wayland needs a real activation
  token, so confirm "brings Basecamp to the front" on the user's GNOME.

## Filming a walkthrough (demo video with captions and tap rings)

The same driving, filmed: `demo.sh` records the run's window, plays a small script, then burns in
captions, an arrow cursor that glides (0.8 s, smootherstep ease along a slight arc, drawn at 30 fps
over the 10 fps app frames) to each thing it points at, opens or types into, and a
ring on every click. Built 2026-11-27; first clip: LEZ wallet first run, 16 s, 190 KB.

```bash
export DEMO_OUT=$HEADLESS_ROOT/my-demos; mkdir -p $DEMO_OUT        # + RUN/PORT/QML_INSPECTOR_PORT/LOGOS_INSPECTOR_FRAMEWORK as above
$S/resize.sh $RUN 1280 800                                       # the recorder crops to the window at 20,20 1280x800
$S/demo.sh my-flow.demo my-flow                                  # → $DEMO_OUT/my-flow.final.mp4 (+ .mp4 raw, .events timeline)
```
Script (`scripts/example-lez-first-run.demo` is a real one), one step a line:
`cap <text>` (empty hides it) · `open <module>` (the app's sidebar icon, else Applications → its tile) ·
`point <objectName>` (move only) · `tap <objectName>` (move, click, ring) · `type <objectName> <text>`
(move, click, then letter by letter) · `do <any ui.mjs step>` (not shown) · `wait <ms>`.
More steps: `waitfor <objectName>::<js>` (poll until the expression is true, up to 60 s: wait for the
**result on screen**, not for the call to return) · `tapcmd <shell>` / `pointcmd <shell>` (a shell command
prints the selector, for a target only known at run time, such as the account just created).
Selectors (`obj:`, `tap`, `point` …): `name@N` is the Nth visible match (repeated delegates, list rows);
`name%text` is the first visible match whose `text` is exactly `text` (a row by its label).
The cursor (`demo_cursor.png`, 19×30, about a 24 px theme cursor; regenerate with `demo_mkcursor.py`)
glides to every point/tap/type/open target, so it moves between the things it uses.
Copy finished clips somewhere dated (`YYYY-MM-DD-<what>.mp4`). Then **look at it**: a contact sheet of the tap moments,
`ffmpeg -i X.final.mp4 -vf "select='eq(n\,72)+eq(n\,123)',scale=640:-1,tile=2x2" -frames:v 1 -vsync vfr sheet.png`.

**Narration** (`DEMO_NARRATE=1`): every `cap` and `say <text>` line (`say` = spoken, no caption) is voiced
BEFORE filming with the local Kokoro model (`demo_voice.py`, offline, CPU, ~0.5 s a line; `DEMO_TTS_DIR`, default `~/.local/share/kokoro`),
so the driver knows each line's length: every on-screen step waits until the line before it has been
spoken, and the voice is mixed into `<name>.final.mp4` (`<name>.silent.mp4` keeps the silent cut).
`DEMO_VOICE` (default `af_heart`; 54 voices, e.g. `am_michael`, `bf_emma`), `DEMO_SPEED`, and
`DEMO_PRONOUNCE=<file>` of `word=spoken` lines on top of the built-in list (LEZ → "L E Z", PUK, RLN, LGX,
RPC, ETH …), so captions keep the written form. Example: `scripts/example-lez-first-run-narrated.demo`.
Captions are spoken too; keep them short and put the explaining sentence in `say`.

### Writing the demo script (Alisher's review rules, 2026-11-27)

- **Open with what it is:** the PR (number, repo, one line of what it does) and the **real** Basecamp build
  filmed. The films run on the inspector build, not a release: say "a development build from main of
  <date>" (`git -C <basecamp src> log -1`), and name the release it was hand-tested on, if it was.
- **Captions are signposts, narration is speech.** Captions are read, not heard (they are not spoken unless
  `DEMO_SPEAK_CAPS=1`), so they can be short and numbered ("2 · Open another wallet", "PR #65 · Basecamp dev
  build (main 7c6c7f5)"). Narration goes in `say`, written to be heard: full sentences, numbers and versions
  as words ("sixty-five", "zero point three point two"), no symbols, no list numbers, and never a repeat of
  the caption's words. Say what happens on screen and why it matters ("the field is cleared, so nothing typed
  is left behind"), one idea a line, one or two sentences.
- **Show each behaviour once.** If the same error shows in the same place twice, cut the second; show it again
  only on another route, and say it's the same answer.
- **Cut the waits.** Restarts go in a `run` step: its span is cut from the video (0.4 s kept so the app is
  seen going away), and every later caption, move, tap and line shifts back with it.
- **Use real data, never a real secret in the script.** Film on a copy of a real wallet/profile; type
  passwords with `typefile` from a 0600 file, and delete the file after.
- **Check before delivering:** a contact sheet at every result (each error, each screen change), and that the
  narration over it says what the frame shows. A mismatch is a bug (the 5.5 s clock drift was found this way).

What each piece does, and why (each cost a try):
- **Frames come from `grim`** (10 fps, ~25 ms a frame) via `demo_rec.sh`, joined by ffmpeg. `wf-recorder` on
  the headless output captured ONE frame: it records on damage, which the headless output doesn't report.
- **Captions and rings are burned in afterwards** (`demo_burn.py`, ffmpeg drawtext + overlay), not drawn by
  injected QML: Basecamp's window is several QQuickWidgets (sidebar, content, the app in ui-host), so an
  overlay injected into one covers only that piece.
- **Frames are placed at their real capture times** (`demo_rec.sh` logs each frame's time and builds an ffconcat
  list), and the events use the recording's own clock (`<name>.t0`): grim averages ≈9.7 fps, and a fixed
  10 fps drifted 5.5 s over a 3-minute film (the narration said "the card asks again" over the dashboard).
- New steps for longer films: `typefile <field> <file>` (a password from a 0600 file, read by `ui.mjs` itself so it is never on a command line, never in the script or
  log), `tapxy <x> <y> <ui step>` (a native widget with no objectName, e.g. a tab's ×), `run <shell>` (restart
  the app mid-film; stop helpers by `XDG_DATA_HOME`, and resize again after).
- **The cursor is drawn afterwards too** (`demo_cursor.png`, tip at its top-left, overlaid with a piecewise
  x/y expression over the `move` events): the headless seat has no pointer to film.
- **A ring goes at `mapToGlobal(width/2, height/2)`** of the tapped item: on Wayland that is window
  coordinates. A click's reported x,y is in its own widget's space (off by the sidebar and tab strip, ~90,33).
- `-t <length>` on the encode: the looped ring image is an endless input and `-shortest` doesn't stop a
  filter graph (the first encode ran away to 25 MB).
- In an `on:` IIFE use `(function(){ … }).call(this)`, or `this` is lost; and no `//` comments in a script
  passed through `on:`/`eval:`, it is flattened to one line.

**On a testbed with real chain state** (a funded wallet, a synced node): run Basecamp there on an Xvfb
and film it with `DEMO_REC=demo_rec_x11.sh` (`DEMO_REC_HOST=<ssh host>`, `DEMO_REC_DISPLAY`,
`DEMO_REC_SIZE`). The driver stays here; the inspector port is forwarded over ssh. The clocks of the
two machines must agree.

### Review rules from the LEZ app films (2026-12-05/06)

- **Film it before calling it done.** Four films found five bugs the tests missed (a From field on an
  empty account, a raw "Insufficient funds", base units in the Explorer, a button with no feedback, a
  caption over the wrong screen). Fix, then re-shoot only the part that changed.
- **Each caption ends with its shot.** A caption left up over the next screen says the wrong thing;
  clear it (`cap` with no text) before the screen changes, and check each caption at its last frame.
- **Never fake speed or state.** If a real state flashes by too fast to see ("Creating…" for half a
  second), hold the real frame and say so in a caption ("held 2 s; it took about a second here").
- **Say what you saw, not what was promised.** Narration gives the observed time ("about seven and a
  half hours here"), not the spec ("about 10 hours").
- **Waits of hours: a detached job.** For something that lands later (a bridge credit), a script polls
  the condition, films the clip when it holds, appends it, and writes a status file; give it a
  deadline and keep the previous cut. Check its status and frames before reporting.
- **Splicing a re-shot part into a film:** match the state on both sides of the join (same tab, same
  field values), keep the previous cut as `<name>.takeN.mp4`, then re-check frames against narration
  across the whole film, not just the new part.
- **Chain timing:** don't film a send until the wallet badge says synced; a send right after another
  can be refused on a stale nonce. Films on a live testbed spend real state (fees, merged notes):
  list the side effects in the report.
- **Keep the folder to what gets posted.** Finished films only in the demos folder; old takes go to
  an archive folder.

**On real hardware** (a Keycard in a reader, proven 2026-11-27): copy only the needed modules into a test
profile, install keycard_module from a CLEAN `lgx-portable` (the live copy, with the system libpcsclite swapped
in, fails the dev build's content-hash check), and pass `ENV="LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libpcsclite.so.1"`
so it talks to the host pcscd. Close the main Basecamp first (one holder of the reader). Keep a PIN in a 0600
file read by the driver, never on a printed command line; delete it after.

## macOS

On macOS the test Basecamp opens as a **visible desktop window** next to the user's real Basecamp — no
sway, no `grim`, no `setsid`, no `ss`, no GNU coreutils. Every macOS script and `demo.sh` runs under stock
`/bin/bash` (3.2) with Homebrew `node` + `ffmpeg`, `clang` (Xcode CLT), and stdlib `python3`.

| Script | What |
|---|---|
| `mac/bc-run-mac.sh start\|restart\|stop\|term` | isolated Basecamp on macOS (`RUN=` required, `PORT=`, `BIN=`, `PROFILE=`, `SHELL_SO=`, `SHELL=`, `CONF=`, `ENV=`; builds `prefs-shim.dylib`, refuses hardened-runtime `BIN`, busy `PORT`, and `NOTIFY=1`) |
| `mac/prefs-shim.c` | `DYLD_INSERT_LIBRARIES` shim compiled to `$HEADLESS_ROOT/prefs-shim.dylib`; rewrites `com.logos.*` / `co.logos.*` `CFPreferences` domains to `<id>.bhk-$BHK_PREFS_SUFFIX` |
| `mac/check-isolation.sh [snapshot\|check]` | read-only check of real `~/Library`, live `cfprefsd` domain content (`defaults export <domain> -`), and `basecamp://` LaunchServices; ignores `.bhk-*` (listed as test domains); lists `$R/home/Library`; exit 1 on any `CHANGED` |
| `mac/resize-mac.sh RUN W H` | move to `{20, 40}` and resize by pid via `osascript` / System Events; `W` and `H` are in **points** |
| `mac/demo_rec_mac.sh start\|stop <name>` | default `DEMO_REC` on macOS: captures ~10 fps PNG frames via `mac/rec.mjs` + inspector `screenshot()` (whole window, geometry ignored, works even when covered) |
| `mac/coords.mjs <selector>` | used by `demo.sh`'s `centre()` on macOS: converts `mapToGlobal` screen points to window pixels (`(pt - windowOrigin) * scale`) |

What differs from Linux:
- **QSettings leak & `prefs-shim.dylib`:** `HOME=$R/home` + `CFFIXED_USER_HOME=$R/home` isolate QML
  `LocalStorage` (`$R/home/Library`) and `LOGOS_NO_SCHEME_REGISTER=1` protects LaunchServices, **but native
  macOS `QSettings` goes through `CFPreferences` / `cfprefsd`, which ignores `HOME` and `CFFIXED_USER_HOME`**.
  Without a shim, test writes land in the real `~/Library/Preferences/com.logos.LogosBasecamp.plist` (which
  holds `LogosDesignSystem.theme`) and `com.logos.<app>.plist`, disturbing the user's real Basecamp.
  `bc-run-mac.sh` compiles `mac/prefs-shim.c` into `$HEADLESS_ROOT/prefs-shim.dylib` (rebuilding when missing
  or stale) and launches with `DYLD_INSERT_LIBRARIES` + `BHK_PREFS_SUFFIX=$RUN`, rewriting every
  `com.logos.*` / `co.logos.*` `CFPreferences` application ID to `<id>.bhk-$RUN` while leaving Apple /
  `NSGlobalDomain` / `kCFPreferencesAnyApplication` alone (set `ENV="BHK_PREFS_DEBUG=1"` to log each rewrite
  once to stderr).
- **Hardened-runtime limit:** macOS ignores `DYLD_INSERT_LIBRARIES` on hardened-runtime binaries, so `BIN`
  must be ad-hoc signed without hardened runtime (`codesign -dv "$BIN"` shows `flags=0x2(adhoc)`, not
  `runtime`). `bc-run-mac.sh` refuses to start if `codesign -dv` reports `runtime`.
- **Test domains & lifecycle:** shimmed preferences live in the real `~/Library/Preferences/` as
  `{com,co}.logos.*.bhk-$RUN.plist`. `bc-run-mac.sh stop` / `term` leaves them alone (so `restart` preserves
  state and you can inspect them); the next fresh `bc-run-mac.sh start` for that `RUN` deletes only domains
  ending in `.bhk-$RUN` via `defaults delete`. `mac/check-isolation.sh` checks both files and live `cfprefsd`
  exports (`defaults export <domain> -`) for real `com.logos.*` / `co.logos.*` domains and lists `.bhk-*`
  domains separately as test domains.
- **Accessibility for resize:** `mac/resize-mac.sh` talks to System Events; the app running the shell
  (Terminal, iTerm, VS Code, `sshd-keygen-wrapper`) must be enabled in **System Settings → Privacy &
  Security → Accessibility**. Sizes are in **points** (on 2× Retina, `1280 800` yields `2560×1600` pixel
  screenshots).
- **No `NOTIFY=1`:** private D-Bus / `fake_notifyd.py` is Linux-only and refused on macOS.
- **Filming:** `demo.sh` automatically selects `mac/demo_rec_mac.sh`, uses `mac/coords.mjs` for tap/cursor
  positions in window pixels, caches narration durations in `$DEMO_OUT/voice-cache/*.dur` (no bash 4
  `declare -A`), and falls back to `/System/Library/Fonts/Supplemental/Arial Bold.ttf` when `fc-match` is
  missing.

Run order:

```bash
S=<kit>/scripts
export RUN=mytest PORT=3780 QML_INSPECTOR_PORT=3780 BIN=$HEADLESS_ROOT/res-bundle/bin/LogosBasecamp
$S/mac/check-isolation.sh snapshot            # baseline real ~/Library + cfprefsd + LaunchServices
$S/mac/bc-run-mac.sh start                    # clears .bhk-$RUN domains, builds prefs-shim.dylib, launches
$S/mac/resize-mac.sh $RUN 1280 800            # points
node $S/ui.mjs list
node $S/ui.mjs obj:newTab.sys:settings wait:2000 shot:settings.png
$S/mac/bc-run-mac.sh stop                     # leaves .bhk-$RUN test domains (next start clears them)
$S/mac/check-isolation.sh check               # verify UNCHANGED (exit 1 on any leak) + list test domains & $R/home/Library
```

**No window at all:** `OFFSCREEN=1 bc-run-mac.sh start` uses Qt's offscreen platform. Clicks, `list`, screenshots and `app-audit.mjs` work, but icons (`LogosIcon`, which tints through `MultiEffect`) draw blank and the Mac title-bar strip is wrong, so use the normal window for films and anything about how icons look.

## Runs for a user-journey board (bc-journeys): brief first

When the run judges a step of the Basecamp user journeys (https://github.com/xAlisher/bc-journeys, a
`runs/<date>/*.yaml` record comes out of it), load the step's brief **before** starting Basecamp, once per
step, and keep it open for the whole run:

```bash
cd <bc-journeys> && python3 tools/brief.py <journey> <step> --platform linux
```

It prints the personas to play (their need and where they are in their life with Basecamp), the scenario
file to follow, today's verdict, the UX rules that apply and, on steps that touch an app, the app guards.
Play the first persona, as a newcomer (the scenario's stop rule), not as someone who read the source. The
run record then carries `personas:` (ids, or `all`), `brief:` (the command you ran) and rule ids on every
friction or block check (`rules: [UX-…]`, or `[none-fits]` with a one-line `none_fits:` reason); `python3
build.py --status` in bc-journeys fails without them (runs/README.md, strict lint). Not to be confused with
`scripts/journey.mjs` below, which replays a scripted flow with pass/fail checks.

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

## Done means
You looked at the screenshots, the audit is clean (or every finding is explained), for a journey run the
record names its personas and cites rule ids on every friction or block check, the run is
stopped, and anything only a human can check (real touch, real GNOME focus, look and feel) is
listed for the user as a short "please try" list.
