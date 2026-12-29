#!/usr/bin/env python3
"""Generate audio variants of the evaluation recordings in the research folder."""
import math
import os
import struct
import subprocess
import wave

import scorer

OUT_ROOT = os.path.join(scorer.WORK, "audio")


def read_pcm16(path):
    with wave.open(path, "rb") as wf:
        sr = wf.getframerate()
        nf = wf.getnframes()
        raw = wf.readframes(nf)
    return sr, list(struct.unpack(f"<{nf}h", raw))


def write_pcm16(path, sr, samples):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    clamped = [max(-32768, min(32767, int(round(s)))) for s in samples]
    with wave.open(path, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sr)
        wf.writeframes(struct.pack(f"<{len(clamped)}h", *clamped))


def make_variants():
    os.makedirs(scorer.WORK, mode=0o700, exist_ok=True)
    recs = scorer.load_recs()
    print(f"Generating audio variants for {len(recs)} clips...")

    for rid, _, wav, _ in recs:
        sr, s = read_pcm16(wav)
        n = len(s)

        # 1. Pad 500ms zero silence at BOTH start and end
        pad500 = [0] * (sr // 2)
        write_pcm16(os.path.join(OUT_ROOT, "pad500", rid + ".wav"), sr, pad500 + s + pad500)

        # 2. Pad 300ms at END only (simulates post-release silence tail)
        pad300 = [0] * int(sr * 0.3)
        write_pcm16(os.path.join(OUT_ROOT, "pad300_end", rid + ".wav"), sr, s + pad300)

        # 3. Trim leading/trailing silence (keep 100ms margin around speech > noise_floor+10dB)
        step = sr // 50  # 20ms
        dbs = []
        for i in range(0, max(1, n - step + 1), step):
            seg = s[i:i + step]
            rms = math.sqrt(sum(x * x for x in seg) / max(len(seg), 1))
            dbs.append(20 * math.log10(max(rms, 1.0) / 32768.0))
        nf_db = sorted(dbs)[max(0, int(len(dbs) * 0.10))]
        pk_db = max(dbs)
        thresh = max(nf_db + 10.0, pk_db - 25.0)
        sp = [i for i, d in enumerate(dbs) if d > thresh]
        if sp:
            lo = max(0, sp[0] * step - int(sr * 0.10))
            hi = min(n, (sp[-1] + 1) * step + int(sr * 0.10))
            trimmed = s[lo:hi]
        else:
            trimmed = s
        write_pcm16(os.path.join(OUT_ROOT, "trim100", rid + ".wav"), sr, trimmed)

        # 4. Peak normalize to -1 dBFS (~0.891 * 32767)
        peak = max(abs(x) for x in s) or 1
        gain_peak = (0.891 * 32767.0) / peak
        write_pcm16(os.path.join(OUT_ROOT, "norm_peak", rid + ".wav"), sr, [x * gain_peak for x in s])

        # 5. RMS normalize to -16 dBFS (soft-clip safety at 0.98)
        rms = math.sqrt(sum(x * x for x in s) / max(n, 1)) or 1.0
        target_rms = (10 ** (-16.0 / 20.0)) * 32768.0
        gain_rms = min(target_rms / rms, (0.98 * 32767.0) / peak)
        write_pcm16(os.path.join(OUT_ROOT, "norm_rms16", rid + ".wav"), sr, [x * gain_rms for x in s])

        # 6. Attenuate by -15 dB (simulates live MacBook mic peak ~ -21.9 dBFS vs eval -6.9 dBFS!)
        atten15 = 10 ** (-15.0 / 20.0)
        write_pcm16(os.path.join(OUT_ROOT, "quiet_m15db", rid + ".wav"), sr, [x * atten15 for x in s])

        # 7. Attenuate by -22 dB (simulates p10/quiet live mic peak ~ -29 dBFS)
        atten22 = 10 ** (-22.0 / 20.0)
        write_pcm16(os.path.join(OUT_ROOT, "quiet_m22db", rid + ".wav"), sr, [x * atten22 for x in s])

        # 8. Clip 150ms off the end (simulates releasing hotkey early)
        # Specifically cut 150ms after speech end minus 150ms -> cut from actual speech end!
        if sp:
            sp_end = (sp[-1] + 1) * step
            cut_hi = max(sr // 2, sp_end - int(sr * 0.15))
            write_pcm16(os.path.join(OUT_ROOT, "clip_end150", rid + ".wav"), sr, s[:cut_hi])
        else:
            write_pcm16(os.path.join(OUT_ROOT, "clip_end150", rid + ".wav"), sr, s)

    # 9. ffmpeg variants: highpass 80Hz, 48kHz upsampled, 8kHz downsampled
    for name, extra in [
        ("hp80", ["-af", "highpass=f=80", "-ar", "16000"]),
        ("sr48k", ["-ar", "48000"]),
        ("sr8k", ["-ar", "8000"]),
    ]:
        out_dir = os.path.join(OUT_ROOT, name)
        os.makedirs(out_dir, exist_ok=True)
        for rid, _, wav, _ in recs:
            dst = os.path.join(out_dir, rid + ".wav")
            subprocess.run(
                ["ffmpeg", "-loglevel", "error", "-y", "-i", wav, "-ac", "1", "-c:a", "pcm_s16le"] + extra + [dst],
                check=True,
            )

    print("All audio variants generated in", OUT_ROOT)


if __name__ == "__main__":
    make_variants()
