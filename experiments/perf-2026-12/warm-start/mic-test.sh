#!/bin/zsh
# FOR THE USER, NOT FOR AN AGENT: opens the microphone five times, about 2.5 minutes in all.
# It answers what couldn't be settled without the mic: whether the orange dot stays off while an
# engine is only prepared, how long a prepared mic takes to deliver audio, and the buffer sizes a
# sink node and an AUHAL unit really give, and what happens to a prepared engine when the sound
# output changes: have headphones or a second output at hand. The audio is counted and thrown away.
set -euo pipefail
cd "$(dirname "$0")"
print "This opens the microphone for about 2.5 minutes. Don't dictate meanwhile. Watch the orange dot. Continue? (yes)"
read -r answer
[[ $answer == yes ]] || exit 1
swift build -c release --product MicTest
from=$(date "+%Y-%m-%d %H:%M:%S")
.build/out/Products/Release/MicTest --i-am-at-the-mac
print "\nWhat Control Centre itself logged (each line is the dot turning on or off):"
/usr/bin/log show --start "$from" --style compact --predicate 'process == "ControlCenter" AND category == "sensor-indicators" AND eventMessage BEGINSWITH "Active activity"' | cut -c12-23,90-220
cat <<'TEXT'

How to read the configuration changes:
- None in the step that asks for another output: Murmur's spare can't notice that change. If that
  step then also failed to start or got no buffers, it needs a listener on the default output device.
- One in a step where you changed nothing: opening an engine posts one by itself, and Murmur would
  throw each spare away. SpareMicrophone must then ignore the first.

Then by hand in a build of this branch, with the built-in mic chosen. Do it in two rounds. First as built:
the audio is read without the 100 ms tap, and nothing is opened ahead. If that is good, open it ahead too:
  defaults write io.github.garfield-oo7.Murmur opensMicrophoneAhead -bool YES
and restart Murmur (-bool NO goes back). Follow along with:
  log stream --predicate 'subsystem == "io.github.garfield-oo7.Murmur" AND category == "audio"'
Dictate a short sentence after each of these. The first and last words must be there.
 1. Nothing: just launched and idle for a minute. The orange dot is off until the key goes down.
 2. Sound output changed, and headphones plugged in and out.
 3. A USB microphone plugged in; then chosen in Settings and unplugged.
 4. The input's sample rate changed in Audio MIDI Setup.
 5. The Mac asleep for a minute; press as soon as it is unlocked, and once more later.
 6. Several hours idle.
 7. A quick tap, then at once a real dictation; and the key pressed again right after a release.
 8. Microphone permission switched off in System Settings while idle (macOS may offer to quit
    Murmur): a press must say it isn't allowed, and the dot must stay off.
 9. AirPods as the microphone, with "System default" chosen: the last word must not be cut off.
TEXT
