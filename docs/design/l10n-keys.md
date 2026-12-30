# Singee Localization Key Conventions

All UI copy lives in `apps/Singee/Resources/Localization/<lang>.lproj/Localizable.strings` across all 7 shipped locales (`en`, `zh-Hans`, `zh-Hant`, `ja`, `ko`, `de`, `fr`) and is accessed through `L10n.tr(_:)` / `L10n.fmt(_:_:)`.

## 1. Functional Domain Namespaces

New and migrated keys must be named by **functional domain**, not by screen file or platform:

| Domain Prefix | Owns | Examples |
|---|---|---|
| `action.*` | Generic reusable verbs and dialog buttons | `action.cancel`, `action.done`, `action.reset`, `action.save`, `action.delete`, `action.rename`, `action.retry`, `action.open_settings` |
| `common.*` | Shared nouns, appearance modes, language picker, generic labels | `common.appearance.system`, `common.language.system` |
| `editor.*` | Project editor sections, trim bar, A/B compare, vocal/accompaniment controls, export | `editor.section.playbackStage`, `editor.trim.done`, `editor.ab.compare`, `editor.export.action` |
| `record.*` | Recording stage, transport, latency badges, live monitor / mic check, accompaniment modes | `record.mode.system_passthrough`, `record.latency.ultra_low`, `record.transport.start` |
| `settings.*` | Settings categories, studio defaults, device routing, calibration, storage, diagnostics | `settings.section.general`, `settings.calibration.action`, `settings.storage.title` |
| `stage.*` | Studio stage controls: waveforms, meters, faders, manual note tuning piano roll | `stage.meter.clipped`, `stage.notes.title`, `stage.notes.analyzing` |
| `feedback.*` | Tiered feedback copy: toasts, `SingeeIssue` titles/messages, recovery button titles, fatal alerts | `feedback.toast.project_renamed`, `feedback.issue.mic_permission_denied`, `feedback.recovery.open_settings` |
| `track.*` | Canonical audio track identities | `track.vocal`, `track.bgm`, `track.dry_vocal` |
| `preset.*` | Vocal polish presets | `preset.original`, `preset.natural`, `preset.pop_ktv`, `preset.studio`, `preset.warm_folk`, `preset.light_electro` |
| `models.*` | Model pack metadata, install/license states, license terms, pack errors | `models.pack.denoise_dfnet3.name`, `models.status.ready`, `models.error.checksum_mismatch` |

### Formatting & Locale Parity Rules

1. Use lowercase `snake_case` dot-separated segments (use `camelCase` only where directly matching an enum `rawValue`, e.g., `editor.section.playbackStage`).
2. Positional format placeholders must use `{0}`, `{1}`, … matching `L10n.fmt` (`native/apple/Sources/SingeeAssets/SingeeLocalization.swift`), with `SingeeLocaleController` driving live in-app updates without restart.
3. Every commit adding or modifying keys must update all 7 `.lproj/Localizable.strings` files in lockstep so missing/extra key counts stay `0`.
4. During parallel wave 0–1 branches, append new keys to the **end** of each `Localizable.strings` under a `/* <branch-name> */` comment; do not delete or rename legacy keys until wave 2 consolidation.

## 2. Platform Prefix Rule (`mac.*` / `ios.*`)

Platform prefixes (`mac.*` and `ios.*`) are **forbidden** for shared concepts, errors, presets, actions, or editor controls.

Reserve `mac.*` or `ios.*` strictly for copy that describes genuinely platform-exclusive behavior, OS navigation paths, or hardware interactions:

- **Allowed `mac.*`**: `Move to Trash` (Finder Trash vs. iOS Delete), `System Settings → Privacy & Security → Microphone`, `CATap` / third-party app tap controls, live ear-return monitor FX, speaker-to-mic acoustic calibration.
- **Allowed `ios.*`**: `Files → On My iPhone → Singee → …`, `Settings → Privacy & Security → Microphone`, `ScreenCaptureKit` system audio capture (backed by the legacy `replaykitBroadcast` capability enum case), pre-record `Mic Check`.
- **Forbidden**: separate `mac.err.mix_save_failed` vs. `ios.error.save_mix_failed`, `mac.common.cancel` vs. `ios.common.cancel`, or `mac.polish.preset.*` vs. `ios.polish.preset.*`.

## 3. Duplicate Prevention (`L10N001`)

`ops/check-design-system.sh` enforces rule **`L10N001`**: it scans `apps/Singee/Resources/Localization/en.lproj/Localizable.strings` and flags any English string value mapped to more than one key.

- **Current baseline**: Pre-wave-1 `en.lproj/Localizable.strings` has 994 keys across 7 locales containing 114 duplicate English value groups (247 keys total, 67 groups with non-English translation drift) from legacy `mac.*` / `ios.*` / `shared.*` splits.
- **Wave 0–1 rule**: Reuse existing canonical keys or introduce a single domain key. Never add a new key whose English value duplicates an existing key in `en.lproj/Localizable.strings`.
- **Wave 2 rule**: Consolidate all 114 legacy duplicate groups into canonical domain keys (resolving the translation drifts listed in [glossary.md](glossary.md)) and remove legacy `mac.*` / `ios.*` duplicates, bringing `L10N001` violations to `0` before enabling `--strict` in CI.
- **Homograph edge cases**: If two genuinely distinct UI meanings share identical English spelling yet require different translations in another language (for example, `"Record"` noun vs. verb, or `"Studio"` preset vs. settings tab), disambiguate the English wording where possible or keep separate keys only with an explicit justification documented in [glossary.md](glossary.md).
