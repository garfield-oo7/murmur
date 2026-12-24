// The parts of Murmur's typing that both the harness and the randomized comparison need.
const graphemes = (text) => [...new Intl.Segmenter("en", { granularity: "grapheme" }).segment(text)].map((s) => s.segment);

/** LiveTyper.chunks: up to 20 UTF-16 units each, never splitting a character. */
function chunks(text, limit = 20) {
  const out = [];
  let chunk = "";
  for (const g of graphemes(text)) {
    if (chunk && chunk.length + g.length > limit) { out.push(chunk); chunk = ""; }
    chunk += g;
  }
  if (chunk) out.push(chunk);
  return out;
}

/** LiveEdit.edit: keep the shared start, delete the rest, type the rest. Counts are characters. */
function suffixEdit(from, to) {
  const a = graphemes(from), b = graphemes(to);
  let kept = 0;
  while (kept < a.length && kept < b.length && a[kept] === b[kept]) kept++;
  return { kept: a.slice(0, kept).join(""), deleting: a.length - kept, deleted: a.slice(kept).join(""), typing: b.slice(kept).join("") };
}

/** One replacement in the middle: also keeps the shared end. */
function middleEdit(from, to) {
  const a = graphemes(from), b = graphemes(to);
  let start = 0;
  while (start < a.length && start < b.length && a[start] === b[start]) start++;
  let end = 0;
  while (end < a.length - start && end < b.length - start && a[a.length - 1 - end] === b[b.length - 1 - end]) end++;
  return { before: a.slice(0, start).join(""), deleted: a.slice(start, a.length - end).join(""), typing: b.slice(start, b.length - end).join(""), after: a.slice(a.length - end).join("") };
}

/** A small seeded generator, so every run makes the same edits. */
function random(seed) {
  let a = seed >>> 0;
  const next = () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  return { next, int: (n) => Math.floor(next() * n), pick: (list) => list[Math.floor(next() * list.length)] };
}

const WORDS = ("the a an of to and in is it that for on with as this we can you be not are from at by or if so when " +
  "please check update remove rename button message thread window server latest branch commit review typing model " +
  "again before after instead because really should would want make sure everything works properly without breaking").split(" ");
const ODD = ["don't", "it's", "I'm", "co-op", "e.g.", "3.5", "50%", "C++", "node.js", "v2.1", "👍", "👩‍💻", "café", "naïve", "—", "…", "“quoted”", "(maybe)", "$5", "A/B", "a@b.co", "https://x.dev/a?b=1"];

function sentence(rng, words, odd = 0.08) {
  const out = [];
  for (let i = 0; i < words; i++) {
    let word = rng.next() < odd ? rng.pick(ODD) : rng.pick(WORDS);
    if (i === 0 || /[.?!]$/.test(out.at(-1))) word = word[0].toUpperCase() + word.slice(1);
    if (rng.next() < 0.09) word += rng.pick([",", ".", "?", "!", ":"]);
    out.push(word);
  }
  return out.join(" ") + ".";
}

module.exports = { graphemes, chunks, suffixEdit, middleEdit, random, sentence, WORDS };
