# Conduit — Android ↔ macOS Integration Suite

**Conduit** is a local-first, privacy-centric integration suite that makes an Android smartphone or tablet feel like a native extension of a Mac.

It is engineered from the ground up with first-class support for **Intel (`x86_64`)** and **Apple Silicon (`arm64`)** Macs running macOS 12 Monterey or later, paired with a modular Kotlin / Jetpack Compose Android companion app (API 26+).

> **Status:** Initial Architecture & Specification Phase (Deliverables 1–11 ready for review before Phase 1 implementation).

---

## Core Capabilities

- **Direct Local Transports:** Automatic Wi-Fi discovery (Bonjour/mDNS + QR/manual fallback) and USB connectivity (Android Open Accessory without Developer Options + ADB forwarding for advanced control).
- **Cryptographic Pairing & Session Security:** Ephemeral QR-based X25519 key agreement, Ed25519 device identities, mutual TLS 1.3 authentication, and Keychain / Android Keystore storage. Zero mandatory cloud servers or accounts.
- **Two-Way Chunked File Transfer & Storage Browser:** Resumable, SHA-256 verified chunked binary transfers, Finder drag-and-drop, and folder navigation.
- **Universal Clipboard:** Bidirectional text, URL, and image sync with searchable history, pinned items, and explicit Android 10+ share triggers.
- **Notification Mirroring & Quick Replies:** Native `UNUserNotificationCenter` alerts with per-app filtering, dismissal sync, and inline replies.
- **Photos Gallery:** Paginated, cached thumbnail browsing, metadata inspection, and Finder drag-export.
- **SMS & Messaging:** Native SMS thread browsing and sending (respecting Play Store vs. direct-build SMS role rules) plus notification-based replies for third-party apps.
- **Screen Mirroring & Remote Control:** Hardware-accelerated H.264 `MediaProjection` streaming with `VideoToolbox` decode, plus optional ADB-powered mouse/keyboard/gesture control.
- **Media, Call Controls & Virtual Webcam:** Active `MediaSession` playback control, incoming call alerts/actions, and a macOS 12.3+ `CoreMediaIO` Camera Extension (with in-app preview fallback on 12.0–12.2).
- **Conduit Ring (Quick Action Launcher):** Floating macOS command launcher with configurable global hotkey and menu bar companion.

---

## Repository Structure

```text
conduit/
├── macos/
│   ├── App/                        # App entry point, NSApplicationDelegate, MenuBar, Window management
│   ├── Features/
│   │   ├── Dashboard/              # Active device status, health, battery, storage, recent activity
│   │   ├── Devices/                # QR pairing, trusted device management, transport switching
│   │   ├── Files/                  # Two-way chunked transfers, storage browser, Finder drag-and-drop
│   │   ├── Photos/                 # Paginated gallery, thumbnail cache, Finder drag export
│   │   ├── Notifications/          # Notification center, per-app rules, inline reply routing
│   │   ├── Messages/               # SMS threads, search, compose, notification-reply bridge
│   │   ├── Clipboard/              # History, pinning, search, size/privacy rules
│   │   ├── Mirroring/              # VideoToolbox H.264 decoder, Metal/AVSampleBufferDisplayLayer view, input
│   │   ├── Calls/                  # Incoming call HUD, answer/decline actions
│   │   ├── Media/                  # Now-playing widget, artwork, playback controls
│   │   ├── Camera/                 # CoreMediaIO Camera Extension host & in-app preview
│   │   ├── QuickRing/              # Floating quick-action launcher & global shortcut manager
│   │   └── Settings/               # Transport preferences, security, diagnostics, updates
│   ├── Core/
│   │   ├── Networking/             # TLS 1.3 NWConnection/NWListener transport & session multiplexer
│   │   ├── Protocol/               # Versioned binary/JSON frame codec & message router
│   │   ├── Security/               # CryptoKit Ed25519/X25519, Keychain identity store, pinning
│   │   ├── Storage/                # CoreData models (history, device metadata, thumbnail index)
│   │   ├── DeviceDiscovery/        # Bonjour (_conduit._tcp) browser & advertiser
│   │   └── USB/                    # IOKit AOA accessory transport & ADB forward bridge
│   ├── Platform/                   # AppKit helpers (NSDragOperation, hotkeys, UNUserNotificationCenter)
│   └── Tests/                      # Unit, protocol codec, crypto, and transport integration tests
│
├── android/
│   ├── app/                        # Application class, DI graph, Foreground Services, MainActivity
│   ├── core/
│   │   ├── networking/             # TLS 1.3 socket server/client, Wi-Fi/USB transport abstraction
│   │   ├── protocol/               # Shared Kotlinx Serialization frames & chunked stream engine
│   │   ├── security/               # Android Keystore identities, QR pairing crypto, EncryptedPrefs
│   │   └── storage/                # Room DB (paired Macs, transfer logs, clipboard history, app rules)
│   ├── feature/
│   │   ├── home/                   # Paired Macs, live connection badge, quick actions
│   │   ├── devices/                # NSD discovery, CameraX QR scanner, pairing confirmation
│   │   ├── files/                  # SAF / MediaStore / File browser & chunked transfer workers
│   │   ├── photos/                 # MediaStore paginated indexer & thumbnail transcoder
│   │   ├── clipboard/              # Clipboard monitor, Quick Settings Tile, Share trampoline
│   │   ├── notifications/          # NotificationListenerService, icon cache, RemoteInput dispatcher
│   │   ├── messages/               # Telephony SMS provider bridge (where permitted)
│   │   ├── mirroring/              # MediaProjection + MediaCodec H.264 encoder + ADB control helper
│   │   ├── calls/                  # TelecomManager / PhoneStateListener bridge
│   │   ├── media/                  # MediaSessionManager active controller bridge
│   │   ├── camera/                 # CameraX H.264/MJPEG webcam streamer
│   │   └── settings/               # Permissions checklist, OEM battery guide, diagnostics
│   └── tests/                      # JUnit5, protocol parity, and instrumented Android tests
│
├── protocol/
│   ├── specification/              # Versioned wire protocol & state machine specifications
│   └── schemas/                    # JSON schemas & binary frame definitions shared by macOS/Android
│
├── docs/
│   ├── prd.md                      # Deliverable 1: Product Requirements Document
│   ├── architecture.md             # Deliverable 2: System Architecture & Diagrams
│   ├── tech-stack.md               # Deliverable 3: macOS & Android Technology Stack
│   ├── security.md                 # Deliverable 5: Pairing, Auth & Privacy Architecture
│   ├── feasibility-matrix.md       # Deliverable 6: Feature Feasibility Matrix
│   ├── intel-apple-silicon-matrix.md # Deliverable 7: Intel x86_64 vs Apple Silicon Compatibility
│   ├── permissions.md              # Deliverable 8: Android Permissions & API Compatibility Matrix
│   ├── wireframes.md               # Deliverable 9: macOS & Android UI Wireframes
│   ├── roadmap.md                  # Deliverable 10: Phased Development Roadmap
│   └── development.md              # Local build, signing, and testing guide
│
└── README.md                       # Project overview & Deliverable 11: Initial Repository Structure
```

---

## Documentation Index (Initial Deliverables)

| # | Deliverable | Document |
|---|---|---|
| 1 | Product Requirements Document (PRD) | [`docs/prd.md`](docs/prd.md) |
| 2 | Complete System Architecture Diagram | [`docs/architecture.md`](docs/architecture.md) |
| 3 | macOS & Android Technology Stack | [`docs/tech-stack.md`](docs/tech-stack.md) |
| 4 | Communication Protocol Specification | [`protocol/specification/protocol-v1.md`](protocol/specification/protocol-v1.md) & [`protocol/schemas/`](protocol/schemas/) |
| 5 | Device Pairing & Authentication Design | [`docs/security.md`](docs/security.md) |
| 6 | Feature Feasibility Matrix | [`docs/feasibility-matrix.md`](docs/feasibility-matrix.md) |
| 7 | Intel vs. Apple Silicon Compatibility Matrix | [`docs/intel-apple-silicon-matrix.md`](docs/intel-apple-silicon-matrix.md) |
| 8 | Android Permissions & API Compatibility Matrix | [`docs/permissions.md`](docs/permissions.md) |
| 9 | UI Wireframes (macOS & Android) | [`docs/wireframes.md`](docs/wireframes.md) |
| 10 | Phased Development Roadmap | [`docs/roadmap.md`](docs/roadmap.md) |
| 11 | Initial Repository Structure | [`README.md`](README.md) & [`docs/development.md`](docs/development.md) |
