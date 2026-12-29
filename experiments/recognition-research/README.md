# Murmur Recognition Accuracy Research Prototypes (Dec 2026)

Standalone experiment harness and prototypes used to evaluate recognition accuracy improvements for Murmur on macOS 27 (Apple Silicon M5 Pro). Production sources under `Sources/` are untouched.

## Contents
- `SpeechProbe/` — SwiftPM CLI testing `SpeechTranscriber`, `DictationTranscriber`, `AssetInventory`, `AnalysisContext`, `SFCustomLanguageModelData` + `SFSpeechLanguageModel`, `SFSpeechRecognizer`, and on-device `FoundationModels` (`SystemLanguageModel.default`).
- `scorer.py`, `run_eval.py`, `table.py` — Eval harness reusing `scripts/tune.py`'s `word_errors()` without writing to `~/Library/Application Support/Murmur`.
- `build_lm_data.py` — Builds leakage-free `SFCustomLanguageModelData` phrase-count TSVs from bundled + user `Vocabulary.txt` and real sent messages (filtering out any sentence overlapping eval prompts).
- `make_audio_variants.py` — Generates audio front-end variants (80 Hz high-pass, silence padding/trimming, peak/RMS normalization, -15/-22 dB attenuation, 150 ms end-clipping, 8/48 kHz resampling).
- `nbest_rescore.py` — Deterministic vocabulary-hit N-best rescorer over `SpeechTranscriber`'s `.alternativeTranscriptions`.
- `bench_mlx_whisper.py` — Offline benchmark harness for MLX Whisper (`small`, `large-v3-turbo`, `large-v3`) with vocabulary `initial_prompt` and anti-loop temperature fallback.
- `bench_parakeet.py` — Offline benchmark harness for MLX `parakeet-tdt-0.6b-v3` (greedy, beam search, and Mealy vocabulary boosting).

## Reproduce the recording score

Run these commands at the repository root. The recordings and results contain private text. Keep them outside Git.

```sh
export MURMUR_RESEARCH_DIR="$HOME/scratch/murmur-recognition"
mkdir -p -m 700 "$MURMUR_RESEARCH_DIR"
swift build -c release
export MURMUR_BIN="$(swift build -c release --show-bin-path)/Murmur"
python3 experiments/recognition-research/run_eval.py --raw \
    --out "$MURMUR_RESEARCH_DIR/speech.jsonl" -- "$MURMUR_BIN" --transcribe --engine transcription --json
```

The scorer reads the weekly tuner's paired WAV and text files. To use a private copy, set `MURMUR_TUNING_DIR` to its `Tuning` folder. Pass `--user-vocabulary` to the executable when testing a different vocabulary.

`build_lm_data.py` writes the two hints lists and the local phrase counts under `MURMUR_RESEARCH_DIR`. If present, it reads additional messages prefixed with `R ` from `expanded.txt` there. The Swift probe uses the same output folder for its custom language model.
