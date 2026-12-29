// What accessibility says around a caret at the end of a paragraph.
const { open, wait } = require("./native.cjs");
(async () => {
  const h = await open();
  for (const [text, fromEnd] of [["First one.\nNext paragraph", 15], ["First one.\n\nNext", 6], ["One\nTwo\nThree", 9], ["a 👩‍💻 b", 0], ["word and what follows.", 18]]) {
    await h.page(`harness.reset(${JSON.stringify(text)},{fromEnd:${fromEnd}})`); await wait(80);
    h.ax.pooled(() => {
      const e = h.ax.focused(), r = h.ax.selectedRange(e);
      const around = [-2, -1, 0, 1, 2].map((d) => (r.location + d < 0 ? null : h.ax.string(e, r.location + d, 1)));
      console.log(JSON.stringify(text), "caret wanted", text.length - fromEnd, "accessibility", r.location, "characters around", JSON.stringify(around), "all", JSON.stringify(h.ax.string(e, 0, text.length)));
    });
  }
  h.close();
})().catch((e) => { console.error(e); process.exit(1); });
