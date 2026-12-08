#!/usr/bin/env python3
"""Narration for filmed demos, with the local Kokoro model (offline, CPU).

  demo_voice.py synth <cache-dir> <text>        voice one line (cached by text+voice); prints its length in s
  demo_voice.py mix <name.events> <in.mp4> <out.mp4> <cache-dir>
                                                mix every `say` line in at its time (and `cap` lines
                                                too with DEMO_SPEAK_CAPS=1; by default captions are read,
                                                not heard)

Env: DEMO_TTS_DIR (the Kokoro files, default ~/.local/share/kokoro), DEMO_VOICE (default af_heart), DEMO_SPEED (1.0), DEMO_PRONOUNCE (extra "word=spoken" file).
Spoken text goes through the pronunciation list first (built in: LEZ → L E Z, PUK, RLN, …), so a caption
can keep the written form.
"""
import hashlib, os, re, subprocess, sys, wave
import numpy as np

TTS = os.environ.get("DEMO_TTS_DIR", os.path.expanduser("~/.local/share/kokoro"))   # kokoro-v1.0.onnx + voices-v1.0.bin (+ kokoro_onnx)
VOICE = os.environ.get("DEMO_VOICE", "af_heart")
SPEED = float(os.environ.get("DEMO_SPEED", "1.0"))
os.environ.setdefault("OMP_NUM_THREADS", "4")
SAY = {"LEZ": "L E Z", "PUK": "P U K", "RLN": "R L N", "LGX": "L G X", "QML": "Q M L", "UI": "U I",
       "CLI": "C L I", "RPC": "R P C", "ETH": "eeth", "e.g.": "for example", "i.e.": "that is"}

def pronounce(text):
    table = dict(SAY)
    extra = os.environ.get("DEMO_PRONOUNCE")
    if extra and os.path.exists(extra):
        for line in open(extra):
            if "=" in line and not line.startswith("#"):
                k, v = line.rstrip("\n").split("=", 1); table[k.strip()] = v.strip()
    for k, v in table.items():
        text = re.sub(r"(?<![\w.])" + re.escape(k) + r"(?![\w])", v, text)
    return text.replace('"', "")

def cache_path(cache, text):
    h = hashlib.sha1(f"{VOICE}|{SPEED}|{text}".encode()).hexdigest()[:16]
    return os.path.join(cache, f"{h}.wav")

def synth(cache, text):
    os.makedirs(cache, exist_ok=True)
    f = cache_path(cache, text)
    if not os.path.exists(f):
        sys.path.insert(0, TTS)
        from kokoro_onnx import Kokoro
        kok = Kokoro(os.path.join(TTS, "kokoro-v1.0.onnx"), os.path.join(TTS, "voices-v1.0.bin"))
        samples, rate = kok.create(pronounce(text), voice=VOICE, speed=SPEED, lang="en-us")
        pcm = (np.clip(samples, -1, 1) * 32767).astype("<i2")
        with wave.open(f + ".tmp", "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate); w.writeframes(pcm.tobytes())
        os.replace(f + ".tmp", f)
    with wave.open(f) as w:
        return f, w.getnframes() / w.getframerate()

def mix(events, src, out, cache):
    lines = []
    for raw in open(events):
        p = raw.rstrip("\n").split(" ", 2)
        spoken = ("cap", "say") if os.environ.get("DEMO_SPEAK_CAPS") == "1" else ("say",)
        if p[0] in spoken and len(p) > 2 and p[2].strip():
            lines.append((float(p[1]), p[2].strip()))
    if not lines:
        subprocess.run(["cp", src, out], check=True); return
    inputs, filters = [], []
    for k, (t, text) in enumerate(lines):
        f, dur = synth(cache, text)
        inputs += ["-i", f]
        filters.append(f"[{k+1}:a]adelay={int((t + 0.1) * 1000)}:all=1[a{k}]")
        print(f"{t+0.1:6.2f}s  {dur:4.1f}s  {text}")
    m = "".join(f"[a{k}]" for k in range(len(lines))) + f"amix=inputs={len(lines)}:normalize=0,apad[aout]"
    subprocess.run([os.environ.get("DEMO_FFMPEG", "ffmpeg"), "-v", "error", "-y", "-i", src, *inputs, "-filter_complex", ";".join(filters + [m]),
                    "-map", "0:v", "-map", "[aout]", "-c:v", "copy", "-c:a", "aac", "-b:a", "128k", "-ac", "2", "-shortest", out],
                   check=True)

if __name__ == "__main__":
    if sys.argv[1] == "synth":
        print(f"{synth(sys.argv[2], ' '.join(sys.argv[3:]))[1]:.2f}")
    elif sys.argv[1] == "mix":
        mix(*sys.argv[2:6])
    else:
        sys.exit(__doc__)
