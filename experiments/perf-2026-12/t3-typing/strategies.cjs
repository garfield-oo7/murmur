// Ways to turn the live words into the final text. Each gets the harness, the live text and the
// final text, posts events with the sleeps Murmur's code has, and counts what it did.
const { wait, FLAGS } = require("./native.cjs");
const { graphemes, chunks, suffixEdit, middleEdit, pieces } = require("./edits.cjs");

/** Like chunks(), but no chunk after the first starts with a space (macOS would read a double space). */
function safeChunks(text, limit = 20) {
  const out = [];
  let chunk = [];
  const units = () => chunk.join("").length;
  const all = graphemes(text);
  for (let i = 0; i < all.length; i++) {
    if (chunk.length && units() + all[i].length > limit) {
      const carry = all[i] === " " && chunk.length > 1 && chunk.at(-1) !== " " ? [chunk.pop()] : [];
      out.push(chunk.join(""));
      chunk = carry;
    }
    chunk.push(all[i]);
  }
  if (chunk.length) out.push(chunk.join(""));
  // A lone chunk that starts with a space: the next live edit starts with one too, so end on a letter.
  if (out.length === 1 && out[0][0] === " " && graphemes(out[0]).length > 1) {
    const letters = graphemes(out[0]);
    out.splice(0, 1, letters.slice(0, -1).join(""), letters.at(-1));
  }
  return out;
}

const words = (text) => (text.match(/\S+\s*|\s+/g) ?? []).length;

function make(h) {
  const count = { keys: 0, axReads: 0, axWrites: 0, pastes: 0, sleepMs: 0, rechecks: 0, stopped: null };
  const pause = async (ms) => { count.sleepMs += ms; await wait(ms); };
  const key = (name, flags) => { count.keys++; h.key(name, flags); };
  const home = h.ax.pooled(() => h.ax.focusedKey());
  /** midEditRecheck: does the box still have focus? */
  const recheck = () => { count.rechecks++; const same = h.ax.pooled(() => h.ax.focusedKey()) === home; if (!same) count.stopped = "focus moved"; return same; };
  const range = () => { count.axReads++; return h.ax.pooled(() => { const e = h.ax.focused(); return e && h.ax.selectedRange(e); }); };
  const string = (at, length) => { count.axReads++; return h.ax.pooled(() => h.ax.string(h.ax.focused(), at, length)); };
  const type = async (text, cut = chunks) => {
    for (const [i, chunk] of cut(text).entries()) {
      if (i && i % 10 === 0 && !recheck()) return;
      count.keys++; h.text(chunk); await pause(5);
    }
  };
  const paste = async (text) => { count.pastes++; await h.paste(text); };
  /** Whether a new paragraph may start right after the caret. T3's accessibility text has nothing between
      paragraphs, so the end of one and the start of the next are the same place, and a selection ending
      there takes the break with it. A paragraph's first letter touching the caret gives it away. */
  const lineBreakAfter = (caret) => { const next = string(caret, 1); return !!next && next !== " "; };
  /** Waits until accessibility agrees that exactly `expected` is selected; false if it never does. */
  const select = async (at, expected) => {
    count.axWrites++;
    h.ax.pooled(() => h.ax.setSelectedRange(h.ax.focused(), at, expected.length));
    const started = performance.now();
    let asked = started;
    while (performance.now() - started < 250) {
      // A request that arrives while the page is updating is dropped without a word: ask again.
      if (performance.now() - asked > 40) { asked = performance.now(); count.axWrites++; h.ax.pooled(() => h.ax.setSelectedRange(h.ax.focused(), at, expected.length)); }
      const now = range();
      if (now && now.location === at && now.length === expected.length && (!expected || string(at, expected.length) === expected)) return true;
      await wait(1);
    }
    return false;
  };
  /** The caret, once the text before it is what was typed (matchedTextBeforeCaret). */
  const caretAfter = async (typed) => {
    for (let i = 0; i < 40; i++) {
      const now = range();
      if (now && !now.length && now.location >= typed.length && string(now.location - typed.length, typed.length) === typed) return now.location;
      await wait(5);
    }
    return null;
  };
  const ask = (at, length) => { count.axWrites++; h.ax.pooled(() => h.ax.setSelectedRange(h.ax.focused(), at, length)); };
  return { count, ask, pause, key, recheck, range, string, type, paste, select, caretAfter, lineBreakAfter };
}

const strategies = {
  "A today: a backspace per letter": async (m, live, final) => {
    const edit = suffixEdit(live, final);
    for (let i = 0; i < edit.deleting; i++) {
      if (i && i % 10 === 0 && !m.recheck()) return;
      m.key("backspace");
      if (i + 1 < edit.deleting) await m.pause(2);
    }
    if (edit.deleting && edit.typing) { await m.pause(10); if (!m.recheck()) return; }
    await m.type(edit.typing);
    if (edit.deleting) await m.pause(80);
  },
  "B option-backspace per word": async (m, live, final) => {
    const edit = suffixEdit(live, final);
    // Whole words only: back up to the start of the word the change is in.
    const keep = edit.kept.length - (/\S*$/.exec(edit.kept)?.[0].length ?? 0);
    const count = edit.deleting ? words(live.slice(keep)) : 0;
    for (let i = 0; i < count; i++) {
      if (i && i % 10 === 0 && !m.recheck()) return;
      m.key("backspace", FLAGS.option); await m.pause(2);
    }
    if (count) { await m.pause(10); if (!m.recheck()) return; }
    await m.type(count ? final.slice(keep) : edit.typing);
    if (count) await m.pause(80);
  },
  "C shift-left per letter, one paste": async (m, live, final) => {
    const edit = suffixEdit(live, final);
    for (let i = 0; i < edit.deleting; i++) {
      if (i && i % 10 === 0 && !m.recheck()) return;
      m.key("left", FLAGS.shift); await m.pause(2);
    }
    if (!m.recheck()) return;
    if (edit.typing) await m.paste(edit.typing);
    else if (edit.deleting) { m.key("backspace"); await m.pause(80); }
  },
  "C2 shift-option-left per word, one paste": async (m, live, final) => {
    const edit = suffixEdit(live, final);
    const keep = edit.kept.length - (/\S*$/.exec(edit.kept)?.[0].length ?? 0);
    const count = edit.deleting ? words(live.slice(keep)) : 0;
    for (let i = 0; i < count; i++) { m.key("left", FLAGS.shift | FLAGS.option); await m.pause(2); }
    if (!m.recheck()) return;
    const typing = count ? final.slice(keep) : edit.typing;
    if (typing) await m.paste(typing); else if (count) { m.key("backspace"); await m.pause(80); }
  },
  "D accessibility selection of the changed end, one paste": async (m, live, final) => {
    const edit = suffixEdit(live, final);
    const caret = await m.caretAfter(live);
    if (caret === null) { m.count.stopped = "caret"; return; }
    if (edit.deleting && !(await m.select(caret - edit.deleted.length, edit.deleted))) { m.count.stopped = "selection"; return; }
    if (!m.recheck()) return;
    if (edit.typing) await m.paste(edit.typing);
    else if (edit.deleting) { m.key("backspace"); await m.pause(80); }
  },
  "E accessibility selection of the changed middle, typed": async (m, live, final) => {
    const caret = await m.caretAfter(live);
    if (caret === null) { m.count.stopped = "caret"; return; }
    if (m.lineBreakAfter(caret)) { m.count.fallback = true; return strategies["A today: a backspace per letter"](m, live, final); }
    let { before, deleted, typing, after } = middleEdit(live, final);
    if (!deleted && !typing) return;
    if (!typing) { // Retype a neighbour instead of pressing ⌫, which is Murmur's own hotkey.
      const left = graphemes(before).at(-1), right = graphemes(after)[0];
      if (left !== undefined && left !== " ") { before = before.slice(0, -left.length); deleted = left + deleted; typing = left; }
      else if (right !== undefined) { after = after.slice(right.length); deleted += right; typing = right; }
      else if (left !== undefined) { before = before.slice(0, -1); deleted = left + deleted; typing = left; }
    }
    const start = caret - live.length + before.length;
    if ((deleted || after) && !(await m.select(start, deleted))) { m.count.stopped = "selection"; return; }
    if (!m.recheck()) return;
    if (typing) await m.type(typing, safeChunks);
    else { m.key("backspace"); await m.pause(80); }
    if (after) {
      if ((await m.caretAfter(before + typing)) === null) { m.count.stopped = "caret after"; return; }
      if (!(await m.select(start + typing.length + after.length, ""))) m.count.stopped = "caret not put back";
    }
  },
  // LiveTyper.replaceChangedWords and PieceEditor.swift, step for step.
  "G accessibility selection of each changed run, typed": async (m, live, final) => {
    const caret = await m.caretAfter(live);
    if (caret === null) { m.count.stopped = "caret"; return; }
    const plan = pieces(live, final), anchor = caret - live.length;
    if (!plan.length) return;
    for (let i = 0; i < 2; i++) if (m.string(caret, 1) || !m.string(caret - 1, 1)) { m.count.fallback = true; return strategies["A today: a backspace per letter"](m, live, final); }
    let text = live, left = 3000;
    m.count.pieces = plan.length;
    const until = async (turn, holds) => {
      turn = Math.min(turn, left);
      for (;;) {
        const began = performance.now();
        if (holds()) return true;
        if (turn <= 0) return false;
        await wait(1);
        const cost = Math.min(performance.now() - began, 500);
        turn -= cost; left -= cost;
      }
    };
    const select = async (at, expected) => {
      const shows = () => { const r = m.range(); return !!r && r.location === at && r.length === expected.length && (!expected || m.string(at, expected.length) === expected); };
      let turn = 40, asked = 0;
      do {
        m.ask(at, expected.length); asked++;
        if (await until(turn, shows)) { if (asked === 1) return true; await wait(30); if (shows()) return true; }
        turn *= 2;
      } while (left > 0);
      return false;
    };
    for (const { offset, deleted, typing } of plan) {
      const start = anchor + offset, end = anchor + text.length;
      if ((deleted || start !== end) && !(await select(start, deleted))) { m.ask(end, 0); m.count.stopped = "selection"; return; }
      if (!m.recheck()) return;
      await m.type(typing, safeChunks);
      text = text.slice(0, offset) + typing + text.slice(offset + deleted.length);
      if (!(await until(60000, () => { const r = m.range(); return !!r && !r.length && r.location === start + typing.length && m.string(start, typing.length) === typing; }))) { m.count.stopped = "typed words didn't show"; return; }
    }
    if (m.range()?.location !== anchor + text.length && !(await select(anchor + text.length, ""))) m.count.stopped = "caret not put back";
  },
  "F accessibility selection of everything, one paste": async (m, live, final) => {
    const caret = await m.caretAfter(live);
    if (caret === null) { m.count.stopped = "caret"; return; }
    if (live === final) return;
    if (!(await m.select(caret - live.length, live))) { m.count.stopped = "selection"; return; }
    if (!m.recheck()) return;
    await m.paste(final);
  },
};

module.exports = { strategies, make, safeChunks };
