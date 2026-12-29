# Murmur

Hold **Option+D**, speak, and release to paste in the focused Mac app. Double-tap the shortcut for hands-free dictation. A waveform at the bottom center of the display shows when the microphone is live.

Murmur recognizes speech on the Mac. It uses Apple Speech by default and can run a second English pass with Cohere Transcribe Nano or Parakeet Ultra. Voice typing keeps audio in memory. The optional [weekly tune](#weekly-tune) can send saved text to Claude.

[Choosing a model, measuring accuracy and embedding voice typing in Open Granola](docs/voice-typing.md)

## Requirements
- macOS 27, Apple silicon
- Swift 6.4 toolchain (Xcode 27 or the Command Line Tools); no Xcode project needed

## Install

```sh
git clone git@github.com:garfield-oo7/murmur.git && cd murmur
scripts/install.sh
```

The install script builds and signs `~/Applications/Murmur.app` and launches it. Run the script again to update. Use `--debug` for a debug build or `--no-open` to leave the app closed. Add `--with-local-models` to build the optional speech helper. [Model files](docs/voice-typing.md#optional-english-models) are separate.

Murmur lives in the menu bar (no Dock icon). On first launch a setup window asks for **Microphone** and **Accessibility** access and downloads the English speech model.

macOS ties those permissions to the app's code signature, so the install script signs every build with one local certificate, "Murmur Dev". If it's missing, the script offers to create it (`scripts/make-dev-cert.sh`, which asks for your Mac password once). Without it the app is signed ad-hoc and you have to re-grant Accessibility after every update.

## Uninstall

```sh
scripts/uninstall.sh                     # asks first; --yes to skip the question
scripts/uninstall.sh --keep-vocabulary   # keep ~/Library/Application Support/Murmur (vocabulary and history)
```

It quits Murmur, removes the login item, the app, its settings, your vocabulary file and dictation history, the weekly tune's folder (`Tuning/`, inside the same folder; `--keep-vocabulary` keeps it too), and its privacy permissions. It also removes the weekly tune's schedule. The speech model is shared with macOS dictation and stays. The script prints how to delete the "Murmur Dev" certificate if you want that gone too.

## Using Murmur

- **Hold ⌥D** and speak after the start sound. Release to insert. **Esc** cancels. **Delete** starts over while you hold the key.
- **Double-tap ⌥D** or press **Space** while holding it to go hands-free. Press the shortcut again or choose Finish on the waveform. Recording stops after 20 minutes.
- **Settings → Voice typing → Shortcuts** changes the hold key, including an optional fn / Globe button, and adds keys for hands-free, paste last, history, or cancel. When using fn, set its action to Do Nothing in macOS Keyboard settings and disable conflicting shortcuts in other apps.
- **Voice typing → Insert text** defaults to **On release**. The finished text goes in once. **As I speak** shows editable interim words in the destination. If the caret or focus moves, Murmur stops editing. Interim words may remain. It avoids inserting line breaks during live typing. A saved choice survives updates.
- Paste restores your clipboard when safe. Choose **Type characters** or **Accessibility API** for apps that need another method. Password fields and Secure Keyboard Entry can block insertion. Use **Copy** on the waveform, or **Copy Last Dictation** or **Paste Last Dictation** in the menu when you are ready.
- **Waveform** previews the meter and adjusts sensitivity. Choose **Bottom center**, **Screen center** or **Above text field**. The last option follows the field when macOS can find it.
- **Speech models** chooses the recognizer. **English + Hinglish** supports Hindi and mixed speech. Its optional **Type Hindi as English** uses installed language packs and keeps the original words if translation is unavailable.
- **Writing → Add Term…** saves a name and optional mishearing. **Open Vocabulary File** gives you [more control](#vocabulary-format). You can say “tilde slash dot claude slash settings dot json” for `~/.claude/settings.json` or “slash model” for `/model`.
- **Writing** also controls hesitation cleanup and styles for email, work chat, personal messages and other apps. Structured can turn spoken ordinals into a numbered list. Use On release and Paste or Accessibility API for line breaks.
- **Try dictation** scores a short reading without typing into an app or saving it in history. **Dictation History…** in the menu lets you search, copy and check saved text against what you meant to say.
- **History** defaults to 30 days of text and timing in `~/Library/Application Support/Murmur/History.jsonl`. Choose how long to keep it, clear it or turn it off. Canceled dictations stay out of history.
- **Microphone** in the menu changes the input. Automatic prefers a wired headset and then the built-in mic. System default follows the macOS input selection. You can change sounds and login behavior under Voice typing.

## Weekly tune

`scripts/tune.py` keeps the vocabulary accurate without you. Once a week it reads the week's dictations from your history, matches them to the messages you actually sent in T3 Code, and asks Claude (`claude -p`, Opus) to flag what Murmur misheard and to propose vocabulary rules. **This sends that week's dictation text to Claude.** Code then checks every proposed rule: it may only change words that you corrected by hand or that were flagged, must produce the expected outputs for `guard.txt`, and must not lower the score of your eval recordings. Rules that pass are added to your vocabulary file under `## Weekly tune <date>`, after a backup, and a report is written.

```sh
/usr/bin/python3 -I scripts/tune.py schedule      # every Sunday at 10:00 (--remove to stop)
/usr/bin/python3 -I scripts/tune.py undo          # put back the vocabulary from before the last run
/usr/bin/python3 -I scripts/tune.py run --dry-run # preview labels and rules in stdout without saving changes
/usr/bin/python3 -I scripts/tune.py eval          # score the eval recordings with the current vocabulary
```

The LaunchAgent checks at login and daily at 10 a.m. If the Mac slept through that time, launchd delivers the missed calendar event on wake. A successful weekly run covers its Sunday slot. The next scheduled run must also be at least six days later. Manual runs bypass that check.

Each line of `guard.txt` is either text to preserve or spoken input followed by a tab and the expected output. The report lists existing guard failures and prompt IDs without a WAV.

Its private folder is `~/Library/Application Support/Murmur/Tuning/`: `config.json` (where `claude`, Murmur and the T3 databases are), `about-me.md` (who you are, for Claude), `guard.txt`, the recordings in `eval/`, every dictation and label so far, the proposals with their status, `backups/`, `reports/<date>.md` and `accuracy.csv`. The log is `~/Library/Logs/Murmur/tune.log`. Set `MURMUR_TUNING_DIR` to run it against a copy; the vocabulary and history are then read from that folder's parent. Tests: `/usr/bin/python3 -I scripts/tune_test.py`.

## For other apps

Murmur tells other apps on your Mac (like TouchDeck) which microphone it uses and whether it's dictating, through distributed notifications. No permissions are needed.

- **`io.github.garfield-oo7.Murmur.status`**: Murmur posts this whenever something changes. Its `userInfo` holds strings:
  - `state`: `idle`, `listening` or `transcribing`
  - `microphoneName`: e.g. "EarPods Microphone"
  - `microphoneUID`: the CoreAudio device UID
  - `microphoneSetting`: `auto`, `builtin`, `system` or a device UID
  - `version`: `1`
- **`io.github.garfield-oo7.Murmur.requestStatus`**: post this and Murmur replies with a status notification. Use it when your app starts.

The microphone is the one Murmur would record from if you pressed the shortcut now. While a dictation is running, it's the one in use.

```swift
let center = DistributedNotificationCenter.default()
center.addObserver(forName: .init("io.github.garfield-oo7.Murmur.status"), object: nil, queue: .main) { note in
    let info = note.userInfo as? [String: String] ?? [:]
    print(info["state"] ?? "", info["microphoneName"] ?? "")
}
center.postNotificationName(.init("io.github.garfield-oo7.Murmur.requestStatus"), object: nil, userInfo: nil, deliverImmediately: true)
```

From a terminal: `~/Applications/Murmur.app/Contents/MacOS/Murmur --status` prints the same information as JSON.

## Vocabulary format

`Resources/Vocabulary.txt` is the bundled list; your own file at `~/Library/Application Support/Murmur/Vocabulary.txt` uses the same format:

```
## Section headings and blank lines are ignored
Tailscale                      # a term: spelled exactly like this
TouchDeck | touch desk         # a term with mishearings to correct
Murmur | !mural                # "!" corrects it even in ordinary sentences
```

Single English words in the list (like "Linear") never rewrite ordinary speech. A real-word alias such as `clots on it` needs a technical marker within 14 words in the same clause. An exact capitalized vocabulary term such as `Fable` counts mid-sentence. Prefix an alias with `?` to require technical context regardless of its spelling. Use a bracketed list such as `11 apps [api voice]` to require a specific nearby word. A `?` plus brackets accepts either type of cue.

## Development

```sh
swift build                    # debug build
swift test                     # language, history, audio ordering, shortcuts and embedding
scripts/install.sh --debug     # run the real app (permissions need the signed bundle)

# What would Murmur type for this audio? Uses the same recognizer and vocabulary.
say -o /tmp/sample.wav --file-format=WAVE --data-format=LEI16@16000 "open tilde slash dot claude"
~/Applications/Murmur.app/Contents/MacOS/Murmur --transcribe /tmp/sample.wav
# Use both recognizers. Add --translate for on-device Hindi to English translation.
~/Applications/Murmur.app/Contents/MacOS/Murmur --transcribe --engine hinglish --translate --json /tmp/sample.wav
# --translate selects hinglish if you omit --engine. JSON includes translationMs only when translation succeeded,
# and never with --realtime, which feeds the file at speaking speed through a real dictation (--captions adds
# every live caption to the JSON).
# Compare the same recording with --engine dictation or --engine transcription.
# The JSON engine name for transcription is "speech". The override lasts for one invocation.
# --json prints {"file", "heard", "text", "engine"} per file; --user-vocabulary FILE replaces your vocabulary file

# What would Murmur type for this raw recognition? One line out per line in.
echo "open a board request" | .build/debug/Murmur --canonicalize --user-vocabulary Resources/Vocabulary.txt

# Does Murmur recover when macOS never finishes opening the mic? Injects that failure into a debug copy
# (about a minute; quits your Murmur meanwhile and reopens it)
scripts/mic-hang-test.sh

# Live logs
/usr/bin/log stream --info --predicate 'subsystem == "io.github.garfield-oo7.Murmur"'
```

Apple Dictation accepts up to 100 short vocabulary hints, with user terms first. Every recognizer uses the vocabulary to correct its output. See the [benchmark instructions](docs/voice-typing.md#benchmark-on-your-own-recordings) to replay labeled audio at speaking speed.

## Repo layout

- `Package.swift` builds the executable in `Sources/MurmurLauncher/` and the `MurmurKit` library in `Sources/Murmur/`.
- `Sources/Murmur/App/` contains setup, settings, history, the embedding API and the command-line entry point.
- `Sources/Murmur/Dictation/` handles audio and recognizers. `Pill/` draws the waveform. `System/` handles permissions, keyboard shortcuts and insertion.
- `Sources/MurmurCore/` contains vocabulary, spoken syntax, writing styles, word comparison, live transcripts and history storage.
- `Tools/LocalSpeech/` builds the optional offline Core ML helper separately.
- `Tests/` contains Swift tests. `scripts/` includes installation, local benchmarking and weekly tuning. `Resources/` holds app metadata and the bundled vocabulary.
