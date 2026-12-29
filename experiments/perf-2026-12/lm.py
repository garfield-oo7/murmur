"""A small word model of how the user writes: trigram counts from messages they really sent, backed
off to bigrams and single words. Trained without any sentence that resembles an eval clip."""
import json
import math
import os
import re
from collections import Counter

from common import TUNING, clips

WORD = re.compile(r"[a-z0-9][a-z0-9.'@/_-]*[a-z0-9]|[a-z0-9]")


def tokens(text):
    return WORD.findall(text.lower().replace("’", "'"))


def grams(t, n):
    return {tuple(t[i:i + n]) for i in range(len(t) - n + 1)}


def corpus(before=None):
    """Sentences of sent messages, minus any sharing a 5-word run with an eval reference."""
    banned = set().union(*(grams(tokens(c.ref), 5) for c in clips()))
    short = {tuple(tokens(c.ref)) for c in clips()}
    out, dropped = [], 0
    with open(os.path.join(TUNING, "dictations.jsonl"), encoding="utf-8") as f:
        for line in f:
            d = json.loads(line)
            if before and d["date"] >= before:
                continue
            for sentence in re.split(r"(?<=[.?!])\s+|\n", d.get("sent") or d["text"]):
                t = tokens(sentence)
                if not t:
                    continue
                if grams(t, 5) & banned or tuple(t) in short:
                    dropped += 1
                    continue
                out.append(t)
    return out, dropped


class Trigrams:
    def __init__(self, sentences):
        self.n = [Counter(), Counter(), Counter()]
        for s in sentences:
            s = ["<s>", "<s>"] + s + ["</s>"]
            for i in range(2, len(s)):
                self.n[0][s[i]] += 1
                self.n[1][s[i - 1], s[i]] += 1
                self.n[2][s[i - 2], s[i - 1], s[i]] += 1
        self.total = sum(self.n[0].values())
        self.context = [Counter(), Counter()]
        self.kinds = [Counter(), Counter()]
        for (a, b), c in self.n[1].items():
            self.context[0][a] += c; self.kinds[0][a] += 1
        for (a, b, c), k in self.n[2].items():
            self.context[1][a, b] += k; self.kinds[1][a, b] += 1

    def logp(self, a, b, w):
        """Witten-Bell backoff."""
        p = (self.n[0][w] + 0.5) / (self.total + 20000)
        for order, context in ((0, b), (1, (a, b))):
            seen, kinds = self.context[order][context], self.kinds[order][context]
            if seen:
                count = self.n[1][b, w] if order == 0 else self.n[2][a, b, w]
                p = (count + kinds * p) / (seen + kinds)
        return math.log(p)
