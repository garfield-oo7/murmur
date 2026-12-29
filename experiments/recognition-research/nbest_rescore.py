#!/usr/bin/env python3
"""Deterministic vocabulary-hit N-best rescorer over SpeechTranscriber alternativeTranscriptions."""
import argparse
import os
import re
import sys

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.join(REPO, "scripts"))
sys.path.insert(0, os.path.dirname(__file__))
import tune
import scorer


def load_strong_terms(user_vocab):
    bundled = open(os.path.join(REPO, "Resources/Vocabulary.txt"), encoding="utf-8").read()
    user = open(user_vocab, encoding="utf-8").read() if os.path.exists(user_vocab) else ""
    terms = tune.vocabulary_terms(user) + tune.vocabulary_terms(bundled)
    return {
        t for t in terms
        if (not tune.is_dictionary_word(t))
        or (" " in t and any(w[0].isupper() for w in t.split()))
    }


def term_hits(text, strong_terms):
    score = 0
    for t in strong_terms:
        if re.search(r"(?<!\w)" + re.escape(t) + r"(?!\w)", text):
            score += 1 + (1 if " " in t else 0)
    return score


def main():
    p = argparse.ArgumentParser()
    p.add_argument("alts_jsonl", help="JSONL produced by SpeechProbe transcribe --alternatives")
    p.add_argument("--baseline", help="Optional baseline JSONL to diff against")
    p.add_argument("--user-vocab", default=scorer.USER_VOCAB)
    args = p.parse_args()

    recs = scorer.load_recs()
    alts = scorer.load_jsonl(args.alts_jsonl, recs)
    strong_terms = load_strong_terms(args.user_vocab)

    all_flat, slices = [], []
    for rid, part, _, ref in recs:
        aps = alts[rid].get("alternatives", [])
        cands = [""]
        for sa in aps:
            cands = [p + a for p in cands for a in (sa[:5] or [""])][:25]
        if not any(cands):
            cands = [alts[rid]["heard"]]
        s0 = len(all_flat)
        all_flat.extend(cands)
        slices.append((rid, part, ref, s0, len(all_flat)))

    canon_flat = scorer.canonicalize_batch(all_flat, user_vocab=args.user_vocab)
    picked = {}
    for rid, part, ref, s0, s1 in slices:
        cs = canon_flat[s0:s1]
        best_i, best_h = 0, term_hits(cs[0], strong_terms)
        for idx, c in enumerate(cs[1:], 1):
            h = term_hits(c, strong_terms)
            if h > best_h:
                best_h, best_i = h, idx
        picked[rid] = {"text": cs[best_i], "heard": all_flat[s0 + best_i]}

    txt, _ = scorer.summarize(recs, scorer.score_rows(recs, picked, "text"))
    print(txt)
    if args.baseline:
        base = scorer.load_jsonl(args.baseline, recs)
        scorer.diff_runs(recs, scorer.score_rows(recs, base, "text"), scorer.score_rows(recs, picked, "text"), "nbest_vocab_rescore")


if __name__ == "__main__":
    main()
