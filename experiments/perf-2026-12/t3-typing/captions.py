"""Live captions of the 5 long and 20 short tune recordings, at speaking speed, into captions.jsonl."""
import concurrent.futures as cf
import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import common  # noqa: E402

OUT = os.path.join(common.WORK, "t3-typing", "captions.jsonl")
long = common.clips("long", "tune")[:5]
short = common.clips("short", "tune")
short = short[:: max(1, len(short) // 20)][:20]


def run(clip):
    p = subprocess.run([common.MURMUR, "--transcribe", "--realtime", "--captions", "--json",
                        "--user-vocabulary", common.USER_VOCABULARY, clip.wav], capture_output=True, text=True, timeout=300)
    row = json.loads(p.stdout.strip().splitlines()[-1])
    return {"id": clip.id, "length": clip.length, "row": row}


with cf.ThreadPoolExecutor(4) as pool, open(OUT + ".part", "w", encoding="utf-8") as f:
    for row in pool.map(run, long + short):
        f.write(json.dumps(row, ensure_ascii=False) + "\n")
os.replace(OUT + ".part", OUT)
print("wrote", OUT)
