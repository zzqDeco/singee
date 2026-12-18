# Project Format Contract (v1)

Each recording session is stored as a directory package `<name>.singee/`:

```text
<name>.singee/
├── project.json          # Validated against contracts/schema/project.schema.json
├── vocal_raw.wav         # 48 kHz / 32-bit float dry vocal (immutable after capture)
├── bgm_raw.wav           # 48 kHz / 32-bit float accompaniment (immutable after capture; optional in vocal-only mode)
├── analysis_cache.bin    # Disposable cached F0 curve, notes, and waveform peaks
└── render_cache/         # Disposable per-segment resynthesized audio cache
```

## Persistence Rules
- `project.json` carries a positive integer `schemaVersion` (currently `1`).
- Migrations are forward-only; never downgrade or overwrite `vocal_raw.wav` / `bgm_raw.wav`.
- Updates write `project.json.tmp`, `fsync`, and atomically `rename` into place.
