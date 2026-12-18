# Phase 3: Pro Neural Engine, iOS ReplayKit & Cross-Platform Expansion

Optional high-fidelity extensions and additional platforms, delivered incrementally while preserving all Phase 1/2 invariants.

## Included (incremental)
- Optional downloadable Pro model pack (`RMVPE` + `GAME` + `PC-NSF-HiFiGAN`, weights under `CC BY-NC-SA 4.0` with explicit non-commercial acceptance) running serially in 4–8 s chunks on iOS to stay within Jetsam memory limits.
- Optional accompaniment vocal removal / stem separation (triggered automatically as a suggestion when `MusicUnderstanding` `InstrumentActivity` detects vocals in `bgm_raw.wav`).
- Experimental iOS `RPBroadcastUploadExtension` (`replaykit_broadcast`) for non-DRM external audio capture via App Group (strictly `< 40 MB` peak extension memory; passthrough only).
- Optional `SpeechAnalyzer` lyric labels above note blobs and `FoundationModels` natural-language preset assistant.
- Punch-in phrase retake and simplified comping.
- Windows (`WASAPI`/`ASIO` + `ONNX Runtime`) and Android (`Oboe` + `ONNX Runtime`) ports reusing `crates/`.
