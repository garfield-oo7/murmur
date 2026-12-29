#!/bin/bash
# Add the optional offline ASR helper before the outer application is signed.
set -euo pipefail
if [[ $# != 2 || ! -d "$1/Contents/MacOS" ]]; then
  echo 'usage: bundle-local-speech.sh APP SIGNING_IDENTITY' >&2
  exit 2
fi
package="$(cd "$(dirname "$0")/../Tools/LocalSpeech" && pwd)"
swift build --package-path "$package" -c release --product MurmurLocalSpeech --disable-automatic-resolution
bin="$(swift build --package-path "$package" -c release --show-bin-path)"
dest="$1/Contents/Helpers/MurmurLocalSpeech"
notices="$1/Contents/Resources/MurmurLocalSpeechLicenses"
mkdir -p "$1/Contents/Helpers" "$notices"
install -m 755 "$bin/MurmurLocalSpeech" "$dest"
cp "$package/.build/checkouts/FluidAudio/LICENSE" "$notices/FluidAudio.txt"
cp "$package/.build/checkouts/FluidAudio/ThirdPartyLicenses/fastcluster-LICENSE.md" "$notices/"
codesign --force --options runtime --timestamp=none --sign "$2" "$dest"
codesign --verify --strict "$dest"
