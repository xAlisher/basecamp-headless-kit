import os, sys, subprocess
ev, src, out, font, ring = sys.argv[1:6]
cursor = sys.argv[6] if len(sys.argv) > 6 else ""
lines = [l.rstrip("\n").split(" ", 2) for l in open(ev) if l.strip()]
end = float([l for l in lines if l[0] == "end"][0][1])
caps = [(float(l[1]), l[2] if len(l) > 2 else "") for l in lines if l[0] == "cap"]
taps = [(float(l[1]),) + tuple(map(float, l[2].split())) for l in lines if l[0] == "tap"]
moves = [(float(l[1]),) + tuple(map(float, l[2].split())) for l in lines if l[0] == "move"]
GLIDE = 0.8      # demo.sh waits 0.9 s after logging a move, so the click lands after it
FPS = 30         # the app is filmed at 10 fps; the cursor is drawn at 30
def film_scale():
    # Captions are sized for a 1x film. A Retina (2x) film is twice as wide, so scale them with it.
    # DEMO_SCALE overrides; otherwise a film 2200 px or wider counts as 2x (a 1280-wide window on Retina is 2560).
    if os.environ.get("DEMO_SCALE"):
        return float(os.environ["DEMO_SCALE"])
    try:
        w = int(subprocess.run([os.environ.get("DEMO_FFPROBE", "ffprobe"), "-v", "error", "-select_streams", "v:0",
                                "-show_entries", "stream=width", "-of", "csv=p=0", src],
                               capture_output=True, text=True, check=True).stdout.strip().split()[0])
    except Exception:
        return 1.0
    return 2.0 if w >= 2200 else 1.0
S = film_scale()
def path(axis, start, moves=moves):
    # Hold, then glide to each move's target with a smootherstep ease along a gentle arc (a hand
    # doesn't move a mouse in a ruler line), then hold there.
    segs, cx, cy = [], start[0], start[1]
    for t, x, y in moves:
        segs.append((t, t + GLIDE, cx, cy, x, y)); cx, cy = x, y
    expr = f"{cx if axis == 0 else cy:.1f}"
    for a, b, x0, y0, x1, y1 in reversed(segs):
        dx, dy = x1 - x0, y1 - y0
        dist = (dx * dx + dy * dy) ** 0.5 or 1.0
        bend = min(60.0, 0.12 * dist)                 # sideways bulge, px
        nx, ny = -dy / dist * bend, dx / dist * bend  # perpendicular to the move
        p0, d, n = (x0, dx, nx) if axis == 0 else (y0, dy, ny)
        u = f"((t-{a:.3f})/{GLIDE})"
        ease = f"({u}*{u}*{u}*({u}*(6*{u}-15)+10))"   # smootherstep
        arc = f"sin(PI*{ease})"
        expr = f"if(lt(t,{a:.3f}),{p0:.1f},if(lt(t,{b:.3f}),{p0:.1f}+({d:.1f})*{ease}+({n:.1f})*{arc},{expr}))"
    return expr
# DEMO_CAPTIONS=top-right moves captions off the bottom edge, where toasts and sheet buttons live.
CAP_XY = (f"x=w-tw-{36*S:.0f}:y={36*S:.0f}" if os.environ.get("DEMO_CAPTIONS") == "top-right"
          else f"x={28*S:.0f}:y=h-th-{44*S:.0f}")
f, chain, i = [f"[0:v]fps={FPS}[b0]"], "[b0]", 0
font_esc = font.replace("\\", "\\\\").replace(":", "\\:").replace("'", "\\'")
for k, (t, text) in enumerate(caps):
    if not text.strip(): continue
    t2 = caps[k + 1][0] if k + 1 < len(caps) else end
    txt = text.replace("\\", "\\\\").replace(":", "\\:").replace("'", "’")
    f.append(f"{chain}drawtext=fontfile='{font_esc}':text='{txt}':fontsize={26*S:.0f}:fontcolor=white:box=1:boxcolor=0x111418@0.88:boxborderw={16*S:.0f}:{CAP_XY}:enable='between(t,{t:.2f},{t2:.2f})'[c{i}]")
    chain = f"[c{i}]"; i += 1
for j, (t, x, y) in enumerate(taps):
    f.append(f"{chain}[1:v]overlay=x={x-36:.0f}:y={y-36:.0f}:enable='between(t,{t:.2f},{t+0.7:.2f})'[c{i}]")
    chain = f"[c{i}]"; i += 1
if cursor and moves:
    # One overlay per chunk of moves, so each expression stays short enough for ffmpeg's
    # evaluator: a film with ~150 moves failed as a single nested if() (2026-12-07).
    CH = 15
    start = (640.0, 420.0)
    for k in range(0, len(moves), CH):
        part = moves[k:k + CH]
        s0 = start if k == 0 else (moves[k - 1][1], moves[k - 1][2])
        a = 0.0 if k == 0 else part[0][0]
        b = moves[k + CH][0] if k + CH < len(moves) else end + 1
        f.append(f"{chain}[2:v]overlay=x='{path(0, s0, part)}':y='{path(1, s0, part)}':eval=frame:enable='gte(t,{a:.3f})*lt(t,{b:.3f})'[c{i}]")
        chain = f"[c{i}]"; i += 1
cmd = [os.environ.get("DEMO_FFMPEG", "ffmpeg"), "-v", "error", "-y", "-i", src, "-loop", "1", "-i", ring] + (["-loop", "1", "-i", cursor] if cursor and moves else [])
cmd += ["-t", f"{end:.2f}"]
cmd += ["-filter_complex", ";".join(f), "-map", chain, "-r", str(FPS)] + ["-shortest", "-c:v", "libx264", "-crf", "22", "-preset", "veryfast", "-pix_fmt", "yuv420p", out]
subprocess.run(cmd, check=True, stdin=subprocess.DEVNULL)
print(out)
