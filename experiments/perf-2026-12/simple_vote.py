#!/usr/bin/env python3
"""How little voting is enough, with and without the word model made from Murmur's own history? No
ordinals. TUNE clips. "mid" joins neighbouring short clips into 10-20 s ones, the length of most real
dictations, which neither recorded set covers.

  simple_vote.py            choose on tune
  simple_vote.py --heldout  only the chosen one, on held-out"""
import wave
from sets import *
from variants import make

SOME = ("", "pad20", "pad30")
CHOSEN = ("faster results + slower",)
OPTIONS = {
    "faster results alone": [(FAST, "", 1)],
    "today + slower": [(US, "", 1), (US, "slow94", .9)],
    "today + faster results": [(US, "", 1), (FAST, "", .9)],
    "today + faster results + slower": [(US, "", 1), (FAST, "", .9), (US, "slow94", .9)],
    "faster results + slower": [(FAST, "", 1), (US, "slow94", .9)],
}


def joined(part, target=14):
    """Short clips, in order, joined with 0.3 s of silence until each is at least `target` seconds."""
    folder = os.path.join(WORK, "variants", f"mid-{part}")
    os.makedirs(folder, exist_ok=True)
    out, frames, refs, ids = [], b"", [], []
    for c in clips("short", part):
        with wave.open(c.wav) as w:
            assert (w.getframerate(), w.getnchannels(), w.getsampwidth()) == (16000, 1, 2)
            frames += (b"\0\0" * 4800 if frames else b"") + w.readframes(w.getnframes())
        refs.append(c.ref); ids.append(c.id)
        if len(frames) >= target * 32000:
            path = os.path.join(folder, "M" + "".join(ids) + ".wav")
            if not os.path.exists(path):
                with wave.open(path, "wb") as w:
                    w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000); w.writeframes(frames)
            clip = type(c)(os.path.basename(path)[:-4], part, path, " ".join(refs), "mid")
            out.append(clip)
            frames, refs, ids = b"", [], []
    return out


def load_mid(group, part):
    """Recognitions of the joined clips, put where passes() looks for them."""
    import ensemble
    for shift in SOME:
        for slow in ("", "slow94"):
            for rec in (US, FAST):
                if slow and rec == FAST: continue
                name = shift + slow
                wavs = make(name, group) if name else [c.wav for c in group]
                rows = recognize([rec], wavs=wavs, label=f"mid-{part}")[rec]
                key = rec + ("@" + name if name else "")
                ensemble.passes(rec, shift, slow, [])
                ensemble._words[key].update({i: words(r) for i, r in rows.items()})


if __name__ == "__main__":
    from vote import words
    part = "heldout" if "--heldout" in sys.argv else "tune"
    from history_model import from_history
    model, cache = lm.Trigrams(from_history()), {}
    options = {k: v for k, v in OPTIONS.items() if part == "tune" or k in CHOSEN}
    mid = joined(part)
    load_mid(mid, part)
    for name, g, shifts in (("mid", mid, SOME), ("long", clips("long", part), SHIFTS), ("short", clips("short", part), SHIFTS)):
        base = per_clip(right(run([(US, "")], [1], g, shifts), g, shifts), g, shifts)
        n = sum(w for _, w in base.values())
        print(f"{name}: {len(g)} clips, today {100 * (1 - sum(e for e, _ in base.values()) / n):.2f}%")
        for label, spec, worded in [(k + end, v, w) for k, v in options.items() for end, w in (("", False), (" + words", True))]:
            if len(spec) == 1 and worded: continue
            parts = [p[:2] for p in spec], [p[2] for p in spec], g, shifts
            s = right(choose(prepare(*parts), model, 0.1, cache) if worded else run(*parts), g, shifts)
            per = per_clip(s, g, shifts)
            c = compare(base, per)
            print(f"   {label:34} {c['points']:+.2f}  bootstrap [{c['low']:+.2f}, {c['high']:+.2f}]  t [{t_interval(base, per)[1]:+.2f}, {t_interval(base, per)[2]:+.2f}]  clips better {c['better']} worse {c['worse']}", flush=True)
