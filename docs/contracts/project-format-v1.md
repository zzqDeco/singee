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
    ├── bgm_raw_glued.wav # Optional disposable 48 kHz / 32-bit float stereo Mid-pocket-carved accompaniment (from bgm_raw.wav)
    ├── bgm_inst_glued.wav # Optional disposable 48 kHz / 32-bit float stereo Mid-pocket-carved instrumental (from bgm_inst.wav)
    ├── vocal_clean.wav   # Optional disposable 48 kHz / 32-bit float mono echo-cancelled / cleaned vocal
    ├── vocal_polished.wav # Optional disposable 48 kHz / 32-bit IEEE float mono (1-ch) or stereo (2-ch) polished vocal
    ├── pitch_f0_cache.json # Optional disposable, regenerable cached F0 contour (JSON)
    └── pitch_ref_f0_cache.json # Optional disposable, regenerable cached accompaniment reference F0 contour (JSON)
```

## Persistence Rules
- `project.json` carries a positive integer `schemaVersion` (currently `1`).
- Migrations are forward-only; never downgrade or overwrite `vocal_raw.wav` / `bgm_raw.wav`.
- Updates write `project.json.tmp`, `fsync`, and atomically `rename` into place.
- `render_cache/bgm_inst.wav`, `render_cache/bgm_raw_glued.wav`, `render_cache/bgm_inst_glued.wav`, `render_cache/vocal_clean.wav`, `render_cache/vocal_polished.wav` (1-ch or 2-ch 48 kHz IEEE float32), `render_cache/pitch_f0_cache.json` (regenerable cached F0 contour), and `render_cache/pitch_ref_f0_cache.json` (regenerable cached accompaniment reference F0 contour) are optional, disposable derived caches. Missing, empty, wrong-format, or corrupt cache files are ignored during load (never failing bundle open) and fall back cleanly on export (`vocal_polished.wav` -> `vocal_clean.wav` when `useCleanVocal` is enabled -> `vocal_raw.wav`; `bgm_inst.wav` -> `bgm_raw.wav`), while `bgm_raw_glued.wav`, `bgm_inst_glued.wav`, `pitch_f0_cache.json`, and `pitch_ref_f0_cache.json` are regenerated on demand and protected from export overwrite. `vocal_raw.wav` and `bgm_raw.wav` always remain strictly immutable after capture.
- `mix.originalVocalMix` (optional number in `[0, 1]`, default `1.0`), `mix.useCleanVocal` (optional boolean, default `false`), `mix.usePolishedVocal` (optional boolean, default `false`), `mix.trimStartMs` (optional number in `[0, 86400000]`, default `0.0`), and `mix.trimEndMs` (optional number in `[0, 86400000]`, omitted when untrimmed; when set, `trimEndMs - trimStartMs >= 200.0`) are omitted when set to their defaults so existing `schemaVersion: 1` manifests remain backwards-compatible. Saving trim bounds never modifies `vocal_raw.wav` or `bgm_raw.wav`.
- `polish` (optional top-level object with `additionalProperties: false`) stores non-destructive vocal polish parameters: required `preset` (`natural`, `pop_ktv`, `studio`, `warm_folk`, `light_electro`, `custom`) and `[0, 1]` numeric sliders (`pitchAmount`, `pitchSpeed`, `clarity`, `reverb`), plus optional `[0, 1]` numeric sliders `highNoteSupport`, `roomClarity`, and `mixGlue` (defaulted per `preset` when omitted in legacy `schemaVersion: 1` manifests), optional `keyRoot` (integer `0..=11`, omitted when unset), `scale` (`major`, `minor`, `chromatic`, default `major`), `keyManual` (boolean, default `false`), and `noteEdits` (array of up to `4096` objects with `noteId >= 0`, `semitoneOffset` in `-24..=24`, and `mode` in `auto` / `flatten` / `bypass`, omitted when empty). When `mix.usePolishedVocal` is `false` and `polish` equals the default settings, `polish` is omitted from `project.json` for backwards compatibility with older `schemaVersion: 1` manifests. Updating `mix` or `displayName` preserves `mix.usePolishedVocal` and `polish`, and saving polish state never modifies `vocal_raw.wav` or `bgm_raw.wav`.
- `displayName` (optional UTF-8 title, 1–120 characters after trimming leading/trailing whitespace, containing no control characters) is omitted when unset and stored atomically in `project.json` without renaming the `.singee` bundle folder or modifying `vocal_raw.wav` / `bgm_raw.wav`.
