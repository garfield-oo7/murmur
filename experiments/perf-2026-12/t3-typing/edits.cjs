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

/** LiveEdit.pieces: each changed run of words, last first; runs under 12 characters apart are one. */
function pieces(from, to) {
  const split = (t) => { const out = []; for (const g of graphemes(t)) { const last = out.at(-1)?.at(-1); if (last !== undefined && (/\s/.test(g) === /\s/.test(last) || /\s/.test(last))) out.at(-1).push(g); else out.push([g]); } return out; };
  const A = split(from), B = split(to), key = (w) => w.join("");
  const lcs = Array.from({ length: A.length + 1 }, () => new Int32Array(B.length + 1));
  for (let i = A.length - 1; i >= 0; i--) for (let j = B.length - 1; j >= 0; j--)
    lcs[i][j] = key(A[i]) === key(B[j]) ? lcs[i + 1][j + 1] + 1 : Math.max(lcs[i + 1][j], lcs[i][j + 1]);
  const runs = [];
  let i = 0, j = 0, at = 0, into = 0;
  while (i < A.length || j < B.length) {
    const a = at, b = into;
    while (i < A.length && !(j < B.length && key(A[i]) === key(B[j])) && (j >= B.length || lcs[i + 1][j] >= lcs[i][j + 1])) at += A[i++].length;
    while (j < B.length && !(i < A.length && key(A[i]) === key(B[j])) && (i >= A.length || lcs[i][j + 1] >= lcs[i + 1][j])) into += B[j++].length;
    if (at > a || into > b) {
      const last = runs.at(-1);
      if (last && a - last[1] < 12) { last[1] = at; last[3] = into; } else runs.push([a, at, b, into]);
    } else { at += A[i++].length; into += B[j++].length; }
  }
  const f = graphemes(from), w = graphemes(to), space = (g) => /\s/.test(g);
  return runs.reverse().map(([a, b, c, d]) => {
    while (a < b && c < d && f[a] === w[c]) { a++; c++; }
    while (a < b && c < d && f[b - 1] === w[d - 1]) { b--; d--; }
    if (c === d && a < b) {
      let left = a - 1; while (left >= 0 && space(f[left])) left--;
      let right = b; while (right < f.length && space(f[right])) right++;
      if (left >= 0) { c -= a - left; a = left; } else if (right < f.length) { d += right + 1 - b; b = right + 1; }
    }
    // Pieces are typed milliseconds apart, and two events that start with a space make a full stop.
    while (c < d && c > 0 && a > 0 && space(w[c])) { a--; c--; }
    return { offset: f.slice(0, a).join("").length, deleted: f.slice(a, b).join(""), typing: w.slice(c, d).join("") };
  }).filter((p) => p.deleted || p.typing);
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

module.exports = { pieces, graphemes, chunks, suffixEdit, middleEdit, random, sentence, WORDS };
