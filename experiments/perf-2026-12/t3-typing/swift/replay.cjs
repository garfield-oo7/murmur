// The final edit in T3's real message box: today's, and the compiled Swift editor's. The edits are the live
// words and final texts of whole sessions on the tuning recordings (captions.py; edit_plan.py for the vote).
const fs = require("node:fs"), path = require("node:path");
const { start } = require("./box.cjs");
(async () => {
  const b = await start(), rows = [];
  for (const file of ["edits.json", "voted-edits.json"]) for (const x of JSON.parse(fs.readFileSync(path.join(process.env.MURMUR_WORK, file)))) for (const engine of ["today", "new"]) {
    const anchor = await b.set("", x.from, "", 0);
    const kind = (file[0] === "v" ? "voted" : "default") + (x.from.length > 200 ? " long" : " short");
    if (anchor === null) { rows.push({ kind, engine, setup: false }); continue; }
    const r = await b.release(engine, x.from, anchor, x.to), got = await b.settle(100);
    rows.push({ kind, engine, setup: true, ms: r.took, out: r.out, right: got.value === x.to, caret: !got.selected && got.before === got.text });
  }
  fs.writeFileSync(path.join(process.env.MURMUR_WORK, "replay.json"), JSON.stringify(rows));
  b.close();
})().catch((e) => { console.error(e); process.exit(1); });
