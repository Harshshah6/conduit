# Deliverable 1 — Product Requirements Document (PRD)

**Product Name:** Conduit  
**Version:** 1.0 (Initial Specification)  
**Target Platforms:** macOS 12 Monterey+ (`x86_64` Intel primary, `arm64` Apple Silicon secondary, Universal 2 binary); Android 8.0 Oreo+ (API 26+, phones & tablets)

---

## 1. Executive Summary & Vision

Conduit is a local-first, privacy-respecting desktop-to-mobile bridge that integrates an Android smartphone or tablet into the macOS workspace. Unlike cloud-tethered sync suites or generic web dashboards, Conduit communicates directly over local Wi-Fi or USB using mutually authenticated TLS 1.3 sessions, presenting a native AppKit/SwiftUI experience on macOS and a modern Jetpack Compose companion on Android.

### Core Design Tenets
1. **Local-First & Private:** Zero mandatory user accounts, zero cloud relays, zero third-party file hosting, and no logging of private clipboard or notification payloads.
2. **Intel Macs Are First-Class:** Built, profiled, and optimized on `x86_64` Mac hardware (CPU, memory, VideoToolbox hardware decode, battery life, thermal budget) alongside Universal 2 `arm64` support.
3. **Honest Platform Semantics:** Never fake unsupported OS capabilities, never bypass Android security boundaries silently, and clearly distinguish standard capabilities from features requiring Android Special Access or ADB/Developer Options.
4. **Resilient Real-World Connectivity:** Handles sleep/wake cycles, IP changes, unstable Wi-Fi, OEM Android background limits, and seamless Wi-Fi ↔ USB switching.

---

## 2. Target Personas & Use Cases

| Persona | Primary Needs | Key Features |
|---|---|---|
| **Daily Mac + Android User (Intel/Apple Silicon MacBook)** | Stay focused on Mac without picking up phone for 2FA codes, texts, quick photos, or files | Notification mirroring, inline replies, Universal Clipboard, Conduit Ring, Photo drag-out |
| **Creator / Power User** | Fast multi-GB video/archive transfers, full screen mirroring with keyboard/mouse, phone as Mac webcam | Chunked resumable USB/Wi-Fi file transfer, H.264 mirroring + ADB input, CMIO virtual webcam |
| **Privacy-Conscious Engineer** | Zero cloud exposure, verifiable open protocol, trusted device revocation | QR X25519/Ed25519 pairing, Keychain/Keystore pinning, local-only mDNS/USB |

---

## 3. Functional Requirements

### 3.1 Connectivity & Pairing (`FR-CONN`)
- **FR-CONN-01 (Wi-Fi Discovery):** Discover paired Android devices on the LAN via Bonjour/NSD (`_conduit._tcp`) with automatic reconnection and signal/RTT health reporting.
- **FR-CONN-02 (Multicast-Restricted Fallback):** Support QR-embedded direct IP/port hints and manual `host:port` entry when mDNS/multicast is blocked (corporate/university Wi-Fi, client isolation).
- **FR-CONN-03 (USB without Developer Options):** Support USB data transport via **Android Open Accessory (AOA)** protocol so basic file transfer, clipboard, notifications, and photos work over USB without enabling USB Debugging.
- **FR-CONN-04 (USB with ADB):** Detect ADB-authorized devices (`adb forward` / `adb reverse`) for high-throughput USB transport and advanced input control / screen mirroring helpers.
- **FR-CONN-05 (Transport Preference & Failover):** Allow configuring preferred transport (Auto: USB-first then Wi-Fi, Wi-Fi-only, USB-only) and cleanly migrating sessions on cable plug/unplug.
- **FR-CONN-06 (Multi-Device Support):** Pair and store multiple Android devices; clearly designate one active device for live features (Mirroring, Clipboard, Webcam) while allowing quick switching.
- **FR-CONN-07 (QR Pairing & Revocation):** Ephemeral QR invitation (90-second TTL, single-use nonce), 6-digit SAS / visual fingerprint confirmation, persistent Ed25519 identity storage, and one-click device revocation on either side.

### 3.2 Two-Way File Transfer & Storage Browser (`FR-FILE`)
- **FR-FILE-01:** Browse Android storage directories from macOS (via SAF tree grants on Play-compliant builds, plus optional All Files Access on direct builds, and `MediaStore` collections).
- **FR-FILE-02:** Upload files/folders from macOS to Android and download files/folders from Android to macOS.
- **FR-FILE-03:** Native Finder integration: drag files/folders from Finder into Conduit, and drag remote Android files from Conduit into Finder (`NSFilePromiseProvider`).
- **FR-FILE-04:** Chunked binary framing (configurable 256 KiB – 1 MiB chunks), per-chunk and whole-file SHA-256 verification, transfer pause/resume across reconnects, cancel, duplicate-name policies (Ask / Keep Both / Replace / Skip), and persistent transfer history.
- **FR-FILE-05:** Quick-preview supported files (images, PDFs, text, audio/video metadata) via Quick Look / in-app preview.

### 3.3 Universal Clipboard (`FR-CLIP`)
- **FR-CLIP-01:** Bidirectional sync for plain text, rich text (RTF/HTML where supported), URLs, and images (PNG/JPEG up to configurable size limit, default 10 MiB).
- **FR-CLIP-02:** Searchable clipboard history on both platforms with pinning, type badges (Text, Link, Image, File), duplicate suppression via content hash, and configurable max history/size.
- **FR-CLIP-03:** Respect Android 10+ background clipboard read restrictions: provide instant foreground sync, a **Quick Settings Tile**, a **persistent notification "Send Clipboard"** action (transparent trampoline activity), and Android Share Sheet target (`ACTION_SEND`).
- **FR-CLIP-04:** Privacy mode: pause sync, auto-clear sensitive/OTP heuristics (optional), and zero plaintext clipboard persistence in logs.

### 3.4 Notification Mirroring (`FR-NOTIF`)
- **FR-NOTIF-01:** Stream Android notifications via `NotificationListenerService` including app name, package ID, app icon (cached by package+version), title, body, group/category, and timestamp.
- **FR-NOTIF-02:** Present native macOS notifications (`UNUserNotificationCenter`) and an in-app Notifications feed.
- **FR-NOTIF-03:** Support dismissing notifications (synced both ways), invoking exposed `Notification.Action` buttons, and sending inline replies via `RemoteInput`.
- **FR-NOTIF-04:** Per-app allow/mute toggles, sensitive-app default exclusion (e.g., password managers, banking apps suggested/flagged), and quiet hours / Focus awareness.

### 3.5 SMS & Messaging (`FR-MSG`)
- **FR-MSG-01:** Browse SMS/MMS conversation threads, contact names/avatars (with `READ_CONTACTS`), search messages, and send/reply to SMS from macOS where Android build flavor & permissions permit.
- **FR-MSG-02:** Clearly differentiate **Direct APK build** (runtime `READ_SMS`/`SEND_SMS`/`RECEIVE_SMS`) from **Play Store build** (notification-based SMS/messaging replies unless user selects Conduit as Default SMS Handler via `ROLE_SMS`).
- **FR-MSG-03:** Support third-party messaging apps (WhatsApp, Signal, Telegram, etc.) strictly via official `NotificationListenerService` conversations and `RemoteInput` replies—never scraping private databases.

### 3.6 Photo Gallery (`FR-PHOTO`)
- **FR-PHOTO-01:** Paginated `MediaStore` browsing (images and videos), sorted by date, filtered by type (All, Photos, Videos, Screenshots, Camera) and album/bucket.
- **FR-PHOTO-02:** On-demand downscaled WebP/JPEG thumbnails generated on Android and cached in a bounded disk LRU cache on macOS.
- **FR-PHOTO-03:** Multi-select download, Finder drag-out (`NSFilePromiseProvider`), EXIF/resolution/codec metadata inspector, and full-res preview.

### 3.7 Screen Mirroring & Remote Control (`FR-MIRROR`)
- **FR-MIRROR-01:** Real-time screen capture via `MediaProjection` + hardware `MediaCodec` H.264 encoding streamed to macOS `VideoToolbox` hardware decoder (`AVSampleBufferDisplayLayer` / Metal).
- **FR-MIRROR-02:** Resizable window preserving aspect ratio, fullscreen mode, automatic rotation handling, quality/bitrate/FPS presets (e.g., 720p/1080p, 30/60 FPS, adaptive bitrate), and session reconnect recovery.
- **FR-MIRROR-03:** Remote control (mouse clicks, drag/swipe gestures, scroll wheel, keyboard typing, Back/Home/Recents/Volume/Power actions) powered by an authorized ADB control agent (USB or Wireless Debugging). Display clear guided onboarding when ADB is not yet authorized, never misrepresenting standard app capabilities.

### 3.8 Call & Media Controls (`FR-CALL`, `FR-MEDIA`)
- **FR-CALL-01:** Incoming/active/ended call banner and Call history/status view on macOS (`READ_PHONE_STATE`, optional `READ_CALL_LOG` / `READ_CONTACTS`). Answer (`API 26+`) and Decline/End (`API 28+` `TelecomManager.endCall()`) controls; audio remains routed on Android by default.
- **FR-MEDIA-01:** Active `MediaSession` metadata (track, artist, album, playback state, artwork) and controls (Play, Pause, Next, Previous, Seek) via `NotificationListenerService` + `MediaSessionManager`.

### 3.9 Android as Mac Webcam (`FR-CAM`)
- **FR-CAM-01:** Stream front/rear camera from Android via `CameraX` + `MediaCodec` H.264/MJPEG with live switching, resolution (720p/1080p), and FPS (24/30) controls.
- **FR-CAM-02:** On macOS 12.3+, expose a system-wide selectable virtual camera via a **CoreMediaIO Camera Extension** (`.appex`) so Zoom, Meet, FaceTime, and OBS see "Conduit Camera". On macOS 12.0–12.2 (or when extension is not enabled), provide an explicit in-app live camera preview with clear status messaging.

### 3.10 Conduit Ring & Menu Bar (`FR-RING`)
- **FR-RING-01:** Global configurable hotkey (e.g., `⌥Space` or `⌘⇧K`) opens a lightweight floating radial/command launcher (**Conduit Ring**) with smooth CoreAnimation transitions.
- **FR-RING-02:** Provides one-keystroke access to: Send Files, Browse Photos, Clipboard History, Notifications, Screen Mirroring, Messages, Media Controls, and Device Switcher.
- **FR-RING-03:** Optional macOS Menu Bar item (`NSStatusItem`) showing connection status, battery, quick clipboard send, and pause sync.

---

## 4. Non-Functional Requirements

| Category | Requirement |
|---|---|
| **Performance (Intel `x86_64`)** | Idle CPU < 1.5% on dual-core/quad-core Intel Macs; memory footprint < 120 MB idle, < 350 MB during 1080p60 mirroring; zero continuous network polling; event-driven `DispatchSource` / `NWConnection` I/O. |
| **Latency** | Clipboard/notification propagation < 150 ms on local 5 GHz Wi-Fi or USB; screen mirroring end-to-end glass-to-glass < 60 ms over USB / < 90 ms over 5 GHz Wi-Fi. |
| **Throughput** | File transfer saturates link within reasonable overhead (> 30 MB/s on USB 2.0/ADB, > 50 MB/s on USB 3.0/5 GHz Wi-Fi 6). |
| **Reliability** | Automatic reconnect within 3 seconds of network recovery or Mac wake; zero corrupted files (SHA-256 enforced). |
| **Compatibility** | macOS 12.0+ (`x86_64` + `arm64` Universal 2); Android 8.0+ (API 26–37), portrait & tablet layouts. |
| **Accessibility & UI** | Full VoiceOver / TalkBack labels, keyboard navigation, Light & Dark mode, Dynamic Type / macOS text sizing, reduced-motion respect. |

---

## 5. Out-of-Scope (v1.0)
- Cloud relay / internet remote access (architecture reserves a pluggable `RelayTransport` interface for future versions, disabled by default).
- Scraping third-party encrypted app databases (WhatsApp/Signal/iMessage).
- Cellular voice audio routing over Bluetooth HFP emulation (requires custom HFP/SCO role outside standard app scope).
