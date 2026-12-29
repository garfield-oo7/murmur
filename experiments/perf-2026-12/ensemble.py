#!/usr/bin/env python3
"""Voting between passes, judged on the TUNE clips over every audio shift."""
import sys
from common import *
from fetch import source
from variants import SHIFTS
from vote import vote, words

US = "st:en-US:alt"
_words = {}


def passes(rec, shift, slow, ids):
    name = rec + ("@" + shift + slow if shift + slow else "")
    if name not in _words:
        _words[name] = {i: words(r) for i, r in source(name).items()}
    return {i: _words[name][i] for i in ids}


def run(sources, weights, group, shifts=SHIFTS, **kw):
    """{(shift, clip id): text}, `sources` being (recognizer, speed) pairs, before vocabulary rules."""
    ids = [c.id for c in group]
    out = {}
    for shift in shifts:
        got = [passes(rec, shift, slow, ids) for rec, slow in sources]
        for i in ids:
            out[shift, i] = vote([g[i] for g in got], weights, **kw)
    return out


def right(texts, group, shifts=SHIFTS):
    """Typed scores per shift: {(shift, id): (errors, words)}"""
    keys = list(texts)
    typed = dict(zip(keys, canonicalize([texts[k] for k in keys])))
    refs = {c.id: c.ref for c in group}
    return {k: tune.word_errors(typed[k], refs[k[1]]) for k in keys}


def pct(scores):
    return round(100 * (1 - sum(e for e, _ in scores.values()) / sum(n for _, n in scores.values())), 2)
