# Singee Localization Key Conventions

All UI copy spans all 7 shipped locales (`en`, `zh-Hans`, `zh-Hant`, `ja`, `ko`, `de`, `fr`) and is accessed through `L10n.tr(_:)` / `L10n.fmt(_:_:)` (`native/apple/Sources/SingeeAssets/SingeeLocalization.swift`), with `SingeeLocaleController` driving live in-app updates without restart.

Edit localization strings exclusively in the source catalogs under `tools/i18n/catalogs/` (`apple_shared.json`, `apple_mac.json`, `apple_ios.json`) and regenerate with `python3 tools/i18n/generate_i18n.py` — **never edit `Localizable.strings` directly**. The generator writes both byte-identical Apple bundles and CI enforces `python3 tools/i18n/generate_i18n.py --verify --check-only`:

- `apps/Singee/Resources/Localization/<lang>.lproj/Localizable.strings` (`Bundle.main`)
- `native/apple/Sources/SingeeAssets/Resources/<lang>.lproj/Localizable.strings` (`Bundle.module`, used by SwiftPM and `SingeeLocalizationTests`)

## 1. Functional Domain Namespaces

All shared keys are named by **functional domain**, not by screen file or platform:

| Domain Prefix | Owns | Examples |
|---|---|---|
| `action.*` | Generic reusable verbs and dialog buttons | `action.cancel`, `action.done`, `action.reset`, `action.save`, `action.export`, `action.undo`, `action.redo` |
| `common.*` | Shared nouns, appearance modes, language picker, generic labels | `common.appearance.system`, `common.language.system` |
| `editor.*` | Project editor sections, trim bar, A/B compare, vocal/accompaniment controls, export | `editor.section.playbackStage`, `editor.ab.compare`, `editor.optimize.action`, `editor.mix.title`, `editor.export.format_m4a` |
| `record.*` | Recording stage, transport, latency badges, live monitor / mic check, accompaniment modes | `record.title`, `record.mode.system_passthrough`, `record.mode.managed_mix_short`, `record.mic_check` |
| `settings.*` | Settings categories, studio defaults, device routing, calibration, storage, diagnostics | `settings.title`, `settings.section.general`, `settings.calibration.action`, `settings.default_polish_preset` |
| `stage.*` | Studio stage controls: waveforms, meters, faders, AI progress, manual note tuning piano roll | `stage.meter.clipped`, `stage.notes.title`, `stage.notes.analyzing`, `stage.ai.extracting_clean_vocal` |
| `feedback.*` | Tiered feedback copy: toasts, `SingeeIssue` titles/messages, recovery button titles, fatal alerts | `feedback.toast.project_renamed`, `feedback.issue.export_failed_detail`, `feedback.fatal.save_recording_detail` |
| `track.*` | Canonical audio track identities | `track.vocal`, `track.bgm`, `track.dry_vocal` |
| `preset.*` | Vocal polish presets | `preset.original`, `preset.natural`, `preset.pop_ktv`, `preset.studio`, `preset.warm_folk`, `preset.light_electro` |
| `models.*` | Model pack metadata, install/license states, license terms, pack errors | `models.title`, `models.action.download`, `models.status.ready`, `models.license.permissive` |
| `root.*` | Shared platform diagnostics & capabilities sheet (`RootView`) | `root.section.platform_core`, `root.label.ios_internal_capture`, `root.badge.uniffi_linked` |
| `shared.*` | Legacy cross-platform shared components (vinyl export, trim, waveform, model bundles, support links) | `shared.vinyl.export_done`, `shared.trim.start_label`, `shared.models.voxglue_bundle.name` |

### Formatting & Locale Parity Rules

1. Use lowercase `snake_case` dot-separated segments (use `camelCase` only where directly matching an enum `rawValue`, e.g., `editor.section.playbackStage`).
2. Positional format placeholders must use `{0}`, `{1}`, … matching `L10n.fmt`.
3. Every commit adding or modifying keys must update all 7 locales in `tools/i18n/catalogs/apple_*.json`, regenerate both bundles via `python3 tools/i18n/generate_i18n.py`, and verify with `python3 tools/i18n/generate_i18n.py --verify --check-only`, `plutil -lint`, `make check-design-strict`, and `swift test --package-path native/apple --filter SingeeLocalizationTests`.
4. Always use Traditional `錄製` (never Simplified `錄制`) in `zh-Hant`.

## 2. Platform Prefix Rule (`mac.*` / `ios.*`)

Platform prefixes (`mac.*` and `ios.*`) are **forbidden** for shared concepts, errors, presets, actions, or editor controls.

Reserve `mac.*` or `ios.*` strictly for copy that describes genuinely platform-exclusive behavior, OS navigation paths, or hardware interactions:

- **Allowed `mac.*`**: `Move to Trash` (`mac.projects.action.move_to_trash`), `System Settings → Privacy & Security → Microphone`, `CATap` / third-party app tap controls, live ear-return monitor FX, speaker-to-mic acoustic calibration.
- **Allowed `ios.*`**: `Files → On My iPhone → Singee → …`, `Settings → Privacy & Security → Microphone`, `ScreenCaptureKit` system audio capture (backed by the legacy `replaykitBroadcast` capability enum case), `Delete Project` (`ios.projects.action.delete_project`).
- **Forbidden**: separate `mac.*` vs. `ios.*` keys for identical shared errors, actions, presets, or track names.

## 3. Duplicate Prevention (`L10N001`)

`ops/check-design-system.sh` enforces rule **`L10N001`** as part of `make check-design-strict` (`make check` and CI): it scans `apps/Singee/Resources/Localization/en.lproj/Localizable.strings` and fails if any English string value is mapped to more than one key.

- **Current baseline**: `L10N001 = 0` across all 7 locales (wave 2 consolidated 115 legacy duplicate groups into canonical domain keys).
- **Adding new keys**: Reuse existing canonical keys whenever meaning matches. Never introduce a new key whose English value duplicates an existing key in `en.lproj/Localizable.strings`.
- **Homograph edge cases**: If two genuinely distinct UI meanings share identical English spelling yet require different translations or scopes (for example, `track.vocal` vs. `editor.section.vocal`, or `preset.original` vs. `record.track.original`), give each a distinct, clear English label documented in [glossary.md](glossary.md).
