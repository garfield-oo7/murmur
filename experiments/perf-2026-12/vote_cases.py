#!/usr/bin/env python3
"""Writes synthetic voting cases with this harness's answers, so the Swift port is held to the code
the scores came from. No dictation text: the words are a fixed made-up list."""
import json
import os
import random

import lm
from common import REPO
from rescore import candidates, network, render, sentence_logp, slot_votes, vote

WORDS = "open the pull request merge queue check cue again run it now, Ship this Release today. fix build! a and then".split()
W = [1, .9, .6]


def pick(passes, model, weight=0.1):
    slots = network(passes)
    votes = [slot_votes(s, W, nothing=.3) for s in slots]
    top, cands = candidates(slots, votes)
    text = lambda swap: render(slots, [swap.get(n, k) for n, k in enumerate(top)])
    base = sentence_logp(model, text({}))[0]
    taken = {}
    for gain, swap in sorted(((c + weight * (sentence_logp(model, text(s))[0] - base), s) for s, c in cands[1:]), key=lambda x: -x[0]):
        if gain <= 0: break
        if any(abs(i - j) <= 1 for i in swap for j in taken): continue
        taken |= swap
    return text(taken)


if __name__ == "__main__":
    rng = random.Random(7)
    learned = [" ".join(rng.choice(WORDS) for _ in range(8)) for _ in range(60)]
    model = lm.Trigrams([lm.tokens(s) for s in learned])
    cases = []
    for _ in range(300):
        said = [rng.choice(WORDS) for _ in range(rng.randint(1, 9))]
        passes = []
        for _ in range(3):
            heard = []
            for w in said:
                r = rng.random()
                if r < .1: continue
                heard.append([rng.choice(WORDS) if r < .3 else w, round(rng.uniform(.05, 1), 3)])
                if r > .95: heard.append([rng.choice(WORDS), round(rng.uniform(.05, 1), 3)])
            passes.append(heard or [["it", .5]])
        rows = [[(w, w.strip(" \t.,!?;:\"“”()").lower() or w, c) for w, c in p] for p in passes]
        cases.append({"passes": [[w for w, _ in p] for p in passes], "confidence": [[c for _, c in p] for p in passes],
                      "voted": vote(rows, W, nothing=.3), "withModel": pick(rows, model)})
    with open(os.path.join(REPO, "Tests/MurmurCoreTests/VoteCases.json"), "w") as f:
        json.dump({"learned": learned, "cases": cases}, f, separators=(",", ":"))
    print(len(cases), "cases,", sum(c["voted"] != c["withModel"] for c in cases), "changed by the word model")
