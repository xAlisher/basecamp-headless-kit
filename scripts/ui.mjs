// ui.mjs — drive a running Basecamp (or any app with the Logos QML inspector) step by step.
//   QML_INSPECTOR_PORT=<port> node ui.mjs <step> <step> …
// Steps:
//   list                       interactive elements: [objectName, text, type, local geometry]
//   obj:<objectName>           click the first VISIBLE match (prefer this; never click by text)
//   text:<visible text>        click by text (last resort: it silently hits the wrong item)
//   xy:<x>,<y>                 click at window coordinates
//   props:<objectName>         x/y/width/height/visible of every match (local coordinates)
//   eval:<js>                  evaluate in the first QML engine's root context (e.g. backend.openApp("x",""))
//   on:<objectName>::<js>      evaluate with `this` = the first visible match (any engine)
//   keys:<text>                type text into the focused item
//   typefile:<objectName>:<file>  type a secret from a file (a password) letter by letter; the secret is
//                              never on a command line or printed (UI_TYPE_MS between letters, default 90)
//   touch:<objectName>:<ms>    a real touch press–hold–release on the match's centre (QtTest);
//                              needs QtTest importable in the app (ENV="QML_IMPORT_PATH=<dir with QtTest>")
//   shot:<path.png>            screenshot of the window (relative names go to $SHOTS or cwd)
//   settle:<ms>                wait until two screenshots in a row are identical, at most <ms>; use it before shot:
//   wait:<ms>
// Prints one line per step. Exit 1 on the first error.
import { readFileSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";

import { FRAMEWORK } from "./_env.mjs";
const { Inspector, App } = await import(FRAMEWORK);
const insp = new Inspector();
const app = new App(insp);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const evalOn = async (id, expression) => {
  const r = await insp.send("evaluate", id ? { objectId: id, expression } : { expression });
  if (r.error) throw new Error(r.error);
  return r.result !== undefined ? r.result : r;
};
// "Visible" means on screen: QML visible, not transparent, its window not hidden, and its centre inside the window
// and inside every clipping parent (a scrolled-out list row is not on screen). Basecamp hosts each section in
// its own widget, and a hidden section keeps visible === true; only its window's visibility drops to 0.
const ON_SCREEN = '(function(){ if (!(this.visible === true && this.opacity > 0)) return false; var w = this.Window ? this.Window.window : null; if (w && w.visibility === 0) return false; var cx = this.width / 2, cy = this.height / 2; if (w) { var p = this.mapToItem(null, cx, cy); if (p.x < 0 || p.y < 0 || p.x > this.Window.width || p.y > this.Window.height) return false; } for (var a = this.parent; a; a = a.parent) { if (a.clip) { var q = this.mapToItem(a, cx, cy); if (q.x < 0 || q.y < 0 || q.x > a.width || q.y > a.height) return false; } } return true }).call(this)';
const firstVisible = async (sel) => {
  // "name%text": the first visible match whose text is exactly `text` (an account row by name).
  const pc = sel.indexOf("%");
  if (pc > 0) {
    const nm = sel.slice(0, pc), want = sel.slice(pc + 1);
    for (const m of (await app.findByProperty("objectName", nm)).matches || []) {
      try {
        if ((await evalOn(m.id, ON_SCREEN)) === true && (await evalOn(m.id, "String(text)")) === want) return m.id;
      } catch { /* not an Item */ }
    }
    throw new Error(`no visible ${nm} with text ${want}`);
  }
  // "name@N": the Nth visible match (0-based), for repeated delegates (account rows).
  const at = sel.lastIndexOf("@");
  const name = at > 0 ? sel.slice(0, at) : sel;
  let skip = at > 0 ? +sel.slice(at + 1) : 0;
  const ms = (await app.findByProperty("objectName", name)).matches || [];
  for (const m of ms) {
    try {
      if ((await evalOn(m.id, ON_SCREEN)) === true) { if (skip === 0) return m.id; skip--; }
    } catch { /* not an Item */ }
  }
  if (at > 0) throw new Error(`no visible match ${sel}`);
  if (ms.length) return ms[0].id;
  throw new Error(`no object named ${name}`);
};

try {
  for (const step of process.argv.slice(2)) {
    const [kind, ...rest] = step.split(":");
    const arg = rest.join(":");
    if (step === "list") {
      const li = await app.listInteractive();
      console.log(JSON.stringify((li.elements || []).map((e) =>
        [e.objectName, e.text, e.type, e.geometry && [e.geometry.x, e.geometry.y, e.geometry.width, e.geometry.height]])));
    } else if (kind === "obj") {
      const id = await firstVisible(arg);
      console.log(JSON.stringify(await insp.send("click", { objectId: id })).slice(0, 160));
    } else if (kind === "text") {
      console.log(JSON.stringify(await app.click(arg)).slice(0, 160));
    } else if (kind === "xy") {
      const [x, y] = arg.split(",").map(Number);
      console.log(JSON.stringify(await insp.send("click", { x, y })).slice(0, 160));
    } else if (kind === "props") {
      for (const m of (await app.findByProperty("objectName", arg)).matches || []) {
        const p = await app.getProperties(m.id); const q = p.properties || p;
        console.log(m.id, JSON.stringify({ x: q.x, y: q.y, w: q.width, h: q.height, visible: q.visible }));
      }
    } else if (kind === "eval") {
      console.log(JSON.stringify(await evalOn(null, arg)));
    } else if (kind === "on") {
      const [name, js] = arg.split("::");
      console.log(JSON.stringify(await evalOn(await firstVisible(name), `(function(){ return (${js}) }).call(this)`)));
    } else if (kind === "typefile") {
      // typefile:<objectName>:<file>: type a secret read from a file, letter by letter. The secret is read
      // here, never passed as an argument, so it doesn't show in `ps` / /proc/<pid>/cmdline, and it is
      // never printed, not even in an error.
      const i = arg.indexOf(":");
      if (i <= 0) throw new Error("usage: typefile:<objectName>:<file>");
      const name = arg.slice(0, i), file = arg.slice(i + 1);
      const id = await firstVisible(name);
      const secret = readFileSync(file, "utf8").replace(/\n+$/, "");   // like $(cat file)
      const ms = +(process.env.UI_TYPE_MS || 90);
      let pre = "";
      try {
        for (const ch of secret) {
          pre += ch;
          await evalOn(id, `(function(){ this.text = ${JSON.stringify(pre)}; return "x" }).call(this)`);
          await sleep(ms);
        }
      } catch {
        throw new Error(`typefile: typing into ${name} failed (details withheld: they may contain the secret)`);
      }
      console.log(`typed ${[...secret].length} characters into ${name}`);
    } else if (kind === "keys") {
      console.log(JSON.stringify(await insp.send("sendKeys", { text: arg })).slice(0, 120));
    } else if (kind === "touch") {
      const [name, ms] = arg.split(":"); const id = await firstVisible(name); const probe = "touchProbe" + process.pid;
      console.log("press", await evalOn(id, `(function(){ var t=this;
        var tc = Qt.createQmlObject('import QtQuick; import QtTest; TestCase { name: "${probe}"; when: false; property var seq; property var tgt }', t.parent);
        tc.objectName = "${probe}"; tc.tgt = t; tc.seq = tc.touchEvent(t); tc.seq.press(0, t, t.width/2, t.height/2).commit();
        return "pressed " + t.objectName }).call(this)`));
      await sleep(+(ms || 600));
      const pid = (await app.findByProperty("objectName", probe)).matches[0].id;
      console.log("release", await evalOn(pid, `(function(){ seq.release(0, tgt, tgt.width/2, tgt.height/2).commit(); var o=objectName; destroy(); return "released" }).call(this)`));
    } else if (kind === "shot") {
      const r = await app.screenshot(); const img = r.image || (r.result && r.result.image);
      const out = arg.startsWith("/") ? arg : resolve(process.env.SHOTS || ".", arg);
      writeFileSync(out, Buffer.from(img, "base64"));
      console.log("shot", out, r.width, r.height);
    } else if (kind === "settle") {
      const most = +arg; if (!(most > 0)) throw new Error("usage: settle:<ms>");
      const picture = async () => { const r = await app.screenshot(); return r.image || (r.result && r.result.image); };
      const t0 = Date.now(); let last = await picture();
      for (;;) {
        await sleep(250); const next = await picture();
        if (next && next === last) break;
        if (Date.now() - t0 >= most) throw new Error(`the picture was still changing after ${most} ms`);
        last = next;
      }
      console.log("settled after", Date.now() - t0, "ms");
    } else if (kind === "wait") {
      await sleep(+arg);
    } else {
      throw new Error(`unknown step ${step}`);
    }
  }
} catch (e) {
  console.error("ERR", e.message);
  process.exitCode = 1;
}
insp.disconnect();
