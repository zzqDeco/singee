# Project Format Contract (v1)

Each recording session is stored as a directory package `<name>.singee/`:

```text
<name>.singee/
├── project.json          # Validated against contracts/schema/project.schema.json
├── vocal_raw.wav         # 48 kHz / 32-bit float dry vocal (immutable after capture)
├── bgm_raw.wav           # 48 kHz / 32-bit float accompaniment (immutable after capture; optional in vocal-only mode)
├── analysis_cache.bin    # Disposable cached F0 curve, notes, and waveform peaks
└── render_cache/         # Disposable per-segment resynthesized / derived audio cache
    ├── bgm_inst.wav      # Optional disposable 48 kHz / 32-bit float stereo AI-separated instrumental
    └── vocal_clean.wav   # Optional disposable 48 kHz / 32-bit float mono echo-cancelled / cleaned vocal
```

## Persistence Rules
- `project.json` carries a positive integer `schemaVersion` (currently `1`).
- Migrations are forward-only; never downgrade or overwrite `vocal_raw.wav` / `bgm_raw.wav`.
- Updates write `project.json.tmp`, `fsync`, and atomically `rename` into place.
- `render_cache/bgm_inst.wav` and `render_cache/vocal_clean.wav` are optional, disposable derived caches. Missing, empty, wrong-format, or corrupt cache files are ignored during load (never failing bundle open) and fall back to the raw tracks on export; `vocal_raw.wav` and `bgm_raw.wav` always remain immutable.
- `mix.originalVocalMix` (optional number in `[0, 1]`, default `1.0`) and `mix.useCleanVocal` (optional boolean, default `false`) are omitted when set to their defaults so existing `schemaVersion: 1` manifests remain backwards-compatible.
- `displayName` (optional UTF-8 title, 1–120 characters after trimming leading/trailing whitespace, containing no control characters) is omitted when unset and stored atomically in `project.json` without renaming the `.singee` bundle folder or modifying `vocal_raw.wav` / `bgm_raw.wav`.
