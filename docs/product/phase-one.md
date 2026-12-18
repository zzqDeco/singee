# Phase 1: Recording, Monitoring & Dual Accompaniment Modes

Delivers a rock-solid, zero-AI-dependency vocal recorder for macOS 27 and iOS 27.

## Included
- Independent `singee-audio` and `singee-project` crates (no ML dependencies).
- macOS 27: `AUHAL` low-latency vocal monitoring (optional lightweight zero-lookahead reverb, never baked into `vocal_raw.wav`), hardware health banner (Bluetooth warning, speaker feedback lock, measured RTL), per-app or global system capture, **both** `system_passthrough` (`CATapMuteBehavior.unmuted`) and `system_managed_mix` (`CATapMuteBehavior.mutedWhenTapped`) modes with three-layer self-exclusion, pre-fader `bgm_raw.wav` recording, idle hot-switch, active-recording mode lock, and silent-buffer TCC denial detection.
- iOS 27: `RemoteIO` + `AVAudioSession` (`.playAndRecord`, `.measurement`) monitoring, `file_playback` accompaniment (local audio/video audio-track import), `external_mix_vocal_only` (`.mixWithOthers`), interruption handling, and instant mute on headphone unplug.
- Automatic timestamp-based alignment (`delta_A` vs `delta_B` on macOS; playback-aligned on iOS) plus manual alignment nudge slider (`±ms`).
- Non-destructive `.singee` project storage (atomic `project.json` writes) and simple vocal/BGM mix export (`WAV`, `M4A`).

## Deferred (no visible disabled placeholders)
- Automatic pitch correction, vocal polish chain beyond monitor FX, piano-roll manual editor, AI model downloads, iOS ReplayKit broadcast extension, stem separation, lyric overlay, and Windows/Android builds.

## Acceptance
Record contract sync, architecture gates, unit/RT tests, offline acceptance, CI build, and real-hardware acceptance separately. Required hardware checks: macOS wired RTL `< 12 ms`, Mode B smooth heard-BGM volume control with zero feedback, process exit/crash audio restoration, zero self-bleed in `bgm_raw.wav`, Bluetooth/speaker guards, iOS headphone-unplug instant mute, and 3-minute drift stability.
