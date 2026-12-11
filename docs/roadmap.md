# Deliverable 10 — Phased Development Roadmap

Each phase produces a **compiling, tested, working build** on both macOS (`x86_64` + `arm64`) and Android (`minSdk 26+`), committed at clean Git milestones.

---

## Phase 1 — Foundation (Pairing, Discovery & Authenticated Transport)
**Goal:** A Mac and Android device can discover each other, pair securely via QR code, and maintain a mutually authenticated TLS 1.3 session over Wi-Fi and USB.
- **Tasks:**
  1. Initialize Xcode/SwiftPM Universal 2 macOS app skeleton (`MACOSX_DEPLOYMENT_TARGET = 12.0`) and Gradle Kotlin/Compose Android project (`minSdk = 26`).
  2. Implement `ConduitProtocol v1` binary frame encoder/decoder + JSON envelope + unit test suite verifying byte-for-byte parity between Swift and Kotlin.
  3. Implement CryptoKit / Keychain & Android Keystore ECDSA P-256 identity generation, X25519 QR pairing, and 6-digit SAS confirmation.
  4. Implement Wi-Fi discovery (`NWBrowser` Bonjour ↔ `NsdManager`) + QR direct IP fallback.
  5. Implement `ConduitLinkService` Android foreground service (`connectedDevice`) + macOS session reconnect state machine.
  6. Implement USB transport foundations (ADB forward bridge + AOA accessory detection).
- **Exit Criteria:** Automated protocol & crypto tests pass; real Intel Mac and Android phone pair via QR, disconnect/sleep, and auto-reconnect.

---

## Phase 2 — Essential Integration (Files, Clipboard & Dashboard)
**Goal:** Daily-use reliability for moving files and clipboard items cleanly.
- **Tasks:**
  1. Two-way chunked file transfer engine (512 KiB chunks, per-chunk + whole-file SHA-256, pause/resume/cancel, duplicate handling, CoreData & Room transfer history).
  2. Android Storage Browser (SAF tree picker + `MediaStore`, plus optional `MANAGE_EXTERNAL_STORAGE` on direct flavor) and macOS Finder drag-and-drop (`NSFilePromiseProvider`).
  3. Universal Clipboard (text, URL, image sync, searchable history, pinning, loop suppression, Android Quick Settings Tile + Share Sheet + notification trampoline).
  4. Native macOS Dashboard displaying real live device telemetry (battery, storage, RTT, transport, recent activity).
- **Exit Criteria:** 2 GB+ file transfers survive Wi-Fi interruption and resume cleanly with matching SHA-256; clipboard syncs bidirectionally without loops.

---

## Phase 3 — Android Integration (Notifications, Photos & SMS)
**Goal:** Surface phone alerts, photos, and messages natively inside macOS.
- **Tasks:**
  1. `NotificationListenerService` bridge, icon cache, per-app exclusion rules, native `UNUserNotificationCenter` alerts with dismissal sync and inline `RemoteInput` replies.
  2. Paginated `MediaStore` Photos & Videos browser on macOS with WebP thumbnail LRU cache, metadata inspector, and Finder drag-export.
  3. SMS & Messaging feature: notification-based replies (Play-compliant) + full SMS thread/send integration (Direct APK / Default SMS Role), plus search.
- **Exit Criteria:** Inline replies work from macOS notifications; scrolling 10,000+ Android photos uses `< 150 MB` RAM on Intel Mac.

---

## Phase 4 — Advanced Features (Mirroring, Remote Control, Calls, Media, Webcam)
**Goal:** Deep interactive desktop integration.
- **Tasks:**
  1. `MediaProjection` + `MediaCodec` H.264 streaming to macOS `VideoToolbox` + `AVSampleBufferDisplayLayer` with rotation, adaptive quality, and Intel thermal throttling.
  2. Clean-room `ConduitInputAgent` (`app_process` over ADB) for mouse clicks, drags, scroll wheel, keyboard typing, and Android nav keys, with clear ADB onboarding UI.
  3. `MediaSessionManager` now-playing widget & playback controls.
  4. `TelecomManager` incoming call HUD & answer (`API 26+`) / decline (`API 28+`).
  5. `CameraX` H.264 stream + macOS 12.3+ `CoreMediaIO` Camera Extension (`ConduitCameraExtension.appex`) with 12.0–12.2 in-app preview fallback.
- **Exit Criteria:** Smooth 1080p30/60 mirroring on Intel Mac; virtual webcam selectable in Photo Booth / Zoom / OBS on macOS 12.3+.

---

## Phase 5 — Product Polish (Conduit Ring, Menu Bar & Intel Optimization)
**Goal:** Refined UX, accessibility, and resource efficiency.
- **Tasks:**
  1. Floating **Conduit Ring** launcher (`NSPanel` + Carbon global shortcut) with customizable actions.
  2. Menu bar companion (`NSStatusItem`), keyboard shortcuts, multi-device quick switcher.
  3. Intel `x86_64` CPU/memory/wake-latency profiling, VoiceOver/TalkBack audit, localization strings extraction.
- **Exit Criteria:** Idle CPU `< 1.5%`, cold start `< 1.5s`, full VoiceOver navigation pass.

---

## Phase 6 — Distribution & Packaging
**Goal:** Production signing, installers, and release automation.
- **Tasks:**
  1. Universal 2 archive (`x86_64` + `arm64`), Developer ID signing, hardened runtime, Apple Notarization, DMG packaging.
  2. Sparkle 2 EdDSA-signed appcast feed for macOS auto-updates.
  3. Android release AAB (Play-compliant flavor) and signed APK (Direct flavor with `MANAGE_EXTERNAL_STORAGE` / full SMS option).
  4. Complete user & release documentation.
