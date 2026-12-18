# iOS Platform Capability Boundaries

Because iOS sandboxes applications strictly and does not expose `AudioHardwareCreateProcessTap`, Singee documents and enforces the following real boundaries on iOS 27:

1. **`file_playback` (Primary)**: Import local audio or extract the audio track from a user-selected video. Singee plays the track through `RemoteIO`, enabling low-latency monitoring, independent in-app BGM/monitor volume sliders, and sample-accurate alignment.
2. **`external_mix_vocal_only` (Phase 1)**: Activates `AVAudioSession` with `.playAndRecord` and `.mixWithOthers` so the user can sing along to another app while hearing ear monitoring and recording `vocal_raw.wav` only. iOS does not expose the other app's audio stream for recording here.
3. **`replaykit_broadcast` (Phase 3, Experimental)**: Uses `RPBroadcastUploadExtension` with an explicit user-triggered `RPSystemBroadcastPickerView`.
   - Cannot capture DRM-protected audio (e.g., FairPlay-encrypted streams).
   - Extension process memory is strictly bounded (~50 MB Jetsam ceiling; write raw PCM zero-copy via App Group only).
   - Passthrough only: cannot mute or regulate another app's headphone volume inside Singee.
   - Coexistence with main-app `RemoteIO` monitoring must pass dedicated real-device verification before leaving experimental status.
