# Synthetic Test Fixtures (`tools/fixtures`)

> **Phase 0 scaffold:** Fixture generators are added as audio DSP, project persistence, and pitch-correction acceptance tests expand in Phase 1+.

This directory holds deterministic synthetic fixture generators (such as 48 kHz sine sweeps, pitch-stepped vocal contours, click tracks for alignment checks, silence buffers, and sample `.singee/project.json` payloads) used by offline unit/RT tests and `ops/ci-acceptance.sh`.

## Rules

1. **Prefer procedural generation.** Generate deterministic PCM waveforms in code at test time (48 kHz, 32-bit float `f32`) instead of checking in binary audio whenever possible.
2. **No copyrighted or private recordings.** Never commit commercial music, real user vocals, or files containing personal metadata.
3. **Hard 1 MiB audio ceiling.** Any audio file (`*.wav`, `*.flac`, `*.mp3`, `*.m4a`, `*.aac`, `*.aiff`, `*.ogg`) exceeding 1 MiB (`1048576` bytes) is rejected by `ops/check-architecture.sh`.
4. **Validate schema fixtures.** Any `project.json` fixture must conform to [`contracts/schema/project.schema.json`](../../contracts/schema/project.schema.json).
