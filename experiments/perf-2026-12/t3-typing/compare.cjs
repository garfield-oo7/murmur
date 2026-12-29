// The randomized comparison: the same edits through every strategy, in the real message box.
// Run it with compare.sh, which splits the work over several processes and prints the table.
const fs = require("node:fs"), path = require("node:path");
const { open, wait } = require("./native.cjs");
const { chunks, random, sentence, suffixEdit, graphemes } = require("./edits.cjs");
const { strategies, make } = require("./strategies.cjs");
const EDITS = Number(process.env.EDITS ?? 500), work = process.env.MURMUR_WORK;
const [shard, shards] = (process.env.SHARD ?? "0/1").split("/").map(Number);
const only = process.env.ONLY, picked = process.env.CASES?.split(",").map(Number);

const CHIP = "[main.ts](src/main.ts)";
const rng = random(2026);
function change(live) {
  const words = live.split(" "), at = rng.int(words.length), kind = rng.int(9);
  const from = Math.max(0, words.length - 1 - rng.int(12));
  switch (kind) {
    case 0: return live + " " + sentence(rng, 2 + rng.int(8));
    case 1: return live.replace(/.$/, rng.pick(["?", "!", ""]));
    case 2: words[at] = rng.pick(["ElevenLabs", "Tiptap", "it's", "👍"]); return words.join(" ");
    case 3: words[at] = words[at][0].toUpperCase() + words[at].slice(1) + ","; return words.join(" ");
    case 4: words.splice(at, 1); return words.join(" ") || "Ok.";
    case 5: return words.slice(0, from).concat(sentence(rng, 3 + rng.int(14)).split(" ")).join(" ");
    case 6: return sentence(rng, 4 + rng.int(30));
    case 7: { const b = rng.int(words.length); words[b] = "Codex"; words[at] = "worktree"; return words.join(" "); }
    default: return live;
  }
}
const befores = [["", 5], ["Some text that was here first. ", 3], ["First paragraph.\nSecond paragraph starts ", 2], ["First paragraph.\n", 1], ["Intro.\n\n", 1], [`Look at ${CHIP} and `, 2], [`${CHIP} `, 1], ["Nice 👩‍💻👍 work ", 1], ["x".repeat(30) + " " + "Long old text that wraps over many lines. ".repeat(60), 1]];
const afters = [["", 0, 8], [" and what follows it.", 21, 2], ["\nNext paragraph here.", 22, 2], [" 👩‍💻", 6, 1]];
const weighted = (list) => { let n = rng.int(list.reduce((sum, x) => sum + x.at(-1), 0)); return list.find((x) => (n -= x.at(-1)) < 0); };
const cases = Array.from({ length: EDITS }, () => {
  const live = sentence(rng, 1 + rng.int(rng.int(3) ? 25 : 90)).replace(/\.$/, () => rng.pick([".", ""]));
  const [before] = weighted(befores), [after, units] = weighted(afters);
  return { before, live, final: change(live), after, units };
});
// The real pairs (live words at release -> final text), when captions.py and distribution.py have run.
const real = path.join(work, "edits.json");
if (fs.existsSync(real)) for (const row of JSON.parse(fs.readFileSync(real))) cases.push({ before: "", live: row.from, final: row.to, after: "", units: 0, real: true });

// The voting engine's own live words and final texts (edit_plan.py --write), as typed into an empty box.
const voted = path.join(work, "voted-edits.json");
if (fs.existsSync(voted)) for (const row of JSON.parse(fs.readFileSync(voted))) cases.push({ before: "", live: row.from, final: row.to, after: "", units: 0, voted: true });

(async () => {
  const jobs = Object.keys(strategies).filter((name) => !only || only.includes(name[0])).flatMap((name) => cases.map((c, i) => ({ name, c, i })));
  const rows = [];
  const h = await open();
  for (const { name, c, i } of jobs.filter((j, n) => (picked ? picked.includes(j.i) : n % shards === shard))) {
      if (process.env.VERBOSE) console.log(name, i);
      await h.page(`harness.reset(${JSON.stringify(c.before + c.after)},{fromEnd:${c.units}})`);
      for (const chunk of chunks(c.live)) h.text(chunk);
      const typed = c.before + c.live + c.after;
      for (let k = 0; k < 200 && (await h.page("harness.value()")) !== typed; k++) await wait(5);
      if ((await h.page("harness.value()")) !== typed) { rows.push({ name, i, setup: false }); continue; }
      const m = make(h);
      const started = performance.now();
      await strategies[name](m, c.live, c.final);
      const elapsed = performance.now() - started;
      const want = c.before + c.final + c.after;
      let got;
      for (let k = 0; k < 60; k++) { got = await h.page("harness.read()"); if (got.value === want && !got.selected) break; await wait(10); }
      const caretOk = got.selected === 0 && (c.after ? got.text.length - got.before.length === c.after.length : got.before === got.text);
      let undos = null;
      if (got.value === want && c.live !== c.final && i % 5 === 0) {
        for (undos = 1; undos <= 12; undos++) { await h.page("harness.undo()"); if ((await h.page("harness.value()")) === typed) break; }
        if (undos > 12) undos = "never";
      }
      rows.push({ name, i, kind: c.voted ? "voted" : c.real ? "real" : "made up", length: c.live.length, setup: true, ok: got.value === want, caretOk, menu: got.menu, undos, elapsed, ...m.count, deleting: suffixEdit(c.live, c.final).deleting,
        ...(got.value === want ? {} : { live: c.live.slice(-90), want: want.slice(-90), got: got.value.slice(-90) }) });
  }
  fs.writeFileSync(path.join(work, "parts", `${process.env.TAG ?? "compare"}-${shard}.json`), JSON.stringify(rows));
  h.close();
})().catch((e) => { console.error(e); process.exit(1); });
