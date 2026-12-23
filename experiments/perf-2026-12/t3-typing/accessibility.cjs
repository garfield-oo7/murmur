// What Murmur sees through accessibility: how late, how accurate, and which writes are honoured.
const fs = require("node:fs"), path = require("node:path");
const { open, wait, FLAGS } = require("./native.cjs");
const { chunks, random, sentence, graphemes } = require("./edits.cjs");
const report = {};
const q = (list, p) => { const s = [...list].sort((a, b) => a - b); return s.length ? +s[Math.min(s.length - 1, Math.floor(p * s.length))].toFixed(1) : null; };

(async () => {
  const h = await open();
  const see = () => h.ax.pooled(() => {
    const element = h.ax.focused();
    if (!element) return null;
    const range = h.ax.selectedRange(element);
    if (!range) return null;
    const start = Math.max(0, range.location - 600);
    return { ...range, before: h.ax.string(element, start, range.location - start) ?? "", key: String(require(path.join(process.env.MURMUR_WORK, "electron/node_modules/koffi")).address(element)) };
  });
  const rng = random(11);

  // 1. Lag: how long after the last key the tree shows the new text and caret.
  for (const [name, c] of Object.entries({ quiet: {}, "page re-renders every 40 ms, 12 ms each": { cost: 12, stream: 40 }, "20,000 characters already there": { existing: 20000 }, "CPU 6x slower": { cpu: 6 } })) {
    const waits = []; let mixed = 0, never = 0;
    await h.page(`harness.reset(${JSON.stringify(c.existing ? sentence(rng, c.existing / 6, 0) + " " : "")},{renderCost:${c.cost ?? 0}})`);
    await wait(700);
    await h.page(`harness.stream(${c.stream ?? 0})`);
    if (c.cpu) await h.cdp("Emulation.setCPUThrottlingRate", { rate: c.cpu });
    let typed = "";
    for (let i = 0; i < 30; i++) {
      const add = (typed ? " " : "") + sentence(rng, 3 + rng.int(6), 0).slice(0, -1).toLowerCase();
      for (const chunk of chunks(add)) { h.text(chunk); await wait(5); }
      const from = performance.now(); typed += add;
      let ok = false;
      while (performance.now() - from < 3000) {
        const s = see();
        if (s && s.before.endsWith(typed.slice(-200))) { ok = true; break; }
        await wait(3);
      }
      if (ok) waits.push(performance.now() - from); else never++;
      await wait(120 + rng.int(200));
    }
    if (c.cpu) await h.cdp("Emulation.setCPUThrottlingRate", { rate: 1 });
    await h.page("harness.stream(0)");
    report[`lag: ${name}`] = { edits: 30, never, medianMs: q(waits, 0.5), p90Ms: q(waits, 0.9), maxMs: q(waits, 1), over120Ms: waits.filter((w) => w > 120).length };
    console.log(name, JSON.stringify(report[`lag: ${name}`]));
  }

  // 2. Accuracy at rest: does the text before the caret, as accessibility gives it, end with what was typed?
  const boxes = {
    empty: "", "one line": "Some text already here. ", "two paragraphs": "First paragraph.\nSecond one ", "blank line": "First.\n\n", "bullet list": "- one\n- two ",
    "numbered list": "1. one\n2. two ", "file mention": "Look at [main.ts](src/main.ts) and ", "right after mention": "See [main.ts](src/main.ts) ", "skill": "$review ",
    bold: "Some **bold** text ", "inline code": "Run `npm test` then ", emoji: "Nice 👩‍💻👍 work ", heading: "# Title\nbody ", quote: "> quoted\nbody ",
  };
  for (const [name, existing] of Object.entries(boxes)) {
    await h.page(`harness.reset(${JSON.stringify(existing)})`);
    await wait(500);
    const first = see();
    const add = "please check the café's “big” button again, okay?";
    for (const chunk of chunks(add)) { h.text(chunk); await wait(5); }
    await wait(500);
    const s = see(), got = await h.page("harness.read()");
    report[`at rest: ${name}`] = { matches: !!s?.before.endsWith(add), caretMoved: s && first ? s.location - first.location : null, wanted: add.length, valueOk: got.value === existing + add, sameRoot: got.sameRoot, sameElement: s?.key === first?.key };
    console.log(name, JSON.stringify(report[`at rest: ${name}`]), s?.before.endsWith(add) ? "" : JSON.stringify(s));
  }

  // 3. Writes: is AXSelectedTextRange honoured, and what follows it?
  report.settable = h.ax.pooled(() => { const e = h.ax.focused(); return Object.fromEntries(["AXSelectedTextRange", "AXSelectedText", "AXValue"].map((n) => [n, h.ax.settable(e, n)])); });
  for (const [name, existing] of Object.entries({ "one line": "", "after mention": "See [main.ts](src/main.ts) ", "second paragraph": "First paragraph.\nSecond " })) {
    const text = "please check the big button again";
    await h.page(`harness.reset(${JSON.stringify(existing)})`); await wait(300);
    for (const chunk of chunks(text)) h.text(chunk);
    await wait(400);
    const at = see().location;
    const started = performance.now();
    h.ax.pooled(() => h.ax.setSelectedRange(h.ax.focused(), at - "big button again".length, 3));
    let selected; for (let i = 0; i < 100; i++) { selected = await h.page("harness.read().selected"); if (selected) break; await wait(2); }
    const took = performance.now() - started;
    h.text("small");
    await wait(300);
    const got = await h.page("harness.read()");
    report[`select then type: ${name}`] = { selected, selectMs: +took.toFixed(1), ok: got.value === existing + "please check the small button again", value: got.value.slice(-60) };
    console.log(name, JSON.stringify(report[`select then type: ${name}`]));
  }

  // 4. Does the first text into an empty box replace the editor's root or its accessibility element?
  let rootChanged = 0, elementChanged = 0;
  for (let i = 0; i < 20; i++) {
    await h.page("harness.reset('')"); await wait(250);
    const before = see(); h.text("hello there"); await wait(250);
    const after = see(); if (before?.key !== after?.key) elementChanged++;
    if (!(await h.page("harness.read().sameRoot"))) rootChanged++;
  }
  report["first text into an empty box"] = { trials: 20, rootChanged, elementChanged };

  // 5. What T3 changes in typed text, and which menus it opens.
  const inputs = ["He said \"don't\" -- wait... ok", "- buy milk", "* star", "1. first thing", "# heading", "> quote", "--- rule", "[ ] task", "use **bold** and `code` now", "see https://example.com/a now", "@", "ask @main", "/", "/rev", "$rev", "$review now", "(c) 1/2 ->", "that's 5 > 3", "two  spaces", "ends with space "];
  report.typedText = {};
  for (const text of inputs) for (const how of ["chunks", "one key each"]) {
    await h.page("harness.reset('')");
    for (const chunk of how === "chunks" ? chunks(text) : graphemes(text)) { h.text(chunk); await wait(5); }
    await wait(150);
    const got = await h.page("harness.read()");
    report.typedText[`${text} | ${how}`] = { value: got.value, boxText: got.text, same: got.value === text && got.text === text, menu: got.menu };
    if (got.value !== text || got.text !== text || got.menu) console.log(how, JSON.stringify(text), "->", JSON.stringify(got.value), JSON.stringify(got.text), got.menu);
  }
  fs.writeFileSync(path.join(process.env.MURMUR_WORK, "accessibility.json"), JSON.stringify(report, null, 1));
  console.log(JSON.stringify(report.settable), JSON.stringify(report["first text into an empty box"]));
  h.close();
})().catch((e) => { console.error(e); process.exit(1); });
