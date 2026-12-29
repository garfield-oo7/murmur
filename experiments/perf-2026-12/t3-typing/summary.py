"""Merges the comparison's parts and prints one line per strategy."""
import glob
import json
import os
import sys

WORK = os.environ.get("MURMUR_WORK", os.path.expanduser("~/scratch/murmur-perf-2026-12-24/t3-typing"))
tag = sys.argv[1] if len(sys.argv) > 1 else "compare"
rows = [r for f in sorted(glob.glob(os.path.join(WORK, "parts", tag + "-*.json"))) for r in json.load(open(f))]


def mid(values, p=0.5):
    v = sorted(x for x in values if isinstance(x, (int, float)))
    return round(v[int(p * (len(v) - 1))]) if v else None


out = []
for name in sorted({r["name"] for r in rows}):
    g = [r for r in rows if r["name"] == name and r["setup"]]
    undo = [r["undos"] for r in g if r["undos"] is not None]
    out.append({"strategy": name, "edits": len(g), "setupFailed": sum(r["name"] == name and not r["setup"] for r in rows),
                "wrongText": sum(not r["ok"] for r in g), "wrongCaret": sum(r["ok"] and not r["caretOk"] for r in g),
                "gaveUp": sum(bool(r["stopped"]) for r in g), "keys50": mid(r["keys"] for r in g), "keys90": mid((r["keys"] for r in g), .9),
                "keysMax": max(r["keys"] for r in g), "sleep50ms": mid(r["sleepMs"] for r in g), "sleep90ms": mid((r["sleepMs"] for r in g), .9),
                "rechecks50": mid(r["rechecks"] for r in g), "pastes": sum(r["pastes"] for r in g), "undoSteps50": mid(undo),
                "undoNever": undo.count("never"), "undoChecked": len(undo), "menuOpen": sum(bool(r["menu"]) for r in g)})
json.dump(out, open(os.path.join(WORK, tag + ".json"), "w"), indent=1)
json.dump(rows, open(os.path.join(WORK, tag + "-rows.json"), "w"), ensure_ascii=False)
for r in out:
    print(r["strategy"])
    print("   ", "  ".join(f"{k} {v}" for k, v in r.items() if k != "strategy"))
