// Does the message box lose, reorder or change text that arrives as 20-unit chunks and ⌫s?
const fs = require("node:fs"), path = require("node:path");
const { open, wait } = require("./native.cjs");
const { chunks, random, sentence, graphemes } = require("./edits.cjs");
const TRIALS = Number(process.env.TRIALS ?? 12);

const conditions = {
  plain: {},
  "20,000 characters already there": { existing: 20000 },
  "page re-renders every 16 ms": { stream: 16 },
  "each render costs 12 ms": { cost: 12 },
  "render 30 ms, re-renders every 40 ms": { cost: 30, stream: 40 },
  "CPU 6x slower": { cpu: 6 },
  "CPU 20x slower, re-renders every 40 ms": { cpu: 20, stream: 40 },
  "120 ms main-thread stalls every 300 ms": { jank: [300, 120] },
  "plain-text mode": { rich: false },
};

(async () => {
  const h = await open({ accessibility: !process.env.NO_AX });
  const rows = [];
  for (const [name, c] of Object.entries(conditions)) {
    for (const gap of [0, 2, 5]) {
      const rng = random(7 + gap);
      let bad = 0, moved = 0, stale = 0, events = 0; const samples = [];
      for (let trial = 0; trial < TRIALS; trial++) {
        const existing = c.existing ? sentence(rng, c.existing / 6, 0) + " " : trial % 3 === 2 ? sentence(rng, 12, 0) + " " : "";
        await h.page(`harness.stream(0),harness.jank(0,0),harness.reset(${JSON.stringify(existing)},{rich:${c.rich ?? true},renderCost:${c.cost ?? 0}})`);
        if (c.cpu) await h.cdp("Emulation.setCPUThrottlingRate", { rate: c.cpu });
        await h.page(`harness.stream(${c.stream ?? 0}),harness.jank(${(c.jank ?? [0, 0]).join()})`);
        const live = sentence(rng, 25 + rng.int(20)), deletes = 20 + rng.int(60), rest = sentence(rng, 10 + rng.int(20));
        for (const chunk of chunks(live)) { h.text(chunk); events++; if (gap) await wait(gap); }
        for (let i = 0; i < deletes; i++) { h.key("backspace"); events++; if (gap) await wait(gap); }
        for (const chunk of chunks(rest)) { h.text(chunk); events++; if (gap) await wait(gap); }
        const want = existing + graphemes(live).slice(0, -deletes).join("") + rest;
        let got;
        for (let i = 0; i < 100; i++) { await wait(50); got = await h.page("harness.read()"); if (got.text === want && got.value === want) break; if (i > 40 && got.text === got.value) break; }
        if (c.cpu) await h.cdp("Emulation.setCPUThrottlingRate", { rate: 1 });
        if (got.text !== want) { bad++; if (samples.length < 2) samples.push({ trial, existing: existing.length, want: want.slice(-160), got: got.text.slice(-160), focused: got.focused, sameRoot: got.sameRoot, changes: got.changes }); }
        if (got.value !== got.text) stale++;
        if (got.before !== got.text) moved++;
      }
      rows.push({ condition: name, gapMs: gap, trials: TRIALS, events, wrongText: bad, reactValueDiffers: stale, caretNotAtEnd: moved, samples });
      console.log(JSON.stringify({ ...rows.at(-1) }));
    }
  }
  fs.writeFileSync(path.join(process.env.MURMUR_WORK, "drops.json"), JSON.stringify(rows, null, 1));
  h.close();
})().catch((e) => { console.error(e); process.exit(1); });
