# Singee Design System

Singee's UI unifies macOS 27 and iOS 27 around one semantic system while keeping each platform faithful to its own human interface conventions.

## 1. Core Principles

1. **Hybrid visual language**: Shell chrome (navigation, sidebars, `Form`/`List`/`Section` settings, project lists, and modal sheets) uses native macOS 27 / iOS 27 HIG controls, semantic system backgrounds, and default system glass materials. The studio stage (waveforms, level meters, faders, piano roll, and hero timer) uses custom Studio styling.
2. **Unified semantics, platform-native layout**: macOS and iOS share tokens, component roles, terminology, workflow steps, and feedback patterns. Page layout, navigation containers, and pointer vs. touch ergonomics follow each platform's native idioms.
3. **Strict shell vs. stage boundary**: `SingeeColor.stage*` surfaces (`stageCanvas`, `stageSurface`, `stageInset`, `stageBorder`, `stageDivider`) and `singeeStageSurface(_:)` are reserved exclusively for the studio stage. Never apply custom stage backgrounds, custom card borders, or drop shadows to shell settings, lists, or forms.
4. **Adaptive Light and Dark stage**: The studio stage adapts to both Light and Dark appearances via Asset Catalog color sets rather than locking the entire app to a dark-only palette.

## 2. Source of Truth

Code in `apps/Singee/Sources/Shared/DesignSystem/` is the single source of truth. Do not duplicate numeric token values in documentation or maintain external Figma specs.

- **Tokens**: `apps/Singee/Sources/Shared/DesignSystem/Tokens/` (`SingeeColor`, `SingeeSpacing`, `SingeeRadius`, `SingeeOpacity`, `SingeeTextRole` / `singeeTextStyle(_:)`, `singeeStageSurface(_:)`).
- **Color assets**: `apps/Singee/Resources/Assets.xcassets/AccentColor.colorset` and `apps/Singee/Resources/Assets.xcassets/Singee/*.colorset` (Light, Dark, and optional High Contrast variants).
- **Live gallery**: `apps/Singee/Sources/Shared/DesignSystem/DesignSystemGallery.swift` renders all tokens and components across Light/Dark, macOS/iOS, and maximum Dynamic Type (`#Preview`).
- **Companion guides**: [patterns.md](patterns.md) (feedback, capabilities, editor flow, navigation), [glossary.md](glossary.md) (canonical 7-language terms), and [l10n-keys.md](l10n-keys.md) (key naming and `L10N001`).

## 3. Color Semantics

| Token | Semantic Role | Constraints |
|---|---|---|
| `SingeeColor.brand` | Primary actions (`.buttonStyle(.singeePrimary)`), active selection, focus rings | Bound to `Color.accentColor` (`AccentColor.colorset`). Never leave `AccentColor` unset (system blue collides with `bgm`). Never use `brand` to identify audio tracks. |
| `SingeeColor.onBrand` | Foreground label/icon color inside `.singeePrimary` filled buttons | Light/Dark Asset Catalog pair clearing WCAG 4.5:1 over `brand` fills (white on dark-mode violet fell below 3:1). |
| `SingeeColor.onWarning` | Foreground label/icon color inside filled `warning` / orange active controls | Dark foreground clearing WCAG 4.5:1 over orange fills in both Light and Dark modes. |
| `SingeeColor.vocal` | Vocal track graphics (waveforms, meters, fader fills, track icons) | Reserved strictly for vocal track identity. Never apply as `.tint(...)` on generic buttons or shell navigation. |
| `SingeeColor.vocalText` | Vocal track text labels on light/dark backgrounds | Paired with `vocal` when rendering small text labels. |
| `SingeeColor.bgm` | Backing track graphics (waveforms, meters, fader fills, track icons) | Reserved strictly for backing/accompaniment track identity. Never apply as `.tint(...)` on generic buttons or shell controls. |
| `SingeeColor.bgmText` | Backing track text labels on light/dark backgrounds | Paired with `bgm` when rendering small text labels. |
| `SingeeColor.record` | Record transport (`SingeeRecordButtonStyle`), active recording indicator | System red (`Color.red`). Only `SingeeRecordButtonStyle` and active recording indicators may use `record`. |
| `SingeeColor.danger` / `SingeeColor.dangerText` | Destructive actions (`Button(role: .destructive)`), critical error fills (`danger`), and AA text labels (`dangerText`) | `danger` is system red (`Color.red`); use `dangerText` for small text and status badges to clear WCAG 4.5:1 on light surfaces. |
| `SingeeColor.success` / `SingeeColor.successText` | Positive status indicators (`success`) and AA text labels (`successText`) | Use `successText` for text and badges on translucent/light surfaces so green copy clears 4.5:1 contrast. |
| `SingeeColor.warning` / `SingeeColor.warningText` | Warning indicators/fills (`warning`) and AA text labels (`warningText`) | Use `warningText` for text and badges on light/dark backgrounds instead of raw system orange. |
| `SingeeColor.stage*` | Studio stage canvas, card surface, inset well, border, and divider | Stage-only (`DesignSystem/` and stage views). Forbidden in shell `Form`/`List` screens (`DS010`). |

Primary actions use `.buttonStyle(.singeePrimary)` (`brand` fill + `onBrand` foreground, `SingeeOpacity.disabled` when disabled, platform minimum hit target). Secondary actions use neutral `.bordered` button styling rather than borrowing track colors. Destructive actions use `Button(role: .destructive)`.

### WCAG Contrast Rationale

WCAG 2.2 AA requires at least **4.5:1** contrast for normal text and **3:1** for non-text graphics and UI components:

- Darkened Light Mode track graphics (`vocal`, `bgm`) ensure waveforms, faders, and track icons clear the 3:1 floor on light stage surfaces (the legacy cyan backing color fell below 3:1 on white).
- Separate text tokens (`vocalText`, `bgmText`) darken the Light Mode chroma further so track labels and inline readouts clear the 4.5:1 text threshold without dulling Dark Mode waveforms.
- Dedicated `onBrand` and `onWarning` foreground tokens ensure filled primary and active warning buttons clear the 4.5:1 text threshold in both Light and Dark modes (avoiding raw `Color.white` or `Color.black`).

## 4. Typography Roles

All text styles use `SingeeTextRole` via `.singeeTextStyle(_:)` in `DesignSystem/Tokens/`:

- **Shell roles** (`screenTitle`, `sectionTitle`, `body`, `bodyEmphasized`, `caption`, `captionEmphasized`, `footnote`): map directly to system SwiftUI text styles with full Dynamic Type scaling.
- **Stage roles** (`stageLabel`, `stageValue`, `heroTimer`): scale via `@ScaledMetric` and cap at `.xxLarge` inside the modifier so meter labels, timeline readouts, and the recording timer remain geometrically aligned at extreme accessibility sizes. Only `heroTimer` uses the `.rounded` font design.
- **Numeric stability**: Every fluctuating number (timers, dB meters, percentages, alignment milliseconds, pitch cents) must apply `.monospacedDigit()`.

## 5. Spacing, Radius, and Concentricity

- **Spacing**: All layout spacing and padding must use `SingeeSpacing` (`xxs`, `xs`, `s`, `m`, `l`, `xl`, `xxl`) on the 4pt grid defined in `DesignSystem/Tokens/`. Do not hardcode ad-hoc numeric spacing or padding constants.
- **Corner radii**: All rounded containers and controls must use `SingeeRadius` (`small`, `medium`, `large`) or `Capsule()`.
- **Concentric radii rule**: When nesting a rounded child inside a padded rounded container, compute the inner radius with `SingeeRadius.concentric(outer:padding:)` instead of guessing constants.
- **Stage drawing exception**: Fine geometry inside custom-drawn canvas waveforms, meters, and piano-roll notes may use pixel-level coordinates when annotated with `// ds-allow: <reason>`.

## 6. Accessibility Baseline

Singee treats **WCAG 2.2 AA** as a hard engineering floor:

1. **Contrast**: Text ≥ 4.5:1; graphics, icons, and interactive borders ≥ 3:1 across Light, Dark, and High Contrast appearances.
2. **Touch targets**: Every interactive element on iOS must provide at least a 44×44 pt hit target (`.contentShape(...)` + `frame(minWidth:minHeight:)`).
3. **Never rely on color alone**:
   - Tracks always pair color with an icon and localized label (`SingeeTrackLabel`: `mic.fill` for Vocal, `music.note` for Backing Track).
   - `SingeeRecordButtonStyle` morphs from a circle to a rounded square while recording.
   - `SingeeStatusBadge` pairs semantic color with capsule geometry and optional SF Symbols; clipping indicators change shape/label rather than tinting only.
4. **Motion and contrast preferences**: Respect `@Environment(\.accessibilityReduceMotion)` (replace spring transitions with opacity fades) and Increase Contrast.
5. **Adjustable custom controls**: Custom faders, timeline scrubbers, and piano-roll note controls must expose `accessibilityValue` and implement `accessibilityAdjustableAction` for VoiceOver / Switch Control stepping.
6. **Stable automation identifiers**: Shared wrapper components accept optional identifier parameters (`SingeeSheetAction(accessibilityIdentifier:)`, `SingeeSheetScaffold(cancelAccessibilityIdentifier:)`, `SingeeDisclosureDrawer(accessibilityIdentifier:)`, `SingeeInlineIssue(actionAccessibilityIdentifier:)`). Keep every existing `accessibilityIdentifier` unique on its interactive control.

## 7. Adding a New Component

1. Check `DesignSystem/Components/` and `DesignSystem/Feedback/` first—do not duplicate an existing pattern.
2. Consume only `SingeeColor`, `SingeeSpacing`, `SingeeRadius`, `SingeeOpacity`, and `SingeeTextRole`.
3. Keep `DesignSystem/` purely visual and presentational: never place `UserDefaults` keys, disk usage helpers, URLs, or business state inside `DesignSystem/`.
4. Support both macOS 27 and iOS 27; isolate platform idioms with `#if os(...)` only when HIG behavior genuinely differs (e.g., sheet action bars, pointer hover vs. 44pt touch target).
5. Verify WCAG AA contrast, Reduce Motion, Dynamic Type scaling, and VoiceOver labels/actions.
6. Add a live example to `DesignSystem/DesignSystemGallery.swift` and run `bash ops/check-design-system.sh --report` to confirm zero violations.

## 8. Design Gate (`ops/check-design-system.sh`)

`ops/check-design-system.sh` scans `apps/Singee/Sources/Shared/` (excluding `DesignSystem/Tokens/`, `DesignSystem/Components/`, `DesignSystem/Feedback/`, and `DesignSystem/DesignSystemGallery.swift`) plus `en.lproj/Localizable.strings`:

| Rule | Disallowed Pattern |
|---|---|
| `DS000` | Inline `// ds-allow` waiver missing a non-empty reason (`// ds-allow: <reason>`), or malformed `.strings` syntax |
| `DS001` | Literal `cornerRadius: <number>` or `.cornerRadius(<number>)` outside `DesignSystem` tokens/components |
| `DS002` | Hardcoded `.font(.system(size: ...))` or `Font.system(size: ...)` |
| `DS003` | Non-token `spacing: <number>` outside the `SingeeSpacing` scale |
| `DS004` | Non-token `.padding(<number>)` outside the `SingeeSpacing` scale |
| `DS005` | Raw `Color.white.opacity(...)`, `Color.black.opacity(...)`, or implicit `.white.opacity(...)` / `.black.opacity(...)` |
| `DS006` | Raw `Color(red:/white:/hue:/.sRGB/.displayP3)` or `.purple` |
| `DS007` | Deprecated `SingeePalette.*`, `studioCard(`, or `studioInset(` |
| `DS008` | Track colors (`vocal` / `bgm`) passed to `.tint(...)` |
| `DS009` | `.buttonStyle(.borderedProminent)` outside `DesignSystem` (use `.buttonStyle(.singeePrimary)`) |
| `DS010` | Stage tokens (`SingeeColor.stage*` or `.singeeStageSurface(...)`) used inside shell screens (`*SettingsView.swift`, `*ProjectList*.swift`, `*ProjectRow.swift`, `ModelPackSheet.swift`) |
| `L10N001` | Duplicate English string values across multiple keys in `en.lproj/Localizable.strings` |

- **Inline waivers**: Append `// ds-allow: <reason>` to a single line only for genuinely custom-drawn studio graphics geometry. A waiver without a concrete reason fails `DS000`.
- **Enforcement**: `make check-design-strict` (`--strict`, exit 1 on any violation) runs as part of `make check` and CI after `check-architecture`. `make check-design` runs non-blocking `--report` mode for local diagnostics.

## 9. Visual Screenshot Matrix vs. Hardware Acceptance

`ops/screenshot-matrix.sh` runs an `XCTest` native hosting harness (`NSWindow` + `NSHostingView` on macOS, `UIWindow` + `UIHostingController` with `traitOverrides` on iOS) over `PreviewFixtures` to generate visual review artifacts across:

- **Platforms**: macOS (`1280×820` `default` and `960×720` `compact`) and iOS (`402×874 @3x`, `default` and `.accessibility3`)
- **Appearances**: Light and Dark
- **Locales**: `en` and `zh-Hans`
- **Second layout axis**: macOS window width (`default` vs. `compact`) and iOS Dynamic Type (`default` vs. `ax3` with UIKit `preferredContentSizeCategory`)

The screenshot matrix produces human-reviewable comparison images only—never brittle pixel-equality assertions. Visual regression artifacts are completely separate from real-hardware / real-Apple-ML acceptance (`SINGEE_HARDWARE_ACCEPTANCE=1` in [live-hardware-acceptance.md](../architecture/live-hardware-acceptance.md)), and both must be reported independently.
