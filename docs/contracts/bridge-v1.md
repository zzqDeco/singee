# Control-Plane Bridge Contract (v1)

The control plane crosses between SwiftUI (`apps/Singee`) and the Rust composition root (`crates/singee-bridge`) via `UniFFI`. Generated Swift bindings live in `contracts/gen/swift/` and must never be edited by hand.

## Principles
- Real-time audio callbacks must never cross `UniFFI`. Call `UniFFI` only from UI, control, or dedicated non-RT background worker threads.
- In Phase 1, `TakeRecorder::append_vocal_pcm` and `TakeRecorder::append_bgm_pcm` accept chunked PCM strictly on a **non-RT** background writer thread that drains the lock-free SPSC ring buffers populated by `SingeeRT` callbacks.
- Errors use coded `BridgeError` variants without exposing untrusted filesystem paths, titles, lyrics, or raw OS text.
- `PlatformCapabilities` returned by `platform_capabilities` is authoritative for UI rendering.

## Phase 0 Surface
- `TargetPlatform`: `MacOS`, `IOS`
- `PlatformCapabilities`: 11 authoritative boolean flags
- `core_version() -> String`
- `platform_capabilities(platform: TargetPlatform) -> PlatformCapabilities`

## Phase 1 Surface

### Enums & Errors
- `AccompanimentMode`: `FilePlayback`, `SystemPassthrough`, `SystemManagedMix`, `ExternalMixVocalOnly`
- `RecordingState`: `Idle`, `Monitoring`, `Recording`
- `BridgeError`: `InvalidArgument`, `InvalidState`, `UnsupportedCapability`, `SelfExclusionRequired`, `PermissionDenied`, `IoFailure`, `SchemaMismatch`, `LockedWhileRecording`

### Records
- `AlignmentInputs { mode, input_latency_ms, output_latency_ms, tap_to_mix_latency_ms, stream_start_delta_ms }`
- `ProjectSummary { project_id, bundle_path, created_at, sample_rate_hz, accompaniment_mode, alignment_offset_ms, has_bgm, vocal_gain_db, bgm_gain_db, vocal_duration_ms, bgm_duration_ms, original_vocal_mix, use_clean_vocal, has_bgm_instrumental, has_clean_vocal, display_name: Option<String> }`
- `ExportRequest { vocal_gain_db, bgm_gain_db, alignment_offset_ms, include_bgm, original_vocal_mix, use_clean_vocal }`
- `ExportResult { output_frames, duration_ms, peak_linear, sample_rate_hz }`

### Objects
- `TakeRecorder` (non-RT bundle writer; never overwrites an existing `<project_id>.singee` bundle):
  - `TakeRecorder::start(parent_dir, project_id, created_at, mode, has_bgm) -> Result<TakeRecorder, BridgeError>`
  - `append_vocal_pcm(samples: Vec<f32>) -> Result<(), BridgeError>` (mono 48 kHz)
  - `append_bgm_pcm(interleaved_stereo: Vec<f32>) -> Result<(), BridgeError>` (stereo 48 kHz; rejects odd length with `InvalidArgument`)
  - `finish(alignment_offset_ms: f64) -> Result<ProjectSummary, BridgeError>` (syncs WAV headers, atomically writes `project.json`)
  - `cancel()` (closes handles and removes the incomplete bundle directory if not finished)

### Functions
- `validate_mode_switch(platform, current_mode, recording_state, next_mode, self_process_excluded) -> Result<AccompanimentMode, BridgeError>`
- `compute_alignment_offset_ms(inputs: AlignmentInputs) -> f64` (sanitizes non-finite inputs, clamps to `[-10000.0, 10000.0]`)
- `load_project(bundle_path: String) -> Result<ProjectSummary, BridgeError>`
- `save_project_mix(bundle_path: String, vocal_gain_db: f64, bgm_gain_db: f64, alignment_offset_ms: f64, original_vocal_mix: f64, use_clean_vocal: bool) -> Result<ProjectSummary, BridgeError>` (updates `project.json` atomically; raw WAV files stay untouched)
- `rename_project(bundle_path: String, display_name: String) -> Result<ProjectSummary, BridgeError>` (trims and validates a 1–120 character UTF-8 title without control characters, then atomically updates `displayName` in `project.json`; never renames the `.singee` directory, modifies raw WAV files, or logs the title or path)
- `export_mix_wav(bundle_path: String, output_wav_path: String, request: ExportRequest) -> Result<ExportResult, BridgeError>` (streaming 48 kHz stereo float32 mixdown soft-limited to `-1.0 dBTP`, atomic rename from `.tmp`; optionally uses `render_cache/vocal_clean.wav` and blends `render_cache/bgm_inst.wav` with `bgm_raw.wav` when present and valid)
- `list_projects(parent_dir: String) -> Result<Vec<ProjectSummary>, BridgeError>` (sorted descending by `created_at`, then `project_id`)
