#!/usr/bin/env python3
"""Benchmark cached mlx-community/parakeet-tdt-0.6b-v3 on the 106 Murmur eval clips."""
import argparse
import json
import os
import resource
import sys
import time
import wave
import numpy as np
import mlx.core as mx
import parakeet_mlx
import parakeet_mlx.audio as paudio
import parakeet_mlx.boost as pboost

import scorer


def fast_load_wav(filename, sampling_rate, dtype=mx.bfloat16):
    with wave.open(str(filename), "rb") as wf:
        assert wf.getframerate() == sampling_rate and wf.getnchannels() == 1 and wf.getsampwidth() == 2
        raw = wf.readframes(wf.getnframes())
    arr = np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0
    return mx.array(arr).astype(dtype)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--model", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--beam", type=int, default=0, help="0=Greedy, >0=Beam size")
    p.add_argument("--boost-weight", type=float, default=0.0, help="Vocab booster weight (requires --beam > 0)")
    p.add_argument("--boost-file", default=os.path.join(scorer.WORK, "hints_all.txt"))
    args = p.parse_args()

    # Replace ffmpeg load with zero-overhead WAV reader
    paudio.load_audio = fast_load_wav

    recs = scorer.load_recs()
    t_load0 = time.monotonic()
    model = parakeet_mlx.from_pretrained(args.model)
    t_load = time.monotonic() - t_load0
    print(f"Model load: {t_load*1000:.0f} ms (sample_rate={model.preprocessor_config.sample_rate})", file=sys.stderr)

    if args.beam > 0:
        booster = pboost.EMPTY
        if args.boost_weight > 0:
            terms = [l.strip() for l in open(args.boost_file, encoding="utf-8") if l.strip()]
            # Boost both exact case and lowercase variants gently (excluding plain short single English words)
            weights = {}
            for t in terms:
                if len(t) >= 3:
                    weights[t] = args.boost_weight
            print(f"Boosting {len(weights)} terms with weight={args.boost_weight}", file=sys.stderr)
            raw_m = pboost.words(weights)
            booster = pboost.lift(raw_m, model.vocabulary)
        cfg = parakeet_mlx.DecodingConfig(decoding=parakeet_mlx.Beam(beam_size=args.beam, booster=booster))
    else:
        cfg = parakeet_mlx.DecodingConfig(decoding=parakeet_mlx.Greedy())

    # Warmup
    t_w0 = time.monotonic()
    _ = model.transcribe(recs[0][2], decoding_config=cfg)
    print(f"Warmup clip 0: {(time.monotonic()-t_w0)*1000:.0f} ms", file=sys.stderr)

    mx.reset_peak_memory()
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    latencies = []
    t_all0 = time.monotonic()
    with open(args.out, "w", encoding="utf-8") as fout:
        for rid, part, wav, ref in recs:
            t0 = time.monotonic()
            res = model.transcribe(wav, decoding_config=cfg)
            dt_ms = int((time.monotonic() - t0) * 1000)
            latencies.append(dt_ms)
            heard = (res.text or "").strip()
            fout.write(json.dumps({
                "file": wav,
                "heard": heard,
                "engine": f"parakeet_v3_b{args.beam}_w{args.boost_weight}",
                "elapsedMs": dt_ms,
            }, ensure_ascii=False) + "\n")
    total_s = time.monotonic() - t_all0
    peak_metal_mb = mx.get_peak_memory() / (1024 * 1024)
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
