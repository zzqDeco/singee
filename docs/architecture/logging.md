# Structured Logging and Privacy

- **Never log from real-time audio threads** (`SingeeRT` or Rust RT callbacks).
- Control-plane and background threads emit one JSON line per event via `singee-core-shared::observability`.
- Common allowlisted fields: `timestamp_ns`, `level`, `component`, `event_action`, `event_outcome`, `duration_ns` (integer nanoseconds), opaque IDs (`session_id`, `project_id`, `take_id`), numeric audio metrics (`sample_rate_hz`, `buffer_frames`, `latency_ms`, `dropped_frames`), and owned safe error codes.
- **Strictly redacted / forbidden**: raw PCM audio, user filesystem paths, song titles, lyrics text, external application display names or bundle IDs (use SHA-256 prefixes when correlation is needed), credentials, and unrestricted third-party error strings.
- Local logs write under `.runtime/` (development) or the platform cache container with bounded rotation.
