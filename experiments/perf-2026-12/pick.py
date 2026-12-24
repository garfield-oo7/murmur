#!/usr/bin/env python3
"""Idea c: Apple's on-device language model picks between the passes' words, only where the vote is
close. It never writes a word of its own. TUNE clips; compared with the user's word model on the same
slots. `--shifts N` uses the first N audio shifts.

"whole sentences" is the fairer question: every option as the full sentence Murmur would type, with the
user's names and terms given. An independent check found the first way of asking left both out."""
import statistics
from rescore import *
from ceiling import W

PICKER = os.path.join(HERE, "Picker/.build/out/Products/Release/Picker")
SOURCES = [(US, ""), (US, "slow94"), (MUL, ""), (DT, "")]


def ask(questions, terms=(), shards=2):
    """{question id: (pick, ms)}, cached."""
    text = [json.dumps({**q, "terms": list(terms)}) for q in questions]
    path = os.path.join(RAW, "pick-" + hashlib.sha256("\n".join(text).encode()).hexdigest()[:12] + ".jsonl")
    if not os.path.exists(path):
        def one(part):
            p = subprocess.run([PICKER], input="\n".join(part) + "\n", capture_output=True, text=True, timeout=3000)
            if p.returncode: raise RuntimeError(p.stderr[-400:])
            return p.stdout
        with cf.ThreadPoolExecutor(shards) as pool:
            got = "".join(pool.map(one, [text[i::shards] for i in range(shards)]))
        with open(path, "w") as f: f.write(got)
    return {r["id"]: (r["pick"], r["ms"]) for r in map(json.loads, open(path))}


def close(votes, margin):
    """The words worth asking about: runner-up within `margin` (share of the winner's votes)."""
    order = sorted(votes, key=votes.get, reverse=True)
    return [k for k in order if votes[k] >= margin * votes[order[0]]][:4]


def questions(group, shifts, margin):
    ids, qs, state = [c.id for c in group], [], []
    for shift in shifts:
        got = [passes(r, shift, s, ids) for r, s in SOURCES]
        for i in ids:
            slots = network([g[i] for g in got])
            votes = [slot_votes(s, W) for s in slots]
            top = [max(v, key=v.get) for v in votes]
            asked = {}
            for n, v in enumerate(votes):
                options = close(v, margin)
                if len(options) < 2: continue
                # Two votes hide inside one slot otherwise: neighbours show their voted word.
                before = render(slots[:n], top[:n]).split()[-14:]
                after = render(slots[n + 1:], top[n + 1:]).split()[:10]
                qid = f"{shift}/{i}/{n}"
                qs.append({"id": qid, "sentence": " ".join(before + ["___"] + after),
                           "options": ["" if k is None else next(w[0] for w in slots[n].values() if w[1] == k).strip(".,!?;:") for k in options]})
                asked[n] = (qid, options)
            state.append(((shift, i), slots, top, asked))
    return qs, state


def in_full(questions_, state):
    """The same questions with each option written out as the sentence Murmur would type."""
    texts, owner = [], []
    for _, slots, top, asked in state:
        for n, (qid, options) in asked.items():
            low = max(0, n - 14)
            for o in options:
                texts.append(render(slots[low:n + 11], top[low:n] + [o] + top[n + 1:n + 11]))
                owner.append(qid)
    full = {}
    for qid, text in zip(owner, canonicalize(texts)): full.setdefault(qid, []).append(text)
    return [{**q, "sentence": "___", "options": full[q["id"]]} for q in questions_]


if __name__ == "__main__":
    shifts = SHIFTS[:int(sys.argv[sys.argv.index("--shifts") + 1])] if "--shifts" in sys.argv else SHIFTS[:2]
    model = lm.Trigrams(lm.corpus()[0])
    for margin, whole in ((0.6, False), (0.35, False), (0.6, True)):
        for l in ("short", "long"):
            g = clips(l, "tune")
            qs, state = questions(g, shifts, margin)
            answers = ask(in_full(qs, state), hints()[:80], shards=1) if whole else ask(qs)
            out = {key: render(slots, [asked[n][1][answers[asked[n][0]][0]] if n in asked and answers[asked[n][0]][0] >= 0 else k for n, k in enumerate(top)])
                   for key, slots, top, asked in state}
            one = per_clip(right(run([(US, "")], [1], g, shifts), g, shifts), g, shifts)
            voted = right(run(SOURCES, W, g, shifts), g, shifts)
            word = right(choose(prepare(SOURCES, W, g, shifts), model, .1, {}), g, shifts)
            picked = right(out, g, shifts)
            c = compare(per_clip(word, g, shifts), per_clip(picked, g, shifts), draws=1000)
            times = [a[1] for a in answers.values()]
            changed = sum(a[0] > 0 for a in answers.values())
            print(f"margin {margin}{', whole sentences' if whole else ''} {l:5} one pass {100 * (1 - sum(e for e, _ in one.values()) / sum(n for _, n in one.values())):.2f}  voted {pct(voted)}  word model {pct(word)}  Apple's model picks {pct(picked)} "
                  f"({c['points']:+.2f} [{c['low']:+.2f},{c['high']:+.2f}] against the word model)  questions per clip {len(qs) / len(state):.1f}, answered against the vote {changed}/{len(qs)}, "
                  f"failed {sum(a[0] < 0 for a in answers.values())}, ms each on a busy Mac {statistics.median(times)}", flush=True)
