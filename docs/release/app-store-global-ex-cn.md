# Singee Global App Store Release Playbook (Ex-Mainland China / 174 Territories)

This playbook documents the exact App Store Connect configuration, release checklist, 7-language store metadata, and App Review notes for releasing **Singee** (`dev.singee.app`) as a **100% Free, Universal (iOS 27 + iPadOS 27 + macOS 27)** app in **all 174 territories outside Mainland China (`CHN`)**.

---

## 1. Locked Release Decisions

| Parameter | Setting |
| :--- | :--- |
| **Bundle Identifier (Universal)** | `dev.singee.app` (shared across iOS, iPadOS, and macOS — single App Store page) |
| **Pricing & Business Model** | **Free ($0.00)**, zero IAP, zero subscriptions, zero ads |
| **Territories** | **174 / 175**: Select all territories, **uncheck ONLY `China mainland (CHN)`** (keeps Hong Kong, Macau, Taiwan, Singapore, Japan, Korea, US, EU, UK, CA, AU, etc.) |
| **Supported Languages (7)** | `en`, `zh-Hans`, `zh-Hant`, `ja`, `ko`, `fr`, `de` |
| **Privacy Nutrition Label** | **Data Not Collected** (`PrivacyInfo.xcprivacy` bundled; `NSPrivacyTracking = false`) |
| **Export Compliance** | `ITSAppUsesNonExemptEncryption = NO` (standard OS HTTPS/TLS only) |
| **EU Digital Services Act (DSA)** | Declare **Non-Trader** under *Business → Compliance* (applicable for free, non-commercial open-source distribution) |
| **Privacy Policy URL** | `https://zzqdeco.github.io/singee/privacy.html` (source: `docs/site/privacy.html`) |
| **Support URL** | `https://zzqdeco.github.io/singee/support.html` (source: `docs/site/support.html`) |
| **Optional Model Packs Host** | GitHub Releases `model-packs-v1` (`https://github.com/zzqDeco/singee/releases/download/model-packs-v1/<pack>-<ver>-coreai.tar.gz`) |
| **macOS Distribution Profiles** | Mac App Store (`Resources/macOS/Singee.entitlements`, `app-sandbox = true`) + optional Developer ID Direct DMG (`Resources/macOS/SingeeDirect.entitlements`) |

> **Xcode 27 Beta vs RC Gate**: Builds archived with an Xcode beta seed (such as `27A5252f`) can be uploaded to **TestFlight** and signed/notarized for **macOS Developer ID Direct Distribution** immediately. Final **"Submit for Review"** to the public App Store requires archiving with the **Xcode 27 RC / Release** build once Apple opens OS 27 submissions.

---

## 2. Step-by-Step Launch Checklist

### A. Publish Privacy & Support Pages (GitHub Pages)
1. Enable GitHub Pages on `zzqDeco/singee` serving `docs/site/` (or deploy `docs/site/` via a Pages workflow).
2. Verify both URLs return HTTP 200 publicly without login:
   - `https://zzqdeco.github.io/singee/privacy.html`
   - `https://zzqdeco.github.io/singee/support.html`

### B. Publish Optional CoreAI Model Packs to GitHub Releases (`model-packs-v1`)
1. Package verified local CoreAI `.aimodel` packs:
   ```bash
   python3 ops/package-model-packs.py
   ```
2. Upload the `.tar.gz` archives to tag `model-packs-v1` using the printed `gh release create` command.
3. *(Recommended)* Pin the printed `canonical_model_sha256` strings into `ModelPackCatalog.all` in `native/apple/Sources/SingeeAssets/ModelPackManager.swift` before cutting the final RC tag.

### C. Configure App Store Connect (`dev.singee.app`)
1. **Certificates, Identifiers & Profiles** (`developer.apple.com`):
   - Register App ID **`dev.singee.app`** (Explicit, same ID for iOS & macOS).
   - Enable **Apple Distribution** certificate in Xcode → Settings → Accounts (your newly approved Apple Developer Program team).
2. **Create App Record** (`appstoreconnect.apple.com`):
   - Platform: check **iOS** (and add **macOS** under the same App record once created for Universal distribution).
   - Name: `Singee` (or `Singee: Vocal Studio` if `Singee` is taken in the primary locale).
   - Primary Language: `English (U.S.)`, Bundle ID: `dev.singee.app`, SKU: `singee-universal-v1`.
3. **Pricing and Availability**:
   - Price: `$0.00 (Free)`.
   - App Availability: Click **Edit** → Select All → **uncheck `China mainland`** → Confirm **174 territories**.
4. **App Privacy & Compliance**:
   - Privacy Policy URL: `https://zzqdeco.github.io/singee/privacy.html`.
   - Data Collection: **No, we do not collect data from this app**.
   - EU DSA (*Business → Compliance*): Complete **Non-Trader** declaration so all 27 EU countries (`FRA`, `DEU`, etc.) remain enabled.
   - Age Rating: `4+` (no UGC, no gambling, no mature content, no unrestricted web browsing).

### D. Archive, Validate, and TestFlight First
1. Run dry-run verification anytime:
   ```bash
   bash ops/release-apple.sh --dry-run
   ```
2. Run real signed archive for App Store / TestFlight:
   ```bash
   bash ops/release-apple.sh --channel appstore --team <YOUR_TEAM_ID>
   ```
3. Verify **macOS App Sandbox** on real hardware (`SINGEE_HARDWARE_ACCEPTANCE=1`):
   - Confirm microphone input permission prompt (`NSMicrophoneUsageDescription`),
   - Confirm `CATapDescription` system audio capture prompt (`NSAudioCaptureUsageDescription`) in both `system_passthrough` and `system_managed_mix`,
   - Confirm 1-tap **Try Demo Backing**, recording, mixing, WAV/M4A export via `NSSavePanel`, and downloading an optional `.tar.gz` model pack inside the sandboxed `.app`.
4. Upload both iOS and macOS archives to **TestFlight** first, test clean installs on physical iPhone/iPad/Mac, and submit for public App Store review once built with Xcode 27 RC.

---

## 3. Ready-to-Paste 7-Language App Store Metadata

### English (`en-US` — Primary)
- **Subtitle (≤30 chars)**: `On-Device Split Vocal Studio`
- **Keywords (≤100 chars)**: `vocal,recorder,karaoke,mixing,audio,singing,pitch,studio,accompaniment,reverb,offline,wav,mic`
- **Description**:
  Singee is a free, 100% on-device split-track vocal studio for macOS, iPhone, and iPad. Record dry vocals and accompaniment separately at 48 kHz, monitor with ultra-low latency on Mac, fine-tune alignment and vocal polish non-destructively, and export lossless WAV or M4A — with zero cloud uploads, zero accounts, and zero subscriptions.

  • Non-Destructive Split-Track Recording: Keep dry vocals (`vocal_raw.wav`) and backing track (`bgm_raw.wav`) separate so you can remix anytime.
  • Instant Start: Load any local audio/video backing track, capture system accompaniment (macOS / iOS ScreenCaptureKit), or tap "Try Demo Backing" to start recording in seconds.
  • Studio Polish & Mix: Independent vocal/backing balance, millisecond alignment sync, pitch & room reverb polish, and A/B dry comparison.
  • Optional On-Device AI Packs: Download optional CoreAI packs for noise suppression, stem separation, and accompaniment-aware vocal mixing — all running strictly locally with transparent license attribution.
  • Private by Design: No login, no tracking, and your recordings never leave your device.

### 繁體中文 (`zh-Hant` — 香港 / 台灣 / 澳門)
- **Subtitle (≤30 chars)**: `本機分軌人聲錄音與混音室`
- **Keywords (≤100 chars)**: `錄音,人聲,伴奏,混音,K歌,耳返,修音,無損,殘響,離線,翻唱,音訊,工作室`
- **Description**:
  Singee 是一款完全免費、100% 本機執行的分軌人聲錄音與混音工作室，支援 Mac、iPhone 與 iPad。以 48 kHz 獨立錄製乾聲人聲與伴奏音軌，非破壞性調整對齊、音準與混音，並匯出無損 WAV 或 M4A——免登入、無廣告、零雲端上傳。

  • 非破壞性分軌錄製：獨立保存乾聲（vocal_raw.wav）與伴奏（bgm_raw.wav），隨時重新混音。
  • 一鍵開始：支援匯入本機音訊/影片伴奏、系統伴奏內錄，或點擊「載入範例伴奏」立即體驗錄音與混音流程。
  • 專業混音與微調：人聲/伴奏獨立增益、毫秒級對齊校正、殘響與人聲潤飾、乾濕聲 A/B 對比。
  • 可選離線 AI 模型包：可依需求線上下載並驗證 CoreAI 模型包（人聲降噪、伴奏分離、智慧混音），全部於本機運算並清楚標示授權條款。
  • 隱私優先：不收集任何個人資料，所有錄音僅儲存在您的裝置上。

### 简体中文 (`zh-Hans` — 新加坡及海外简中用户)
- **Subtitle (≤30 chars)**: `本地分轨人声录音与混音室`
- **Keywords (≤100 chars)**: `录音,人声,伴奏,混音,K歌,耳返,修音,无损,混响,离线,翻唱,音频,工作室`
- **Description**:
  Singee 是一款完全免费、100% 本地运行的分轨人声录音与混音工作室，支持 Mac、iPhone 与 iPad。以 48 kHz 独立录制干声人声与伴奏音轨，非破坏性微调对齐、音准与混音，并导出无损 WAV 或 M4A——无需登录、无广告、零云端上传。

### 日本語 (`ja`)
- **Subtitle (≤30 chars)**: `完全ローカル分トラックボーカル録音`
- **Keywords (≤100 chars)**: `録音,ボーカル,カラオケ,ミキシング,伴奏,歌ってみた,ピッチ,リバーブ,WAV,オフライン,オーディオ`
- **Description**:
  Singee は Mac・iPhone・iPad 対応の完全無料・オンデバイス完結型ボーカル録音＆ミキシングスタジオです。48 kHz でドライボーカルと伴奏を別トラックに非破壊録音し、タイミング補正やボーカル仕上げ、WAV / M4A 書き出しまでクラウド送信なしで完結します。

### 한국어 (`ko`)
- **Subtitle (≤30 chars)**: `온디바이스 분리 트랙 보컬 스튜디오`
- **Keywords (≤100 chars)**: `녹음,보컬,반주,믹싱,노래,피치,리버브,WAV,오프라인,오디오,스튜디오,커버`
- **Description**:
  Singee는 Mac, iPhone, iPad용 100% 무료 온디바이스 분리 트랙 보컬 스튜디오입니다. 48 kHz로 드라이 보컬과 반주를 별도 트랙으로 비파괴 녹음하고, 싱크 정렬·보컬 폴리시·무손실 WAV/M4A 내보내기까지 클라우드 업로드 없이 기기 내에서 안전하게 처리합니다.

### Français (`fr-FR`)
- **Subtitle (≤30 chars)**: `Studio vocal multipiste local`
- **Keywords (≤100 chars)**: `voix,enregistrement,karaoke,mixage,audio,chant,justesse,reverb,wav,hors-ligne,studio`
- **Description**:
  Singee est un studio d’enregistrement vocal multipiste gratuit et 100 % local pour Mac, iPhone et iPad. Enregistrez voix sèche et accompagnement séparément en 48 kHz de façon non destructive, ajustez la synchronisation et le mixage, puis exportez en WAV sans perte ou M4A, sans compte ni envoi cloud.

### Deutsch (`de-DE`)
- **Subtitle (≤30 chars)**: `Lokales Mehrspur-Gesangsstudio`
- **Keywords (≤100 chars)**: `gesang,aufnahme,karaoke,mixing,audio,stimme,tonhoehe,hall,wav,offline,studio`
- **Description**:
  Singee ist ein kostenloses, 100 % lokales Mehrspur-Gesangsstudio für Mac, iPhone und iPad. Nimm trockenen Gesang und Playback verlustfrei und getrennt in 48 kHz auf, passe Timing und Mix zerstörungsfrei an und exportiere als WAV oder M4A – ohne Konto, ohne Werbung und ohne Cloud-Upload.

---

## 4. App Review Notes Template (Copy into App Store Connect)

```text
Thank you for reviewing Singee.

1. No Account Required:
   Singee is 100% free and works completely offline without sign-in or subscriptions.

2. 30-Second End-to-End Test Path (iOS & macOS):
   - Open the Record tab and select File Playback mode (default on iOS; switch to File Playback on macOS if not testing system audio capture).
   - Tap "Try Demo Backing" ("Try Demo Backing Track" on iOS). This synthesizes an original 12-second stereo backing track locally so you do not need to supply your own audio file.
   - Tap Record, grant Microphone permission, speak/sing for a few seconds, and tap Stop.
   - Open the newly created take in Projects / Mix, preview playback, adjust Vocal/Backing sliders or Alignment, and tap Export (M4A or WAV).

3. Background Audio & Screen Capture Modes (`UIBackgroundModes: audio, screen-capture` on iOS):
   Both `audio` and `screen-capture` are required so users can keep recording their dry vocal track while capturing internal accompaniment via iOS ScreenCaptureKit (`SCStream`) after switching to a music or lyrics app in the background.

4. macOS Audio Capture (`NSAudioCaptureUsageDescription`):
   Used only when the user selects System Audio capture mode to record an accompaniment player into a separate backing track (`bgm_raw.wav`) alongside their microphone (`vocal_raw.wav`).

5. Optional On-Device AI Model Packs:
   Singee functions fully without any AI packs installed. Optional model packs in Settings -> Model Packs download over HTTPS from GitHub Releases, verify SHA-256 locally, and require explicit user license acceptance before activation.
```
