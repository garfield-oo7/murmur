"""Error budget from the weekly labels, live typing and endings. Writes budget.json.

Labels are a language model's opinion from text alone, so every label count is a floor. Words are counted
by aligning each label's `heard` with its `meant` (S/D/I, a changed capital counts as S). `sent` starts as
Murmur's own output, so an unedited error looks the same as a correct word: it is never used as proof.
"""
import collections
import random

import data
from data import tune
from align import align

FORMAT = ("capitalisation", "number-format")


def locate(text, phrase):
    t, p = [tune.norm_word(w) for w in data.words(text)], [tune.norm_word(w) for w in data.words(phrase)]
    return next((range(i, i + len(p)) for i in range(len(t) - len(p) + 1) if p and t[i:i + len(p)] == p), None)


def usable(r):
    """Whether `sent` really is this dictation: tune.match() accepts 0.55 and any length."""
    a, b = len(data.words(r["text"])), len(data.words(r.get("sent")))
    return bool(r.get("sent")) and r["sent_score"] >= 0.7 and b <= 1.3 * a + 3


def mangled(old, new):
    """Words of `old` lost to a cut INSIDE a word: `new` is `old` with one run of characters missing or
    replaced by a stray full stop ("window. Next" -> "windNext", "blue" -> "b. ue")."""
    a, b = old.strip(), new.strip()
    if not a or not b or a.lower() == b.lower() or len(b) > len(a) + 2:
        return 0
    p = 0
    while p < min(len(a), len(b)) and a[p] == b[p]:
        p += 1
    s = 0
    while s < min(len(a), len(b)) - p and a[-1 - s] == b[-1 - s]:
        s += 1
    middle, lost = b[p:len(b) - s], a[p:len(a) - s]
    if middle not in ("", ".", ". ") or not any(ch.isalnum() for ch in lost):
        return 0
    odd = [w for w in b.split() if tune.letters(w) and not tune.is_dictionary_word(tune.norm_word(w))]
    if middle == "" and not odd:
        return 0
    if p + s == 0 or (p == 0 and s < 3):
        return 0
    start = a[:p].rfind(" ") + 1
    end = a.find(" ", len(a) - s)
    return len(a[start:end if end >= 0 else len(a)].split())


def interval(pairs, draws=4000):
    """95% bootstrap interval for 1000 * sum(errors) / sum(words), resampling dictations."""
    rng, out = random.Random(1), []
    for _ in range(draws):
        pick = rng.choices(pairs, k=len(pairs))
        out.append(1000 * sum(e for e, _ in pick) / max(sum(n for _, n in pick), 1))
    out.sort()
    return [round(out[int(.025 * draws)], 1), round(out[int(.975 * draws)], 1)]


def main():
    rows, labels, out = data.rows(), data.labels(), {}
    for name in ("all", "dictation", "speech", "current"):
        group = [r for r in rows if name in ("all", r["era"])]
        lab = [r for r in group if r["date"] <= data.LABELLED_TO]
        n, hit, pairs = collections.Counter(), collections.defaultdict(set), []
        zones = collections.defaultdict(list)
        for r in lab:
            size, marked, wrong = len(data.words(r["text"])), set(), 0
            n["labelled words"] += size
            for l in {(l["heard"], l["meant"]): l for l in labels[r["date"]]}.values():
                kind = "format" if l["kind"] in FORMAT else "wrong words"
                n[f"{kind} spans"] += 1
                hit[kind].add(r["date"])
                if locate(r["heard"], l["heard"]) is None:
                    n["span not in raw text"] += 1
                ops = collections.Counter(op for op, _, _ in align(l["heard"], l["meant"]) if op != "=")
                for op, k in ops.items():
                    n[f"{kind} {op}"] += k
                if kind == "wrong words":
                    wrong += sum(ops.values())
                    marked |= set(locate(r["text"], l["heard"]) or ())
            pairs.append((wrong, size))
            if size >= 12:
                for zone, span in (("first 3", range(3)), ("middle", range(3, size - 3)), ("last 3", range(size - 3, size))):
                    zones[zone].append((len(marked & set(span)), len(span)))
        total = sum(e for e, _ in pairs)
        live = {}
        for key, outcome in (("failed", "notInserted"), ("inserted", "inserted")):
            part = [r for r in group if r["outcome"] == outcome]
            good = [r for r in part if usable(r)]
            lost = [sum(mangled(a, b) for a, b in tune.changed_spans(r["text"], r["sent"])) for r in good]
            live[key] = {"dictations": len(part), "with usable sent": len(good), "with mangled words": sum(x > 0 for x in lost),
                         "mangled words": sum(lost), "words": sum(len(data.words(r["text"])) for r in good)}
        out[name] = {
            "dictations": len(group), "words": sum(len(data.words(r["text"])) for r in group), "labelled dictations": len(lab),
            **n, "wrong words per 1000": round(1000 * total / n["labelled words"], 1), "interval": interval(pairs),
            "format edits per 1000": round(1000 * sum(n[f"format {o}"] for o in "SDI") / n["labelled words"], 1),
            "dictations with a wrong-word label": len(hit["wrong words"]), "dictations with a format label": len(hit["format"]),
            "labelled words per 1000 by place": {z: [round(1000 * sum(e for e, _ in p) / sum(w for _, w in p), 1), interval(p)] for z, p in zones.items()},
            "no closing punctuation": sum(r["text"].rstrip()[-1:] not in list(".?!\"')") for r in group), "live typing": live}
        print(name, *(f"\n   {k}: {v}" for k, v in out[name].items()))
    data.save("budget.json", out)


if __name__ == "__main__":
    main()
