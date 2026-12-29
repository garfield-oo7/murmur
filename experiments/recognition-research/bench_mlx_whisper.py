#!/usr/bin/env python3
"""Benchmark cached MLX Whisper models on the 106 Murmur eval recordings."""
import argparse
import json
import os
import resource
import sys
import time
import wave
import numpy as np
import mlx.core as mx
import mlx_whisper

import scorer


def load_wav_f32(path):
    with wave.open(path, "rb") as wf:
        assert wf.getframerate() == 16000 and wf.getnchannels() == 1 and wf.getsampwidth() == 2
        raw = wf.readframes(wf.getnframes())
    return np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--model", required=True, help="HF repo id or local snapshot path")
    p.add_argument("--out", required=True)
    p.add_argument("--use-prompt", action="store_true")
    p.add_argument("--language", default="en")
    p.add_argument("--condition-on-prev", action="store_true")
    p.add_argument("--temp-fallback", action="store_true", help="Use (0.0, 0.2, 0.4, 0.6) to catch repetition loops")
    p.add_argument("--max-prompt-terms", type=int, default=90)
    args = p.parse_args()

    recs = scorer.load_recs()
    prompt = None
    if args.use_prompt:
        hints = [l.strip() for l in open(os.path.join(scorer.WORK, "hints100.txt")) if l.strip()]
        prompt = "Dictation with developer and AI terms: " + ", ".join(hints[:args.max_prompt_terms]) + "."
        print(f"Using initial_prompt ({len(prompt)} chars, {len(prompt.split())} words)", file=sys.stderr)
    temp = (0.0, 0.2, 0.4, 0.6) if args.temp_fallback else 0.0
    lang = None if args.language == "auto" else args.language

    # Preload WAVs as float32 arrays (no ffmpeg subprocess overhead, matching live mic buffer!)
    audios = [(rid, part, wav, ref, load_wav_f32(wav)) for rid, part, wav, ref in recs]

    # Warmup on first clip (measure cold load separately)
    t_load0 = time.monotonic()
    _ = mlx_whisper.transcribe(
        audios[0][4],
        path_or_hf_repo=args.model,
        language=lang,
        initial_prompt=prompt,
        condition_on_previous_text=args.condition_on_prev,
        temperature=temp,
        compression_ratio_threshold=2.2,
    )
    t_load = time.monotonic() - t_load0
    print(f"Warmup/load clip 0: {t_load*1000:.0f} ms", file=sys.stderr)

    mx.reset_peak_memory()
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    latencies = []
    t_all0 = time.monotonic()
    with open(args.out, "w", encoding="utf-8") as fout:
        for rid, part, wav, ref, audio in audios:
            t0 = time.monotonic()
            res = mlx_whisper.transcribe(
                audio,
                path_or_hf_repo=args.model,
                language=lang,
                initial_prompt=prompt,
                condition_on_previous_text=args.condition_on_prev,
                temperature=temp,
                compression_ratio_threshold=2.2,
            )
            dt_ms = int((time.monotonic() - t0) * 1000)
            latencies.append(dt_ms)
            heard = (res.get("text") or "").strip()
            fout.write(json.dumps({
                "file": wav,
                "heard": heard,
                "engine": os.path.basename(args.model),
                "elapsedMs": dt_ms,
            }, ensure_ascii=False) + "\n")
    total_s = time.monotonic() - t_all0
    peak_metal_mb = mx.get_peak_memory() / (1024 * 1024)
    # macOS ru_maxrss is in bytes
    rss_mb = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / (1024 * 1024)
    s_lat = sorted(latencies)
    print(
        f"DONE {args.out}: total={total_s:.2f}s "
        f"med={s_lat[len(s_lat)//2]}ms p90={s_lat[9*len(s_lat)//10]}ms max={s_lat[-1]}ms "
        f"peakMetal={peak_metal_mb:.0f}MB peakRSS={rss_mb:.0f}MB",
        file=sys.stderr,
    )


if __name__ == "__main__":
    main()
