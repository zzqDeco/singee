# Singee Terminology Glossary

Canonical product terminology across all 7 supported locales (`en`, `zh-Hans`, `zh-Hant`, `ja`, `ko`, `de`, `fr`), matching the post-wave-2 consolidated keys in `apps/Singee/Resources/Localization/*.lproj/Localizable.strings` (and byte-identical `native/apple/Sources/SingeeAssets/Resources/*.lproj/Localizable.strings`).

## 1. Canonical Terms Table

| Concept | Shipped Key | `en` | `zh-Hans` | `zh-Hant` | `ja` | `ko` | `de` | `fr` | Notes / Don't-use Variants |
|---|---|---|---|---|---|---|---|---|---|
| **Vocal** | `track.vocal` | Vocal | 人声 | 人聲 | ボーカル | 보컬 | Gesang | Voix | Avoid `de: Stimme` for track labels (`Gesang` is the musical vocal track). |
| **Backing Track (Accompaniment)** | `track.bgm` | Backing Track | 伴奏 | 伴奏 | 伴奏 | 반주 | Begleitung | Accompagnement | Editor section header uses `editor.section.accompaniment` (`Accompaniment`). |
| **Dry Vocal** | `track.dry_vocal` | Dry Vocal | 人声干声 | 人聲乾聲 | ドライボーカル | 드라이 보컬 | Trockene Stimme | Voix sèche | Distinct from `record.mode.vocal_only_short` (`Dry Vocal Only` / `纯干声`) and `editor.ab.comparing` (`Dry Active` / `原声对比中`). |
| **Project** | `nav.projects` | Projects | 作品 | 作品 | プロジェクト | 프로젝트 | Projekte | Projets | Singular: `Project` / `作品` / `作品` / `プロジェクト` / `프로젝트` / `Projekt` / `Projet`. |
| **Recording / Take** | `record.title` | Record | 录音 | 錄音 | 録音 | 녹음 | Aufnahme | Enregistrer | Noun "Recording": `Recording` / `录音` / `錄音` / `録音` / `녹음` / `Aufnahme` / `Enregistrement`. Always use Traditional `錄製` (never Simplified `錄制`) in `zh-Hant`. |
| **Playback** | `editor.section.playbackStage` | Playback | 播放 | 播放 | 再生 | 재생 | Wiedergabe | Lecture | Editor section 1 header (replaces legacy `Playback Stage` / `回放舞台`). |
| **Smart Optimize (section)** | `editor.section.quickOptimize` | Smart Optimize | 智能优化 | 智能優化 | スマート最適化 | 스마트 최적화 | Smart-Optimierung | Optimisation intelligente | Editor section 2 header (distinct from button action `editor.optimize.action`). |
| **One-Tap Optimize (button)** | `editor.optimize.action` | One-Tap Optimize | 一键优化 | 一鍵優化 | ワンタップ最適化 | 원탭 최적화 | 1-Klick-Optimierung | Optimiser en un clic | Button CTA inside Smart Optimize section; avoid `一括最適化` in `ja`. |
| **Pitch Correction / Tuning** | `editor.pitch_correction.title` | Pitch Correction | 修音风格 | 修音風格 | ピッチ補正 | 음정 보정 | Tonhöhenkorrektur | Correction de hauteur | Default preset setting uses `settings.default_polish_preset`. |
| **Note Editing** | `editor.note_editing.action` | Edit Notes | 微调音符 | 微調音符 | ノート編集 | 음표 편집 | Noten bearbeiten | Éditer les notes | Sheet title: `stage.notes.title` (`Manual Note Tuning` / `手动微调音符` / `手動微調音符` / `手動ノート補正` / `수동 음표 보정` / `Manuelle Notenkorrektur` / `Ajustement manuel des notes`). |
| **Vocal Polish Preset** | `settings.default_polish_preset` | Default Pitch Correction Preset | 一键优化默认修音风格 | 一鍵優化預設修音風格 | ワンタップ最適化の既定ピッチ補正プリセット | 원탭 최적화 기본 음정 보정 프리셋 | Standard-Korrektur-Preset | Préréglage de correction par défaut | Keep `Preset` wording consistent across locales (do not alternate `Preset` vs `Style`). |
| **Preset: Original** | `preset.original` | Original | 原声 | 原聲 | 原音 | 원음 | Original | Original | Distinct from `record.track.original` (`Original Track` / `原曲`). |
| **Preset: Natural** | `preset.natural` | Natural | 自然微修 | 自然微修 | ナチュラル微補正 | 자연스러운 보정 | Natürlich dezent | Naturel subtil | Canonical preset label. |
| **Preset: Pop KTV** | `preset.pop_ktv` | Pop KTV | 流行 KTV | 流行 KTV | ポップ KTV | 팝 KTV | Pop-KTV | Pop KTV | Canonical preset label. |
| **Preset: Studio** | `preset.studio` | Studio | 录音棚 | 錄音棚 | スタジオ | 스튜디오 | Studio | Studio | Settings tab/section uses `settings.section.studio_audio` (`Studio & Audio` / `录音室与音频`). |
| **Preset: Warm Folk** | `preset.warm_folk` | Warm Folk | 温暖民谣 | 溫暖民謠 | ウォームフォーク | 따뜻한 포크 | Warmer Folk | Folk chaleureux | Canonical preset label. |
| **Preset: Light Electro** | `preset.light_electro` | Light Electro | 轻电音 | 輕電音 | ライトエレクトロ | 라이트 일렉트로 | Leichter Elektro | Électro léger | Canonical preset label. |
| **Model Pack** | `models.title` | Offline AI Models | 离线 AI 模型 | 離線 AI 模型 | オフライン AI モデル | 오프라인 AI 모델 | Offline-KI-Modelle | Modèles IA hors ligne | Management sheet title uses `models.sheet_title` (`Manage Offline AI Models` / `离线 AI 模型管理`). |
| **System Passthrough** | `record.mode.system_passthrough` | System Passthrough | 系统直通 | 系統直通 | システムパススルー | 시스템 패스스루 | System-Passthrough | Pass-through système | Avoid `システムスルー` (`ja`) and `Relais système` (`fr`). |
| **Managed Live Mix** | `record.mode.managed_mix_short` | Managed Mix | 接管调音 | 接管調音 | マネージドミックス | 관리형 믹스 | Verwalteter Mix | Mixage géré | Avoid `Gesteuerter Mix` / `제어 믹스` / `管理ミックス`. |
| **Monitor** | `mac.record.transport.monitor_toggle` | Live Monitor | 耳返监听 | 耳返監聽 | モニター（耳返し） | 실시간 모니터 | Live-Monitoring | Retour casque | On iOS (`supportsLiveMonitoring == false`), pre-record level check uses `record.mic_check` (`Mic Check` / `试麦`). |
| **Export** | `action.export` | Export | 导出 | 匯出 | 書き出し | 내보내기 | Exportieren | Exporter | Editor section 5 header uses `editor.section.export` (`Export Options`). |
| **Mix** | `editor.mix.title` | Levels & Alignment | 音量与对齐 | 音量與對齊 | 音量とアライメント | 음량 및 정렬 | Pegel & Ausrichtung | Niveaux et alignement | Avoid `タイミング調整` / `싱크 정렬` / `Synchronisierung` drift. |
| **Latency** | `mac.latency.pending` | Latency pending | 延迟待检测 | 延遲待檢測 | 遅延未測定 | 지연 측정 대기 | Latenz ausstehend | Latence en attente | Used in `{0} ms · Ultra-Low / Low / Elevated Latency`. |
| **Calibrate** | `settings.calibration.action` | Calibrate… | 声学标定… | 聲學標定… | キャリブレーション… | 음향 보정… | Kalibrieren… | Calibrer… | Avoid `采样标定…` / `音響測定…` / `보정하기…`. |
| **A/B Compare** | `editor.ab.compare` | Compare Dry | 对比原声 | 對比原聲 | 原音と比較 | 원음 비교 | Original vergleichen | Comparer brut | Active state: `editor.ab.comparing` (`Dry Active` / `原声对比中` / `原聲對比中` / `原音比較中` / `원음 비교 중` / `Original aktiv` / `Brut actif`). |
| **Cancel** | `action.cancel` | Cancel | 取消 | 取消 | キャンセル | 취소 | Abbrechen | Annuler | Model download cancel uses `models.action.cancel_download` (`Cancel Download` / `取消下载`). |
| **Done** | `action.done` | Done | 完成 | 完成 | 完了 | 완료 | Fertig | Terminé | Canonical completion action. |
| **Reset** | `action.reset` | Reset | 重置 | 重置 | リセット | 초기화 | Zurücksetzen | Réinitialiser | Avoid `归零` / `歸零` / `Zéro` / `重設`. |
| **Save** | `action.save` | Save | 保存 | 儲存 | 保存 | 저장 | Sichern | Enregistrer | In `fr`, `Enregistrer` also translates "Record", so label buttons unambiguously by context. |
| **Delete** | `ios.projects.action.delete_project` / `mac.projects.action.move_to_trash` | Delete Project / Move to Trash | 删除作品 / 移至废纸篓 | 刪除作品 / 移至廢紙簍 | プロジェクトを削除 / ゴミ箱に入れる | 프로젝트 삭제 / 휴지통으로 이동 | Projekt löschen / In den Papierkorb legen | Supprimer le projet / Placer dans la corbeille | Platform HIG distinction: macOS Finder uses `Move to Trash`; iOS uses `Delete Project`. |
| **Rename** | `editor.project.rename_title` | Rename Project | 重命名作品 | 重命名作品 | プロジェクト名を変更 | 프로젝트 이름 변경 | Projekt umbenennen | Renommer le projet | Action menu items: `ios.projects.action.rename` (`Rename`), `mac.projects.action.rename` (`Rename…`). |

## 2. Wave-2 Consolidation Status

Wave 2 (`ui/l10n-keys`) resolved all 20 terminology inconsistencies identified in the pre-wave-1 audit:

- **Duplicate English values (`L10N001`)**: reduced from 115 duplicate groups (136 violations across 1,026 keys) to **0**, enforced blocking via `make check-design-strict`.
- **Traditional Chinese (`zh-Hant`) consistency**: all 43 Simplified `錄制` strings updated to Traditional `錄製` (0 remaining).
- **Homograph splits**: `action.cancel` vs. `models.action.cancel_download`, `track.dry_vocal` vs. `record.mode.vocal_only_short` vs. `editor.ab.comparing`, `preset.original` vs. `record.track.original`, `preset.studio` vs. `settings.section.studio_audio`, `stage.notes.mode_auto` vs. `editor.key.auto_label`, and `models.title` vs. `models.sheet_title`.
- **Editor section copy polish (wave 3)**: `editor.section.playbackStage` updated to `Playback` / `播放`, and `editor.section.quickOptimize` aligned to `Smart Optimize` / `智能优化` (distinct from button label `editor.optimize.action` = `One-Tap Optimize` / `一键优化`).
- **Bundle sync**: `apps/Singee/Resources/Localization/*.lproj/Localizable.strings` (`Bundle.main`) and `native/apple/Sources/SingeeAssets/Resources/*.lproj/Localizable.strings` (`Bundle.module`) are kept byte-identical across all 7 locales.
