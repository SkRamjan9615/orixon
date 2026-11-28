<div align="center">

<img src="docs/assets/orixon-logo.png" alt="ORIXON Official App Icon" width="124" height="124" />

# ORIXON

### **One Platform. Endless Possibilities.**

**Smart TV-Style Launcher • Live IPTV & M3U Studio • MediaKit Local Media Player • File Hub & Wi-Fi Sharing • WebX Browser**

**Source Version:** `v1.1.2+12` (`org.orixon.app`) • **Latest published APK:** `v1.1.1` • **License:** `Apache-2.0` • **Author:** **Sk Ramjan Ali**  
**Official Website:** [https://skramjan9615.github.io/orixon/](https://skramjan9615.github.io/orixon/) • **Source:** [GitHub](https://github.com/SkRamjan9615/orixon)

</div>

---

## Executive Overview

**ORIXON** is an open-source multimedia app and Smart TV-style launcher built with Flutter and native Android Kotlin. Android phone and Android TV are the primary targets. Windows and macOS project scaffolds exist, but release builds are not currently verified by CI.

1. **Smart TV OS Launcher & Reactive Theme Engine:** 10-foot D-Pad Leanback interface and mobile touchscreen mode with live reactive wallpapers (`Orixon Default`, `Custom Gallery Photo`, `Cosmic Nebula`, `Cyberpunk Grid`, `Aurora Borealis`, `Deep Ocean`, `Minimal OLED Pitch`), 1-minute idle Ambient Clock Screensaver, and hardware gyroscope 2-way/4-way orientation.
2. **Live IPTV & M3U Channel Studio:** High-stability stream engine with a **128 MB RAM cache**, `#KODIPROP` ClearKey DRM decryption, `#EXTVLCOPT` / `#EXTHTTP` header parsing, 9-profile User-Agent auto-rotation, and category-wise `.m3u` playlist exporter.
3. **Local Media Player:** MediaKit/libmpv-based local video playback with hardware decoding where supported, playback controls, and Android Picture-in-Picture. HDR display filters and gyro/3D viewing controls are experimental UI features; they do not guarantee a device-level HDR10 pipeline or full spherical 360° projection.
4. **File Hub:** Browse and manage local storage, create/extract ZIP archives, share through Android's system Sharesheet, use the token-protected local Wi-Fi Web Portal (`:8888`), or explicitly upload/download through the third-party Filebin relay. The FTP server is disabled pending secure authentication and path isolation.
5. **WebX DuckDuckGo Privacy Browser:** Native ad-blocking privacy browser centered around DuckDuckGo search with desktop mode and customizable quick-dial shortcuts.

---

## 1-Click Direct Downloads

| Target Platform | System Requirements | Package Type | Direct Download Link |
| :--- | :--- | :--- | :--- |
| **Android Phone** | Android 8.0+ | `.apk` Installer (`v1.1.1`) | [**Download Orixon.apk**](https://github.com/SkRamjan9615/orixon/releases/download/v1.1.1/Orixon.apk) |
| **Android TV / Google TV** | Android TV 8.0+ (D-Pad & Voice Remote) | Same Android APK (`v1.1.1`) | [**Download Orixon.apk**](https://github.com/SkRamjan9615/orixon/releases/download/v1.1.1/Orixon.apk) |
| **Windows 10 / 11** | Source scaffold only; build not CI-verified | Build from source | [**GitHub source**](https://github.com/SkRamjan9615/orixon) |
| **iPhone / iPad (iOS)** | No verified iOS release | Not currently supported as a release | [**GitHub source**](https://github.com/SkRamjan9615/orixon) |
| **macOS** | Source scaffold only; build not CI-verified | Build from source | [**GitHub source**](https://github.com/SkRamjan9615/orixon) |

---

## Detailed Functional Specifications

### 1. 4K HDR10 & VR 3D Media Hub (`lib/features/local_media/`)
- **Supported Containers & Codecs:** `MKV`, `MP4`, `AVI`, `MOV`, `WEBM`, `TS`, `FLV`, `M4V` with hardware-accelerated `H.264`, `HEVC (H.265)`, `VP9`, and `AV1` decoding (`hwdec=auto-safe`).
- **Viewing modes:** HDR color filters and gyro/3D controls are experimental presentation features. Full HDR10 hardware output and spherical 360° projection are not claimed as verified.
- **Precision Touch Gestures:**
  - **Left 22% Edge Vertical Swipe:** Adjusts screen brightness from `0%` to `200%`.
  - **Right 22% Edge Vertical Swipe:** Two-tier volume control (`0%–100%` hardware volume + `100%–200%` software amplification with Dolby Atmos passthrough).
  - **Horizontal Drag / Timeline Scrub:** Zero-lag instant seeking with auto-play on release.
  - **Double-Tap Left / Right:** Instant `-10s` / `+10s` skip.

### 2. Live TV & IPTV M3U Studio (`lib/features/live_tv/`)
- **M3U / M3U8 Playlist Studio:** Import playlists via URL or local file, filter and select channels by category, toggle active playlists, and export customized `.m3u` files.
- **Stream Resilience:** 128 MB RAM buffer (`cache-secs=60`), automatic 9-profile User-Agent probing, `#KODIPROP:inputstream.adaptive.license_key` ClearKey DRM support, and custom HTTP pipe header parsing.

### 3. File Hub & Global Share Suite (`lib/features/file_hub/`)
- **Storage Explorer:** Browse Internal Storage, SD Cards, and USB OTG drives with search, sort, rename, copy, move, delete, and `.zip` archive creation/extraction.
- **Available sharing methods:**
  - **Cloud Relay:** Explicitly uploads a file to third-party Filebin using a random 192-bit token. Anyone with the link/token may download it; do not upload confidential files.
  - **Android Share Sheet:** Uses Android's system sharing targets; this is not a proprietary peer-to-peer engine.
  - **Wi-Fi Web Portal (`:8888`):** Token-protected local-network browser upload/download. **FTP is currently disabled** until secure authentication and path isolation are implemented.

### 4. Universal Voice Search, Full Backup & Silent OTA Updater
- **Voice Auto-Play:** Speak a TV channel number, channel name, video title, or setting name to launch or play it immediately.
- **1-Click Full Backup & Restore:** Export all playlists, channels, media metadata, and settings into `/Download/Orixon_Backups/ORIXON_Backup_<timestamp>.json` and restore directly through File Hub.
- **In-App Silent Auto-Updater:** Check and install official updates directly inside `Settings ➔ About` with a live `0%–100%` progress modal.

---

## Technical Architecture

| Layer | Technology Stack |
| :--- | :--- |
| **UI & Cross-Platform Framework** | Flutter 3 / Dart 3 (`Material 3` + Custom Glassmorphism OS Shell) |
| **State & Local Persistence** | Riverpod (`flutter_riverpod`) + Drift SQLite (`drift` / `sqlite3_flutter_libs`) |
| **Media & IPTV Playback Core** | `media_kit` (`libmpv` hardware-accelerated video/audio pipeline) |
| **Native Android Integration** | Kotlin `MainActivity` (`SensorManager` Gyroscope, `OrientationEventListener`, `PictureInPictureParams`, `MediaStore`, `WebView`, `WifiLock`) |

---

## Building from Source

```bash
git clone https://github.com/SkRamjan9615/orixon.git
cd orixon
flutter pub get
flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64 --tree-shake-icons
```

---

## License & Brand Protection

- **Open-Source Code License:** Licensed under the **Apache License, Version 2.0** (see [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE)).
- **Trademark & Brand Policy:** The **ORIXON** name, official app icon, and brand assets are governed by [`BRAND_POLICY.md`](BRAND_POLICY.md).
- **Copyright © 2026 ORIXON. Created by Sk Ramjan Ali. All Rights Reserved.**
