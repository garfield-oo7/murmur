// The final edit while T3's page is frozen, before it or in the middle of it. The words the user wrote
// before dictating must survive. An independent checker found the first version of G deleting them.
//   LIMIT=500 ONLY=AG electron.sh stall.cjs
const { open, wait } = require("./native.cjs");
const { chunks } = require("./edits.cjs");
const { strategies, make } = require("./strategies.cjs");
(async () => {
  const h = await open(), groups = {}, times = {};
  const mine = "My own note, written by hand before dictating, must survive. ";
  const live = "Check the merge cue again before we ship the follow-up release to every user today";
  const one = live.replace("merge cue", "merge queue"), many = one.replace("follow-up", "follow up").replace("every user", "all users") + ".";
  const names = Object.keys(strategies).filter((n) => (process.env.ONLY ?? "AG").includes(n[0]));
  const rounds = +(process.env.ROUNDS ?? 3);
  for (const after of ["", " and what follows it."]) for (const stall of [0, 150, 300, 500, 1000, 2000, 4500]) for (const [k, delay] of [0, 0, 20, 45].entries())
    for (const target of [one, many]) for (let round = 0; round < (stall > 1000 ? 1 : rounds); round++) for (const name of names) {
      await h.page(`harness.reset(${JSON.stringify(mine + after)},{fromEnd:${after.length}})`);
      for (const c of chunks(live)) h.text(c);
      for (let i = 0; i < 300 && (await h.page("harness.value()")) !== mine + live + after; i++) await wait(5);
      await wait(80);
      const m = make(h);
      // k 0: frozen first, then the edit. Otherwise the freeze starts while the edit runs.
      if (stall) { h.contents.executeJavaScript(`setTimeout(() => { const e = performance.now() + ${stall}; while (performance.now() < e); }, ${k ? delay : 0}); 0`); if (!k) await wait(15); }
      const began = performance.now();
      await strategies[name](m, live, target);
      const took = performance.now() - began;
      await wait(Math.max(0, stall - took) + 400);
      const got = await h.page("harness.read()"), right = got.value === mine + target + after;
      const key = [name[0], after ? "text after" : "at the end", String(stall).padStart(4) + " ms", m.count.stopped ? "stopped: " + m.count.stopped : m.count.fallback ? "deleted back" : "done",
        right ? "right" : got.value === mine + live + after ? "live words kept" : "MIXED", got.value.startsWith(mine) ? "" : "USER TEXT LOST",
        got.value.endsWith(after) && !got.selected && got.before.endsWith(got.value.slice(mine.length, got.value.length - after.length || undefined).slice(-8)) ? "" : "caret off"].filter(Boolean).join(" | ");
      groups[key] = (groups[key] ?? 0) + 1;
      (times[[name[0], stall]] ??= []).push(took);
      if (!right && got.value !== mine + live + after) console.log("BAD", key, JSON.stringify(got.value));
    }
  for (const key of Object.keys(groups).sort()) console.log(String(groups[key]).padStart(4), key);
  for (const [key, t] of Object.entries(times)) console.log("ms, engine and stall", key, "median", Math.round(t.sort((a, b) => a - b)[t.length >> 1]), "max", Math.round(t.at(-1)));
  h.close();
})().catch((e) => { console.error(e); process.exit(1); });
