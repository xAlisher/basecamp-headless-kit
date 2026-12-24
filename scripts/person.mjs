// person.mjs: use Basecamp with only what a person has: eyes and hands. For quorum seats (QUORUM.md).
//   QML_INSPECTOR_PORT=<port> SHOTS=<dir> node person.mjs <action> [args] [, <action> [args]] …
// Actions (separate several with a lone comma):
//   look [name]            just look
//   tap <x> <y>            click there; prints how long until the screen first changed
//   double <x> <y>         two clicks as fast as the driver can
//   type <text>            type into the box that has the cursor (tap it first)
//   enter                  press Enter
//   clear                  empty the box that has the cursor
//   scroll <x> <y> <dy>    scroll what is under the point by dy (positive = down)
//   wait <seconds>         (at most 60)
// Every call ends with a screenshot in $SHOTS (NNN-<action>.png), and every line goes to $SHOTS/actions.log.
// Coordinates are window points: a 1280-wide window is 1280 wide, whatever the screenshot's pixel size
// (on macOS the shot is scaled down to points). Used on macOS only so far: on sway, check that `scroll` and `type` find
// the item under the point (they map global coordinates) before trusting a run. There is deliberately no list, eval or click by name.
import { appendFileSync, existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { join, resolve } from "node:path";
import { FRAMEWORK } from "./_env.mjs";

const { Inspector, App } = await import(FRAMEWORK);
const insp = new Inspector(), app = new App(insp);
const OUT = resolve(process.env.SHOTS || "person-shots");
mkdirSync(OUT, { recursive: true });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const say = (s) => { console.log(s); appendFileSync(join(OUT, "actions.log"), `${new Date().toISOString()} ${s}\n`); };
const send = async (cmd, p) => { const r = await insp.send(cmd, p); if (r.error) throw new Error(r.error); return r; };
const on = async (id, js) => (await send("evaluate", { objectId: id, expression: `(function(){ ${js} }).call(this)` })).result;
const image = async () => { const r = await app.screenshot(); return r.image || (r.result && r.result.image); };
const num = (v, what) => { const n = Number(v); if (v === undefined || !Number.isFinite(n)) throw new Error(`${what} must be a number`); return n; };

const mainWindow = async () => {
  const m = ((await app.findByProperty("objectName", "logosMainWindow")).matches || [])[0];
  if (!m) throw new Error("no Basecamp main window");
  const g = ((await app.getProperties(m.id)).properties || []).find((p) => p.name === "geometry");
  return g.value;
};
const inside = (g, x, y) => { if (x < 0 || y < 0 || x >= g.width || y >= g.height) throw new Error(`${x},${y} is outside the ${g.width}x${g.height} window`); };

// Click, then watch the window for up to 3 s. The time includes one screenshot (about 0.1 s).
const click = async (x, y, times) => {
  inside(await mainWindow(), x, y);
  const before = await image(), t0 = Date.now();
  for (let i = 0; i < times; i++) await send("click", { x, y });
  let last = before, first = 0, moved = 0;
  while (Date.now() - t0 < 3000) {
    const now = await image(), t = Date.now() - t0;
    if (now !== last) { first ||= t; moved = t; last = now; }
    else if (first && t - moved > 700) break;
    await sleep(50);
  }
  return first ? `screen changed after ${first} ms, last change ${moved} ms` : "nothing changed on screen in 3 s";
};
// A window in the background never gets a text cursor, so the box a tap lands on is remembered here (in
// $SHOTS/.box, between calls) and typing goes to it, as it would for a person. Tapping elsewhere leaves it.
const BOX = join(OUT, ".box");
const box = () => (existsSync(BOX) ? readFileSync(BOX, "utf8") : "");
const boxAt = async (g, x, y) => {
  for (const m of (await app.findByProperty("activeFocusOnPress", true)).matches || []) {
    try {
      if ((await on(m.id, `if (this.cursorPosition === undefined || !this.visible || !this.enabled || this.readOnly) return false;
        if (this.Window && this.Window.window && this.Window.window.visibility === 0) return false;
        for (var a = this; a; a = a.parent) {
          if (a !== this && !a.clip) continue;
          var p = a.mapFromGlobal(${g.x + x}, ${g.y + y}), pad = a === this ? 12 : 0;
          if (p.x < -pad || p.y < -pad || p.x >= a.width + pad || p.y >= a.height + pad) return false;
        }
        return true`)) === true) return m.id;
    } catch { /* not an Item */ }
  }
  return "";
};
const intoBox = async (js) => {
  if (!box()) throw new Error("no box has the cursor: tap one first");
  try { return await on(box(), js); } catch { writeFileSync(BOX, ""); throw new Error("that box is gone: tap one again"); }
};
const focusAt = async (x, y) => {
  const next = await boxAt(await mainWindow(), x, y), was = box();
  if (was && was !== next) await on(was, "if (this.editingFinished) this.editingFinished()").catch(() => {});
  writeFileSync(BOX, next);
  return next ? "; cursor is in this box" : "";
};

const actions = {
  look: async () => "",
  tap: async ([x, y]) => {
    x = num(x, "x"); y = num(y, "y");
    const b = await focusAt(x, y);   // looked up before the click, which may move things
    return (await click(x, y, 1)) + b;
  },
  double: async ([x, y]) => click(num(x, "x"), num(y, "y"), 2),
  type: async (a) => { await intoBox(`this.insert(this.length, ${JSON.stringify(a.join(" "))}); if (this.textEdited) this.textEdited(); return "ok"`); await sleep(300); return ""; },
  enter: async () => { await intoBox('if (this.accepted) this.accepted(); if (this.editingFinished) this.editingFinished(); return "ok"'); await sleep(500); return ""; },
  clear: async () => { await intoBox('this.clear ? this.clear() : (this.text = ""); if (this.textEdited) this.textEdited(); return "ok"'); await sleep(200); return ""; },
  wait: async ([s]) => { await sleep(Math.min(60, num(s, "seconds")) * 1000); return ""; },
  scroll: async ([x, y, dy]) => {
    x = num(x, "x"); y = num(y, "y"); dy = num(dy, "dy");
    const g = await mainWindow(); inside(g, x, y);
    let best = null;
    for (const m of (await app.findByProperty("interactive", true)).matches || []) {
      try {
        const s = await on(m.id, `if (this.contentY === undefined || !this.visible || !(this.contentHeight > this.height + 1)) return "";
          if (this.Window && this.Window.window && this.Window.window.visibility === 0) return "";
          var p = this.mapFromGlobal(${g.x + x}, ${g.y + y});
          return p.x >= 0 && p.y >= 0 && p.x < this.width && p.y < this.height ? String(this.width * this.height) : ""`);
        if (s && (!best || +s < best.area)) best = { id: m.id, area: +s };
      } catch { /* not an Item */ }
    }
    if (!best) return "nothing to scroll there";
    const r = await on(best.id, `var top = this.originY || 0, was = this.contentY;
      this.contentY = Math.max(top, Math.min(was + ${dy}, top + this.contentHeight - this.height));
      return Math.round(this.contentY - was) + (this.contentY >= top + this.contentHeight - this.height - 1 ? " (bottom)" : this.contentY <= top ? " (top)" : "")`);
    await sleep(300);
    return `moved ${r}`;
  },
};

let name = "look";
try {
  const steps = [[]];
  for (const a of process.argv.slice(2)) a === "," ? steps.push([]) : steps.at(-1).push(a);
  for (const [k, ...args] of steps.filter((s) => s.length)) {
    if (!Object.hasOwn(actions, k)) throw new Error(`unknown action ${k}; use ${Object.keys(actions).join(", ")}`);
    name = k;
    const r = await actions[k](args);
    say(`${[k, ...args].join(" ")}${r ? `: ${r}` : ""}`);
  }
} catch (e) {
  say(`ERR ${e.message}`);
  process.exitCode = 1;
}
try {
  const n = String(readdirSync(OUT).filter((f) => /^\d{3}-/.test(f)).length + 1).padStart(3, "0");
  const f = join(OUT, `${n}-${name}.png`);
  writeFileSync(f, Buffer.from(await image(), "base64"));
  if (process.platform === "darwin") execFileSync("sips", ["--resampleWidth", String((await mainWindow()).width), f], { stdio: "ignore" });
  say(`shot ${f}`);
} catch (e) {
  say(`ERR screenshot: ${e.message}`);
  process.exitCode = 1;
}
insp.disconnect();
