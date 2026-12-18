# Third-Party Notices

This file lists third-party open-source dependencies compiled into or distributed with Singee's core binaries. All core dependencies must remain compatible with the repository's Apache-2.0 license and Apple App Store distribution (no GPL/AGPL dependencies).

| Component | Purpose | License | Status |
| :--- | :--- | :--- | :--- |
| `uniffi` | Rust <-> Swift control-plane binding generator | MPL-2.0 | Planned / Workspace |
| `rtrb` | Lock-free wait-free SPSC ring buffer | MIT OR Apache-2.0 | Planned (Phase 1) |
| `signalsmith-stretch` | DSP pitch shifting with formant preservation | MIT | Planned (Phase 2) |

Update this table whenever adding or removing a core dependency; `deny.toml` enforces license compliance via `cargo-deny`.
