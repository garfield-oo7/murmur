#!/bin/zsh
# Checks that a stuck or slow microphone can't leave Murmur "transcribing" forever.
#
#   scripts/mic-hang-test.sh          # every case, just over a minute
#   scripts/mic-hang-test.sh "slow"   # only cases with "slow" in their name
#
# It records the microphone and types nothing.
#
# On macOS 27, AVAudioEngine.inputNode never returns when Core Audio refuses a listener on its
# private default-device aggregate (seen 2026-12-24: "listener was already added", then "Error
# setting device on iounit, err = 'nope'"). This injects that refusal into a debug copy of the app,
# signed without the hardened runtime so the injected library loads. Your Murmur is quit
# meanwhile and reopened at the end.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$PWD/build/mic-hang-test"
app="$work/Murmur.app"
installed="$HOME/Applications/Murmur.app"
rm -rf "$work"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

cat > "$work/inject.c" <<'C'
#include <CoreAudio/CoreAudio.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
typedef void *V;
extern OSStatus AudioObjectAddPropertyListenerInternal(AudioObjectID, const AudioObjectPropertyAddress *, V, V, V, V, V, V);
static atomic_int left, slow;
__attribute__((constructor)) static void loaded(void) {
    const char *n = getenv("INJECT_FAILS");
    atomic_store(&left, n ? atoi(n) : 0);
    const char *s = getenv("INJECT_SLOW");
    atomic_store(&slow, s ? atoi(s) : 0);
    fprintf(stderr, "[inject] loaded\n");
}
static int isDefaultAggregate(AudioObjectID object) {
    AudioObjectPropertyAddress uid = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, 0};
    CFStringRef value = NULL;
    UInt32 size = sizeof value;
    char text[256] = "";
    if (object == kAudioObjectSystemObject || AudioObjectGetPropertyData(object, &uid, 0, NULL, &size, &value) || !value) return 0;
    CFStringGetCString(value, text, sizeof text, kCFStringEncodingUTF8);
    CFRelease(value);
    return strstr(text, "CADefaultDeviceAggregate") != NULL;
}
static OSStatus add(AudioObjectID object, const AudioObjectPropertyAddress *address, V a, V b, V c, V d, V e, V f) {
    if (atomic_load(&left) > 0 && isDefaultAggregate(object)) {
        atomic_fetch_sub(&left, 1);
        fprintf(stderr, "[inject] refused\n");
        return 'nope';
    }
    if (atomic_load(&slow) > 0 && isDefaultAggregate(object)) {
        atomic_fetch_sub(&slow, 1);
        fprintf(stderr, "[inject] slowed\n");
        sleep(3);
    }
    return AudioObjectAddPropertyListenerInternal(object, address, a, b, c, d, e, f);
}
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *new, *old; } interpose[] = {
    {(void *)add, (void *)AudioObjectAddPropertyListenerInternal}};
C
clang -dynamiclib -framework CoreAudio -framework CoreFoundation -o "$work/inject.dylib" "$work/inject.c"

swift build --product Murmur
cp "$(swift build --show-bin-path)/Murmur" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp Resources/Vocabulary.txt "$app/Contents/Resources/"
codesign --force --timestamp=none --entitlements Resources/Murmur.entitlements --sign "${MURMUR_SIGN_IDENTITY:-Murmur Dev}" "$app"

restore() {
  pkill -9 -f "$app/Contents/MacOS/Murmur" || true
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" || true
  open "$installed"
}
trap restore EXIT

only=${1:-}
failures=0
# run NAME "INJECT_X=N" "TEST ARGUMENTS" SECONDS RECORDED PATTERN: starts a self-test with that
# injection and looks SECONDS after it is up. Passes when every injection happened, the log has PATTERN
# and RECORDED finished recordings, and Murmur is idle.
run() {
  local name=$1 inject=$2 arguments=$3 seconds=$4 expected=$5 pattern=$6
  [[ $name == *$only* ]] || return 0
  local file="$work/${name// /-}" since state injected recorded
  since=$(date "+%Y-%m-%d %H:%M:%S")
  open -n --env DYLD_INSERT_LIBRARIES="$work/inject.dylib" --env "$inject" --stderr "$file.err" "$app" \
    --args ${=arguments} --test-no-insert
  for _ in {1..10}; do "$app/Contents/MacOS/Murmur" --status >/dev/null 2>&1 && break; done
  sleep "$seconds"
  state=$("$app/Contents/MacOS/Murmur" --status | sed -n 's/.*"state" : "\(.*\)".*/\1/p')
  pkill -9 -f "$app/Contents/MacOS/Murmur" || true
  /usr/bin/log show --start "$since" --style compact \
    --predicate 'subsystem == "io.github.garfield-oo7.Murmur" AND category IN {"audio", "dictation", "recognizer"}' > "$file.log"
  injected=$(grep -cE "refused|slowed" "$file.err" || true)
  recorded=$(grep -c "dictation: held" "$file.log" || true)
  if (( injected == ${inject#*=} && recorded == expected )) && [[ "$state" == idle ]] && grep -q "$pattern" "$file.log"; then
    echo "PASS $name"
  else
    echo "FAIL $name (injected $injected, recorded $recorded of $expected, state ${state:-none}); see $file.log"
    failures=1
  fi
}

# The self-test presses the key 6 s after launch, and again 20 s after a release.
run "stuck once, second try records" INJECT_FAILS=1 "--test-dictation 4" 13 1 "trying once more"
run "stuck twice, key released meanwhile, next press works" INJECT_FAILS=2 "--test-dictation 1 --test-repeat 2" 32 1 "start failed"
run "slow mic, second try records" INJECT_SLOW=2 "--test-dictation 7" 16 1 "abandoned mic opening returned"
run "start over while stuck" INJECT_FAILS=2 "--test-dictation 8 --test-restart 1" 19 1 "restarted"
exit $failures
