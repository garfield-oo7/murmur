// Part 1: where the next words land when the page was frozen through the edit. Part 2: odd surroundings.
const { start } = require("./box.cjs");
(async () => {
  const b = await start(), { h, wait } = b; const mine = "My own note, written by hand before dictating, must survive. ";
  const live = "Check the merge cue again before we ship the follow-up release to every user today"; const t1 = live.replace("merge cue", "merge queue"), t2 = t1.replace("every user", "all users") + "."; const c = {};
  const add = (k) => (c[k] = (c[k] ?? 0) + 1);
  if (process.env.PART !== "2") for (const stall of [600, 1500, 3500, 4500]) for (const target of [t1, t2]) for (let n = 0; n < 3; n++) for (const engine of ["new", "today"]) {
    const a = await b.set(mine, live, "", 0); if (a === null) continue;
    await h.contents.executeJavaScript(`setTimeout(()=>__burn(${stall}),0);0`); await wait(10); const t0 = performance.now();
    const r = await b.release(engine, live, a, target);
    for (const x of [" And", " then", " mor", "e"]) { h.text(x); await wait(40); }
    const g = await b.settle(Math.max(500, stall - (performance.now() - t0) + 600)), T = " And then more";
    const v = g.value === mine + target + T ? "right" : g.value === mine + live + T ? "live kept, next words right" : g.value.replace(/ And| then| mor|e/g, "") === (mine + live).replace(/ And| then| mor|e/g, "") ? "next words MISPLACED" : "MIXED";
    add([engine, stall, r.out + ": " + r.why, v, g.value.startsWith(mine) ? "" : "USER LOST"].join(" | ")); if (v[0] !== "r" && v[0] !== "l" && n < 2) console.log("BAD", engine, stall, r.out, JSON.stringify(g.value.slice(mine.length)));
  }
  if (process.env.PART !== "1") { const chip = "[main.ts](src/main.ts)";
    const ends = [live + ".", live.replace("today", "tonight"), t1, live.replace("to every user today", "to all"), live.replace("Check the", "Recheck")];
    for (const [before, after, units] of [["", "\n", 1], ["", "\n\n", 2], ["First.\n", "\n", 1], ["", "\n next", 6], ["", "\n\nNext", 6], ["- one\n- two ", "", 0], ["- ", "\n- two", 4], ["- ", "\n- two", 5], ["First.\n\n", "", 0], [`Look at ${chip} `, "", 0], [`${chip}\n`, "", 0], ["", ` ${chip}`, 2], ["", chip, 1], ["", ` ${chip}`, 1], ["1. one\n2. ", " tail", 5], ["**bold** ", "", 0], ["> quote ", "", 0], ["Nice 👩‍💻👍 work ", "", 0], ["word", "", 0], ["", "👍", 2], ["", "​", 1], ["", " ", 1], ["Para one.\n", "\nPara three", 10], ["", "\nx", 2], ["", "\n- item", 5]])
      for (const [k, target] of ends.entries()) { let a = null; for (let u = units; u < units + 6 && a === null; u++) a = await b.set(before, live, after, u); if (a === null) { add(`setup ${JSON.stringify([before, after, units])}`); continue; }
        const r = await b.release("new", live, a, target), g = await b.settle(150); const ok = g.value === before + target + after && !g.selected;
        add(["edge", r.out, ok ? "right" : "WRONG"].join(" | ")); if (!ok) console.log("EDGE", JSON.stringify([before, after, units]), k, r.out, r.why, JSON.stringify(g.value)); else if (after && r.out === "done") console.log("SELECTED WITH TEXT AFTER", JSON.stringify([before, after, units]), k); } }
  for (const k of Object.keys(c).sort()) console.log(String(c[k]).padStart(4), k); b.close();
})().catch((e) => { console.error(e); process.exit(1); });
