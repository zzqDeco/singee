# Audio Engine & Dual Accompaniment Modes

## Targets

- Internal format: `48 kHz / 32-bit float`.
- Target wired round-trip vocal monitoring latency: `< 12 ms` (64–128 frames @ 48 kHz on macOS `AUHAL`; 128–256 frames via `preferredIOBufferDuration` `0.0029–0.005 s` on iOS `RemoteIO`).
- Monitor chain: zero-lookahead HPF (80 Hz), safety limiter (`-0.5 dBFS`), optional lightweight algorithmic reverb (never baked into `vocal_raw.wav`).

## macOS Dual Accompaniment Modes

Both modes support capturing either global system audio (excluding Singee) or specific target processes (`stereoMixdownOfProcesses`).

### Mode A: `system_passthrough`
- Uses `CATapDescription` with `muteBehavior = .unmuted` and `isPrivate = true`.
- Original system audio continues directly to the output device with zero added accompaniment latency.
- The tapped stream feeds `bgm_raw.wav` (pre-fader). The UI labels the accompaniment slider explicitly as recording/mix gain and directs listening-volume adjustment to the player or offers a one-click switch to Mode B.
- Alignment offset: `delta_A = d_in + d_out_sys`.

### Mode B: `system_managed_mix`
- Uses `CATapDescription` with `muteBehavior = .mutedWhenTapped` and `isPrivate = true` so macOS immediately restores original audio if Singee stops reading or exits/crashes.
- The tapped stream writes pre-fader samples to `bgm_raw.wav` **and** feeds a low-latency mix buffer (with drift handling / ASRC when clocks differ) summed with the monitored vocal in a single output IOProc with 5–10 ms gain smoothing and a safety limiter.
- Alignment offset: `delta_B = d_in + d_tap_to_mix + d_out_mix`.

### Three-Layer Self-Exclusion & Safety
1. Start Singee's audio stream before querying `kAudioHardwarePropertyTranslatePIDToProcessObject` for `getpid()`. If it returns `kAudioObjectUnknown`, refuse to enter `system_managed_mix` (never fall back to an unfiltered tap).
2. When targeting specific processes, verify the resolved list never contains Singee's own `AudioObjectID`.
3. Keep a safety limiter and sustained feedback/clipping detector active; on fault, mute output and fall back to `system_passthrough`.

### Mode Switching & Guards
- Switching between Mode A and Mode B is allowed while idle/monitoring (20 ms fade-out/rebuild/fade-in) and **locked while actively recording**.
- Detect silent all-zero buffers returned despite `AudioHardwareCreateProcessTap` returning `noErr` (TCC denial or pending prompt) and guide the user to System Settings.
- Bluetooth output disables live monitoring by default and warns against HFP microphone downgrade. Built-in speakers lock monitoring off.

## iOS Monitoring (`RemoteIO`)

- Configure `AVAudioSession` with `.playAndRecord` and `.measurement` (avoid `.voiceChat` to prevent aggressive AEC/AGC).
- Read back actual `ioBufferDuration`, `inputLatency`, and `outputLatency` after activation.
- Handle `interruptionNotification` and `routeChangeNotification`; mute monitoring immediately when headphones unplug.
