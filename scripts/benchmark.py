#!/usr/bin/env python3
"""Compare English recognition and key-up latency on labeled local audio. No transcript files are written."""
import argparse
import json
import math
from pathlib import Path
import statistics
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import tune


def clips(root):
    """Use the corrected reference for every prompt, including the optional long set."""
    result = {}
    for name in ("eval", "eval-long"):
        folder = root / name
        if not folder.is_dir():
            continue
        for line in (folder / "prompts.tsv").read_text(encoding="utf-8").splitlines():
            if not line.strip() or line.startswith("#"):
                continue
            clip, group, *_ = line.split("\t")
            if not clip or Path(clip).name != clip or group not in ("tune", "heldout"):
                raise ValueError(f"Invalid prompt in {name}/prompts.tsv")
            wav = folder / "recordings" / (clip + ".wav")
            ref = wav.with_suffix(".txt")
            if not wav.is_file() or not ref.is_file():
                raise ValueError(f"Missing audio or reference for {name}/{clip}")
            reference = ref.read_text(encoding="utf-8").strip()
            if not tune.score_words(reference) or wav in result:
                raise ValueError(f"Empty reference or duplicate prompt in {name}/{clip}")
            result[wav] = (group, reference)
    if not result:
        raise ValueError("No labeled audio found. Check MURMUR_TUNING_DIR.")
    return result


def replay(binary, recordings, engine, vocabulary, live):
    command = [binary, "--transcribe", "--engine", engine, "--json", "--realtime",
               "--user-vocabulary", vocabulary]
    if not live:
        command.append("--on-release")
    process = subprocess.run(command + sorted(recordings), capture_output=True, text=True)
    if process.returncode:
        raise RuntimeError(f"{engine} replay failed ({process.returncode}). Check the selected model and --murmur.")
    return [json.loads(line) for line in process.stdout.splitlines() if line.strip()]


def summarize(recordings, rows):
    """Word edit counts are pooled by reference word. Percentiles count each clip once."""
    if not rows or len(rows) != len(recordings) or len({row["engine"] for row in rows}) != 1:
        raise ValueError("Expected one result per clip from a single engine")
    scores = {}
    for row in rows:
        path = Path(row["file"])
        if path not in recordings or path in scores:
            raise ValueError("Unexpected or duplicate recording")
        delay = row.get("releaseMs")
        if type(delay) is not int or delay < 0:
            raise ValueError("Expected real-time results with releaseMs")
        local = row.get("localModelUsed")
        if row["engine"] in ("cohere", "parakeet") and type(local) is not bool:
            raise ValueError("Expected the local model fallback indicator")
        group, reference = recordings[path]
        errors, words = tune.word_errors(row["text"], reference)
        scores[path] = (group, errors, words, delay, local is False)
    result = {}
    for split in ("all", "tune", "heldout"):
        subset = [s for s in scores.values() if split == "all" or s[0] == split]
        if not subset:
            continue
        errors = sum(r[1] for r in subset)
        words = sum(r[2] for r in subset)
        times = sorted(r[3] for r in subset)
        result[split] = dict(clips=len(subset), words=words, errors=errors, accuracy=1 - errors / words,
                             exact=sum(r[1] == 0 for r in subset), medianMs=statistics.median(times),
                             p95Ms=times[math.ceil(0.95 * len(times)) - 1], fallbacks=sum(r[4] for r in subset))
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", action="append", choices=["transcription", "cohere", "parakeet"],
                        help="Repeat for a serial comparison. Defaults to Apple Speech.")
    parser.add_argument("--live-typing", action="store_true", help="Run the optional live preview recognizer too.")
    parser.add_argument("--murmur", default=Path.home() / "Applications/Murmur.app/Contents/MacOS/Murmur", type=Path)
    parser.add_argument("--vocabulary", type=Path, help="A fixed Vocabulary.txt file to replay with every engine.")
    args = parser.parse_args()
    paths = tune.tuning_paths()
    recordings = clips(Path(paths.tuning))
    if args.vocabulary and not args.vocabulary.is_file():
        parser.error("The requested vocabulary file does not exist.")
    for engine in dict.fromkeys(args.engine or ["transcription"]):
        rows = replay(args.murmur, recordings, engine, args.vocabulary or paths.user_vocabulary, args.live_typing)
        if any(row["engine"] != ("speech" if engine == "transcription" else engine) for row in rows):
            raise ValueError(f"The executable did not return results for {engine}")
        print(json.dumps(dict(engine=engine, liveTyping=args.live_typing, scores=summarize(recordings, rows))), flush=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError) as error:
        sys.exit(str(error))
