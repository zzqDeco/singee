# Singee UI Patterns and Navigation

This document defines the shared interaction, feedback, capability-gating, editor, and navigation patterns across macOS 27 and iOS 27. For tokens and visual rules, see [README.md](README.md).

## 1. Four-Tier Feedback Model

All user-facing feedback routes through `SingeeFeedbackCenter` in `DesignSystem/Feedback/` (`SingeeToast`, `SingeeIssue`, `SingeeFatalAlert`), replacing the legacy `bannerMessage` / `bannerIsError` strings.

| Tier | Component | Behavior & Dismissal | When to Use | Singee Examples |
|---|---|---|---|---|
| **1. Toast** | `SingeeToast` via `singeeToastHost(_:)` | Non-blocking floating capsule (`.info` or `.success`), auto-dismisses after 2.5s; supports tap/dismiss | Confirmation of completed background or user actions that need no follow-up | Export completed; project renamed; model pack license accepted; switched to cached instrumental; iOS audio session interrupted cleanly with take safely saved |
| **2. Inline Issue** | `SingeeInlineIssue` bound to `SingeeIssue` | Persistent contextual banner inside the affected screen/section, deduplicated by stable `id`, paired with a `SingeeRecoveryAction` button (supports optional `actionAccessibilityIdentifier`) | Recoverable warnings or errors where the user can fix state in place | Mic permission denied (`openSystemPrivacy(.microphone)`); system tap audio silent (`openSystemPrivacy(.audioCapture)`); optional model pack missing/unaccepted (`downloadModelPack(id:)`); audio input/output device unplugged (`reconnectAudioDevice`); transient save/export/AI failure (`retry(token:)`) |
| **3. Confirmation** | iOS `confirmationDialog`; macOS `.alert` with destructive role | Modal decision interrupting before an irreversible or high-impact change | Destructive actions or discarding unsaved work | Delete project (Move to Trash on macOS, Delete Project on iOS); remove downloaded model pack; reset all manual note edits |
| **4. Fatal Alert** | `SingeeFatalAlert` via `singeeFatalAlertHost(_:)` | Blocking modal `.alert` requiring explicit user acknowledgment | Unrecoverable runtime interruption where active capture or core state could not continue | Recording unexpectedly aborted due to audio engine failure, hardware disconnect mid-take without recovery, or unrecoverable disk write error |

### Recovery Action Mapping

`SingeeRecoveryAction` ensures every Tier 2 issue offers a direct path forward rather than dead-end error text:

- `.openSettings` / `.openSystemPrivacy(SingeePrivacyPane)` — jumps directly to app Settings or macOS/iOS Privacy & Security (`.microphone`, `.screenCapture`, `.audioCapture`).
- `.downloadModelPack(id:)` — opens or triggers the missing optional pack flow in Model Packs.
- `.reconnectAudioDevice` — refreshes Core Audio routes and devices.
- `.retry(token:)` — retries the failed operation cleanly.

## 2. Empty and Loading States

- **Empty states**: Always use `SingeeEmptyState` (wrapping `ContentUnavailableView`) with a concise title, SF Symbol, short explanation, and a single primary recovery button when actionable. Examples:
  - Empty project library → prompt to switch to `Record`.
  - Empty search results → `ContentUnavailableView.search` / clear search action.
  - macOS unselected project detail pane → prompt to pick a take from the list.
  - Missing microphone/output device → paired with `SingeeInlineIssue` recovery.
- **Loading & AI pipelines**:
  - Multi-stage offline AI workflows (Stem Separation → Clean Vocal Extraction → Pitch & Polish) render `AIStageStepperBar` with deterministic progress (`0–100%`) and a visible Cancel button.
  - Indeterminate analysis (such as pitch segmentation when opening Manual Note Tuning) shows a centered `ProgressView` with localized stage text (`stage.notes.analyzing`) and never blocks navigation dismissal.

## 3. Capability-Gated UI

Per [`AGENTS.md`](../../AGENTS.md), `PlatformCapabilities` and `AppleMLCapabilities` returned by the core bridge are authoritative:

1. **Hide unsupported features completely**: Never render disabled placeholders, grayed-out toggles, or "not available on iOS" badges implying unsupported features exist.
   - Example: iOS has `supportsLiveMonitoring == false` and `supportsProcessTap == false`, so `IOSRecordView` omits macOS ear-return tuning and third-party app tap/mute controls while surfacing only `store.availableModes` (`replaykitBroadcast` — presented as System Audio Capture backed by iOS 27 `ScreenCaptureKit` — `filePlayback`, and `externalMixVocalOnly`).
   - Example: macOS `RecordView` renders only modes present in `PlatformCapabilities.supportedAccompanimentModes` and locks mode/device switching while actively recording.
2. **Core recording independence**: When `supportsCoreAI == false` or zero model packs are installed, hide or omit optional AI model pack settings (`Offline AI`) without disabling recording, monitoring, mixing, or exporting.
3. **Non-destructive project preservation**: Removing a model pack or disabling AI features must never hide, block, or corrupt previously saved `.singee` projects.

## 4. Editor Structure and Progressive Disclosure

Both macOS and iOS share a single unified project editor organized into the 5 canonical sections defined by `SingeeEditorSection`:

```text
playbackStage ─► quickOptimize ─► vocal ─► accompaniment ─► export
```

| Order | Section (`SingeeEditorSection`) | Section Title (`en` / `zh-Hans`) | Default Surface (Simple) | Progressive Disclosure (`SingeeDisclosureDrawer` / Sheet) |
|---|---|---|---|---|
| 1 | `playbackStage` | `Playback` / `播放` | Multi-track waveform timeline, play/pause/stop, elapsed/total time, A/B dry compare pill, Trim toggle | Inline trim range bar (`Set Start`, `Set End`, `Preview`, `Reset`) |
| 2 | `quickOptimize` | `Smart Optimize` / `智能优化` | `One-Tap Optimize` (`.buttonStyle(.singeePrimary)`) bar (or `AIStageStepperBar` with Cancel while active) | — |
| 3 | `vocal` | `Vocal Controls` / `人声` | Pitch Correction preset grid (`Original` + 5 presets), Key/Scale menu, `Edit Notes` sheet trigger, Vocal track mute/solo/gain fader | `SingeeDisclosureDrawer`: 7 fine-tune sliders (`Pitch Amount`, `Pitch Speed`, `High-Note Support`, `Room Clarity`, `Clarity`, `Reverb`, `Mix Glue`), Raw vs. AI-Cleaned vocal source switch, standalone Clean Vocal Extraction |
| 4 | `accompaniment` | `Accompaniment` / `伴奏` | Backing track mute/solo/gain fader, Smart Align trigger & ms readout (hidden for vocal-only projects) | `SingeeDisclosureDrawer`: manual alignment nudges (`±100`, `±10`, `±1` ms), alignment fader (`±ms`), wide-range toggle, Original Vocal Mix slider (when stem-separated), standalone Backing Vocal Removal |
| 5 | `export` | `Export Options` / `导出` | Primary Export action (`.buttonStyle(.singeePrimary)`) + format selector (plus persistent toolbar export shortcut on both macOS and iOS) | Spinning Vinyl Video (`MP4`) export sheet with cover art and preview |

### macOS Wide-Screen Inspector Variant

On narrow macOS windows and all iOS screens, the 5 sections stack vertically in a single scroll flow. On wide macOS windows, `vocal` and `accompaniment` may sit in a trailing inspector column beside `playbackStage` and `quickOptimize`, keeping the same section order, titles, and progressive disclosure rules.

## 5. Navigation Map (macOS vs. iOS)

| Area | macOS (`MacMainView` + `Settings` Scene) | iOS (`IOSMainView`) |
|---|---|---|
| **Top-level shell** | `NavigationSplitView` sidebar with 2 workspace tabs: `Record` (`⌘1`) and `Projects` (`⌘2`); sidebar footer shows live round-trip latency badge and `SettingsLink` (`⌘,`) | Native `TabView` with 3 tabs: `Record`, `Projects`, and `Settings` (with pending-license count badge) |
| **Record** | `RecordView`: top context pills (input/output device menus, latency badge, mode segmented picker), mode context strip (system app tap selector or file loader), single priority `SingeeInlineIssue` strip, centered hero timer + dual-lane waveform, bottom transport bar with ear-monitor toggle & FX popover | `IOSRecordView`: top audio route pill + mode menu (`System Capture` / `Import Track` / `Dry Vocal Only`), mode context strip, hero timer + live waveform, bottom transport bar (`Mic Check`, centered `SingeeRecordButtonStyle`, contextual `Backing Volume` button) |
| **Projects & Editor** | Master-detail workspace (`MixExportView` split into `Mac/Editor/*`): searchable project list on the left, unified 5-section editor on the right with header Export / Vinyl Video actions | `NavigationStack` (`IOSProjectsView` split into `iOS/Editor/*`): searchable take list at root pushing the single-screen 5-section editor subpage with top-right Export button and overflow menu |
| **Settings** | Dedicated `Settings` scene (`MacSettingsView`) with 4 toolbar tabs: `General`, `Studio`, `Offline AI` (capability-gated via `store.supportsCoreAI`), `About` (contains storage/support and launches the `RootView` diagnostics sheet) | `NavigationStack` + inset-grouped `List` (`IOSSettingsView`) pushing subpages: `General`, `Studio & Audio`, `Offline Studio AI` (capability-gated via `store.supportsCoreAI`), and `About` (Storage, Support, and `RootView` diagnostics) |
| **Modal sheets** | `SingeeSheetScaffold`: Model Packs (`ModelPackSheet`), Manual Note Tuning (`NoteTuningSheet`), Speaker-to-Mic Calibration (`SpeakerCalibrationSheet`), Vinyl Video Export | `SingeeSheetScaffold`: Model Packs, Manual Note Tuning, Export & Share (Audio / Vinyl Video), Backing Monitor Volume |
