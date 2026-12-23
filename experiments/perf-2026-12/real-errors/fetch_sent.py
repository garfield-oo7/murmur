"""Matches dictations newer than the last weekly tune to the messages sent from this Mac.

Same query and matcher as the weekly tune, on the same local T3 database (opened read only), and
without its SSH hosts. Writes sent-extra.jsonl next to the other private results. Run once.
"""
import json
import os

import data
from data import tune

pending = [r for r in data.rows() if r["date"] > data.LABELLED_TO]
cfg = {"t3_databases": tune.read_json(os.path.join(data.TUNING, "config.json"), {})["t3_databases"], "ssh_hosts": []}
messages, _ = tune.load_messages(cfg, tune.parse_time(pending[0]["date"]))
found = 0
with open(data.EXTRA, "w", encoding="utf-8") as f:
    for r in pending:
        m = tune.match(r, messages)
        if m:
            found += 1
            f.write(json.dumps({"date": r["date"], "sent": m[0], "sent_score": m[1], "sent_env": m[2]}, ensure_ascii=False) + "\n")
print(f"{len(pending)} dictations, {len(messages)} messages, {found} matched")
