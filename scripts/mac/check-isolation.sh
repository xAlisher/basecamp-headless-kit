#!/usr/bin/env bash
# check-isolation.sh [snapshot|check] — verify a macOS test run never touched the real ~/Library,
# real com.logos.*/co.logos.* cfprefsd domains, or the basecamp:// LaunchServices handler, and
# list test domains (.bhk-*) and what landed under $R/home/Library instead.
#   RUN=<name> scripts/mac/check-isolation.sh snapshot   # record baseline (before or at start of run)
#   RUN=<name> scripts/mac/check-isolation.sh check      # compare after run; exit 1 if anything changed
# With no subcommand: takes a snapshot if none exists yet for RUN, otherwise compares against it.
# Strictly READ-ONLY on the real home directory; never writes or deletes there.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/../_env.sh"
[ -n "${RUN:-}" ] || { echo "usage: RUN=<name> check-isolation.sh [snapshot|check]" >&2; exit 2; }
HR=$HEADLESS_ROOT
R=$HR/headless-ui-runs/$RUN
SNAP=${ISOLATION_SNAP:-$HR/headless-ui-runs/$RUN.isolation.json}
REAL_HOME=${REAL_HOME:-$HOME}

case "${1:-}" in
  snapshot|before) MODE=snapshot ;;
  check|after)     MODE=check ;;
  "")              if [ -f "$SNAP" ]; then MODE=check; else MODE=snapshot; fi ;;
  *)               echo "usage: RUN=<name> check-isolation.sh [snapshot|check]" >&2; exit 2 ;;
esac

python3 - "$MODE" "$REAL_HOME" "$R" "$SNAP" <<'PY'
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys

mode, real_home, run_dir, snap_path = sys.argv[1:5]
TEST_DOMAIN_RE = re.compile(r"\.bhk-.+$")


def is_logos_domain(domain):
    low = domain.lower()
    return low.startswith("com.logos.") or low.startswith("co.logos.")


def is_test_domain(domain):
    return bool(TEST_DOMAIN_RE.search(domain))


def file_stat(path):
    if not os.path.lexists(path):
        return None
    st = os.lstat(path)
    h = hashlib.sha1()
    if os.path.isfile(path) and not os.path.islink(path):
        with open(path, "rb") as f:
            while True:
                chunk = f.read(65536)
                if not chunk:
                    break
                h.update(chunk)
        digest = h.hexdigest()
    else:
        digest = None
    return {"size": st.st_size, "mtime_ns": st.st_mtime_ns, "sha1": digest}


def scan_logos_plists(prefs_dir):
    com_files = {}
    co_files = {}
    real_domains = set()
    test_plists = {}
    if not os.path.isdir(prefs_dir):
        return com_files, co_files, real_domains, test_plists
    for name in sorted(os.listdir(prefs_dir)):
        if not name.endswith(".plist"):
            continue
        domain = name[: -len(".plist")]
        if not is_logos_domain(domain):
            continue
        full = os.path.join(prefs_dir, name)
        info = file_stat(full)
        if info is None:
            continue
        if is_test_domain(domain):
            test_plists[domain] = {"path": full, "size": info["size"]}
        elif domain.lower().startswith("com.logos."):
            com_files[full] = info
            real_domains.add(domain)
        else:
            co_files[full] = info
            real_domains.add(domain)
    return com_files, co_files, real_domains, test_plists


def list_cfprefsd_logos_domains():
    # Read-only query of all domains known to cfprefsd (catches domains not yet flushed to disk).
    proc = subprocess.run(
        ["/usr/bin/defaults", "domains"],
        capture_output=True,
        text=True,
    )
    real_domains = set()
    test_domains = set()
    if proc.returncode != 0:
        return real_domains, test_domains
    for item in proc.stdout.split(","):
        dom = item.strip()
        if not dom or not is_logos_domain(dom):
            continue
        if is_test_domain(dom):
            test_domains.add(dom)
        else:
            real_domains.add(dom)
    return real_domains, test_domains


def export_domain(domain):
    # Read live domain content from cfprefsd (which can hold writes before flushing to .plist).
    proc = subprocess.run(
        ["/usr/bin/defaults", "export", domain, "-"],
        capture_output=True,
    )
    if proc.returncode != 0:
        return {"ok": False, "sha1": None, "size": 0, "key_hashes": {}}
    raw = proc.stdout
    canon = raw
    key_hashes = {}
    try:
        obj = plistlib.loads(raw)
        canon = plistlib.dumps(obj, fmt=plistlib.FMT_XML, sort_keys=True)
        if isinstance(obj, dict):
            for k in sorted(obj):
                val_xml = plistlib.dumps(obj[k], fmt=plistlib.FMT_XML, sort_keys=True)
                key_hashes[str(k)] = hashlib.sha1(val_xml).hexdigest()[:12]
    except Exception:
        pass
    return {
        "ok": True,
        "sha1": hashlib.sha1(canon).hexdigest(),
        "size": len(canon),
        "key_hashes": key_hashes,
    }


def dir_stats(root):
    if not os.path.isdir(root):
        return {"exists": False, "files": {}}
    files = {}
    for base, dirs, names in os.walk(root):
        dirs.sort()
        for name in sorted(names):
            full = os.path.join(base, name)
            rel = os.path.relpath(full, root)
            info = file_stat(full)
            if info is not None:
                files[rel] = info
    return {"exists": True, "files": files}


def parse_lshandlers_basecamp():
    # Read-only query against LaunchServices preferences (through cfprefsd via defaults).
    proc = subprocess.run(
        [
            "/usr/bin/defaults",
            "read",
            "com.apple.LaunchServices/com.apple.launchservices.secure",
            "LSHandlers",
        ],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        return {"readable": False, "entries": [], "sha1": None}

    text = proc.stdout
    blocks = []
    depth = 0
    in_str = False
    esc = False
    start = None
    for idx, ch in enumerate(text):
        if in_str:
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
            continue
        if ch == '"':
            in_str = True
        elif ch == "{":
            if depth == 0:
                start = idx
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0 and start is not None:
                blocks.append(text[start : idx + 1])
                start = None

    scheme_re = re.compile(r'\bLSHandlerURLScheme\s*=\s*"?basecamp"?\s*;', re.IGNORECASE)
    matches = sorted(" ".join(b.split()) for b in blocks if scheme_re.search(b))
    digest = hashlib.sha1("\n".join(matches).encode("utf-8")).hexdigest() if matches else None
    return {"readable": True, "entries": matches, "sha1": digest}


def real_basecamp_pids():
    # A Basecamp started from an installed app bundle (not the kit's test binary) is the person's real one.
    proc = subprocess.run(["/bin/ps", "-axo", "pid=,comm="], capture_output=True, text=True)
    pids = []
    for line in proc.stdout.splitlines():
        parts = line.strip().split(None, 1)
        # LogosBasecamp.bin and its logos_host module processes, from an installed LogosBasecamp.app.
        if len(parts) == 2 and "/Applications/" in parts[1] and "LogosBasecamp.app/Contents/MacOS/" in parts[1]:
            pids.append(int(parts[0]))
    return pids


def open_by(path):
    # PIDs that hold this file open right now (read-only lsof query).
    proc = subprocess.run(["/usr/sbin/lsof", "-t", "--", path], capture_output=True, text=True)
    return sorted({int(x) for x in proc.stdout.split() if x.isdigit()})


def take_snapshot():
    prefs = os.path.join(real_home, "Library", "Preferences")
    offline = os.path.join(
        real_home,
        "Library",
        "Application Support",
        "Logos",
        "LogosBasecamp",
        "QML",
        "OfflineStorage",
        "Databases",
    )
    com_files, co_files, real_from_disk, test_plists = scan_logos_plists(prefs)
    real_from_cf, test_from_cf = list_cfprefsd_logos_domains()
    # Always monitor com.logos.LogosBasecamp even if absent at baseline, to catch unflushed writes.
    all_real_domains = sorted(real_from_disk | real_from_cf | {"com.logos.LogosBasecamp"})
    defaults_exports = {dom: export_domain(dom) for dom in all_real_domains}
    test_domains = {}
    for dom in sorted(set(test_plists) | test_from_cf):
        if dom in test_plists:
            test_domains[dom] = test_plists[dom]
        else:
            test_domains[dom] = {"path": None, "size": None}

    return {
        "real_home": real_home,
        "design_system_ini": {
            "path": os.path.join(prefs, "Logos", "design-system.ini"),
            "stat": file_stat(os.path.join(prefs, "Logos", "design-system.ini")),
        },
        "com_logos_plists": {
            "pattern": os.path.join(prefs, "com.logos.*.plist"),
            "files": com_files,
        },
        "co_logos_plists": {
            "pattern": os.path.join(prefs, "co.logos.*.plist"),
            "files": co_files,
        },
        "defaults_exports": defaults_exports,
        "test_domains": test_domains,
        "offline_storage": {
            "path": offline,
            "tree": dir_stats(offline),
        },
        "launch_services_basecamp": parse_lshandlers_basecamp(),
        "real_basecamp_pids": real_basecamp_pids(),
    }


def fmt_stat(s):
    if s is None:
        return "missing"
    return f"size={s['size']} mtime_ns={s['mtime_ns']} sha1={s['sha1']}"


def fmt_export(e):
    if e is None or not e.get("ok"):
        return "missing"
    return f"keys={len(e.get('key_hashes', {}))} size={e['size']} sha1={e['sha1']}"


def print_test_domains(test_domains):
    print("\nTest domains (.bhk-*, ignored):")
    if not test_domains:
        print("  (none)")
        return
    for dom, info in sorted(test_domains.items()):
        if info.get("path"):
            print(f"  {dom} ({info['size']} B, {info['path']})")
        else:
            print(f"  {dom} (in cfprefsd, no plist on disk)")


if mode == "snapshot":
    snap = take_snapshot()
    os.makedirs(os.path.dirname(snap_path), exist_ok=True)
    with open(snap_path, "w", encoding="utf-8") as f:
        json.dump(snap, f, indent=2, sort_keys=True)
    print(f"snapshot saved: {snap_path}")
    ds = snap["design_system_ini"]
    print(f"  {ds['path']}: {fmt_stat(ds['stat'])}")
    for key in ("com_logos_plists", "co_logos_plists"):
        grp = snap[key]
        if not grp["files"]:
            print(f"  {grp['pattern']}: missing (0 matches)")
        else:
            for p, st in grp["files"].items():
                print(f"  {p}: {fmt_stat(st)}")
    for dom, exp in sorted(snap["defaults_exports"].items()):
        print(f"  defaults:{dom}: {fmt_export(exp)}")
    off = snap["offline_storage"]
    if not off["tree"]["exists"]:
        print(f"  {off['path']}: missing")
    else:
        print(f"  {off['path']}: {len(off['tree']['files'])} file(s)")
    ls = snap["launch_services_basecamp"]
    if not ls["readable"]:
        print("  LaunchServices (basecamp://): missing (LSHandlers unreadable/absent)")
    elif not ls["entries"]:
        print("  LaunchServices (basecamp://): missing (no basecamp entry)")
    else:
        print(f"  LaunchServices (basecamp://): {len(ls['entries'])} entry(s) sha1={ls['sha1']}")
    print_test_domains(snap["test_domains"])
    print("\nrun check-isolation.sh again (or pass 'check') after the run to compare.")
    sys.exit(0)

if not os.path.isfile(snap_path):
    print(f"check-isolation.sh: no snapshot at {snap_path}; run with 'snapshot' first", file=sys.stderr)
    sys.exit(2)

with open(snap_path, "r", encoding="utf-8") as f:
    before = json.load(f)
after = take_snapshot()
changed = False


def report_file(label, a, b):
    global changed
    if a == b:
        note = " (missing)" if b is None else ""
        print(f"UNCHANGED{note}  {label}")
    else:
        changed = True
        print(f"CHANGED    {label}")
        print(f"  before: {fmt_stat(a)}")
        print(f"  after:  {fmt_stat(b)}")


report_file(
    after["design_system_ini"]["path"],
    before["design_system_ini"]["stat"],
    after["design_system_ini"]["stat"],
)

for key in ("com_logos_plists", "co_logos_plists"):
    bf = before[key]["files"]
    af = after[key]["files"]
    all_paths = sorted(set(bf) | set(af))
    if not all_paths:
        print(f"UNCHANGED (missing)  {after[key]['pattern']}")
    else:
        for p in all_paths:
            report_file(p, bf.get(p), af.get(p))

be = before.get("defaults_exports", {})
ae = after.get("defaults_exports", {})
for dom in sorted(set(be) | set(ae)):
    b = be.get(dom)
    a = ae.get(dom)
    if b == a:
        if not a or not a.get("ok"):
            note = " (missing)"
        elif not a.get("key_hashes"):
            note = " (empty)"
        else:
            note = ""
        print(f"UNCHANGED{note}  defaults:{dom}")
    else:
        changed = True
        print(f"CHANGED    defaults:{dom}")
        print(f"  before: {fmt_export(b)}")
        print(f"  after:  {fmt_export(a)}")
        bk = b.get("key_hashes", {}) if b else {}
        ak = a.get("key_hashes", {}) if a else {}
        added = sorted(set(ak) - set(bk))
        removed = sorted(set(bk) - set(ak))
        modified = sorted(k for k in (set(ak) & set(bk)) if ak[k] != bk[k])
        if added:
            print(f"  added keys:    {', '.join(added)}")
        if removed:
            print(f"  removed keys:  {', '.join(removed)}")
        if modified:
            print(f"  modified keys: {', '.join(modified)}")

bo = before["offline_storage"]["tree"]
ao = after["offline_storage"]["tree"]
off_root = after["offline_storage"]["path"]
if not bo["exists"] and not ao["exists"]:
    print(f"UNCHANGED (missing)  {off_root}")
else:
    if bo["exists"] != ao["exists"]:
        changed = True
        print(f"CHANGED    {off_root} (dir {'appeared' if ao['exists'] else 'removed'})")
    all_rel = sorted(set(bo["files"]) | set(ao["files"]))
    if not all_rel and bo["exists"] == ao["exists"]:
        print(f"UNCHANGED (empty dir)  {off_root}")
    real_pids = sorted(set(before.get("real_basecamp_pids", [])) | set(after.get("real_basecamp_pids", [])))
    for rel in all_rel:
        full = os.path.join(off_root, rel)
        a, b = bo["files"].get(rel), ao["files"].get(rel)
        if a != b and real_pids:
            # The real Basecamp writes its own QML LocalStorage (e.g. Feedback's draft queue) while the
            # test runs. Prefs and LaunchServices stay strict; this folder is reported, not failed.
            holders = [p for p in open_by(full) if p in real_pids]
            who = f"open by the real Basecamp, pid {holders[0]}" if holders else "the real Basecamp was running"
            print(f"CHANGED (not counted: {who})  {full}")
            print(f"  before: {fmt_stat(a)}")
            print(f"  after:  {fmt_stat(b)}")
            continue
        report_file(full, a, b)

bl = before["launch_services_basecamp"]
al = after["launch_services_basecamp"]
if bl == al:
    note = " (missing)" if not al["entries"] else ""
    print(f"UNCHANGED{note}  LaunchServices (basecamp://)")
else:
    changed = True
    print("CHANGED    LaunchServices (basecamp://)")
    print(f"  before: {bl['entries'] or 'missing'}")
    print(f"  after:  {al['entries'] or 'missing'}")

print_test_domains(after["test_domains"])

if after.get("real_basecamp_pids") or before.get("real_basecamp_pids"):
    pids = sorted(set(before.get("real_basecamp_pids", [])) | set(after.get("real_basecamp_pids", [])))
    print(f"\nWARNING: the real Basecamp was running during this check (pid {pids[0]}" + (f" and {len(pids) - 1} helper processes" if len(pids) > 1 else "") + ").")
    print("  Its own QML LocalStorage writes are listed but not counted. Quit it for a strict check.")

# List what appeared inside the run's redirected Library so we can confirm Qt wrote there instead.
run_lib = os.path.join(run_dir, "home", "Library")
print(f"\nRedirected run home ({run_lib}):")
if not os.path.isdir(run_lib):
    print("  (missing)")
else:
    found = []
    for base, dirs, names in os.walk(run_lib):
        dirs.sort()
        for name in sorted(names):
            full = os.path.join(base, name)
            rel = os.path.relpath(full, run_lib)
            try:
                sz = os.lstat(full).st_size
            except OSError:
                sz = -1
            found.append((rel, sz))
    if not found:
        print("  (no files)")
    else:
        for rel, sz in found:
            print(f"  {rel} ({sz} B)")

sys.exit(1 if changed else 0)
PY
