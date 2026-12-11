<div align="center">

# Conduit

**Native Android ↔ macOS Integration Suite**

Seamless local-first file transfer, universal clipboard, notification mirroring, photo browsing, screen mirroring, and device control between Android smartphones/tablets and Mac.

[![macOS](https://img.shields.io/badge/macOS-12%20Monterey%2B%20(Universal%202)-000000?logo=apple)](docs/intel-apple-silicon-matrix.md)
[![Android](https://img.shields.io/badge/Android-8.0%2B%20(API%2026%2B)-3DDC84?logo=android&logoColor=white)](docs/permissions.md)
[![Protocol](https://img.shields.io/badge/Protocol-Conduit%20v1%20(mTLS%201.3)-blue)](protocol/specification/protocol-v1.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

</div>

---

## Why Conduit?

Conduit makes your Android phone feel like a natural extension of your Mac—**without cloud relays, mandatory accounts, or telemetry**.

- **First-Class Intel (`x86_64`) & Apple Silicon (`arm64`) Support:** Built as a Universal 2 native SwiftUI + AppKit application targeting macOS 12 Monterey and later, tuned for low idle CPU (`< 1.5%`) and `VideoToolbox` hardware decode.
- **Direct Local Transports:** Automatic Wi-Fi discovery via Bonjour/NSD (`_conduit._tcp`), direct IP/QR fallback for multicast-restricted networks, and dual USB support (**Android Open Accessory** without Developer Options + **ADB forwarding** for advanced control).
- **Cryptographic Zero-Trust Pairing:** Ephemeral 90-second QR invitations using X25519 key agreement, 6-digit SAS verification, persistent ECDSA P-256 device identities in macOS Keychain & Android Keystore, and mutual TLS 1.3 authentication.
- **Honest Platform Semantics:** Built strictly on official macOS and Android APIs. Restricted features (such as Android 10+ background clipboard reads, Play Store SMS rules, and ADB-backed remote input) are handled transparently with compliant alternatives.

---

## Core Capabilities

| Capability | Highlights |
|---|---|
| **Two-Way File Transfer** | Chunked (`512 KiB`) resumable transfers, per-chunk & whole-file SHA-256 verification, Finder drag-and-drop (`NSFilePromiseProvider`), folder browsing |
| **Universal Clipboard** | Bidirectional text, URL, and image sync with searchable history, pinning, loop suppression, Android Quick Settings Tile & Share Sheet triggers |
| **Notification Mirroring** | Real-time `NotificationListenerService` alerts in native macOS `UNUserNotificationCenter`, per-app exclusions, dismissal sync, and inline replies |
| **Photos & Videos** | Paginated `MediaStore` browsing, Android-side WebP thumbnailing, bounded macOS LRU cache, metadata inspector, and Finder drag-export |
| **SMS & Messaging** | Notification-based quick replies (all builds) plus full SMS thread & compose support (Direct APK / Default SMS Role) |
| **Screen Mirroring & Control** | Real-time `MediaProjection` H.264 stream decoded via `VideoToolbox`, adaptive resolution/FPS, and authorized ADB mouse/keyboard/gesture control |
| **Calls, Media & Webcam** | Incoming call alerts (`TelecomManager`), active `MediaSession` playback/artwork controls, and `CoreMediaIO` virtual webcam (macOS 12.3+) |
| **Conduit Ring** | Floating global-hotkey command launcher (`⌥Space`) and Menu Bar companion |

---

## Architecture Overview

```text
┌────────────────────────────────────┐         ┌────────────────────────────────────┐
│        macOS Client (Swift)        │         │     Android Companion (Kotlin)     │
│  AppKit + SwiftUI  │  Conduit Ring │         │ Jetpack Compose │ Foreground Svcs  │
├────────────────────────────────────┤         ├────────────────────────────────────┤
│       ConduitProtocol v1 Engine    │         │       ConduitProtocol v1 Engine    │
│  Multiplexed Framing + Chunk Mgmt  │         │  Multiplexed Framing + Chunk Mgmt  │
├────────────────────────────────────┤         ├────────────────────────────────────┤
│ CryptoKit + Keychain (mTLS 1.3)    │◄═══════►│ Keystore + EncryptedPrefs (mTLS)   │
├────────────────────────────────────┤  Wi-Fi  ├────────────────────────────────────┤
│ Network.framework (Bonjour)        │  or USB │ NsdManager + NetworkCallback       │
│ IOKit AOA + ADB Forward Bridge     │         │ UsbManager AOA + LocalServerSocket │
└────────────────────────────────────┘         └────────────────────────────────────┘
```

See the full specifications in [`docs/architecture.md`](docs/architecture.md) and [`protocol/specification/protocol-v1.md`](protocol/specification/protocol-v1.md).

---

## Project Structure

```text
conduit/
├── macos/                  # Native macOS app (Swift 6 / SwiftUI / AppKit, macOS 12+ Universal 2)
│   ├── App/                # App entry point, NSStatusItem, window & lifecycle management
│   ├── Core/               # Networking, Protocol v1 codec, Security, Discovery, USB, Storage
│   ├── Features/           # Dashboard, Devices, Files, Photos, Notifications, Messages, Mirroring...
│   ├── Platform/           # AppKit bridges (Finder drag-and-drop, global hotkeys, notifications)
│   └── Tests/              # Swift unit & protocol/crypto integration tests
├── android/                # Android companion (Kotlin / Jetpack Compose, API 26+)
│   ├── app/                # Application, Foreground Services, MainActivity
│   ├── core/               # Networking, Protocol v1 codec, Android Keystore security, Room storage
│   └── feature/            # Home, Devices, QR Scanner, Files, Clipboard, Notifications, Settings...
├── protocol/               # Wire protocol specification & shared JSON schemas
└── docs/                   # PRD, architecture, security, compatibility matrices, wireframes & roadmap
```

---

## Building & Testing

### Prerequisites
- **macOS:** Xcode 15+ / Swift 5.10+ (tested on Intel `x86_64` with Xcode 26.5 / Swift 6.3.2), targeting macOS 12 Monterey or later.
- **Android:** Android Studio / JDK 17+, Android SDK (`minSdk 26`, `compileSdk 36/37`).

### macOS (`ConduitCore` & `ConduitApp`)
```bash
cd macos

# Run unit tests (protocol framing, crypto pairing, identity storage)
swift test

# Build Universal 2 binary (Intel x86_64 + Apple Silicon arm64)
swift build -c release --arch x86_64 --arch arm64
```

### Android (`Conduit`)
```bash
cd android

# Run JVM unit tests
./gradlew testPlayDebugUnitTest

# Build debug APKs (Play-compliant & Direct flavors)
./gradlew assemblePlayDebug assembleDirectDebug
```

---

## Roadmap

- [x] **Phase 0 — Architecture & Protocol Specification** ([PRD](docs/prd.md), [Protocol v1](protocol/specification/protocol-v1.md), [Security](docs/security.md), [Matrices](docs/feasibility-matrix.md))
- [ ] **Phase 1 — Foundation:** Protocol v1 codec parity, ECDSA/X25519 QR pairing, Bonjour/NSD Wi-Fi discovery, mTLS 1.3 sessions, USB AOA & ADB bridges
- [ ] **Phase 2 — Essential Integration:** Resumable chunked file transfers, Finder drag-and-drop, Universal Clipboard, live Dashboard
- [ ] **Phase 3 — Android Integration:** Notification mirroring & inline replies, paginated Photos browser, SMS integration
- [ ] **Phase 4 — Advanced Features:** H.264 Screen Mirroring (`VideoToolbox`), ADB remote control, Media/Call controls, `CoreMediaIO` Virtual Webcam
- [ ] **Phase 5 — Polish & Intel Profiling:** Conduit Ring floating launcher, Menu Bar app, VoiceOver/TalkBack, thermal/CPU tuning
- [ ] **Phase 6 — Distribution:** Developer ID signing, Apple Notarization, DMG + Sparkle 2 updates, Android Play AAB & Direct APK

Full details in [`docs/roadmap.md`](docs/roadmap.md).

---

## Documentation

- [Product Requirements Document](docs/prd.md)
- [System Architecture](docs/architecture.md)
- [Technology Stack](docs/tech-stack.md)
- [Communication Protocol v1](protocol/specification/protocol-v1.md)
- [Pairing, Authentication & Privacy](docs/security.md)
- [Feature Feasibility Matrix](docs/feasibility-matrix.md)
- [Intel vs. Apple Silicon Compatibility](docs/intel-apple-silicon-matrix.md)
- [Android Permissions & API Matrix](docs/permissions.md)
- [UI Wireframes](docs/wireframes.md)
- [Development Guide](docs/development.md)

---

## License

Conduit is released under the [MIT License](LICENSE).
