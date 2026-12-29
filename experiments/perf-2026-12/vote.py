"""Word-by-word voting between recognition passes (ROVER). The first pass is the one Murmur types
today: it sets punctuation, capitals and ties. Pure functions; no recordings, no app."""
import re

EDGE = " \t.,!?;:\"“”()"


def words(row):
    """[(surface, key, confidence)] of a probe row's settled text."""
    out = []
    for result in row["results"]:
        if not result["final"]:
            continue
        text, conf = "", []
        for run in result["runs"]:
            # Runs split the text anywhere; a word takes the lowest confidence of its parts.
            for part in re.findall(r"\s+|\S+", run["w"]):
                if part.isspace():
                    if text: out.append((text, min(conf)))
                    text, conf = "", []
                else:
                    text += part
                    conf.append(run.get("c", 0.5))
        if text:
            out.append((text, min(conf)))
    return [(w, w.strip(EDGE).lower() or w, c) for w, c in out]


def network(passes):
    """Slots of the aligned passes: [{pass number: (surface, key, confidence)}]. A pass missing from a
    slot heard nothing there."""
    slots = [{0: w} for w in passes[0]]
    for n, heard in enumerate(passes[1:], 1):
        rows, cols = len(slots), len(heard)
        keys = [{w[1] for w in slot.values()} for slot in slots]
        cost = [[0.0] * (cols + 1) for _ in range(rows + 1)]
        gap = [0.6 if len(slot) < n else 1.0 for slot in slots]  # cheap to skip a slot others skipped
        for i in range(1, rows + 1): cost[i][0] = cost[i - 1][0] + gap[i - 1]
        for j in range(1, cols + 1): cost[0][j] = float(j)
        for i in range(1, rows + 1):
            for j in range(1, cols + 1):
                same = heard[j - 1][1] in keys[i - 1]
                cost[i][j] = min(cost[i - 1][j - 1] + (0 if same else 1.2), cost[i - 1][j] + gap[i - 1], cost[i][j - 1] + 1)
        merged, i, j = [], rows, cols
        while i or j:
            same = i and j and heard[j - 1][1] in keys[i - 1]
            if i and j and abs(cost[i][j] - cost[i - 1][j - 1] - (0 if same else 1.2)) < 1e-9:
                merged.append({**slots[i - 1], n: heard[j - 1]}); i -= 1; j -= 1
            elif i and abs(cost[i][j] - cost[i - 1][j] - gap[i - 1]) < 1e-9:
                merged.append(slots[i - 1]); i -= 1
            else:
                merged.append({n: heard[j - 1]}); j -= 1
        slots = merged[::-1]
    return slots


def open_ended(slots, n):
    """Which slots come after the last word pass `n` heard: an unfinished pass has no opinion there."""
    last = max((i for i, slot in enumerate(slots) if n in slot), default=-1)
    return [i > last for i in range(len(slots))]


def slot_votes(slot, weights, nothing=0.5, flat=0.3, keep=0.0, silent=()):
    """{word key or None for "nothing said": votes}. A pass votes with weight × (flat + (1 - flat) ×
    confidence), and for nothing with weight × `nothing`; the first pass's word gets `keep` extra;
    passes in `silent` don't vote."""
    votes = {}
    for n, weight in enumerate(weights):
        if n in silent: continue
        key, amount = (slot[n][1], flat + (1 - flat) * slot[n][2]) if n in slot else (None, nothing)
        votes[key] = votes.get(key, 0) + weight * amount
    first = slot[0][1] if 0 in slot else None
    votes[first] = votes.get(first, 0) + keep
    return votes


def render(slots, chosen):
    """The text of one chosen key per slot, punctuated and capitalized like the first pass."""
    out = []
    for slot, key in zip(slots, chosen):
        if key is None:
            continue
        surface = next(slot[n][0] for n in sorted(slot) if slot[n][1] == key)
        if 0 in slot and key != slot[0][1]:
            first = slot[0][0]
            surface = surface.rstrip(".,!?;:") + first[len(first.rstrip(".,!?;:")):]
            if first[:1].isupper() and (not out or out[-1][-1:] in ".!?"):
                surface = surface[:1].upper() + surface[1:]
        out.append(surface)
    return " ".join(out)


def vote(passes, weights, **kw):
    """The text the passes agree on."""
    slots = network(passes)
    votes = [slot_votes(slot, weights, **kw) for slot in slots]
    return render(slots, [max(v, key=v.get) for v in votes])
