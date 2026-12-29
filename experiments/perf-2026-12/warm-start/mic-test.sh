#!/bin/zsh
# FOR THE USER, NOT FOR AN AGENT: opens the microphone four times, about 2 minutes in all.
# It answers what couldn't be settled without the mic: whether the orange dot stays off while an
# engine is only prepared, how long a prepared mic takes to deliver audio, and the buffer sizes a
# sink node and an AUHAL unit really give. The audio is counted and thrown away.
set -euo pipefail
cd "$(dirname "$0")"
print "This opens the microphone for about 2 minutes. Don't dictate meanwhile. Watch the orange dot. Continue? (yes)"
read -r answer
[[ $answer == yes ]] || exit 1
swift build -c release --product MicTest
from=$(date "+%Y-%m-%d %H:%M:%S")
.build/out/Products/Release/MicTest --i-am-at-the-mac
print "\nWhat Control Centre itself logged (each line is the dot turning on or off):"
/usr/bin/log show --start "$from" --style compact --predicate 'process == "ControlCenter" AND category == "sensor-indicators" AND eventMessage BEGINSWITH "Active activity"' | cut -c12-23,90-220
