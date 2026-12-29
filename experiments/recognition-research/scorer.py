#!/usr/bin/env python3
"""Evaluation scorer for Murmur recognition experiments.
Reuses word_errors() and recordings() from scripts/tune.py. Never writes to ~/Library/Application Support/Murmur.
"""
import argparse
import json
import os
import subprocess
import sys

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.join(REPO, "scripts"))
import tune

WORK = os.path.expanduser(os.environ.get("MURMUR_RESEARCH_DIR", "~/scratch/murmur-recognition"))
TUNING = tune.tuning_paths().tuning
EVAL_DIR = os.path.join(TUNING, "eval")
RECORDINGS = os.path.join(EVAL_DIR, "recordings")
USER_VOCAB = os.path.join(os.path.dirname(TUNING), "Vocabulary.txt")
MURMUR_BIN = os.environ.get("MURMUR_BIN", os.path.join(REPO, ".build/debug/Murmur"))


def load_recs():
    recs = tune.recordings(tune.Paths(TUNING))
    if not recs:
        raise RuntimeError(f"No recordings and references in {RECORDINGS}")
    return recs


def canonicalize_batch(texts, murmur_bin=MURMUR_BIN, user_vocab=USER_VOCAB):
    if not texts:
        return []
    proc = subprocess.run(
        [murmur_bin, "--canonicalize", "--user-vocabulary", user_vocab],
        input="".join(tune.flatten(t) + "\n" for t in texts),
        capture_output=True, text=True, timeout=120,
    )
    out = proc.stdout.split("\n")
    if proc.returncode != 0 or len(out) != len(texts) + 1 or out[-1] != "":
        raise RuntimeError(f"canonicalize failed: {proc.stderr[:300]}")
    return out[:-1]


def score_rows(recs, by_id, use_field="text"):
    scores = {}
    for rid, part, wav, ref in recs:
        hyp = by_id[rid][use_field]
        e, n = tune.word_errors(hyp, ref)
        scores[rid] = (e, n, hyp, ref)
    return scores


def summarize(recs, scores):
    sets = {rid: part for rid, part, _, _ in recs}
    lines = []
    stats = {}
    for key, name in (
        ("all", f"all {len(recs)}"),
        ("tune", "tuning half"),
        ("heldout", "held-out half"),
        ("T", "term (T)"),
        ("P", "plain (P)"),
        ("R", "recent (R)"),
    ):
        picked = [s for rid, s in scores.items() if key == "all" or rid[0] == key or sets[rid] == key]
        if not picked:
            continue
        e, n = sum(s[0] for s in picked), sum(s[1] for s in picked)
        exact = sum(1 for s in picked if s[0] == 0)
        acc = 100.0 * (1.0 - e / max(n, 1))
        stats[key] = {"right": n - e, "total": n, "errors": e, "acc": acc, "perfect": exact, "count": len(picked)}
        lines.append(f"  {name:16} {n - e:4d}/{n:4d} ({acc:5.2f}%)  err={e:3d}  perfect={exact:2d}/{len(picked)}")
    return "\n".join(lines), stats


def diff_runs(recs, base_scores, cand_scores, label="cand"):
    sets = {rid: part for rid, part, _, _ in recs}
    wins, losses = [], []
    for rid, part, _, ref in recs:
        be, n, bh, _ = base_scores[rid]
        ce, _, ch, _ = cand_scores[rid]
        if ce < be:
            wins.append((rid, part, be, ce, be - ce, bh, ch, ref))
        elif ce > be:
            losses.append((rid, part, be, ce, ce - be, bh, ch, ref))
    hw = [w for w in wins if w[1] == "heldout"]
    hl = [l for l in losses if l[1] == "heldout"]
    print(f"\n--- Diff vs baseline ({label}) ---")
    print(f"All:      {len(wins)} wins (-{sum(w[4] for w in wins)} err), {len(losses)} losses (+{sum(l[4] for l in losses)} err), net={sum(w[4] for w in wins)-sum(l[4] for l in losses):+d} words")
    print(f"Held-out: {len(hw)} wins (-{sum(w[4] for w in hw)} err), {len(hl)} losses (+{sum(l[4] for l in hl)} err), net={sum(w[4] for w in hw)-sum(l[4] for l in hl):+d} words")
    if wins:
        print("  Top wins:")
        for rid, part, be, ce, d, bh, ch, ref in sorted(wins, key=lambda x: -x[4])[:12]:
            print(f"    {rid}({part:7}) {be}->{ce} (-{d}): BASE={bh!r} | NEW={ch!r} | REF={ref!r}")
    if losses:
        print("  Top losses:")
        for rid, part, be, ce, d, bh, ch, ref in sorted(losses, key=lambda x: -x[4])[:12]:
            print(f"    {rid}({part:7}) {be}->{ce} (+{d}): BASE={bh!r} | NEW={ch!r} | REF={ref!r}")


def load_jsonl(path, recs, do_canon=True):
    by_file = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            if line.strip().startswith("{"):
                r = json.loads(line)
                rid = os.path.splitext(os.path.basename(r["file"]))[0]
                if rid in by_file:
                    raise RuntimeError(f"{path} contains duplicate recording {rid}")
                by_file[rid] = r
    missing = [rid for rid, _, _, _ in recs if rid not in by_file]
    if missing:
        raise RuntimeError(f"{path} missing {len(missing)} recordings: {missing[:5]}")
    if do_canon and any("text" not in by_file[rid] for rid, _, _, _ in recs):
        ids = [rid for rid, _, _, _ in recs]
        texts = canonicalize_batch([by_file[rid]["heard"] for rid in ids])
        for rid, t in zip(ids, texts):
            by_file[rid]["text"] = t
    return by_file


def main():
    p = argparse.ArgumentParser()
    p.add_argument("jsonl", help="JSONL results file to score")
    p.add_argument("--baseline", help="Optional baseline JSONL to diff against")
    p.add_argument("--raw", action="store_true", help="Also report raw (pre-vocabulary) scores")
    p.add_argument("--errors", action="store_true", help="Show worst errors")
    args = p.parse_args()

    recs = load_recs()
    cand = load_jsonl(args.jsonl, recs)
    if args.raw:
        print("=== RAW (before vocabulary) ===")
        txt, _ = summarize(recs, score_rows(recs, cand, "heard"))
        print(txt)
    print("=== TYPED (after vocabulary) ===")
    c_scores = score_rows(recs, cand, "text")
    txt, _ = summarize(recs, c_scores)
    print(txt)

    if args.baseline:
        base = load_jsonl(args.baseline, recs)
        b_scores = score_rows(recs, base, "text")
        diff_runs(recs, b_scores, c_scores, os.path.basename(args.jsonl))
        if args.raw:
            diff_runs(recs, score_rows(recs, base, "heard"), score_rows(recs, cand, "heard"), os.path.basename(args.jsonl) + " [RAW]")

    if args.errors:
        print("\n=== Worst errors (typed) ===")
        for rid, part, _, ref in recs:
            e, n, hyp, _ = c_scores[rid]
            if e >= 2:
                print(f"  {rid}({part:7}) err={e:2d}/{n:2d}: HYP={hyp!r} | REF={ref!r}")


if __name__ == "__main__":
    main()
