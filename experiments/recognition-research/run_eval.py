#!/usr/bin/env python3
"""Run a command over the evaluation recordings and score its output."""
import argparse
import os
import subprocess
import sys
import time

import scorer

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--out", required=True, help="Output JSONL path")
    p.add_argument("--baseline", help="Optional baseline JSONL to diff against")
    p.add_argument("--raw", action="store_true")
    p.add_argument("--errors", action="store_true")
    p.add_argument("--wav-dir", help="Override recordings directory (for audio preprocessing tests)")
    p.add_argument("cmd", nargs=argparse.REMAINDER, help="Command prefix; WAV paths appended after '--'")
    args = p.parse_args()

    cmd = args.cmd
    if cmd and cmd[0] == "--":
        cmd = cmd[1:]
    if not cmd:
        sys.exit("missing command after --")

    recs = scorer.load_recs()
    if args.wav_dir:
        wavs = [os.path.join(args.wav_dir, rid + ".wav") for rid, _, _, _ in recs]
    else:
        wavs = [w for _, _, w, _ in recs]

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    t0 = time.monotonic()
    with open(args.out, "w", encoding="utf-8") as fout:
        proc = subprocess.run(cmd + wavs, stdout=fout, stderr=subprocess.PIPE, text=True, timeout=1800)
    elapsed = time.monotonic() - t0
    if proc.returncode != 0:
        sys.stderr.write(f"FAILED (rc={proc.returncode}, {elapsed:.2f}s): {proc.stderr[:1000]}\n")
        sys.exit(proc.returncode)

    print(f"=== {os.path.basename(args.out)} ({elapsed:.2f}s total, {elapsed/len(wavs)*1000:.0f} ms/clip) ===")
    cand = scorer.load_jsonl(args.out, recs)
    if args.raw:
        print("RAW:")
        txt, _ = scorer.summarize(recs, scorer.score_rows(recs, cand, "heard"))
        print(txt)
    print("TYPED:")
    c_scores = scorer.score_rows(recs, cand, "text")
    txt, _ = scorer.summarize(recs, c_scores)
    print(txt)

    if args.baseline:
        base = scorer.load_jsonl(args.baseline, recs)
        scorer.diff_runs(recs, scorer.score_rows(recs, base, "text"), c_scores, os.path.basename(args.out))
        if args.raw:
            scorer.diff_runs(recs, scorer.score_rows(recs, base, "heard"), scorer.score_rows(recs, cand, "heard"), os.path.basename(args.out) + " [RAW]")

    if args.errors:
        print("\nWorst errors (typed):")
        for rid, part, _, ref in recs:
            e, n, hyp, _ = c_scores[rid]
            if e >= 2:
                print(f"  {rid}({part:7}) err={e:2d}/{n:2d}: HYP={hyp!r} | REF={ref!r}")

if __name__ == "__main__":
    main()
