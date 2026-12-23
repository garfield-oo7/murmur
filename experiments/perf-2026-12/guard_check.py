#!/usr/bin/env python3
"""The user's guard sentences through this branch: each must come out as guard.txt says. Prints counts,
and the line numbers of any that fail."""
from common import *


def check(binary):
    class paths: guard = os.path.join(TUNING, "guard.txt")
    pairs = tune.guard_cases(paths)
    p = subprocess.run([binary, "--canonicalize", "--user-vocabulary", USER_VOCABULARY], input="".join(a + "\n" for a, _ in pairs), capture_output=True, text=True)
    out = p.stdout.split("\n")[:-1]
    return len(pairs), [n + 1 for n, ((_, want), got) in enumerate(zip(pairs, out)) if want != got]


if __name__ == "__main__":
    for name, binary in (("today", MURMUR), ("this branch", PROTOTYPE)):
        n, bad = check(binary)
        print(f"guard.txt, {name}: {n - len(bad)}/{n} unchanged", bad or "")
