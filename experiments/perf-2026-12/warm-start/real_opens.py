#!/usr/bin/env python3
"""Where the time goes when Murmur opens the real microphone, from macOS's own log of past dictations.

Opens nothing: it reads what coreaudiod, AVAudioEngine and Control Centre logged while the user dictated.
  real_opens.py --export   refresh the export (private, goes to the scratch folder)
  real_opens.py            print the table and write real_opens.json
"""
import datetime as dt
import json
import os
import random
import re
import statistics
import subprocess
import sys

OUT = os.path.join(os.environ.get("MURMUR_PERF_DIR", os.path.expanduser("~/scratch/murmur-perf-2026-12-24")), "warm-start")
LOG = os.path.join(OUT, "opens.ndjson")
PREDICATE = ('(process == "Murmur" AND ((subsystem == "com.apple.avfaudio" AND category == "avae") OR (subsystem == "com.apple.coreaudio" '
             'AND category == "AUHAL" AND eventMessage CONTAINS "SelectDevice") OR subsystem == "io.github.garfield-oo7.Murmur" OR '
             'eventMessage CONTAINS "setPlayState" OR eventMessage CONTAINS "supportedLanguagesForTaskHint")) OR (process == "coreaudiod" AND (eventMessage CONTAINS "PublishRecordingClientInfo" OR '
             'eventMessage CONTAINS "Digital Mic" OR eventMessage CONTAINS "BuiltInMicrophoneDevice")) OR '
             '(process == "ControlCenter" AND category == "sensor-indicators")')
# Test copies with injected failures ran here.
SKIP = ("2026-12-24 01:50", "2026-12-24 02:06")


def export():
    with open(LOG, "w") as f:
        subprocess.run(["/usr/bin/log", "show", "--start", "2026-12-23 15:50:00", "--end", "2026-12-24 02:59:00", "--style", "ndjson",
                        "--predicate", PREDICATE], stdout=f, check=True)


def events():
    out = []
    for line in open(LOG):
        try:
            r = json.loads(line)
            t = dt.datetime.strptime(r["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z").timestamp() * 1000
        except (ValueError, KeyError):
            continue
        out.append((t, r["timestamp"], r["processImagePath"].rsplit("/", 1)[-1], r.get("processID"), r["eventMessage"].strip()))
    return sorted(out)


def number(name, text):
    m = re.search(re.escape(name) + r" ([\d.]+)", text)
    return float(m.group(1)) if m else None


def project(rows, result):
    """What the same dictations would have shown with everything ready before the press.

    Kept: the main-thread work before the first model check, and engine.start as logged.
    Assumed, not measured on a mic: HOP ms to reach the audio thread, one 512-frame cycle (10.7 ms)
    before the first buffer, LATE ms for a buffer to arrive after its last sample."""
    HOP, CYCLE, LATE = 3, 10.7, 3
    full = [r for r in rows if r["press>first audio (Murmur's own number)"] and r["release>engine.stop (drain)"] is not None
            and r["engine.stop takes (approx)"] is not None and r["press>first model check"]]
    now = [r["press>first audio (Murmur's own number)"] for r in full]
    new = [r["press>first model check"] + HOP + r["engine.start>start returned (approx)"] + CYCLE + LATE for r in full]
    lost_now = [a - r["audio per buffer"] for a, r in zip(now, full)]
    lost_new = [n - CYCLE - LATE for n in new]
    release_now = [r["release>text"] for r in full]
    release_new = [r["release>text"] - max(0, r["release>engine.stop (drain)"] - CYCLE / 2 - LATE) - r["engine.stop takes (approx)"] for r in full]
    print(f"\nPROJECTION over {len(full)} of these dictations (arithmetic on the stages above, not a measurement)")
    out = result["projection ms"] = {}
    for name, a, b in (("press>first audio", now, new), ("start of speech lost after press", lost_now, lost_new), ("release>text", release_now, release_new)):
        pick = lambda v, p: sorted(v)[min(len(v) - 1, int(p * len(v)))]
        saved = [x - y for x, y in zip(a, b)]
        out[name] = {k: [round(f(a)), round(f(b))] for k, f in (("median", statistics.median), ("p90", lambda v: pick(v, .9)), ("max", max))}
        out[name]["median saving"] = round(statistics.median(saved))
        print(f"  {name:34} median {statistics.median(a):4.0f} -> {statistics.median(b):4.0f}   p90 {pick(a, .9):4.0f} -> {pick(b, .9):4.0f}   max {max(a):4.0f} -> {max(b):4.0f}   median saving {statistics.median(saved):3.0f}")
    # Does the user wait for the start sound? Slope of first text against first audio: 1 = waits, 0 = doesn't.
    pairs = [(r["press>first audio (Murmur's own number)"], r["press>first text"]) for r in rows if r["press>first text"] and r["press>first audio (Murmur's own number)"]]
    slopes = sorted((y2 - y1) / (x2 - x1) for i, (x1, y1) in enumerate(pairs) for x2, y2 in pairs[i + 1:] if abs(x2 - x1) >= 20)
    rng, boot = random.Random(1), []
    for _ in range(400):
        pick = rng.choices(pairs, k=len(pairs))
        s = [(y2 - y1) / (x2 - x1) for i, (x1, y1) in enumerate(pick) for x2, y2 in pick[i + 1:] if abs(x2 - x1) >= 20]
        boot.append(statistics.median(s))
    boot.sort()
    out["first text per ms of first audio"] = {"n": len(pairs), "slope": round(statistics.median(slopes), 2), "low": round(boot[10], 2), "high": round(boot[-11], 2)}
    print(f"  first text moves {statistics.median(slopes):.2f} ms per ms of first audio (Theil-Sen, n={len(pairs)}, 95% bootstrap {boot[10]:.2f} to {boot[-11]:.2f})")


def main():
    ev = events()
    rows, skipped = [], 0
    for i, (t, stamp, process, pid, message) in enumerate(ev):
        if process != "Murmur" or not message.startswith("dictation: held"):
            continue
        if SKIP[0] <= stamp[:16] < SKIP[1]:
            skipped += 1
            continue
        held, text = number("held", message), number("release→text", message)
        release, press = t - text, t - text - held
        near = [e for e in ev[max(0, i - 1500):i + 40] if press - 60 <= e[0] <= t + 200]

        def first(match, after, who="Murmur"):
            return next((e[0] for e in near if e[0] >= after and e[2] == who and (who != "Murmur" or e[3] == pid) and match(e[4])), None)
        mic = first(lambda m: m.startswith("mic: "), press - 60)
        if mic is None:
            continue
        asked = first(lambda m: "supportedLanguagesForTaskHint" in m, press - 60)
        node = first(lambda m: "SelectDevice: ->" in m, mic)
        start = first(lambda m: re.search(r"Engine@\S+: start, was running 0", m), mic)
        if start is None:
            continue
        hardware = first(lambda m: "'Digital Mic' is running" in m, start, "coreaudiod")
        started = first(lambda m: "--> setPlayState Started  Input" in m, start)
        indicator = first(lambda m: m.startswith("Active activity") and '"mic:io.github.garfield-oo7.Murmur' in m, press - 60, "ControlCenter")
        early = [e for e in near if mic <= e[0] < start and e[2] == "ControlCenter" and "Active activity" in e[4] and "Murmur" in e[4]]
        stop = first(lambda m: re.search(r"Engine@\S+: stop, was running 1", m), max(start, release - 5))
        stopped = first(lambda m: "<-- setPlayState" in m, stop) if stop else None
        audio, buffers = float(re.search(r", audio ([\d.]+)s in", message).group(1)), int(re.search(r"s in (\d+) buffers", message).group(1))
        first_audio = number("press→first audio", message)
        rows.append({
            "press>first model check": asked and asked < mic and asked - press or None,
            "press>mic chosen": mic - press, "mic chosen>inputNode": node and node - mic,
            "inputNode>engine.start (graph, tap, prepare)": node and start - node,
            "engine.start>hardware running": hardware and hardware - start,
            "engine.start>start returned (approx)": started and started - start,
            "start returned>first tap buffer": started and first_audio and press + first_audio - started,
            "press>first audio (Murmur's own number)": first_audio,
            "engine.start>indicator on": indicator and indicator - start,
            "inputNode>indicator on": indicator and node and indicator - node,
            "indicator before engine.start": len(early),
            "release>engine.stop (drain)": stop and stop - release,
            "engine.stop takes (approx)": stop and stopped and stopped - stop,
            "press>first text": number("press→first text", message),
            "release>text": text,
            "audio per buffer": 1000 * audio / buffers if buffers else None,
        })
    slow = sorted((r for r in rows if r["press>first audio (Murmur's own number)"]), key=lambda r: -r["press>first audio (Murmur's own number)"])[:8]
    print("slowest eight, press>first audio = press>mic + inputNode+graph + engine.start + first buffer")
    for r in slow:
        print("  ", *(f"{(r[k] or 0):7.0f}" for k in ("press>first audio (Murmur's own number)", "press>mic chosen", "mic chosen>inputNode",
                                                    "inputNode>engine.start (graph, tap, prepare)", "engine.start>start returned (approx)", "start returned>first tap buffer")))
    result = {"dictations": len(rows), "skipped in the injected-failure window": skipped, "stages ms": {}}
    print(f"{len(rows)} real dictations with system logs ({skipped} skipped)")
    for name in rows[0]:
        v = sorted(r[name] for r in rows if r[name] is not None)
        if not v:
            continue
        q = lambda p: v[min(len(v) - 1, int(p * len(v)))]
        result["stages ms"][name] = {"n": len(v), "median": round(statistics.median(v), 1), "p10": round(q(.1), 1), "p90": round(q(.9), 1), "max": round(v[-1], 1)}
        s = result["stages ms"][name]
        print(f"  {name:46} n={s['n']:3} median {s['median']:7} p10 {s['p10']:7} p90 {s['p90']:7} max {s['max']:7}")
    project(rows, result)
    with open(os.path.join(OUT, "real_opens.json"), "w") as f:
        json.dump(result, f, indent=1)


if __name__ == "__main__":
    if "--export" in sys.argv:
        export()
    main()
