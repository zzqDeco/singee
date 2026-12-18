# Optional Model Pack Licenses

Singee does **not** commit AI model weights into Git or bundle non-commercial weights into its core binaries. Optional model packs are downloaded on demand (via Apple-Hosted Background Assets or HTTPS mirrors), verified against SHA-256 checksums in `model-manifest.json`, and enabled only after the user reviews the pack's own license and attribution.

| Model Pack | Upstream Project | Code License | Weights License | Attribution / Notes |
| :--- | :--- | :--- | :--- | :--- |
| `pitch-fcpe` | CNChTu / `torchfcpe` | MIT | MIT | Fast context-based pitch estimation |
| `pitch-swiftf0` | Lars Nieradzik et al. / SwiftF0 | MIT | MIT | Ultra-lightweight monophonic F0 estimation |
| `denoise-dfnet3` | Rikorose / DeepFilterNet | MIT OR Apache-2.0 | MIT OR Apache-2.0 | 48 kHz full-band noise suppression |
| `pro-rmvpe` | Dream-High / RMVPE | Apache-2.0 | Apache-2.0 | Verify upstream release notice before redistribution |
| `pro-vocoder-pc-nsf-hifigan` | OpenVPI / SingingVocoders & vocoders | MIT | **CC BY-NC-SA 4.0** | **Non-commercial only**; retain attribution and link to OpenVPI |
| `pro-midi-game` | OpenVPI / GAME | MIT | **CC BY-NC-SA 4.0** | **Non-commercial only**; retain attribution and link to OpenVPI |

> Apple system frameworks (`CoreAI`, `MusicUnderstanding`, `BNNSGraph`, `Speech`, `FoundationModels`) are provided by macOS 27 / iOS 27 and governed by Apple's OS software terms.
