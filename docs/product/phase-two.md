# Phase 2: Auto-Tuning, Apple 27 ML & Simplified Manual Editor

Adds automatic pitch correction, foolproof vocal polishing, and the 3-gesture manual note editor on top of Phase 1.

## Included
- `SingeeAppleML` implementing Rust outbound ports with `MusicUnderstanding` (time-ranged key, LUFS, structure, vocal activity) and `CoreAI` (`FCPE` / `SwiftF0` pitch estimation, `DeepFilterNet 3` gentle denoising).
- `singee-pitch` F0 decomposition (center offset, slow drift, vibrato preservation, consonant/breath bypass) and `Signalsmith Stretch` (MIT) hybrid local resynthesis with `< 150 ms` incremental re-render on single-note edit.
- `singee-mix` 6-step real-time vocal chain (gentle denoise, HPF + EQ, de-esser, compressor, reverb, auto-balance + `-1.0 dBTP` true-peak limiter).
- Simplified Polish UI: 5 presets, hold-to-compare A/B dry button, dual volume sliders, key selector (with modulation segments), 4 plain-language sliders, and expandable simplified piano roll with 3 gestures (drag to snap, double-tap cycle, phrase loop/tune/reset) plus Undo/Redo.
- `singee-models` + `SingeeAssets` (`BackgroundAssets` + HTTPS mirror) with SHA-256 verification and license acceptance gate.

## Deferred (no visible disabled placeholders)
- `PC-NSF-HiFiGAN` / `GAME` Pro neural vocoder pack, stem separation, iOS ReplayKit, lyric overlay, LLM preset assistant, punch-in retake, Windows/Android ports.

## Acceptance
Offline synthetic-audio suite proves pitch error converges without NaN/clipping; single-note edit re-renders in `< 150 ms`; `acceptance-apple-ml.py` records real Apple Silicon timing and memory under both macOS 27 and iOS 27.
