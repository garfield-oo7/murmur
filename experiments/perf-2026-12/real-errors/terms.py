"""Which misheard words recur, how much the most frequent ones cover, and how often a mistake had already
been seen earlier (the most a rule learned from past dictations could fix). Writes terms.json (private)."""
import collections

import data
from align import align
from data import tune

FORMAT = ("capitalisation", "number-format")
rows, labels, out = {r["date"]: r for r in data.rows()}, data.labels(), {}
for name in ("all", "dictation", "speech", "current"):
    target, kinds, spans, spread = collections.Counter(), collections.Counter(), collections.Counter(), collections.defaultdict(set)
    seen_pair, seen_target, repeat = set(), set(), collections.Counter()
    for date in sorted(labels):
        if date not in rows:
            continue
        inside, new_pairs, new_targets = name in ("all", rows[date]["era"]), set(), set()
        for l in {(l["heard"], l["meant"]): l for l in labels[date]}.values():
            if l["kind"] in FORMAT:
                continue
            ops = [(op, r, h) for op, r, h in align(l["heard"], l["meant"]) if op != "="]
            pair = (" ".join(h.lower() for _, _, h in ops if h), " ".join(r.lower() for _, r, _ in ops if r))
            wanted = [tune.norm_word(r) for _, r, _ in ops if r]
            new_pairs.add(pair)
            new_targets.update(wanted)
            if not inside:
                continue
            group = "ordinary words" if l["kind"] == "common-word" else "names and jargon"
            spans[group] += 1
            kinds[group] += len(ops)
            repeat["spans"] += 1
            repeat["same mistake seen on an earlier day"] += any(pair == p and d[:10] < date[:10] for p, d in seen_pair)
            repeat["same intended words seen on an earlier day"] += bool(wanted) and all(
                any(w == s and d[:10] < date[:10] for s, d in seen_target) for w in wanted)
            for w in wanted:
                target[w] += 1
                spread[w].add(date)
        seen_pair |= {(p, date) for p in new_pairs}
        seen_target |= {(w, date) for w in new_targets}
    total = sum(target.values())
    out[name] = {"flagged intended words": total, "distinct": len(target), "edits by kind": dict(kinds), "spans by kind": dict(spans),
                 "share covered by top": {k: round(100 * sum(c for _, c in target.most_common(k)) / total, 1) for k in (20, 50, 100)},
                 "repeats": dict(repeat), "top": [(w, c, len(spread[w])) for w, c in target.most_common(40)]}
    print(name, *(f"\n   {k}: {v}" for k, v in out[name].items()))
data.save("terms.json", out)
