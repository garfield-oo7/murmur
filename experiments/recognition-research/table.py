#!/usr/bin/env python3
"""Print a clean comparison table for one or more JSONL result files."""
import os
import sys

import scorer

def main():
    recs = scorer.load_recs()
    base_path = os.path.join(scorer.WORK, "results/base_hinglish.jsonl")
    base_d = scorer.load_jsonl(base_path, recs)
    _, base_st = scorer.summarize(recs, scorer.score_rows(recs, base_d, "text"))
    base_all_right = base_st["all"]["right"]
    base_ho_right = base_st["heldout"]["right"]

    paths = sys.argv[1:]
    if not paths:
        paths = sorted(
            os.path.join(os.path.join(scorer.WORK, "results"), f)
            for f in os.listdir(os.path.join(scorer.WORK, "results"))
            if f.endswith(".jsonl")
        )

    hdr = f"{'Experiment':32} | {'RAW all':>13} | {'RAW HO':>13} | {'TYP all':>13} | {'TYP tune':>13} | {'TYP HO':>13} | {'Perf':>6} | {'Δall':>5} | {'ΔHO':>5}"
    print(hdr)
    print("-" * len(hdr))
    for p in paths:
        name = os.path.splitext(os.path.basename(p))[0]
        try:
            d = scorer.load_jsonl(p, recs)
        except Exception as e:
            print(f"{name:32} | ERROR: {e}")
            continue
        _, sr = scorer.summarize(recs, scorer.score_rows(recs, d, "heard"))
        _, st = scorer.summarize(recs, scorer.score_rows(recs, d, "text"))
        da = st["all"]["right"] - base_all_right
        dh = st["heldout"]["right"] - base_ho_right
        print(
            f"{name:32} | "
            f"{sr['all']['acc']:6.2f}% ({sr['all']['errors']:3d}) | "
            f"{sr['heldout']['acc']:6.2f}% ({sr['heldout']['errors']:3d}) | "
            f"{st['all']['acc']:6.2f}% ({st['all']['errors']:3d}) | "
            f"{st['tune']['acc']:6.2f}% ({st['tune']['errors']:3d}) | "
            f"{st['heldout']['acc']:6.2f}% ({st['heldout']['errors']:3d}) | "
            f"{st['all']['perfect']:2d}/106 | "
            f"{da:+5d} | {dh:+5d}"
        )

if __name__ == "__main__":
    main()
