#!/usr/bin/env python3
"""Delay budget from Murmur's own system log and dictation history. Takes no new timings.

    python3 experiments/perf-2026-12/delay-logs/budget.py

Reads   $MURMUR_PERF_DIR/logs/murmur-full.ndjson   (log show --style ndjson, Murmur's subsystem)
        $MURMUR_PERF_DIR/data/History.jsonl        (only lengths, times and outcomes are used)
Writes  $MURMUR_PERF_DIR/delay-logs/{budget,dictations}.json  (numbers only, no dictation text)

Clocks. A log line carries a continuous-clock stamp (counts sleep). The first audio buffer's
timestamp is host time (does not). They differ by the time slept since boot, which is constant while
the Mac stays awake. ASLEEP is that difference for the boot the log came from. If it were wrong by
even 10 ms, the "audio past release" stage below would leave its 0-100 ms range; `clock_check` tests that.

ms rounding: the log rounds each duration to 1 ms, so derived stages are good to about +-2 ms.
"""
import json
import math
import os
import re
import statistics
from datetime import datetime, timedelta, timezone

WORK = os.environ.get("MURMUR_PERF_DIR", os.path.expanduser("~/scratch/murmur-perf-2026-12-24"))
OUT = os.path.join(WORK, "delay-logs")
ASLEEP = float(os.environ.get("MURMUR_ASLEEP_S", "50520.929725"))
TICKS = 24e6  # mach units per second on Apple silicon
IST = timezone(timedelta(hours=5, minutes=30))
# Test copies of the app with injected failures ran in this window: left out of everything.
DROP = (datetime(2026, 12, 24, 1, 50, tzinfo=IST), datetime(2026, 12, 24, 2, 6, tzinfo=IST))
BUFFER_MS = 100.0  # the mic tap hands audio over 100 ms at a time


# ---------- statistics (standard library only) ----------

def quantile(values, q):
    """Linear interpolation between closest ranks (numpy's default)."""
    s = sorted(values)
    at = (len(s) - 1) * q
    lo = math.floor(at)
    hi = min(lo + 1, len(s) - 1)
    return s[lo] + (s[hi] - s[lo]) * (at - lo)


def summary(values):
    v = [x for x in values if x is not None]
    if not v:
        return {"n": 0}
    return {"n": len(v), "median": round(quantile(v, .5), 1), "p90": round(quantile(v, .9), 1),
            "p99": round(quantile(v, .99), 1), "max": round(max(v), 1), "min": round(min(v), 1),
            "mean": round(statistics.fmean(v), 1)}


def fit(xs, ys):
    """Least squares y = a + b*x, with R^2."""
    mx, my = statistics.fmean(xs), statistics.fmean(ys)
    b = sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / sum((x - mx) ** 2 for x in xs)
    a = my - b * mx
    left = sum((y - a - b * x) ** 2 for x, y in zip(xs, ys))
    total = sum((y - my) ** 2 for y in ys)
    return {"n": len(xs), "intercept": round(a, 2), "slope": round(b, 3), "r2": round(1 - left / total, 3)}


def theil_sen(xs, ys):
    """Median of pairwise slopes: a few very slow cases can't move it."""
    slopes = [(ys[j] - ys[i]) / (xs[j] - xs[i]) for i in range(len(xs)) for j in range(i) if xs[i] != xs[j]]
    b = statistics.median(slopes)
    a = statistics.median(y - b * x for x, y in zip(xs, ys))
    return {"n": len(xs), "intercept": round(a, 2), "slope": round(b, 3)}


def ranks(v):
    order = sorted(range(len(v)), key=v.__getitem__)
    out = [0.0] * len(v)
    i = 0
    while i < len(order):
        j = i
        while j + 1 < len(order) and v[order[j + 1]] == v[order[i]]:
            j += 1
        for k in range(i, j + 1):
            out[order[k]] = (i + j) / 2
        i = j + 1
    return out


def spearman(xs, ys):
    a, b = ranks(xs), ranks(ys)
    ma, mb = statistics.fmean(a), statistics.fmean(b)
    top = sum((x - ma) * (y - mb) for x, y in zip(a, b))
    return round(top / math.sqrt(sum((x - ma) ** 2 for x in a) * sum((y - mb) ** 2 for y in b)), 2)


def fisher(table):
    """Two-sided Fisher exact p for {name: [hits, total]} with two rows."""
    (a, n), (b, m) = table.values()
    hits = a + b
    weight = lambda x: math.comb(n, x) * math.comb(m, hits - x)
    ways = [weight(x) for x in range(max(0, hits - m), min(n, hits) + 1)]
    return round(sum(w for w in ways if w <= weight(a)) / sum(ways), 3)


def wilson(hits, n):
    """[hits, n, rate %, 95% low, 95% high]"""
    p, z = hits / n, 1.96
    mid, half = p + z * z / (2 * n), z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    return [hits, n] + [round(100 * x / (1 + z * z / n), 1) for x in (p * (1 + z * z / n), mid - half, mid + half)]


# ---------- parsing ----------

def lines():
    with open(os.path.join(WORK, "logs/murmur-full.ndjson"), encoding="utf-8") as f:
        for raw in f:
            d = json.loads(raw)
            if "eventMessage" not in d:
                continue
            at = datetime.strptime(d["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z")
            if not DROP[0] <= at < DROP[1]:
                yield at, (d["machTimestamp"] / TICKS - ASLEEP) * 1000, d["processID"], d["eventMessage"]


def number(pattern, text):
    m = re.search(pattern, text)
    return float(m[1]) if m else None


def dictations():
    """One record per 'dictation: held' line, joined with the outcome line after it."""
    out, stopped = [], None
    for at, host, pid, m in lines():
        if m.startswith("stopped typing live: "):
            stopped = m.split(": ", 1)[1]
        elif m.startswith("dictation: held"):
            r = {"at": at.isoformat(timespec="milliseconds"), "pid": pid, "host": host, "stopped_live": stopped,
                 "held": number(r"held (\d+)", m), "capture_start": number(r"capture start (\d+)", m),
                 "prepare": number(r"prepare (\d+)", m), "first_audio": number(r"first audio (\d+)", m),
                 "first_text": number(r"first text (\d+)", m), "audio": 1000 * number(r"audio ([\d.]+)s", m),
                 "peak_db": number(r"mic peak (-?[\d.]+)", m), "drain_ended_early": "early true" in m,
                 "tail": 1000 * number(r"unsettled en ([\d.]+)", m), "finalize": number(r"finalize en (\d+)", m),
                 "release_to_text": number(r"release→text (\d+)", m), "outcome": None, "typing": None, "done": None}
            stopped = None
            first_sample = 1000 * number(r"timestamp ([\d.]+)", m)
            release = host - r["release_to_text"]
            r["press_to_capture"] = first_sample - (release - r["held"])
            r["audio_past_release"] = first_sample + r["audio"] - release
            r["buffering"] = r["first_audio"] - r["press_to_capture"]
            r["delivery"] = r["buffering"] - BUFFER_MS
            # stop() waits for the buffer holding the release; that arrives `delivery` after it ends.
            r["drain"] = r["audio_past_release"] + r["delivery"]
            r["rest"] = r["release_to_text"] - r["drain"] - r["finalize"]
            if r["first_text"] is not None:
                r["audio_to_text"] = r["first_text"] - r["first_audio"]
                r["capture_to_text"] = r["first_text"] - r["press_to_capture"]
            out.append(r)
        elif out and out[-1]["outcome"] is None:
            r = out[-1]
            if m.startswith("live words turned"):
                r.update(outcome="live→final", done=number(r"done (\d+)", m), typing=host - r["host"])
            elif m.startswith("left the live words"):
                r.update(outcome="left", reason=m.split(": ", 1)[1], typing=host - r["host"])
            elif m.startswith("inserted"):
                r.update(outcome="paste", done=number(r"sent (\d+)", m), typing=host - r["host"],
                         modifier_wait=number(r"wait (\d+)", m))
            elif m.startswith("no speech"):
                r["outcome"] = "nothing"
    for before, r in zip([None] + out, out):
        r["idle_s"] = None if before is None else round((r["host"] - r["release_to_text"] - r["held"] - before["host"]) / 1000, 1)
    return out


def history():
    out = []
    with open(os.path.join(WORK, "data/History.jsonl"), encoding="utf-8") as f:
        for raw in f:
            e = json.loads(raw)
            at = datetime.fromisoformat(e["date"].replace("Z", "+00:00")).astimezone(IST)
            if DROP[0] <= at < DROP[1]:
                continue
            reason = re.search(r"\((.*)\), so Murmur (?:left|stopped)", e.get("error") or "")
            out.append({"at": at, "held": e["heldSeconds"], "latency": e["latencyMs"], "chars": len(e["text"]),
                        "ok": e["outcome"] == "inserted", "app": e["app"], "changed": bool(reason),
                        "reason": reason and re.sub(r"pid \d+: ", "", reason[1])})
    return out


def join(ds, hist):
    """Text length from the history: same hold length to the millisecond, within 5 s."""
    for r in ds:
        at = datetime.fromisoformat(r["at"])
        hit = [h for h in hist if abs(h["held"] * 1000 - r["held"]) < 1.01 and abs((h["at"] - at).total_seconds()) < 5]
        r["chars"] = hit[0]["chars"] if len(hit) == 1 else None
        if r["chars"] and r["audio"]:
            # Characters spoken in the unsettled tail, at this dictation's average rate.
            r["tail_chars"] = r["chars"] * min(1, r["tail"] / r["audio"])


# ---------- the final edit, as LiveTyper.reconcile + apply do it ----------

def edit_ms(deleting, typing, delete_sleep=2.0, type_sleep=5.0, read=0.0, recheck=0.0):
    """Sleeps in the final edit, plus accessibility reads if given. 20 UTF-16 units per typed chunk."""
    t = read
    if deleting:
        t += (deleting - 1) * delete_sleep + (deleting - 1) // 10 * recheck + 80
        if typing:
            t += 10 + recheck
    chunks = math.ceil(typing / 20)
    return t + chunks * type_sleep + max(0, chunks - 1) // 10 * recheck


def main():
    ds, hist = dictations(), history()
    join(ds, hist)
    res = {"source": {"dictations": len(ds), "first": ds[0]["at"], "last": ds[-1]["at"],
                      "outcomes": {k: sum(r["outcome"] == k for r in ds) for k in ("live→final", "left", "paste", "nothing", None)}}}

    past = [r["audio_past_release"] for r in ds]
    res["clock_check"] = {"audio_past_release_ms": summary(past), "delivery_ms": summary(r["delivery"] for r in ds),
                          "outside_0_100": sum(not -2 <= p <= 102 for p in past)}

    live = [r for r in ds if r["outcome"] == "live→final"]
    edited = [r for r in live if r["typing"] >= 90]
    res["stages_ms"] = {
        "press→first sample captured [derived, clocks]": summary(r["press_to_capture"] for r in ds),
        "  of which 'capture start' [logged]": summary(r["capture_start"] for r in ds),
        "first sample→first buffer delivered [derived]": summary(r["buffering"] for r in ds),
        "press→first audio [logged]": summary(r["first_audio"] for r in ds),
        "first audio→first text [subtraction]": summary(r.get("audio_to_text") for r in ds),
        "press→first text [logged]": summary(r["first_text"] for r in ds),
        "release→mic drained [derived, clocks]": summary(r["drain"] for r in ds),
        "finalize [logged]": summary(r["finalize"] for r in ds),
        "engine close + vocabulary + hops [subtraction]": summary(r["rest"] for r in ds),
        "release→text, all [logged]": summary(r["release_to_text"] for r in ds),
        "release→text, live→final only [logged]": summary(r["release_to_text"] for r in live),
        "text→typed, live→final [log line gap]": summary(r["typing"] for r in live),
        "  text→typed, edits that deleted (>=90 ms)": summary(r["typing"] for r in edited),
        "text→left alone, failures [log line gap]": summary(r["typing"] for r in ds if r["outcome"] == "left"),
        "release→done, live→final [logged]": summary(r["done"] for r in live),
        "release→sent, paste [logged]": summary(r["done"] for r in ds if r["outcome"] == "paste"),
    }
    total = sum(r["done"] for r in live)
    res["share_of_release_to_done"] = {k: round(sum(r[k] for r in live) / total, 3)
                                       for k in ("drain", "finalize", "rest", "typing")}

    res["tail"] = {"tail_s, holds over 10 s": summary(r["tail"] / 1000 for r in ds if r["held"] > 10000),
                   "nothing_settled": {b: [sum(r["tail"] >= r["audio"] - 1 for r in g), len(g)] for b, g in
                                       (("under 10 s", [r for r in live if r["held"] <= 10000]), ("over 10 s", [r for r in live if r["held"] > 10000]))},
                   "spearman_done_vs_tail": spearman([r["done"] for r in live], [r["tail"] for r in live]),
                   "spearman_done_vs_held": spearman([r["done"] for r in live], [r["held"] for r in live])}
    # Ceilings: the same dictations with one cost removed.
    res["ceilings_release_to_done"] = {
        "as logged": summary(r["done"] for r in live),
        "final edit free": summary(r["done"] - r["typing"] for r in live),
        "80 ms wait after the last key not counted (text is already posted)": summary(r["done"] - 80 * (r["typing"] >= 90) for r in live),
        "finalize free, same edit": summary(r["done"] - r["finalize"] for r in live),
        "both free": summary(r["done"] - r["finalize"] - r["typing"] for r in live)}

    # Finalize against the unsettled tail.
    calm = [r for r in ds if r["press_to_capture"] <= 150]
    slow = [r for r in ds if r["press_to_capture"] > 150]
    tail = lambda rs: ([r["tail"] / 1000 for r in rs], [r["finalize"] for r in rs])
    res["finalize_vs_tail_s"] = {"all": fit(*tail(ds)), "all_robust": theil_sen(*tail(ds)),
                                 "capture<=150ms": fit(*tail(calm)), "capture>150ms": fit(*tail(slow)),
                                 "spearman": spearman(*tail(ds))}
    line = res["finalize_vs_tail_s"]["all_robust"]
    for r in ds:
        r["finalize_excess"] = r["finalize"] - line["intercept"] - line["slope"] * r["tail"] / 1000

    # Do slow stages come together?
    later = [r for r in ds if r["idle_s"] is not None]
    res["slow_starts"] = {
        "threshold_ms": 150, "n": len(slow),
        "medians_slow_vs_calm": {k: [round(statistics.median(r[k] for r in g if r[k] is not None), 1) for g in (slow, calm)]
                                 for k in ("press_to_capture", "capture_start", "prepare", "delivery", "finalize",
                                           "finalize_excess", "rest", "release_to_text", "idle_s", "tail")},
        "spearman_capture_vs": {k: spearman([r["press_to_capture"] for r in later], [r[k] for r in later])
                                for k in ("prepare", "finalize_excess", "rest", "idle_s")},
        "by_idle": {name: dict(summary(r["press_to_capture"] for r in g), slow=sum(r["press_to_capture"] > 150 for r in g))
                    for name, g in (("idle<=60s", [r for r in later if 0 <= r["idle_s"] <= 60]),
                                    ("60s-10min", [r for r in later if 60 < r["idle_s"] <= 600]),
                                    ("idle>10min", [r for r in later if r["idle_s"] > 600]))},
    }
    flags = [r["press_to_capture"] > 150 for r in ds]
    res["slow_starts"]["neighbour_also_slow"] = {
        "after_slow": [sum(a and b for a, b in zip(flags, flags[1:])), sum(flags[:-1])],
        "after_calm": [sum(b and not a for a, b in zip(flags, flags[1:])), sum(not a for a in flags[:-1])]}
    res["slow_starts"]["fisher_two_sided_p"] = fisher(res["slow_starts"]["neighbour_also_slow"])
    res["slow_starts"]["not_captured_over_ms"] = {str(n): sum(r["press_to_capture"] > n for r in ds) for n in (150, 200, 300, 500)}
    res["slow_starts"]["held_minus_audio_ms"] = summary(r["held"] - r["audio"] for r in ds)

    # The final edit.
    known = [r for r in edited if r.get("tail_chars") is not None]
    whole = [r for r in known if r["tail"] >= r["audio"] - 1]
    reads = [r["typing"] - 120 for r in ds if r["outcome"] == "left" and r["typing"] > 100]
    res["typing"] = {
        "no_delete (<90 ms)": summary(r["typing"] for r in live if r["typing"] < 90),
        "ax_reads_ms (failures minus their 120 ms sleep)": summary(reads),
        "vs_tail_chars": fit([r["tail_chars"] for r in known], [r["typing"] for r in known]),
        "vs_tail_chars_robust": theil_sen([r["tail_chars"] for r in known], [r["typing"] for r in known]),
        "vs_tail_chars_spearman": spearman([r["tail_chars"] for r in known], [r["typing"] for r in known]),
        "nothing_settled_ms_per_char": sorted(round((r["typing"] - 95) / r["chars"], 2) for r in whole),
    }
    # Chars retyped that would explain a time, if as many are typed as deleted.
    def implied(ms, **kw):
        n = 0
        while edit_ms(n + 1, n + 1, **kw) <= ms:
            n += 1
        return n
    typing = [r["typing"] for r in live]
    models = {"sleeps only (2/5 ms)": dict(), "sleeps + 2.5 ms reads": dict(read=5, recheck=2.5),
              "sleeps overshoot 25% + reads": dict(delete_sleep=2.5, type_sleep=6, read=5, recheck=2.5)}
    res["typing"]["implied_chars"] = {name: {f"p{q}": implied(quantile(typing, q / 100), **kw) for q in (50, 90, 99)}
                                      for name, kw in models.items()}
    res["typing"]["model_ms"] = {f"{n} chars": round(edit_ms(n, n), 1) for n in (1, 10, 25, 50, 100, 200, 400)}

    # First word.
    talk = [r for r in ds if r["first_text"] is not None]
    lag = [r["capture_to_text"] for r in talk]
    floor = quantile(lag, 0.05)
    res["first_text"] = {
        "capture→text": summary(lag), "floor_p5_ms": round(floor, 1),
        "within_40ms_of_floor": sum(x <= floor + 40 for x in lag),
        "histogram_100ms": {str(b): sum(int(x // 100) * 100 == b for x in lag) for b in range(800, 3000, 100)},
        "phase_mod_100ms_histogram": {f"{b * 10}-{b * 10 + 10}": sum(int(x % 100 // 10) == b for x in lag) for b in range(10)},
        "median_split_ms": {"press→capture": round(quantile([r["press_to_capture"] for r in talk], .5), 1),
                            "buffering": round(quantile([r["buffering"] for r in talk], .5), 1),
                            "recognizer floor after first buffer": round(floor - quantile([r["buffering"] for r in talk], .5), 1),
                            "beyond the floor (speech onset + extra lag, not separable)": round(quantile([x - floor for x in lag], .5), 1),
                            "press→first text": round(quantile([r["first_text"] for r in talk], .5), 1)}}

    # The longer view.
    eras = [("Dictation engine (to 1 Dec)", None, datetime(2026, 12, 12, tzinfo=IST)),
            ("12-14 Dec, engines changing", datetime(2026, 12, 12, tzinfo=IST), datetime(2026, 12, 15, tzinfo=IST)),
            ("15-20 Dec 17:21, live typing", datetime(2026, 12, 15, tzinfo=IST), datetime(2026, 12, 20, 17, 21, tzinfo=IST)),
            ("20 Dec 17:21 on, AVAudioEngine", datetime(2026, 12, 20, 17, 21, tzinfo=IST), None)]
    buckets = [("<5 s", 0, 5), ("5-15 s", 5, 15), ("15-30 s", 15, 30), (">30 s", 30, 1e9)]
    res["history"] = {"entries": len(hist)}
    for name, start, end in eras:
        g = [h for h in hist if (start is None or h["at"] >= start) and (end is None or h["at"] < end)]
        res["history"][name] = {"all": summary(h["latency"] for h in g),
                                **{b: summary(h["latency"] for h in g if lo <= h["held"] < hi) for b, lo, hi in buckets},
                                "field_changed": wilson(sum(h["changed"] for h in g), len(g))}
    since = [h for h in hist if h["at"] >= datetime(2026, 12, 22, tzinfo=IST)]
    reasons = {}
    for h in since:
        if h["changed"]:
            reasons[h["reason"]] = reasons.get(h["reason"], 0) + 1
    res["field_changed_since_22_dec"] = {
        "all": wilson(sum(h["changed"] for h in since), len(since)),
        "before_the_test_window": wilson(sum(h["changed"] for h in since if h["at"] < DROP[0]), sum(h["at"] < DROP[0] for h in since)),
        "by_hold": {b: wilson(sum(h["changed"] for h in since if lo <= h["held"] < hi), sum(lo <= h["held"] < hi for h in since))
                    for b, lo, hi in buckets},
        "by_reason": reasons}
    stops = [r for r in ds if r["stopped_live"]]
    res["stopped_typing_live"] = {"n": len(stops), "then_failed": sum(r["outcome"] == "left" for r in stops),
                                  "then_recovered": sum(r["outcome"] == "live→final" for r in stops),
                                  "failed_without_a_stop": sum(r["outcome"] == "left" and not r["stopped_live"] for r in ds)}
    res["slowest"] = [{k: (round(r[k], 0) if isinstance(r[k], float) else r[k]) for k in
                       ("at", "held", "done", "drain", "tail", "finalize", "finalize_excess", "rest", "typing", "press_to_capture", "idle_s", "chars")}
                      for r in sorted(live, key=lambda r: -r["done"])[:12]]

    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, "budget.json"), "w") as f:
        json.dump(res, f, indent=1, ensure_ascii=False)
    with open(os.path.join(OUT, "dictations.json"), "w") as f:
        json.dump([{k: round(v, 1) if isinstance(v, float) else v for k, v in r.items()} for r in ds], f, indent=1, ensure_ascii=False)
    print(json.dumps(res, indent=1, ensure_ascii=False))


if __name__ == "__main__":
    main()
