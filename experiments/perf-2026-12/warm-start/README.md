# warm-start

What keeping recognizers and the audio engine ready between presses could save.

- `./run.sh logs|recognizers|idle|memory|audio|summary`: timings. Run alone on a quiet Mac. No mode opens the
  microphone. `audio` plays silence to the default output and is only a proxy for the mic. `logs` reads what macOS
  logged during past dictations and is the only source of real microphone numbers.
- `./mic-test.sh`: **opens the microphone; for the user to run by hand** (about 2 minutes). Not run by any agent.
- `SpareTests.swift`, `SampleRingTests.swift`: throwaway checks for the two patches. Copy them to `Tests/SpareTests/` in a
  patched checkout and add `.testTarget(name: "SpareTests", dependencies: ["Murmur"])` to Package.swift.
