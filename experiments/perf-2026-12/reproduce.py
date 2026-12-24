#!/usr/bin/env python3
"""One command for the baseline and every number the report recommends from.

  reproduce.py             reuse saved recognitions (a few minutes)
  reproduce.py --fresh     recognize every recording again first (about half an hour)
  reproduce.py --live      also run whole dictation sessions through both builds, at speaking speed
  reproduce.py --timing    also take new timings; needs a quiet Mac

Needs a private copy of the tuning folder and the two builds; setup.sh makes them. Prints each
section, and saves everything to reproduce.txt in the work folder."""
import subprocess
import sys

from common import HERE, RAW, WORK, os

STEPS = [
    ("Baseline and finalists on every group, five audio shifts", ["heldout.py", "--again"]),
    ("The vote as built, short, 10-20 s and long, tune and held-out", ["as_built.py"]),
    ("The vote inside the app against the harness (saved whole sessions)", ["app_vs_harness.py"]),
    ("Every option on one scale", ["options.py"]),
    ("How little voting is enough", ["simple_vote.py"]),
    ("How much hearing nothing may count", ["silence_weight.py"]),
    ("guard.txt", ["guard_check.py"]),
    ("Error types and likely misreadings", ["misreadings.py"]),
    ("The live preview as third voter", ["preview_vote.py"]),
    ("The preview at release: finished, as it stands, left out", ["preview_guess.py"]),
    ("Word model from Murmur's own history", ["history_model.py"]),
    ("Rejected: spelling out ordinals", ["ordinals.py"]),
    ("Best any picker could do", ["ceiling.py"]),
    ("Audio cut around the end of speech", ["tail_clips.py"]),
    ("Instant silence at release", ["tail_pad.py"]),
    ("Instant silence on clean endings", ["pad_harm.py"]),
    ("Rejected: one pass's alternatives", ["alternatives.py"]),
    ("Rejected: Apple's language model as picker", ["pick.py", "--shifts", "2"]),
    ("Delay budget from the logs", ["delay-logs/budget.py"]),
    ("Final edit sizes", ["delay-logs/edit_size.py"]),
    ("What is retyped at release", ["edit_plan.py"]),
    ("Edits in T3 Code's message box, the shipped editor (saved run)", ["t3-typing/swift/replay.py"]),
    ("The same with the page frozen, and with the user interfering (saved run)", ["t3-typing/swift/attacks.py"]),
    ("Marks of the double-space full stop in failed messages", ["t3-typing/damage.py"]),
    ("Errors in real dictations", ["real-errors/budget.py"]),
    ("Errors in real dictations, by close reading", ["real-errors/read_score.py"]),
    ("Recognizers prepared ahead (saved run)", ["warm-start/summarize.py", os.path.join(WORK, "warm-start")]),
    ("Opening the real microphone, and what opening it ahead would save", ["warm-start/real_opens.py"]),
    ("Memory (saved run)", ["memory_cost.py", "--report"]),
    ("Timings", ["timing.py", "--report"]),
]

if __name__ == "__main__":
    if "--fresh" in sys.argv:
        # Kept, not deleted: the old answers can be compared.
        os.rename(RAW, RAW + "-before-" + str(int(os.path.getmtime(RAW))))
    if "--timing" in sys.argv:
        STEPS.insert(-1, ("New timings", ["timing.py"]))
    if "--live" in sys.argv:
        for engine in ("today", "new", "voted"):
            for length in ("--short", "--long"):
                STEPS.insert(1, (f"Whole sessions, {engine}, {length[2:]}", ["app_eval.py", "live", "--engine", engine, "--heldout", length]))
    failed = []
    with open(os.path.join(WORK, "reproduce.txt"), "w") as saved:
        for title, args in STEPS:
            p = subprocess.run([sys.executable, *args], cwd=HERE, capture_output=True, text=True)
            text = f"\n== {title}  ({' '.join(args)})\n{p.stdout}" + (p.stderr[-800:] if p.returncode else "")
            if p.returncode: failed.append(title)
            print(text, end="", flush=True)
            saved.write(text)
            saved.flush()
    print("\nfailed: " + ", ".join(failed) if failed else "\nevery section ran")
    sys.exit(bool(failed))
