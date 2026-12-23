#!/usr/bin/env python3
"""Tables from run.sh's JSON lines: summarize.py FOLDER [recognizers|idle|memory|audio]"""
import collections
import json
import os
import statistics
import sys


def rows(folder, name):
    path = os.path.join(folder, name + ".jsonl")
    return [json.loads(line) for line in open(path)] if os.path.exists(path) else []


def table(groups, columns):
    width = max((len(str(k)) for k in groups), default=10) + 2
    print(" " * width + "   n " + "".join(f"{c[:22]:>24}" for c in columns))
    for key, found in groups.items():
        cells = []
        for c in columns:
            v = [r[c] for r in found if isinstance(r.get(c), (int, float))]
            cells.append(f"{statistics.median(v):.1f} ({min(v):.0f}-{max(v):.0f})" if v else "-")
        print(f"{str(key):{width}}{len(found):4} " + "".join(f"{c:>24}" for c in cells))


def main():
    folder, only = sys.argv[1], sys.argv[2:] or ["recognizers", "idle", "memory", "audio"]
    if "recognizers" in only or "idle" in only:
        groups = collections.OrderedDict()
        for name in ("recognizers", "idle"):
            if name in only:
                for r in rows(folder, name):
                    # Word delay counted from when speech starts, so different recordings can be compared.
                    if isinstance(r.get("firstWordFromAudioStartMs"), (int, float)):
                        r["speech>word"] = r["firstWordFromAudioStartMs"] - r["speechOnsetMs"]
                    idle = f", idle {r['idleS']:.0f} s" if r["idleS"] >= 1 else ""
                    groups.setdefault(f"{r['path']}, {r['chunkMs']:.0f} ms chunks{idle}", []).append(r)
        print("\nRecognizers, ms: median (min-max). pressToReady = status + create + format + prepare")
        table(groups, ["pressToReadyMs", "statusMs", "formatMs", "prepareMs", "speech>word", "finalizeMs"])
        hashes = collections.defaultdict(set)
        for g in groups.values():
            for r in g:
                hashes[r.get("clip")].add(r.get("textHash"))
        print("different texts per recording:", {k: len(v) for k, v in hashes.items()}, " errors:", sum("error" in r for g in groups.values() for r in g))
    if "memory" in only:
        print("\nMemory: MB phys_footprint (neural footprint); CPU ms and wakeups since launch")
        for r in rows(folder, "memory"):
            s = r["services"][0] if r["services"] else {}
            print(f"  {r['state']:44} tool {r['selfMB']:6.1f}   speech service {s.get('MB', 0):6.1f} ({s.get('neuralMB', 0):.0f})"
                  f"   cpu {r.get('selfCpuMs', 0) + s.get('cpuMs', 0):8.0f}   wakeups {r.get('selfWakeups', 0) + s.get('wakeups', 0)}")
        for r in rows(folder, "service-death"):
            print("  service killed while a pair waited: idle results stream", r["resultsStreamWhileIdle"], "| old pair", "failed" if "error" in r["oldPair"] else "worked",
                  "| new pair", "worked" if "textHash" in r["newPair"] else "failed")
    if "audio" in only:
        found = rows(folder, "audio")
        print("\nPROXY, default output, silence. ms: median (min-max)")
        groups = collections.OrderedDict()
        for r in found:
            if r["mode"] == "audio":
                groups.setdefault(r["kind"], []).append(r)
        table(groups, ["buildMs", "prepareMs", "startMs", "pressToFirstCallbackMs", "stopMs"])
        for r in found:
            if r["mode"] == "tap":
                print(f"  tap asked {r['askedFrames']:5} frames: got {r['gotFrames']} every {r['gapMsMedian']} ms; IO cycle {r['ioFrames']} frames = {r['ioMs']} ms")
            if r["mode"] == "devices" and "direction" in r:
                print(f"  {r['direction']}: {r['bufferFrames']} frames per IO at {r['rate']:.0f} Hz, latency {r['latency']}, safety offset {r['safetyOffset']}")


if __name__ == "__main__":
    main()
