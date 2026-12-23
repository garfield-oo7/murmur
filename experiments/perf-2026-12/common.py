"""Shared by every experiment: data, recognition cache, vocabulary, scoring, statistics.

Reads a private copy of the tuning folder (MURMUR_TUNING_DIR) and writes only under WORK. Python's
standard library only.
"""
import concurrent.futures as cf
import hashlib
import json
import os
import random
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WORK = os.environ.get("MURMUR_PERF_DIR", os.path.expanduser("~/scratch/murmur-perf-2026-12-24"))
TUNING = os.environ.get("MURMUR_TUNING_DIR", os.path.join(WORK, "data/Tuning"))
USER_VOCABULARY = os.path.join(os.path.dirname(TUNING), "Vocabulary.txt")
BUNDLED_VOCABULARY = os.path.join(REPO, "Resources/Vocabulary.txt")
MURMUR = os.environ.get("MURMUR_BIN", os.path.join(WORK, "today-src/.build/out/Products/Release/Murmur"))  # before this work (7d41296)
PROTOTYPE = os.path.join(REPO, ".build/out/Products/Release/Murmur")
PROBE = os.path.join(HERE, "Probe/.build/out/Products/Release/Probe")
RAW = os.path.join(WORK, "raw")

sys.path.insert(0, os.path.join(REPO, "scripts"))
import tune  # noqa: E402  the app's own scorer, so numbers match its accuracy history


class Clip:
    def __init__(self, rid, part, wav, ref, length):
        self.id, self.part, self.wav, self.ref, self.length = rid, part, wav, ref, length


def clips(length=None, part=None):
    """The recordings: length "short" or "long", part "tune" or "heldout"."""
    out = []
    for folder, name in (("eval", "short"), ("eval-long", "long")):
        base = os.path.join(TUNING, folder)
        with open(os.path.join(base, "prompts.tsv"), encoding="utf-8") as f:
            for line in f:
                if not line.strip() or line.startswith("#"):
                    continue
                rid, half = line.split("\t")[:2]
                wav = os.path.join(base, "recordings", rid + ".wav")
                if not os.path.exists(wav):
                    continue
                with open(wav[:-4] + ".txt", encoding="utf-8") as t:
                    out.append(Clip(rid, half, wav, t.read().strip(), name))
    return [c for c in out if (length is None or c.length == length) and (part is None or c.part == part)]


def hints():
    with open(BUNDLED_VOCABULARY, encoding="utf-8") as b, open(USER_VOCABULARY, encoding="utf-8") as u:
        return tune.recognition_hints(b.read(), u.read())


def recognize(recs, wavs=None, mode="file", extra=(), hint_list=None, label=None, shards=2, fresh=False):
    """{rec: {clip id: probe row}}. Cached under raw/ by everything that changes the answer."""
    wavs = wavs or [c.wav for c in clips()]
    hint_list = hint_list if hint_list is not None else hints()
    os.makedirs(RAW, exist_ok=True)
    result = {}
    for rec in recs:
        uses = hint_list if ":hints" in rec else []
        key = json.dumps([rec, mode, list(extra), uses, [(w, os.path.getsize(w)) for w in wavs]])
        name = f"{(label + '-') if label else ''}{rec.replace(':', '_')}-{mode}-{hashlib.sha256(key.encode()).hexdigest()[:10]}.jsonl"
        path = os.path.join(RAW, name)
        if fresh or not os.path.exists(path):
            hint_file = os.path.join(RAW, "hints-" + hashlib.sha256("\n".join(uses).encode()).hexdigest()[:8] + ".txt")
            with open(hint_file, "w", encoding="utf-8") as f:
                f.write("\n".join(uses))
            parts = [wavs[i::shards] for i in range(shards) if wavs[i::shards]]

            def one(part):
                p = subprocess.run([PROBE, "run", "--rec", rec, "--mode", mode, "--hints", hint_file, *map(str, extra), *part],
                                   capture_output=True, text=True, timeout=3000)
                if p.returncode:
                    raise RuntimeError(f"{rec}: {p.stderr.strip()[-400:]}")
                return p.stdout
            with cf.ThreadPoolExecutor(len(parts)) as pool:
                text = "".join(pool.map(one, parts))
            rows = [json.loads(line) for line in text.splitlines()]
            if len(rows) != len(wavs):
                raise RuntimeError(f"{rec}: {len(rows)} rows for {len(wavs)} files")
            with open(path + ".tmp", "w", encoding="utf-8") as f:
                f.write(text)
            os.replace(path + ".tmp", path)
        with open(path, encoding="utf-8") as f:
            rows = [json.loads(line) for line in f]
        result[rec] = {r["id"]: r for r in rows}
    return result


def canonicalize(texts, vocabulary=None):
    """What Murmur types for each raw recognition."""
    if not texts:
        return []
    p = subprocess.run([MURMUR, "--canonicalize", "--user-vocabulary", vocabulary or USER_VOCABULARY],
                       input="".join(tune.flatten(t).strip() + "\n" for t in texts), capture_output=True, text=True, timeout=600)
    out = p.stdout.split("\n")
    if p.returncode or len(out) != len(texts) + 1:
        raise RuntimeError(f"canonicalize: {p.stderr[-300:]}")
    return out[:-1]


def score(typed, group):
    """{id: (errors, reference words)} for {id: typed text}."""
    return {c.id: tune.word_errors(typed[c.id], c.ref) for c in group}


def total(scores):
    errors, words = sum(e for e, _ in scores.values()), sum(n for _, n in scores.values())
    return {"right": words - errors, "words": words, "pct": round(100 * (words - errors) / words, 2),
            "perfect": sum(e == 0 for e, _ in scores.values()), "clips": len(scores)}


def compare(base, other, draws=10000, seed=1):
    """Points gained by `other` over `base` on the same clips, with a 95% paired bootstrap interval
    (clips resampled, so words of one clip stay together)."""
    ids = sorted(base)
    rng = random.Random(seed)
    gain = [(base[i][0] - other[i][0], base[i][1]) for i in ids]
    draw = []
    for _ in range(draws):
        pick = rng.choices(gain, k=len(gain))
        draw.append(100 * sum(g for g, _ in pick) / sum(n for _, n in pick))
    draw.sort()
    words = sum(n for _, n in gain)
    return {"points": round(100 * sum(g for g, _ in gain) / words, 2), "words": sum(g for g, _ in gain),
            "low": round(draw[int(0.025 * draws)], 2), "high": round(draw[int(0.975 * draws) - 1], 2),
            "better": sum(g > 0 for g, _ in gain), "worse": sum(g < 0 for g, _ in gain)}


GROUPS = (("short", "tune"), ("short", "heldout"), ("long", "tune"), ("long", "heldout"))


def t_interval(base, other):
    """(points gained, low, high) by a t interval over clips. The bootstrap is too narrow for few clips:
    a "95%" interval over five covered the truth about 84% of the time."""
    ids = list(base)
    n, words = len(ids), sum(base[i][1] for i in ids)
    d = {i: base[i][0] - other[i][0] for i in ids}
    r = sum(d.values()) / words
    se = (n / (n - 1) * sum((d[i] - r * base[i][1]) ** 2 for i in ids)) ** 0.5 / words
    z, v = 1.959964, n - 1
    t = z + (z**3 + z) / (4 * v) + (5 * z**5 + 16 * z**3 + 3 * z) / (96 * v**2) + (3 * z**7 + 19 * z**5 + 17 * z**3 - 15 * z) / (384 * v**3)
    return tuple(round(100 * x, 2) for x in (r, r - t * se, r + t * se))
