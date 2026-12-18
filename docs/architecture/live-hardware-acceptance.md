# Live Hardware & Apple ML Acceptance

Automated CI executes contract checks, architecture gates, unit/RT tests, and offline synthetic-audio acceptance (`ops/ci-acceptance.sh`). It cannot exercise physical microphones, wired/Bluetooth headphones, live Core Audio Process Taps, or Apple Neural Engine numerical parity.

## Explicit Operator Harnesses

- `SINGEE_HARDWARE_ACCEPTANCE=1 python3 ops/acceptance-hardware.py`
  - Guides and records real-device verification across macOS wired headphones, USB mic + 3.5 mm headphone drift, Bluetooth warning/HFP avoidance, built-in speaker feedback lock, Mode A (`unmuted`) vs Mode B (`mutedWhenTapped`) hot-switch, process crash/exit audio recovery, self-exclusion silence check on `bgm_raw.wav`, and iOS unplug/interruption handling.
- `SINGEE_APPLE_ML_ACCEPTANCE=1 python3 ops/acceptance-apple-ml.py`
  - Runs `CoreAI` and `MusicUnderstanding` on real Apple Silicon against synthetic/reference fixtures and records numerical accuracy, peak memory, and runtime.

Both harnesses write a mode-`0600` JSON report under `.runtime/` and return:
- `0` when every required scenario passed;
- `1` on a failure;
- `2` when unverified/skipped scenarios remain (never reported as passed).
