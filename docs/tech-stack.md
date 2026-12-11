# Deliverable 3 — macOS and Android Technology Stack

## 1. Local Toolchain Verified on Development Host
- **Host Architecture:** `x86_64` (Intel Mac) running macOS 26.7.3 (Build `25G342`)
- **Swift / Xcode:** Apple Swift `6.3.2`, Xcode `26.5` (Build `17F42`)
- **Java / Android SDK:** OpenJDK `25.0.4.1` (Android Studio JBR), Android SDK Build-Tools `36.0.0`, Platform `android-37.0`, ADB platform-tools installed at `~/Library/Android/sdk/platform-tools/adb`

---

## 2. macOS Desktop Application Stack

| Layer | Technology Choice | Deployment Target & Intel Notes | Rationale |
|---|---|---|---|
| **Language** | Swift 6 (strict concurrency where practical, `@preconcurrency` bridges for C/IOKit) | macOS 12.0+ (`x86_64` + `arm64`) | Native memory safety, structured concurrency (`async`/`await`, `AsyncStream`), zero runtime overhead. |
| **UI Framework** | SwiftUI + AppKit (`NSWindow`, `NSSplitViewController`, `NSStatusItem`, `NSPanel`) | macOS 12.0+ | `NavigationSplitView` requires macOS 13+; using AppKit `NSSplitViewController` hosting SwiftUI views guarantees authentic native sidebar physics, window restoration, and `NSFilePromiseProvider` Finder drag-and-drop on macOS 12+. |
| **Networking & Discovery** | `Network.framework` (`NWListener`, `NWConnection`, `NWBrowser`, `NWProtocolTLS`) | macOS 10.14+ | Kernel-efficient event-driven I/O, native Bonjour `_conduit._tcp` browsing, and low-overhead TLS 1.3 without third-party OpenSSL/BoringSSL Universal 2 binary bloat. |
| **USB Transport** | `IOKit` (`IOUSBHost` / `IOUSBDeviceInterface`) for AOA + `Process`/socket bridge for ADB | macOS 12.0+ | Enables USB connectivity without Developer Options via AOA, plus ADB forwarding when debugging is enabled. |
| **Cryptography & Secrets** | `CryptoKit` (`Curve25519`, `SHA256`, `AES.GCM`) + `Security.framework` (Keychain + `SecIdentity`) | macOS 10.15+ | Hardware-accelerated crypto on both Intel (AES-NI / T2) and Apple Silicon; Keychain enforces local secret protection. |
| **Persistence** | `CoreData` (SQLite store) + bounded LRU disk cache (`FileManager`) | macOS 12.0+ | `SwiftData` requires macOS 14.0+, so `CoreData` is mandatory to cleanly support macOS 12 Monterey and 13 Ventura. |
| **Video Decoding & Display** | `VideoToolbox` (`VTDecompressionSession`) + `AVSampleBufferDisplayLayer` / `Metal` | macOS 12.0+ | Hardware H.264/HEVC decode on Intel Quick Sync / T2 and Apple Silicon Media Engine, with automatic software decode fallback on unsupported GPUs. |
| **Virtual Webcam** | `CoreMediaIO` (`CMIOExtensionProvider`) | macOS 12.3+ | Official Apple replacement for deprecated DAL plugins. Graceful fallback to in-app preview on macOS 12.0–12.2. |
| **Notifications & Shortcuts** | `UserNotifications` (`UNUserNotificationCenter`), Carbon `RegisterEventHotKey` / `NSEvent` | macOS 12.0+ | Native inline-reply notifications; Carbon `RegisterEventHotKey` registers the Conduit Ring global shortcut without requiring invasive Accessibility permissions. |
| **QR Generation** | `CoreImage` (`CIQRCodeGenerator`) | macOS 12.0+ | Zero third-party dependencies. |
| **Packaging & Updates** | Universal 2 `.app` (`lipo` / Xcode `ARCHS="x86_64 arm64"`), Developer ID + Notarization, DMG, Sparkle 2.x (MIT, Universal 2) | macOS 12.0+ | Standard industry update mechanism supporting Intel & Apple Silicon EdDSA-signed updates. |

---

## 3. Android Companion Application Stack

| Layer | Technology Choice | Min API Compatibility | Rationale |
|---|---|---|---|
| **Language** | Kotlin 2.x + Kotlin Coroutines & Flow | API 26+ | Idiomatic async pipelines, structured cancellation on service teardown. |
| **UI Framework** | Jetpack Compose + Material 3 (`material3-window-size-class`) | API 21+ | Adaptive phone & tablet layouts, dynamic theming, crisp animations. |
| **Dependency Injection** | Hilt (or manual modular DI / Koin — **Hilt** recommended with KSP) | API 21+ | Compile-time DI across foreground services, WorkManager workers, and ViewModels. |
| **Serialization** | `kotlinx.serialization` (JSON) + custom binary chunk header | API 21+ | Reflection-free, R8-friendly, strict schema parity with Swift `Codable`. |
| **Networking & Discovery** | `NsdManager` (mDNS) + Java `SSLSocket` / `SSLServerSocket` (Conscrypt/platform TLS 1.3) + `ConnectivityManager.NetworkCallback` | API 26+ (TLS 1.3 native API 29+, Conscrypt fallback API 26–28) | Note: Android 8.0–9 (API 26–28) platform `SSLSocket` only supports up to TLS 1.2 unless Conscrypt (`org.conscrypt:conscrypt-android`, Apache-2.0) is bundled for uniform TLS 1.3 across API 26–37! Let's include Conscrypt or negotiate TLS 1.3 with TLS 1.2 AEAD fallback (`TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384`). |
| **Cryptography & Secrets** | Android Keystore (`Ed25519` API 33+ or `ECDSA P-256` API 26+!) + `EncryptedSharedPreferences` / Tink (Apache-2.0) | API 26+ | **Critical API check:** Android Keystore hardware-backed `Ed25519` was added in API 33! For API 26–32 compatibility, either use **ECDSA P-256** inside Android Keystore (supported since API 23) for TLS/identity OR store Ed25519 key material AES-GCM wrapped by a Keystore MasterKey. Using **ECDSA P-256 in Keystore / SecIdentity** or **Keystore-wrapped Ed25519** keeps API 26+ uniform! |
| **Persistence** | Room (`androidx.room`) + DataStore | API 26+ | Stores paired Macs, transfer queue/history, clipboard history, per-app notification rules. |
| **Background Execution** | Foreground Services (`connectedDevice`, `dataSync`, `mediaProjection`, `camera`), `WorkManager`, `NotificationListenerService` | API 26–37 | Explicit `foregroundServiceType` compliance for Android 14+. |
| **QR Scanning** | `CameraX` + `ML Kit Barcode Scanning` (bundled/unbundled) or `ZXing` (Apache-2.0) | API 26+ | **License & Privacy note:** `ZXing` (Apache-2.0) is 100% offline, tiny, open-source, and contains zero Google Play Services telemetry—ideal for Conduit's privacy-first ethos and F-Droid/direct APK compatibility. |
| **Media & Screen Capture** | `MediaProjection` + `MediaCodec` (H.264/AVC hardware encoder), `CameraX`, `MediaSessionManager` | API 26+ | Official Android APIs; hardware-accelerated H.264 reduces battery drain and thermal throttling. |
| **Files & Photos** | `MediaStore` + Storage Access Framework (`DocumentFile` / `DocumentsContract`) + optional `MANAGE_EXTERNAL_STORAGE` (direct flavor) | API 26+ | Play Store compliant while supporting full storage access for sideloaded users. |

---

## 4. Third-Party Dependency & License Audit Policy
Every third-party dependency must be:
1. Permissively licensed (MIT, BSD, Apache-2.0) — **no GPL/AGPL viral components** bundled into proprietary or App Store-restricted binaries.
2. Universal 2 compatible on macOS (`x86_64` + `arm64`).
3. Audited for zero telemetry or external network calls.

| Candidate Library | Platform | License | Purpose |
|---|---|---|---|
| **Sparkle 2** | macOS | MIT | Signed app auto-updates (Universal 2) |
| **ZXing Core** | Android | Apache-2.0 | Offline QR decoding (zero telemetry) |
| **Conscrypt** (optional if strict TLS 1.3 required on API 26–28) | Android | Apache-2.0 | Uniform TLS 1.3 on Android 8–9 |
| **Kotlinx Serialization / Coroutines / Room / CameraX / Jetpack** | Android | Apache-2.0 | Standard Kotlin & AndroidX stack |

*(Note: For Screen Mirroring & Remote Control, Conduit implements its own clean-room Apache/MIT-compatible `ConduitInputAgent` launched via `adb shell app_process` rather than bundling external binaries, avoiding any GPL/redistribution surprises.)*
