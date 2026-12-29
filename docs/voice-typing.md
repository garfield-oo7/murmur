# Voice typing on your Mac

## Choose how to dictate

Hold ⌥D, wait for the tone and speak. On release, Murmur inserts one result at the original destination. Esc cancels before insertion. For hands-free dictation, double-tap the shortcut, press Space while holding it, or use the menu. Finish with the shortcut or the checkmark on the waveform. The 20-minute limit finishes a session automatically.

Murmur keeps a saved hold shortcut. To use fn instead, choose **Settings → Voice typing → Shortcuts → Use fn / Globe**. Enable Accessibility for the app that owns the shortcut, set the [macOS fn key action](https://support.apple.com/guide/mac-help/change-keyboard-settings-kbdm162/mac) to Do Nothing and disable conflicting dictation shortcuts in other apps. Murmur observes modifier changes only while this binding is active. It cannot reserve fn exclusively or change the macOS action. **Reset** returns to ⌥D.

**As I speak** writes provisional words to the focused field. When the field or caret changes, Murmur can leave provisional text in place to protect edits. If insertion fails, click Copy on the waveform within eight seconds or recover the text from the menu. Check the field before pasting again. **On release** keeps provisional text out of the destination.

**Writing** applies local cleanup rules and formatting after recognition. The app’s bundle identifier selects the style. All tabs in a browser share one style. Recognized code editors and terminals skip those formatting rules. Model punctuation and vocabulary corrections still apply. **Structured** recognizes ordered sequences such as “First, review the draft. Second, send it.” Multiline formatting requires On release with Paste or Accessibility API.

These interactions follow [Granola’s voice typing workflow](https://docs.granola.ai/help-center/voice-typing/intro) and [app-specific styles](https://docs.granola.ai/help-center/voice-typing/dictation-styles). Murmur uses local speech recognition and explicit vocabulary entries. It does not send audio or surrounding text to a dictation service, learn from unrelated edits, or retain recordings for retry. The optional [weekly tuner](../README.md#weekly-tune) sends text to Claude when run.

## Optional English models

**Apple Speech** is the default. **Apple Dictation** can use recognition hints, and **Apple Speech · Three passes** combines local Apple recognizers with a tie-breaker from saved writing. The two optional English models use Apple Speech while you talk. Cohere or Parakeet then rechecks the audio on release.

All three options run on this Mac without a subscription, API key or per-minute transcription fee. [Apple’s speech recognizer](https://developer.apple.com/videos/play/wwdc2025/277/) is part of macOS. The publishers list [Cohere Nano under Apache 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano/tree/main) and [Parakeet Ultra under CC BY 4.0](https://huggingface.co/moondream/parakeet-ultra). The separate weekly vocabulary tuner uses your Claude account and can incur charges.

Build the helper with the app from the Murmur checkout.

```sh
scripts/install.sh --with-local-models
```

The helper is a separate signed executable in `Contents/Helpers`. SwiftPM fetches [FluidAudio](https://github.com/FluidInference/FluidAudio) at build time. The helper runs with its model hub offline. The installer preserves an existing helper on the next update unless you specify `--without-local-models`. Neither build includes model weights.

The default search order is `~/Library/Application Support/Murmur/Models`, then `~/Library/Application Support/OpenGranola/Models`. You can reuse an existing Open Granola installation. An explicit `MURMUR_MODELS_DIR` replaces that search. Otherwise, if `OPEN_GRANOLA_HOME` is set, the only root is `$OPEN_GRANOLA_HOME/Models`.

| Model in Settings | Folder inside the root | Required files or compiled model directories |
| --- | --- | --- |
| [Cohere Transcribe Nano](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml) | `cohere-nano/q8` | `cohere_encoder_v3.mlmodelc`, `cohere_decoder_cache_external_v5_int8.mlmodelc`, `cohere_cross_kv.mlmodelc`, `vocab.json` |
| Parakeet Ultra | `parakeet-ultra` | `Encoder.mlmodelc`, `Decoder.mlmodelc`, `JointDecisionv3.mlmodelc`, `Preprocessor.mlmodelc`, `parakeet_vocab.json` |

Use complete compatible Core ML bundles and follow the model publishers’ license terms. Reopen **Settings → Speech models** after installing files. Select the model, wait for **Ready**, then try a short phrase in **Try dictation**. Click a selected model to load it again or retry a failed load. The helper unloads after five minutes of inactivity.

The helper receives mono 16 kHz samples over a private pipe. The second pass runs alongside Apple’s finalization with a 600 ms budget. A cold, late, empty or implausibly short or long response leaves the Apple result in place. The app also requires speech from Apple before accepting second-pass text. Recognition details in History identify the engine that supplied the result. Standalone file transcription with an explicitly requested, missing model returns an error.

## Benchmark on your own recordings

For a quick check, **Try dictation** compares a reading with a prompt. Choose **Check wording…** in History to compare a saved result with your intended wording. Both checks ignore case and punctuation. The reference and comparison are temporary. Neither is an estimate of accuracy on future speech.

For repeatable testing, keep labeled audio outside the repository. The default root is `~/Library/Application Support/Murmur/Tuning`. Override it with `MURMUR_TUNING_DIR`. Put one tab-separated row per recording in `eval/prompts.tsv` with an ID, a split (`tune` or `heldout`) and a prompt. Put the matching `ID.wav` and a human-checked `ID.txt` in `eval/recordings/`. An optional `eval-long/` follows the same layout. Include natural speech, names, commands, quiet endings and longer passages. Use only the tuning split to design rules. Keep the held-out audio and references fixed.

```sh
python3 -I scripts/benchmark.py --engine transcription --engine cohere --engine parakeet
python3 -I scripts/benchmark.py --live-typing --engine transcription
```

Each engine processes the files serially at speaking speed. Use `--murmur` for a different executable or `--vocabulary` for a fixed vocabulary file. The benchmark prints aggregate JSON for each split. It does not type, access the microphone, save transcripts, invoke the weekly tuner or change the selected engine.

- Word accuracy is one minus the total word edits divided by the reference word count. Edits include substitutions, omissions and insertions. The scorer normalizes edge punctuation, numbers, hyphens, slashes, the first word’s case and a small spelling list. It preserves other casing. Longer recordings carry more weight.
- `exact` counts recordings with zero word edits. `fallbacks` counts second passes that yielded to Apple. The scores include those fallback results.
- `medianMs` and `p95Ms` count each recording once and measure release to recognized text. They exclude application startup, initial helper loading, pasting and destination-specific styling. Results depend on the Mac, speech, vocabulary and recording conditions.
- To inspect one recording, run `Murmur --transcribe --engine cohere --realtime --on-release --json clip.wav` using the executable inside the installed app. The output includes the raw and corrected text. Keep it private. Omit `--on-release` to exercise live recognition.

## Use Murmur inside Open Granola

In a checkout of Open Granola with the optional MurmurKit integration, build from its root. For sibling checkouts, run the following in `open-granola`.

```sh
OPEN_GRANOLA_MURMUR_PATH="$(cd ../murmur && pwd)" MURMUR_LOCAL_SPEECH=1 scripts/install.sh
```

Omit `MURMUR_LOCAL_SPEECH=1` for the Apple-only build. In the standalone app, turn off **Open Murmur at login** if switching permanently, then quit Murmur. Open **Open Granola → Settings → Voice Typing** and enable **Voice typing with Murmur**. Grant Microphone and Accessibility to the host app. If another copy owns the shortcut, quit it and select **Try Again**. To return to standalone Murmur, disable voice typing in the host first.

The host uses the same vocabulary, history and voice typing preferences. It owns one session per user, pauses dictation and releases shortcuts during meeting recording. The embedding API installs no second menu bar item or login item and imports no meeting data into dictation history.

For another SwiftPM host, depend on the `MurmurKit` library. Keep one `MurmurHost` on the main actor and call `start()` after opt-in. Surface `unavailableReason` when startup or shortcut registration fails. Add `menuContent` and `settingsContent` to the host UI, relay meeting state with `setMeetingActive(_:)`, and call `stop()` on opt-out. Bundle `Resources/Vocabulary.txt` as `MurmurVocabulary.txt` in the host resources. If using the helper, call `scripts/bundle-local-speech.sh "$app" "$signing_identity"` before signing the outer app.
