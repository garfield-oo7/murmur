"""How alike two phrases sound, from spelling alone: enough to propose vocabulary terms."""
import functools
import re

RULES = [(r"[^a-z0-9]", ""), ("tion", "S2n"), ("sion", "S2n"), ("igh", "i"), ("ough", "o"), ("augh", "o"), ("tch", "C"), ("ch", "C"),
         ("sh", "S"), ("ph", "f"), ("th", "t"), ("wh", "w"), ("ck", "k"), ("qu", "kw"), ("kn", "n"), ("wr", "r"), ("gh", "g"),
         ("dge", "j"), ("x", "ks"), ("ce", "se"), ("ci", "si"), ("cy", "si"), ("ge", "je"), ("c", "k"), ("q", "k"), ("z", "s"), ("y", "i"),
         ("oo", "u"), ("ou", "u"), ("ow", "u"), ("ee", "i"), ("ea", "i"), ("ai", "e"), ("ay", "e"), ("ei", "e"), ("oa", "o"), ("au", "o"), ("aw", "o")]
NUMBERS = dict(zip("0123456789", "zero one two three four five six seven eight nine".split()))
VOWELS = set("aeiou2")
NEAR = {frozenset(p) for p in ("bp", "dt", "gk", "vf", "vw", "vb", "sS", "sC", "SC", "jC", "jS", "mn", "lr", "tC", "dj", "sf", "tk", "gj")}


@functools.lru_cache(None)
def sounds(text):
    text = re.sub(r"\d", lambda m: " " + NUMBERS[m[0]] + " ", text.lower())
    out = []
    for word in re.split(r"[\s.\-/_@]+", text):
        for a, b in RULES:
            word = re.sub(a, b, word)
        word = re.sub(r"(?<=[^aeiou])e$", "", word)
        out.append(re.sub(r"(.)\1+", r"\1", word))
    return "".join(out)


@functools.lru_cache(None)
def distance(a, b):
    """0 for the same sounds, about 1 for unrelated phrases."""
    a, b = sounds(a), sounds(b)
    if not a or not b:
        return 1.0
    def sub(x, y):
        if x == y: return 0
        if x in VOWELS and y in VOWELS: return 0.35
        if frozenset((x, y)) in NEAR: return 0.45
        return 1.1 if (x in VOWELS) != (y in VOWELS) else 1.0
    def gap(x): return 0.45 if x in VOWELS or x in "h" else 0.8
    prev = [0.0]
    for y in b: prev.append(prev[-1] + gap(y))
    for x in a:
        cur = [prev[0] + gap(x)]
        for j, y in enumerate(b):
            cur.append(min(prev[j] + sub(x, y), prev[j + 1] + gap(x), cur[j] + gap(y)))
        prev = cur
    return prev[-1] / max(len(a), len(b))
