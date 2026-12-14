# Murmur

On-device voice dictation for macOS 27. Hold **Option+D**, speak, and release: your words are typed wherever the text cursor is, in any app.

- Uses Apple's on-device speech models (`SpeechAnalyzer` + `SpeechTranscriber`, or `DictationTranscriber` in Settings), so audio never leaves your Mac
- Hold-to-talk with a bottom-center pill whose bars react to your voice
- Inserts text into any app (paste with clipboard restore, falling back to the Accessibility API and typed keystrokes)

**Status:** early development.

## Requirements
- macOS 27, Apple silicon
- Swift 6.4 toolchain (Xcode 27 or the Command Line Tools); no Xcode project needed

## Install

```sh
git clone git@github.com:garfield-oo7/murmur.git && cd murmur
scripts/install.sh
```

This builds a release binary with SwiftPM, wraps it in `Murmur.app`, signs it and installs it to `~/Applications/Murmur.app`, then launches it. Run it again to update. Options: `--debug`, `--no-open`.

Murmur lives in the menu bar (no Dock icon). On first launch a setup window asks for **Microphone** and **Accessibility** access and downloads the English speech model.

macOS ties those permissions to the app's code signature, so the install script signs every build with one local certificate, "Murmur Dev". If it's missing, the script offers to create it (`scripts/make-dev-cert.sh`, which asks for your Mac password once). Without it the app is signed ad-hoc and you have to re-grant Accessibility after every update.

## Uninstall

```sh
scripts/uninstall.sh                     # asks first; --yes to skip the question
scripts/uninstall.sh --keep-vocabulary   # keep ~/Library/Application Support/Murmur (vocabulary and history)
```

It quits Murmur, removes the login item, the app, its settings, your vocabulary file and dictation history, the weekly tune's folder (`Tuning/`, inside the same folder; `--keep-vocabulary` keeps it too), and its privacy permissions. It also removes the weekly tune's schedule. The speech model is shared with macOS dictation and stays. The script prints how to delete the "Murmur Dev" certificate if you want that gone too.

## Using Murmur

- **Hold ⌥D** (Option+D) in any app. Start speaking after the soft *tink*: that's when the mic is live.
- **Let go** to finish. The text is typed where your text cursor is, and a *pop* confirms it. The last dictation also stays in Murmur's menu (🎙 in the menu bar) with **Copy Last Dictation**.
- Murmur pastes through the clipboard and puts back what you had copied. The dictation is marked as temporary, so clipboard managers that follow the nspasteboard.org convention skip it. If an app doesn't like pasting, switch **Insert text by** in Settings.
- Password fields (and Terminal with Secure Keyboard Entry) block typed input on purpose. Murmur then leaves the text in its menu.
- While you hold the shortcut, a small **waveform pill** at the bottom of the screen shows Murmur is listening. Its bars follow your voice, then shimmer while the text is produced. It never takes focus from your app.
- **Live text:** while you speak, Murmur shows what it hears about half a second behind your voice, with your vocabulary already applied. Settled words are in normal text and words that are still a guess are gray. Nothing is typed until you let go, so Esc leaves the field as it was. With **Insert text by** set to Paste (the default), the text goes in as one paste, so in an editor that keeps undo history one undo removes it. Choose where it shows with **Settings → Show words as you speak**:
  - **In the text box** (default): the words appear in gray italic inside the field you're typing in, right after the text cursor, in the field's font size, as in the Claude app; at release they're replaced by the real text, pasted once. This needs the cursor at the end of the text and an app that reports where its cursor is (T3 Code does). Otherwise the panel below shows instead. An empty field with placeholder text gets the words only in apps whose colours Murmur knows (so far T3 Code's dark theme).
  - **Near the text cursor**: a small panel just below the line you're typing on, or above the text field when Murmur can't find the cursor. It follows the system's light or dark look. In apps where Murmur can't find the text field, the caption above the waveform shows instead, if the waveform is on.
  - **Above the waveform**: the last two lines in a dark caption above the pill.
  - **Off**: no live text.

  Murmur finds the text field through the Accessibility API. Electron apps like T3 Code and Slack only share their text fields after Murmur turns on their accessibility support, which costs the app some memory and CPU while it runs. Murmur checks the focused field about twice a second and again when you let go. It shows words only once a check has found that the field isn't a password field, or that no field has focus. In a password field, while secure input is on, or when the app doesn't say which field has focus, no words show anywhere. If the same field stays focused and only its password check times out, Murmur keeps that field's last result.
- **⌫ (Delete)** while holding starts over: what you've said so far is thrown away, and after the *tink* you continue from scratch without letting go.
- **Esc** while holding cancels (the pill shakes). A very short tap does nothing.
- **Vocabulary:** Murmur knows about 240 names taken from real dictations (projects, coding agents, models, dev stack, Balatro) from `Resources/Vocabulary.txt`, and spells them exactly: "tail scale" → Tailscale, "touch desk" → TouchDeck, "soul 6.1" → Sol 6.1. The list is built from the dictation history, so add a term once it shows up there. Add your own with **Settings → Edit My Vocabulary…** (same format; the changes apply after your next dictation).
- **Paths and commands:** say "tilde slash dot claude slash settings dot json" for `~/.claude/settings.json`, or "slash model" for `/model`.
- **Context-aware fixes:** phrases that are real English ("clots on it") are only corrected to a term (Claude Sonnet) when the sentence is technical, i.e. it has a path, a `/command` or a known name.
- **History:** every dictation is saved on your Mac in `~/Library/Application Support/Murmur/History.jsonl`, one JSON line each: time, app, what the recognizer heard, what was typed, and how long it took. The menu's **Recent Dictations** shows the last 10 (click to copy). Settings lets you turn it off, choose how long to keep it (default 30 days), show it in Finder or clear it. Cancelled dictations (Esc) aren't saved. Comparing `heard` with `text` is a quick way to find words for your vocabulary.
- Murmur **opens at login** (turn it off in Settings, or in System Settings → General → Login Items).
- **Microphone** in the menu: switch mics without opening Settings. Pick **System Default** to follow the input chosen in Control Center, System Settings or another app like TouchDeck.
- **Settings…** lets you change the shortcut, microphone, recognition, text insertion, sounds, and waveform. Automatic microphone selection prefers a wired headset, then the built-in mic. It skips AirPods so they stay out of call mode.
- Under **Recognition**, choose **Transcription** (default), **Dictation** for vocabulary hints, or **English + Hinglish** for English, Hindi, and mixed speech. Murmur uses nearby words to choose between the two recognizers and writes Hindi in Latin script. The live caption shows that same choice once both recognizers have settled a stretch, so it ends on the text that gets typed; only the newest, dimmed words come from a faster English-only guess.
- With **English + Hinglish**, turn on **Type Hindi as English** to translate detected Hindi on this Mac before vocabulary fixes. It starts off. If the Hindi or English translation pack is missing or translation fails, Murmur keeps the original words. History keeps the original transcript and the text you typed.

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
swift test                     # MurmurCore tests: vocabulary, spoken syntax, live transcript, history file
scripts/install.sh --debug     # run the real app (permissions need the signed bundle)

# What would Murmur type for this audio? Uses the same recognizer and vocabulary.
say -o /tmp/sample.wav --data-format=LEI16@16000 "open tilde slash dot claude"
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

# Live logs
/usr/bin/log stream --info --predicate 'subsystem == "io.github.garfield-oo7.Murmur"'
```

`--transcribe` uses the same 100 or fewer short recognition hints as both live dictation paths. User terms take priority. All vocabulary rules still apply to the recognized text.

## Repo layout
- `Package.swift`: SwiftPM package (no Xcode project)
- `Sources/Murmur/`: the menu bar app
  - `App/`: entry point, menu, settings, setup window, command-line options
  - `Dictation/`: mic capture, the speech recognizer and the hold-to-talk session
  - `Pill/`: the waveform pill and the live-text panel at the text cursor
  - `System/`: hotkey, permissions, text insertion, login item, speech model
- `Sources/MurmurCore/`: vocabulary, spoken-syntax rules, live-transcript merging and the history file format (pure Swift, unit-tested)
- `Tests/MurmurCoreTests/`: tests for MurmurCore
- `Resources/`: `Info.plist`, entitlements and the bundled `Vocabulary.txt`
- `scripts/`: `install.sh`, `uninstall.sh`, `make-dev-cert.sh`, `tune.py` (weekly tune) and its tests
