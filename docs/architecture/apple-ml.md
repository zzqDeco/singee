# Apple 27 Native ML Strategy

Singee targets **macOS 27 / iOS 27** as its baseline and adopts Apple's native frameworks directly behind Rust outbound ports in `native/apple/Sources/SingeeAppleML/`. Legacy `Core ML` compatibility paths are intentionally omitted; non-Apple ports (future Windows/Android) will plug `ONNX Runtime` and pure-Rust algorithmic implementations into the same ports.

| Capability | Apple 27 Framework | Notes |
| :--- | :--- | :--- |
| Key, loudness, structure, rhythm, pace, instrument activity | `MusicUnderstanding` (`MusicUnderstandingSession`) | Time-ranged key supports mid-song modulation; `InstrumentActivity` detects vocals inside accompaniment; `Structure` drives phrase boundaries |
| Offline neural inference (`FCPE`, `SwiftF0`, `RMVPE`, `PC-NSF-HiFiGAN`, `DeepFilterNet 3`, `GAME`, stem separation) | `CoreAI` (`AIModel`, `loadFunction(named:)`) | Export PyTorch models via `coreai-torch` to `.aimodel` and AOT-compile with `coreai-build` to `.aimodelc`; schedules across CPU/GPU/ANE |
| Real-time audio-thread ML (future) | `Accelerate` (`BNNSGraph` / `BNNSGraphBuilder`) | Zero-allocation, deterministic CPU execution; never call async ANE/CoreAI from RT callbacks |
| Optional model pack hosting | `BackgroundAssets` (Apple-Hosted) | Up to 200 GB hosted via App Store Connect (`Essential` / `Prefetch` / `On-Demand`); HTTPS + SHA-256 mirror for direct DMG distribution |
| Optional lyric overlay (Phase 3) | `Speech` (`SpeechAnalyzer` / `SpeechTranscriber`) | Displays word labels above note blobs as an optional aid |
| Optional preset assistant (Phase 3) | `FoundationModels` | On-device LLM for guided-generation mapping of natural-language tweaks into valid preset JSON — **not** used for F0 or vocoding |

## iOS Memory Budget

Large neural models (`RMVPE`, `PC-NSF-HiFiGAN`, stem separation) must execute serially in bounded 4–8 second chunks with overlap-add and release weights immediately after finishing to stay safely under iOS Jetsam limits.
