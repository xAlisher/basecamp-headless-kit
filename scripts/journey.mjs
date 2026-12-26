// journey.mjs: play a fixed user journey against a running app and check real outcomes step by step.
//   QML_INSPECTOR_PORT=<port> node journey.mjs <file.journey> [--out <dir>] [--run <RUN>]
// Prints one line per step and writes <out>/<journey>.result.json. Exit 0 = every check passed.
// Journey file, one command a line (blank lines and # comments ignored):
//   step <title>                  start a named step (results are reported per step)
//   click <sel>                   click the first visible match (sel: name, name@N = Nth visible, name%Text = exact text)
//   clicktext <visible text>      click by visible text (last resort: it can hit a hidden page)
//   scrollto <sel>                scroll the nearest scrollable parent so the item is in view (rows below the fold)
//   xy <x> <y>                    click at window coordinates (native widgets with no objectName, e.g. a tab's x)
//   set <sel> <text>              set a field's text (what typing would produce)
//   on <sel> :: <js>              evaluate one expression on the item (side effects allowed)
//   eval <js>                     evaluate in the first QML engine
//   expect <sel> :: <js>          poll until the expression on the item is truthy (default timeout 15 s)
//   expectvisible <sel>           poll until a visible match exists
//   expectgone <sel>              poll until no visible match exists
//   expecteval <js>               poll until the expression in the first engine is truthy
//   expectstays <ms> <sel> :: <js>  truthy now and at every look for that long (about 10 a second, so a shorter blink can slip by)
//   expectstaysgone <ms> <sel>    no visible match now or at any look for that long (an error that must not flash up)
//   settle [ms]                   wait until two screenshots in a row are identical, at most ms (default: the timeout); put it
//                                 before a shot. A view with an endless animation never settles.
//   timeout <ms>                  default timeout for the expect* commands that follow
//   wait <ms>
//   shot <name>                   screenshot to <out>/<journey>.<name>.png
//   resize <W> <H>                resize the run's window (needs --run; mac: resize-mac.sh, linux: resize.sh)
// On the first failure the journey stops, takes <journey>.FAIL.png and reports the step and the reason.
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { FRAMEWORK } from "./_env.mjs";

const HERE = dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const file = argv.find((a) => !a.startsWith("--") && !argv[argv.indexOf(a) - 1]?.startsWith("--"));
const opt = (k, d) => { const i = argv.indexOf(k); return i >= 0 ? argv[i + 1] : d; };
if (!file) { console.error("usage: node journey.mjs <file.journey> [--out dir] [--run RUN]"); process.exit(2); }
const OUT = resolve(opt("--out", process.env.SHOTS || ".")); mkdirSync(OUT, { recursive: true });
const RUN = opt("--run", process.env.RUN || "");
const NAME = basename(file).replace(/\.journey$/, "");

const { Inspector, App } = await import(FRAMEWORK);
const insp = new Inspector();
const app = new App(insp);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const evalOn = async (id, expression) => {
  const r = await insp.send("evaluate", id ? { objectId: id, expression } : { expression });
  if (r.error) throw new Error(r.error);
  return r.result !== undefined ? r.result : r;
};
// "On screen": QML visible, not transparent, its window not hidden, and its centre inside the window and inside
// every clipping parent (a scrolled-out list row is not on screen). Basecamp hosts each section in its own
// widget, and a hidden section keeps visible === true; only its window's visibility drops to 0 (Hidden).
const ON_SCREEN = '(function(){ if (!(this.visible === true && this.opacity > 0)) return false; var w = this.Window ? this.Window.window : null; if (w && w.visibility === 0) return false; var cx = this.width / 2, cy = this.height / 2; if (w) { var p = this.mapToItem(null, cx, cy); if (p.x < 0 || p.y < 0 || p.x > this.Window.width || p.y > this.Window.height) return false; } for (var a = this.parent; a; a = a.parent) { if (a.clip) { var q = this.mapToItem(a, cx, cy); if (q.x < 0 || q.y < 0 || q.x > a.width || q.y > a.height) return false; } } return true }).call(this)';
const truthy = (v) => v === true || v === "true" || (typeof v === "number" && v !== 0) || (typeof v === "string" && v !== "" && v !== "false" && v !== "0");
// The same selector rules as ui.mjs; returns null instead of throwing when nothing visible matches.
const findVisible = async (sel) => {
  const pc = sel.indexOf("%");
  const at = pc > 0 ? -1 : sel.lastIndexOf("@");
  const name = pc > 0 ? sel.slice(0, pc) : at > 0 ? sel.slice(0, at) : sel;
  const want = pc > 0 ? sel.slice(pc + 1) : null;
  let skip = at > 0 ? +sel.slice(at + 1) : 0;
  for (const m of (await app.findByProperty("objectName", name)).matches || []) {
    try {
      if ((await evalOn(m.id, ON_SCREEN)) !== true) continue;
      if (want !== null && (await evalOn(m.id, "String(text)")) !== want) continue;
      if (skip === 0) return m.id;
      skip--;
    } catch { /* not an Item */ }
  }
  return null;
};
// Any shown match (QML visible, window not hidden), ignoring clipping: what scrollto needs to find a row below the fold.
const SHOWN = '(function(){ return this.visible === true && !(this.Window && this.Window.window && this.Window.window.visibility === 0) }).call(this)';
const findShown = async (sel) => {
  const name = sel.split(/[@%]/)[0];
  for (const m of (await app.findByProperty("objectName", name)).matches || []) {
    try { if ((await evalOn(m.id, SHOWN)) === true) return m.id; } catch { /* not an Item */ }
  }
  return null;
};
const SCROLL_INTO_VIEW = '(function(){ for (var a = this.parent; a; a = a.parent) { if (a.contentY !== undefined && a.contentHeight !== undefined && a.height > 0) { var p = this.mapToItem(a.contentItem || a, 0, 0); a.contentY = Math.max(0, Math.min(p.y - a.height / 2 + this.height / 2, a.contentHeight - a.height)); return "ok" } } return "no scrollable parent" }).call(this)';
const need = async (sel) => { const id = await findVisible(sel); if (!id) throw new Error(`no visible ${sel}`); return id; };
const wrap = (js) => `(function(){ return (${js}) }).call(this)`;
const split2 = (s) => { const i = s.indexOf(" :: "); if (i < 0) throw new Error(`expected "<sel> :: <js>" in: ${s}`); return [s.slice(0, i).trim(), s.slice(i + 4).trim()]; };
const shot = async (name) => {
  const r = await app.screenshot(); const img = r.image || (r.result && r.result.image);
  const p = join(OUT, `${NAME}.${name}.png`); writeFileSync(p, Buffer.from(img, "base64")); return p;
};
let TIMEOUT = 15000;
const poll = async (what, fn) => {
  const t0 = Date.now(); let last = "";
  while (Date.now() - t0 < TIMEOUT) {
    try { if (await fn()) return; } catch (e) { last = e.message; }
    await sleep(250);
  }
  throw new Error(`timed out after ${TIMEOUT} ms waiting for ${what}${last ? ` (${last.slice(0, 160)})` : ""}`);
};

// The opposite of poll: every look must pass. The first one that doesn't is the failure, with the time it happened.
const hold = async (ms, what, fn) => {
  const t0 = Date.now(); let looks = 0;
  for (;;) {
    const at = Date.now() - t0;
    if (!(await fn())) throw new Error(`${what} at ${at} ms (it had to hold for ${ms} ms; ${looks} looks were fine)`);
    looks++;
    if (Date.now() - t0 >= ms) return;
    await sleep(100);
  }
};
const splitMs = (s, usage) => { const m = /^(\d+)\s+(\S.*)$/.exec(s); if (!m) throw new Error(`usage: ${usage}`); return [+m[1], m[2]]; };
const picture = async () => { const r = await app.screenshot(); return r.image || (r.result && r.result.image); };

const cmds = {
  click: async (a) => { const r = await insp.send("click", { objectId: await need(a) }); if (r.error) throw new Error(r.error); },
  scrollto: async (a) => { await poll(`${a} to scroll into view`, async () => {
      const id = await findShown(a); if (!id) return false;
      const r = await evalOn(id, SCROLL_INTO_VIEW); if (r !== "ok") throw new Error(`scrollto ${a}: ${r}`);
      await sleep(300); return !!(await findVisible(a)); }); },
  xy: async (a) => { const [x, y] = a.split(/\s+/).map(Number); const r = await insp.send("click", { x, y }); if (r.error) throw new Error(r.error); },
  clicktext: async (a) => { const r = await app.click(a); if (r && r.error) throw new Error(r.error); },
  set: async (a) => { const i = a.indexOf(" "); const sel = i < 0 ? a : a.slice(0, i); const text = i < 0 ? "" : a.slice(i + 1);
    await evalOn(await need(sel), `(function(){ this.text = ${JSON.stringify(text)}; return "x" }).call(this)`); },
  on: async (a) => { const [sel, js] = split2(a); await evalOn(await need(sel), wrap(js)); },
  eval: async (a) => { await evalOn(null, a); },
  expect: async (a) => { const [sel, js] = split2(a); await poll(`${sel} :: ${js}`, async () => { const id = await findVisible(sel); return id && truthy(await evalOn(id, wrap(js))); }); },
  expectvisible: async (a) => { await poll(`${a} visible`, async () => !!(await findVisible(a))); },
  expectgone: async (a) => { await poll(`${a} gone`, async () => !(await findVisible(a))); },
  expecteval: async (a) => { await poll(a, async () => truthy(await evalOn(null, a))); },
  expectstays: async (a) => { const [ms, rest] = splitMs(a, "expectstays <ms> <sel> :: <js>"); const [sel, js] = split2(rest);
    await hold(ms, "not true", async () => { const id = await findVisible(sel); return !!id && truthy(await evalOn(id, wrap(js))); }); },
  expectstaysgone: async (a) => { const [ms, sel] = splitMs(a, "expectstaysgone <ms> <sel>");
    await hold(ms, "on screen", async () => !(await findVisible(sel))); },
  settle: async (a) => { const most = a ? +a : TIMEOUT; if (!(most > 0)) throw new Error("usage: settle [ms]");
    const t0 = Date.now(); let last = await picture();
    for (;;) {
      await sleep(250); const next = await picture();
      if (next && next === last) return;
      if (Date.now() - t0 >= most) throw new Error(`the picture was still changing after ${most} ms`);
      last = next;
    } },
  timeout: async (a) => { TIMEOUT = +a; },
  wait: async (a) => { await sleep(+a); },
  shot: async (a) => { await shot(a); },
  resize: async (a) => {
    if (!RUN) throw new Error("resize needs --run <RUN>");
    const [w, h] = a.split(/\s+/);
    const mac = process.platform === "darwin";
    execFileSync("/bin/bash", [join(HERE, mac ? "mac/resize-mac.sh" : "resize.sh"), RUN, w, h], { stdio: "ignore" });
    await sleep(800);
  },
};

const lines = readFileSync(file, "utf8").split("\n").map((l) => l.trim()).filter((l) => l && !l.startsWith("#"));
const steps = []; let cur = null; let failed = null;
const begin = (title) => { cur = { step: title, ok: true, ms: 0 }; steps.push(cur); };
const t0all = Date.now();
for (const line of lines) {
  const sp = line.indexOf(" "); const cmd = sp < 0 ? line : line.slice(0, sp); const arg = sp < 0 ? "" : line.slice(sp + 1).trim();
  if (cmd === "step") { if (failed) break; begin(arg); continue; }
  if (!cur) begin("(start)");
  if (failed) break;
  const fn = cmds[cmd];
  const t0 = Date.now();
  try {
    if (!fn) throw new Error(`unknown command ${cmd}`);
    await fn(arg);
  } catch (e) {
    cur.ok = false; cur.error = `${line}: ${e.message}`.slice(0, 400);
    try { cur.shot = await shot("FAIL"); } catch { /* app may be gone */ }
    failed = cur;
  }
  cur.ms += Date.now() - t0;
}
const skipped = failed ? lines.filter((l) => l.startsWith("step ")).map((l) => l.slice(5).trim()).filter((t) => !steps.find((s) => s.step === t)) : [];
const result = { journey: NAME, ok: !failed, ms: Date.now() - t0all, steps, skipped };
for (const s of steps) console.log(`${s.ok ? "PASS" : "FAIL"} ${String(s.ms).padStart(6)} ms  ${s.step}${s.ok ? "" : `\n     ${s.error}`}`);
for (const s of skipped) console.log(`SKIP           ${s}`);
console.log(`${result.ok ? "PASSED" : "FAILED"} ${NAME} in ${(result.ms / 1000).toFixed(1)} s`);
writeFileSync(join(OUT, `${NAME}.result.json`), JSON.stringify(result, null, 1));
insp.disconnect();
process.exitCode = result.ok ? 0 : 1;
