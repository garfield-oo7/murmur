// Drives the compiled Swift PieceEditor (bridge) against T3's real message box in Electron.
const R = require("node:path").join(__dirname, ".."); const { spawn } = require("node:child_process"); const path = require("node:path");
const { open, wait } = require(R + "/native.cjs"); const { chunks, suffixEdit, graphemes } = require(R + "/edits.cjs"); const { strategies, make } = require(R + "/strategies.cjs");
async function start(bin = "bridge") {
  const h = await open();
  const child = spawn(path.join(process.env.MURMUR_WORK, bin), [], { stdio: ["pipe", "pipe", "inherit"] });
  let buf = "", waiting = null; const lines = [];
  child.stdout.on("data", (d) => { buf += d; let i; while ((i = buf.indexOf("\n")) >= 0) { const l = JSON.parse(buf.slice(0, i)); buf = buf.slice(i + 1); waiting ? (waiting(l), waiting = null) : lines.push(l); } });
  const next = () => lines.length ? Promise.resolve(lines.shift()) : new Promise((r) => (waiting = r));
  const say = (o) => child.stdin.write(JSON.stringify(o) + "\n");
  const ax = (f) => h.ax.pooled(f);
  const range = () => ax(() => { const e = h.ax.focused(); return e && h.ax.selectedRange(e); });
  const string = (a, n) => ax(() => h.ax.string(h.ax.focused(), a, n));
  await next(); // ready
  /** Runs one edit. hook(op, msg) may inject things before the call is served. */
  async function swift(typed, anchor, target, hook = () => {}, refusal = () => null) {
    const stat = { selects: 0, types: 0, log: [] }, t0 = performance.now();
    const home = ax(() => h.ax.focusedKey());
    say({ typed, anchor, target });
    for (;;) {
      const q = await next(); await hook(q, stat);
      stat.log.push([Math.round(performance.now() - t0), q.op, q.at, q.n ?? q.s]);
      if (q.op === "outcome") return { ...stat, out: q.out, why: q.why, took: performance.now() - t0 };
      if (q.op === "select") {
        if (refusal(stat)) { say({ ok: false }); continue; }
        stat.selects++; ax(() => h.ax.setSelectedRange(h.ax.focused(), q.at, q.n)); say({ ok: true });
      }
      else if (q.op === "selection") { const r = range(); say(r ? { r: [r.location, r.length] } : {}); }
      else if (q.op === "text") { const s = string(q.at, q.n); say(s === null ? {} : { s }); }
      else if (q.op === "refusal") { const why = ax(() => h.ax.focusedKey()) !== home ? "focus moved" : refusal(stat); say(why ? { s: why } : {}); }
      else if (q.op === "type") {
        if (refusal(stat)) { say({ ok: false }); continue; }
        stat.types++; h.text(q.s); say({ ok: true });
      }
    }
  }
  const plan = async (typed, target) => { say({ plan: 1, typed, target }); return (await next()).pieces; };
  const cut = async (t) => { say({ chunks: t, typed: "", target: "" }); return (await next()).chunks; };
  /** Fills the box and types the live words; returns the AX anchor, or null when set-up failed. */
  async function set(before, live, after, units, opts = {}) {
    await h.page(`harness.stream(0); clearInterval(window.__fz); window.__off?.(); harness.reset(${JSON.stringify(before + after)},{...${JSON.stringify(opts)},fromEnd:${units ?? after.length}})`);
    for (const c of await cut(live)) h.text(c);
    for (let i = 0; i < 120 && (await h.page("harness.value()")) !== before + live + after; i++) await wait(5);
    if ((await h.page("harness.value()")) !== before + live + after) return null;
    for (let i = 0; i < 200; i++) { const r = range(); if (r && !r.length && r.location >= live.length && string(r.location - live.length, live.length) === live) return r.location - live.length; await wait(5); }
    return null;
  }
  /** LiveTyper: PieceEditor, then the ⌫ path when untouched. */
  async function release(engine, live, anchor, target, hook, refusal) {
    if (engine === "today") { const m = make(h), t0 = performance.now(); await strategies["A today: a backspace per letter"](m, live, target); return { out: "today", why: m.count.stopped ?? "", took: performance.now() - t0, log: [], selects: 0 }; }
    const r = await swift(live, anchor, target, hook, refusal);
    if (r.out === "untouched") {
      const caret = range();
      if (refusal?.(r) || !caret || caret.length || caret.location !== anchor + live.length) {
        r.out = "stopped"; r.why = "field changed"; return r;
      }
      const m = make(h); await strategies["A today: a backspace per letter"](m, live, target); r.out = "untouched+today";
    }
    return r;
  }
  const burnFn = "window.__burn=(ms)=>{const e=performance.now()+ms;while(performance.now()<e);};0";
  await h.page(burnFn);
  const settle = async (ms = 400) => { await h.page("harness.stream(0); clearInterval(window.__fz); window.__off?.(); 0"); await wait(ms); await h.page("0"); await wait(100); return h.page("harness.read()"); };
  return { h, wait, range, string, swift, plan, cut, set, release, settle, close: () => { child.kill(); h.close(); }, suffixEdit, graphemes, chunks };
}
module.exports = { start };
