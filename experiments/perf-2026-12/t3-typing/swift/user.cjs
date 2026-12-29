// A user who types a letter, clicks elsewhere in the box, or presses ⌫ while the final edit runs.
const { start } = require("./box.cjs");
(async () => {
  const b = await start(), { h, wait } = b, rng = require("../edits.cjs").random(+(process.env.SEED ?? 5));
  const mine = "My own note, written by hand before dictating, must survive. ";
  const live = "Check the merge cue again before we ship the follow-up release to every user today";
  const t1 = live.replace("merge cue", "merge queue"), t3 = t1.replace("follow-up", "follow up").replace("Check", "Recheck").replace("every user today", "every user tomorrow.");
  const table = {}, N = +(process.env.N ?? 40), modes = (process.env.MODES ?? "letter,click").split(","), stalls = (process.env.STALLS ?? "0").split(",").map(Number);
  const lost = (v) => { // Every word of the user's own note still there, in order, ignoring anything inserted.
    let i = 0; for (const c of v) if (c === mine[i]) i++; return i < mine.length; };
  for (const mode of modes) for (const stall of stalls) for (const [ti, target] of [t1, t3].entries()) for (let n = 0; n < N; n++) { const delay = rng.next() * (stall ? stall + 60 : ti ? 90 : 45), pos = 5 + rng.int(40);
    for (const engine of ["new", "today"]) {
      const anchor = await b.set(mine, live, "", 0); if (anchor === null) { console.log("SETUP"); continue; }
      const xy = await h.page(`(()=>{const e=document.querySelector(".composer-tiptap").editor,c=e.view.coordsAtPos(${pos});return [c.left,(c.top+c.bottom)/2]})()`);
      if (stall) { await h.contents.executeJavaScript(`setTimeout(()=>__burn(${stall}),0);0`); await wait(10); }
      // What today's editor takes is longer: spread the user's act over its whole length.
      const at = engine === "today" && !stall ? delay * (ti ? 3 : 7) : delay;
      let acted = false; const act = (async () => { await wait(at); acted = true;
        if (mode === "letter") h.text("Z"); else if (mode === "back") h.key("backspace");
        else for (const type of ["mousePressed", "mouseReleased"]) h.cdp("Input.dispatchMouseEvent", { type, x: xy[0], y: xy[1], button: "left", clickCount: 1 }); })();
      // CDP clicks bypass the macOS event counter used by LiveTyper.Box.
      const clicked = () => acted && mode === "click" && !process.env.AX_ONLY ? "mouse down" : null;
      const r = await b.release(engine, live, anchor, target, undefined, clicked); const during = acted; await act;
      const g = await b.settle(500), v = mode === "letter" ? g.value.replace("Z", "") : g.value;
      const verdict = (v === mine + target ? "right" : v === mine + live ? "live kept" : "mixed") + (mode === "letter" && !g.value.includes("Z") ? ", letter gone" : "");
      const bad = lost(v), foreign = !bad && !v.startsWith(mine);
      const key = [mode, "stall " + stall, "t" + (ti ? 3 : 1), engine, during ? "during" : "after", r.out + (r.why ? ": " + r.why : ""), verdict, bad ? "USER TEXT LOST" : foreign ? "typed into user text" : ""].join(" | ");
      table[key] = (table[key] ?? 0) + 1; if (bad || foreign) console.log("BAD", key, Math.round(at), JSON.stringify(g.value));
    } }
  for (const k of Object.keys(table).sort()) console.log(String(table[k]).padStart(4), k); b.close();
})().catch((e) => { console.error(e); process.exit(1); });
