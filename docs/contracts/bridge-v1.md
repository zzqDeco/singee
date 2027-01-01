# Control-Plane Bridge Contract (v1)

The control plane crosses between SwiftUI (`apps/Singee`) and the Rust composition root (`crates/singee-bridge`) via `UniFFI`. Generated Swift bindings live in `contracts/gen/swift/` and must never be edited by hand.

## Principles
- Real-time audio callbacks must never cross `UniFFI`. Call `UniFFI` only from UI, control, or dedicated non-RT background worker threads.
- In Phase 1, `TakeRecorder::append_vocal_pcm` and `TakeRecorder::append_bgm_pcm` accept chunked PCM strictly on a **non-RT** background writer thread that drains the lock-free SPSC ring buffers populated by `SingeeRT` callbacks.
- Errors use coded `BridgeError` variants without exposing untrusted filesystem paths, titles, lyrics, or raw OS text.
- `PlatformCapabilities` returned by `platform_capabilities` is authoritative for UI rendering.

## Phase 0 Surface
- `TargetPlatform`: `MacOS`, `IOS`, `Android`
- `PlatformCapabilities`: 12 authoritative boolean flags (`file_playback`, `system_passthrough`, `system_managed_mix`, `external_mix_vocal_only`, `replaykit_broadcast`, `live_vocal_monitoring`, plus 6 Apple ML framework flags). On iOS, `replaykit_broadcast` is `true` (in-process iOS 27 `ScreenCaptureKit` system audio capture); on Android 10+, `system_passthrough` is `true` (`AudioPlaybackCaptureConfiguration` with `excludeUid(Process.myUid())`) and Apple ML flags are `false`; `live_vocal_monitoring` is `false` on mobile (`IOS` and `Android`).
- `core_version() -> String`
- `platform_capabilities(platform: TargetPlatform) -> PlatformCapabilities`

## Phase 1 Surface

### Enums & Errors
- `AccompanimentMode`: `FilePlayback`, `SystemPassthrough`, `SystemManagedMix`, `ExternalMixVocalOnly`, `ReplaykitBroadcast`
- `RecordingState`: `Idle`, `Monitoring`, `Recording`
- `BridgeError`: `InvalidArgument`, `InvalidState`, `UnsupportedCapability`, `SelfExclusionRequired`, `PermissionDenied`, `IoFailure`, `SchemaMismatch`, `LockedWhileRecording`

### Records
- `AlignmentInputs { mode, input_latency_ms, output_latency_ms, tap_to_mix_latency_ms, stream_start_delta_ms }`
- `ProjectSummary { project_id, bundle_path, created_at, sample_rate_hz, accompaniment_mode, alignment_offset_ms, has_bgm, vocal_gain_db, bgm_gain_db, vocal_duration_ms, bgm_duration_ms, original_vocal_mix, use_clean_vocal, has_bgm_instrumental, has_clean_vocal, display_name: Option<String>, use_polished_vocal, has_polished_vocal, polish_config, trim_start_ms, trim_end_ms }`
- `ExportRequest { vocal_gain_db, bgm_gain_db, alignment_offset_ms, include_bgm, original_vocal_mix, use_clean_vocal, use_polished_vocal, trim_start_ms, trim_end_ms }`
- `ExportResult { output_frames, duration_ms, peak_linear, true_peak_linear, sample_rate_hz }`

### Objects
- `TakeRecorder` (non-RT bundle writer; never overwrites an existing `<project_id>.singee` bundle):
  - `TakeRecorder::start(parent_dir, project_id, created_at, mode, has_bgm) -> Result<TakeRecorder, BridgeError>`
  - `append_vocal_pcm(samples: Vec<f32>) -> Result<(), BridgeError>` (mono 48 kHz)
  - `append_bgm_pcm(interleaved_stereo: Vec<f32>) -> Result<(), BridgeError>` (stereo 48 kHz; rejects odd length with `InvalidArgument`)
  - `append_vocal_pcm_le_bytes(pcm_f32_le: Vec<u8>) -> Result<(), BridgeError>` (zero-boxing packed little-endian IEEE-754 float32 mono 48 kHz; rejects lengths not divisible by 4 with `InvalidArgument`)
  - `append_bgm_pcm_le_bytes(pcm_f32_le: Vec<u8>) -> Result<(), BridgeError>` (zero-boxing packed little-endian IEEE-754 float32 stereo 48 kHz; rejects lengths not divisible by 8 with `InvalidArgument`)
  - `finish(alignment_offset_ms: f64) -> Result<ProjectSummary, BridgeError>` (syncs WAV headers, atomically writes `project.json`)
  - `cancel()` (closes handles and removes the incomplete bundle directory if not finished)

### Functions
- `validate_mode_switch(platform, current_mode, recording_state, next_mode, self_process_excluded) -> Result<AccompanimentMode, BridgeError>`
- `compute_alignment_offset_ms(inputs: AlignmentInputs) -> f64` (sanitizes non-finite inputs, clamps to `[-10000.0, 10000.0]`)
- `load_project(bundle_path: String) -> Result<ProjectSummary, BridgeError>`
- `save_project_mix(bundle_path: String, vocal_gain_db: f64, bgm_gain_db: f64, alignment_offset_ms: f64, original_vocal_mix: f64, use_clean_vocal: bool) -> Result<ProjectSummary, BridgeError>` (updates `project.json` atomically while preserving `displayName`, `usePolishedVocal`, `polish`, `trimStartMs`, and `trimEndMs`; raw WAV files stay untouched)
- `save_project_trim(bundle_path: String, trim_start_ms: f64, trim_end_ms: Option<f64>) -> Result<ProjectSummary, BridgeError>` (validates non-destructive trim bounds `[0, 86400000]` with minimum 200 ms span when `trim_end_ms` is set, then atomically updates `mix.trimStartMs` and `mix.trimEndMs` in `project.json` while preserving all other fields; omits defaults and never touches raw WAV files)
- `rename_project(bundle_path: String, display_name: String) -> Result<ProjectSummary, BridgeError>` (trims and validates a 1–120 character UTF-8 title without control characters, then atomically updates `displayName` in `project.json` while preserving `mix` and `polish`; never renames the `.singee` directory, modifies raw WAV files, or logs the title or path)
- `export_mix_wav(bundle_path: String, output_wav_path: String, request: ExportRequest) -> Result<ExportResult, BridgeError>` (streaming 48 kHz stereo float32 mixdown soft-limited to `-1.0 dBTP`, atomic rename from `.tmp`; honors optional non-destructive `[trim_start_ms, trim_end_ms)` slice with smooth 15 ms fade-in / 25 ms fade-out cosine micro-fades at trimmed boundaries; selects `render_cache/vocal_polished.wav` when `use_polished_vocal` is `true` and valid (1-ch duplicated to L/R or 2-ch preserved), otherwise falls back to `render_cache/vocal_clean.wav` when `use_clean_vocal` is `true` and valid, else `vocal_raw.wav`; blends `render_cache/bgm_inst.wav` with `bgm_raw.wav` when present and valid; when polished vocal and accompaniment are both active with `polish.mixGlue > 0`, applies streaming Mid-channel presence pocket carving and stereo bus glue compression prior to soft limiting)
- `list_projects(parent_dir: String) -> Result<Vec<ProjectSummary>, BridgeError>` (sorted descending by `created_at`, then `project_id`)

## Phase 2 Surface

### Enums
- `VocalPolishPreset`: `Natural`, `PopKtv`, `Studio`, `WarmFolk`, `LightElectro`, `Custom`
- `MusicalScale`: `Major`, `Minor`, `Chromatic`
- `NoteEditMode`: `Auto`, `Flatten`, `Bypass`

### Records
- `NoteEdit`: `{ note_id: u32, semitone_offset: i32, mode: NoteEditMode }` (per-note pitch correction override; `semitone_offset` in `-24..=24`)
- `KeySegmentInput`: time-bounded musical key hint segment supplied to vocal polish rendering
- `VocalPolishConfig`: `enabled: bool`, vocal polish preset, key/scale (`key_root: Option<u8>` in `0..=11`, `scale: MusicalScale`, `key_manual: bool`), normalized `[0.0, 1.0]` controls (`pitch_amount`, `pitch_speed`, `clarity`, `reverb`, `high_note_support`, `room_clarity`, `mix_glue`), and `note_edits: Vec<NoteEdit>` (up to 4096 entries)
- `DetectedVocalNote`: detected sung note span and pitch metadata returned from vocal polish analysis/rendering, including optional accompaniment reference pitch (`reference_midi: Option<f32>`)
- `PitchContourPoint`: downsampled F0 contour sample (original/corrected pitch trajectory and optional accompaniment reference pitch `reference_midi: Option<f32>`) returned for UI display
- `VocalPolishResult`: outcome of `render_project_vocal_polish`, including updated polish render metrics/key summary, detected notes, and pitch contour points

### Record Extensions (v1 additive fields)
- `ProjectSummary`: adds `use_polished_vocal: bool`, `has_polished_vocal: bool`, `polish_config: VocalPolishConfig`
- `ExportRequest`: adds `use_polished_vocal: bool`

### Functions
- `preset_default_vocal_polish_config(preset: VocalPolishPreset) -> VocalPolishConfig`
- `render_project_vocal_polish(bundle_path, config, key_segments, bgm_lufs_db, use_clean_vocal) -> Result<VocalPolishResult, BridgeError>` (runs offline pitch correction and accompaniment-aware vocal polish on a non-RT thread, writing disposable `render_cache/vocal_polished.wav`, optional Mid-pocket-carved accompaniment caches `render_cache/bgm_raw_glued.wav` and `render_cache/bgm_inst_glued.wav`, and caching F0 analysis in `render_cache/pitch_f0_cache.json` and optional accompaniment reference F0 in `render_cache/pitch_ref_f0_cache.json` atomically; never modifies `vocal_raw.wav` or `bgm_raw.wav`)
- `save_project_vocal_polish_state(bundle_path, config) -> Result<ProjectSummary, BridgeError>` (validates and atomically persists vocal polish state in `project.json` under `schemaVersion: 1`; raw WAV files stay untouched)

### VoxGlue v4/v5 Optional Neural Mixing Surface (Additive)
- `VoxGluePreparedJob`: `{ window_count: u32, window_frames: u32, feature_dim: u32, features_flat: Vec<f32>, window_weights: Vec<f32>, used_clean_vocal_source: bool }` — song-anchored 50 Hz 171-dim feature windows prepared for external `CoreAI` (`mix-voxglue-v4` / `mix-voxglue-dfnet3-v4`) or `ONNX Runtime` inference.
- `VoxGluePreparedJobBytes`: `{ window_count: u32, window_frames: u32, feature_dim: u32, features_f32_le: Vec<u8>, window_weights: Vec<f32>, used_clean_vocal_source: bool }` — zero-boxing little-endian IEEE-754 float32 byte-buffer counterpart to `VoxGluePreparedJob`.
- `VoxGlueCurveInput`: `{ window_count: u32, rider_db_flat: Vec<f32>, vocal_eq_db_flat: Vec<f32>, bgm_mid_cut_db_flat: Vec<f32>, global_params_flat: Vec<f32> }` — bounded automation curves returned from neural inference; `global_params_flat` carries `10` floats/window for Console v4/v4.3 or `13` floats/window for Console v5 (`+exciter_drive`, `+transient_punch`, `+deess_strength`) with zero ABI break.
- `VoxGlueCurveInputBytes`: `{ window_count: u32, rider_db_f32_le: Vec<u8>, vocal_eq_db_f32_le: Vec<u8>, bgm_mid_cut_db_f32_le: Vec<u8>, global_params_f32_le: Vec<u8> }` — zero-boxing little-endian IEEE-754 float32 byte-buffer counterpart to `VoxGlueCurveInput` (rejects lengths not divisible by 4 with `InvalidArgument`; accepts `10` or `13` floats/window in `global_params_f32_le`).
- `prepare_project_voxglue_job(bundle_path, config, key_segments, bgm_lufs_db, use_clean_vocal) -> Result<VoxGluePreparedJob, BridgeError>` (runs pitch-correction frontend + 171-dim VoxGlue v4 feature extraction on a non-RT thread, caching the prepared pitch stage in-process).
- `prepare_project_voxglue_job_bytes(bundle_path, config, key_segments, bgm_lufs_db, use_clean_vocal) -> Result<VoxGluePreparedJobBytes, BridgeError>` (zero-boxing byte-buffer counterpart to `prepare_project_voxglue_job`).
- `render_project_voxglue_polish(bundle_path, config, key_segments, bgm_lufs_db, use_clean_vocal, curves) -> Result<VocalPolishResult, BridgeError>` (renders DiffVoxConsole v4/v5 stereo vocal — including backward-compatible Console v5 nonlinear harmonic air exciter, differential-envelope transient designer, and neural-steered split-band de-esser when 13 global params are supplied — plus 75%-overlap 8-band Mid-channel BGM pocket carving to `render_cache/vocal_polished.wav`, `render_cache/bgm_raw_glued.wav`, and optional `render_cache/bgm_inst_glued.wav` atomically; raw WAV files stay untouched; when no VoxGlue model pack is installed, apps fall back seamlessly to `render_project_vocal_polish`).
- `render_project_voxglue_polish_bytes(bundle_path, config, key_segments, bgm_lufs_db, use_clean_vocal, curves) -> Result<VocalPolishResult, BridgeError>` (zero-boxing byte-buffer counterpart to `render_project_voxglue_polish`).

### `pitch-fcpe` Optional Neural F0 Surface (Additive)
- `FcpePreparedJobBytes`: `{ vocal_window_count: u32, ref_window_count: u32, window_frames: u32, mel_bins: u32, out_bins: u32, vocal_mel_f32_le: Vec<u8>, ref_mel_f32_le: Vec<u8>, used_clean_vocal_source: bool }` — packed little-endian IEEE-754 `f32` overlapping `[W, 1000, 128]` 16 kHz / 100 Hz Log-Mel windows ready for external `CoreAI` (`pitch-fcpe`) or `ONNX Runtime` inference.
- `prepare_project_fcpe_job_bytes(bundle_path, use_clean_vocal) -> Result<FcpePreparedJobBytes, BridgeError>` (returns `0` windows when a fresh `tracker: "fcpe"` F0 cache with per-frame 360-bin posterior `aux` already matches the current WAV file stamps; extracts reference melody windows from `bgm_raw - bgm_inst` when present and active).
- `commit_project_fcpe_f0_bytes(bundle_path, use_clean_vocal, vocal_window_count, vocal_probs_f32_le, ref_window_count, ref_probs_f32_le) -> Result<(), BridgeError>` (decodes packed `[W, 1000, 360]` FCPE probability tensors via raised-cosine overlap stitching and 9-bin `local_argmax`, atomically writes v2 F0 caches tagged `tracker: "fcpe"` alongside optional `aux: [[soft_frequency_hz, raw_peak_prob, entropy_norm, octave_alt_ratio]]` for VoxTune v2.0, and invalidates any cached VoxTune/VoxGlue staging).

### `pitch-voxtune` Optional Neural Pitch-Curve Surface (Additive)
- `VoxTunePreparedJobBytes`: `{ window_count: u32, total_frames: u32, window_frames: u32, feature_dim: u32, controls_dim: u32, features_f32_le: Vec<u8>, controls_f32_le: Vec<u8>, used_clean_vocal_source: bool }` — packed little-endian IEEE-754 `f32` overlapping `[W, T_win, D]` (`D = 36` for `VoxTune v1.1`, `D = 40` for `VoxTune v1.2`, `D = 64` for `VoxTune v2.0` with FCPE posterior uncertainty, 4x-decimated dual-band `C1..C3` bass + percussion-suppressed `C3..C6` harmony chroma, harmonicity, concert tuning offset, and `10`-dim isolated reference stream) 100 Hz feature windows and `[1, 4]` expressive controls (`[pitch_amount, pitch_speed, high_note_support, vibrato_preserve]`) ready for external `CoreAI` (`pitch-voxtune`) or `ONNX Runtime` inference.
- `VoxTuneCurveInputBytes`: `{ window_count: u32, delta_cents_f32_le: Vec<u8>, note_boundary_probs_f32_le: Vec<u8>, note_center_delta_cents_f32_le: Vec<u8> }` — packed little-endian IEEE-754 `f32` `[W, T_win]` neural pitch predictions returned from `CoreAI` / `ONNX Runtime`.
- `prepare_project_voxtune_job_bytes(bundle_path, config, key_segments, use_clean_vocal) -> Result<VoxTunePreparedJobBytes, BridgeError>` (delegates to `prepare_project_voxtune_job_bytes_v2(..., 36, 1000, 200)` for `VoxTune v1.1` compatibility; returns `window_count == 0` when vocal polish is disabled or an identical neural curve is already committed in-process; reuses cached feature bytes across pitch-slider changes while refreshing `controls_f32_le`).
- `prepare_project_voxtune_job_bytes_with_dim(bundle_path, config, key_segments, use_clean_vocal, requested_feature_dim) -> Result<VoxTunePreparedJobBytes, BridgeError>` (additive multi-contract entrypoint accepting `requested_feature_dim` of `36` (`1000/200`), `40` (`1000/200`), or `64` (`4000/800`), rejecting other values with `InvalidArgument`).
- `prepare_project_voxtune_job_bytes_v2(bundle_path, config, key_segments, use_clean_vocal, requested_feature_dim, requested_window_frames, requested_overlap_frames) -> Result<VoxTunePreparedJobBytes, BridgeError>` (full v2 contract entrypoint accepting `requested_feature_dim` in `{36, 40, 64}` and configurable `(window_frames >= 64, overlap_frames < window_frames)`, e.g. `(64, 4000, 800)` for `VoxTune v2.0` 40 s Hourglass Conformer-RoPE windows; rejects invalid dims/geometry with `InvalidArgument`).
- `commit_project_voxtune_curve_bytes(bundle_path, config, key_segments, use_clean_vocal, curves) -> Result<(), BridgeError>` (validates and Hann-stitches overlapping `[W, T_win]` predictions using cached or inferred `(window_frames, overlap_frames)` into the in-process vocal polish cache, bumps the VoxTune generation counter, and clears any cached VoxGlue staging so subsequent `render_project_vocal_polish` or `prepare_project_voxglue_job*` calls fuse the neural delta-cents curve with per-note manual `NoteEdit` overrides and resynthesize via 48 kHz HNM-PS v3.1; when `pitch-voxtune` is absent or fails, callers fall back seamlessly to pure-DSP `build_pitch_curve_v2`).
