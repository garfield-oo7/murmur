"""How much Murmur deletes and types at release, from the captured captions."""
import json
import os
import statistics as st

WORK = os.path.join(os.environ.get("MURMUR_PERF_DIR", os.path.expanduser("~/scratch/murmur-perf-2026-12-24")), "t3-typing")
NO_SPACE_BEFORE, NO_SPACE_AFTER = ",.?!;:)]}%…", "([{"


def live_text(settled, pending):  # LiveEdit.text
    settled, pending = settled.strip(), pending.strip()
    if pending and (not settled or settled[-1] in ".?!"):
        pending = pending[0].upper() + pending[1:]
    if not settled or not pending:
        return (settled or pending).replace("\n", " ")
    gap = "" if pending[0] in NO_SPACE_BEFORE or settled[-1] in NO_SPACE_AFTER else " "
    return (settled + gap + pending).replace("\n", " ")


def suffix(a, b):
    k = 0
    while k < min(len(a), len(b)) and a[k] == b[k]:
        k += 1
    return len(a) - k, len(b) - k


def middle(a, b):
    k = 0
    while k < min(len(a), len(b)) and a[k] == b[k]:
        k += 1
    e = 0
    while e < min(len(a), len(b)) - k and a[len(a) - 1 - e] == b[len(b) - 1 - e]:
        e += 1
    return len(a) - k - e, len(b) - k - e, e


def main():
    rows = []
    for line in open(os.path.join(WORK, "captions.jsonl"), encoding="utf-8"):
        d = json.loads(line)
        r = d["row"]
        frm, to = live_text(*r["captionAtRelease"]), r["text"].replace("\n", " ")
        steps = [live_text(*c) for c in r["captions"]]
        deletes = [suffix(a, b)[0] for a, b in zip([""] + steps, steps)]
        dele, typ = suffix(frm, to)
        md, mt, after = middle(frm, to)
        rows.append({"id": d["id"], "length": d["length"], "chars": len(to), "deleted": dele, "typed": typ, "middleDeleted": md,
                     "middleTyped": mt, "sharedEnd": after, "liveEdits": len(steps), "liveDeletesMax": max(deletes or [0]),
                     "liveDeletesTotal": sum(deletes), "from": frm, "to": to})
    for length in ("long", "short"):
        g = [r for r in rows if r["length"] == length]
        for k in ("chars", "deleted", "typed", "middleDeleted", "middleTyped", "sharedEnd", "liveDeletesMax", "liveDeletesTotal"):
            v = sorted(r[k] for r in g)
            print(f"{length:5} {k:17} median {st.median(v):6.1f}  max {v[-1]:4}  all {v}")
    json.dump(rows, open(os.path.join(WORK, "edits.json"), "w"), ensure_ascii=False, indent=1)


main()
