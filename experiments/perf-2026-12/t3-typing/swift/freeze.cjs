const { start } = require("./box.cjs");
(async () => {
  const b = await start(process.env.BIN ?? "bridge"), { h, wait } = b;
  const mine = "My own note, written by hand before dictating, must survive. ";
  const live = "Check the merge cue again before we ship the follow-up release to every user today";
  const t1 = live.replace("merge cue", "merge queue"), t2 = t1.replace("every user", "all of our users") + ".";
  const t3 = t1.replace("follow-up", "follow up").replace("Check", "Recheck").replace("every user today", "every user tomorrow.");
  const t4 = live.replace("merge cue", "merge queue and the deploy window for staging"), t5 = live.replace("every user today", "all users");
  const sel = (d, ms, times) => `let k=0; const f=()=>{ if(!getSelection().isCollapsed && k++<${times}) setTimeout(()=>__burn(${ms}),${d}); }; document.addEventListener("selectionchange",f); window.__off=()=>document.removeEventListener("selectionchange",f); 0`;
  const inp = (d, ms, times) => `let k=0; const f=()=>{ if(k++<${times}) setTimeout(()=>__burn(${ms}),${d}); }; document.addEventListener("input",f,true); window.__off=()=>document.removeEventListener("input",f,true); 0`;
  const start0 = (ms) => `setTimeout(()=>__burn(${ms}),0); 0`;
  const many = (ms, gap) => `let on=true; const g=()=>{ if(!on) return; __burn(${ms}); setTimeout(g,${gap}); }; setTimeout(g,0); window.__off=()=>{on=false}; 0`;
  const S = {};
  for (const d of [0, 5, 15, 25, 32]) for (const ms of [120, 600, 2000]) S[`selection shows +${d}, freeze ${ms}`] = { js: sel(d, ms, 9) };
  // frozen at the start so requests pile up, then again right after the selection shows
  for (const d of [0, 5, 15, 25]) for (const ms of [150, 700]) S[`pile-up 500, then shows +${d}, freeze ${ms}`] = { js: start0(500) + ";" + sel(d, ms, 9) };
  for (const d of [0, 5, 20]) for (const ms of [120, 600, 2000]) S[`after a key +${d}, freeze ${ms}`] = { js: inp(d, ms, 9) };
  for (const [ms, gap] of [[60, 5], [60, 20], [120, 5], [120, 20], [120, 60], [250, 10], [250, 40], [500, 30]]) S[`freezes of ${ms} every +${gap}`] = { js: many(ms, gap) };
  for (const f of [25, 30, 35, 40, 45, 50]) for (const d of [0, 4, 8, 12]) S[`late repeat: frozen ${f}, then shows +${d}, freeze 150`] = { js: start0(f + 10) + ";" + sel(d, 150, 1) };
  S["re-render every 40"] = { js: "harness.stream(40);0" };
  S["re-render every 40, cost 30"] = { js: "harness.stream(40);0", opts: { renderCost: 30 } };
  S["cpu 6x"] = { cpu: 6 }; S["cpu 6x + re-render every 40"] = { cpu: 6, js: "harness.stream(40);0" };
  S["cpu 6x + re-render 40, cost 5"] = { cpu: 6, js: "harness.stream(40);0", opts: { renderCost: 5 } };
  const engines = (process.env.ENGINES ?? "new,today").split(","), only = process.env.ONLY && new RegExp(process.env.ONLY);
  const table = {}; let n = 0;
  for (const [name, s] of Object.entries(S)) { if (only && !only.test(name)) continue;
    for (const [ti, target] of [t1, t2, t3, t4, t5].entries()) for (let round = 0; round < +(process.env.ROUNDS ?? 1); round++) if (!process.env.T || process.env.T.includes(ti + 1)) for (const engine of engines) {
      const anchor = await b.set(mine, live, "", 0, s.opts); if (anchor === null) { console.log("SETUP", name); continue; }
      if (s.cpu) await h.cdp("Emulation.setCPUThrottlingRate", { rate: s.cpu });
      if (s.js) { await h.contents.executeJavaScript("{" + s.js + "}"); await wait(10); }
      const r = await b.release(engine, live, anchor, target);
      // The user goes straight on typing, as the next dictation would.
      const more = process.env.MORE && r.out === "done"; if (more) { for (const c of [" And", " then", " mor", "e"]) { h.text(c); await wait(30); } }
      if (s.cpu) await h.cdp("Emulation.setCPUThrottlingRate", { rate: 1 });
      const g = await b.settle(500), tail = more ? " And then more" : ""; n++;
      const verdict = g.value === mine + target + tail ? "right" : g.value === mine + live ? "live kept" : "MIXED";
      const flags = [g.value.startsWith(mine) ? "" : "USER TEXT LOST", g.before.length === g.text.length && !g.selected ? "" : g.selected ? "left selected" : "caret off"].filter(Boolean).join(",");
      const key = [engine, r.out + (r.why ? ": " + r.why : ""), verdict, flags].join(" | "); (table[key] ??= []).push(name); 
      if (verdict === "MIXED" && r.out !== "stopped" || flags.includes("LOST")) console.log("BAD", engine, name, "t" + (ti + 1), r.out, r.why, flags, JSON.stringify(g.value), process.env.V ? JSON.stringify(r.log.filter((x) => !["text", "selection"].includes(x[1]))) : "");
      if (process.env.V && flags) console.log("CARET", name, "t" + (ti + 1), r.out, r.why, JSON.stringify(r.log.filter((x) => !["text", "selection"].includes(x[1]))), "caret", g.before.length - mine.length, "selected", g.selected, "of", g.text.length - mine.length);
      if (r.took > 4000) console.log("SLOW", engine, name, "t" + (ti + 1), Math.round(r.took));
    } }
  console.log("edits", n); for (const k of Object.keys(table).sort()) { const c = {}; for (const x of table[k]) c[x] = (c[x] ?? 0) + 1; console.log(String(table[k].length).padStart(4), k, k.includes("right |") && !k.includes("caret") && !k.includes("selected") ? "" : JSON.stringify(c)); }
  b.close();
})().catch((e) => { console.error(e); process.exit(1); });
