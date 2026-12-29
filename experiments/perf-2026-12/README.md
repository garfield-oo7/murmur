# Accuracy and speed study, 24 December 2026

How Murmur's errors and delay break down, what each fix is worth, and the code behind every number.
Nothing here holds dictated text; the scripts read a private copy that `setup.sh` makes.

    ./setup.sh               private copy, today's build, this branch's build
    python3 reproduce.py     the baseline and every recommended number (--fresh, --live, --timing)

- `Probe/` runs Apple's recognizers on files and prints all they report. `Picker/` lets Apple's language
  model choose between words. Neither opens a microphone or downloads anything.
- `vote.py`, `rescore.py`, `lm.py`: the voting that `Sources/MurmurCore/PassVote.swift` ports.
- `heldout.py`: the first finalists, on every group of recordings and five audio shifts. `as_built.py`: the
  engine as finally built, 10-20 s recordings included. `options.py`: everything tested, on one scale.
- `app_vs_harness.py`: whether the app's own vote does what these scripts say.
- `t3-typing/swift/run.sh`: the shipped `PieceEditor.swift` against T3's real message box, also while its page
  is frozen or the user types and clicks. Run `freeze`, `user` and `emoji` before touching that file.
- `app_eval.py`, `timing.py`: whole dictation sessions, for text and for delay.
- `delay-logs/`, `real-errors/`, `t3-typing/`, `warm-start/`: one question each, with its own runner.
- `memory.py --guard` keeps the study under a memory limit. `privacy_check.py` guards the public repo.
