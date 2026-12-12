<div align="center">

# Conduit

**Connect your Android phone seamlessly to your Mac — no accounts, no cloud, no cables required.**

Transfer files, copy and paste text or images across devices, read Android notifications and reply from your Mac, browse your phone's photo gallery, and view SMS messages directly over your local Wi-Fi or USB.

[![Download Latest Release](https://img.shields.io/badge/Download-Latest%20Release-0A84FF?style=for-the-badge)](https://github.com/Harshshah6/conduit/releases/latest)
[![macOS](https://img.shields.io/badge/macOS-12%2B%20(Intel%20%26%20Apple%20Silicon)-000000?logo=apple)](https://github.com/Harshshah6/conduit/releases/latest)
[![Android](https://img.shields.io/badge/Android-8.0%2B-3DDC84?logo=android&logoColor=white)](https://github.com/Harshshah6/conduit/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

</div>

---

## What You Can Do With Conduit

- **Fast Two-Way File Transfers:** Send photos, videos, documents, or entire folders between Mac and Android—or drag files directly from Finder into Conduit and out of Conduit back into Finder.
- **Universal Clipboard:** Copy text, links, or images on your Mac and paste on Android (and vice versa) with searchable clipboard history and pinned items.
- **Android Notifications on Mac:** Get live phone notifications on your Mac desktop, dismiss alerts, filter out apps you don't want mirrored, and type quick inline replies.
- **Photos & Videos Browser:** Browse your Android gallery with thumbnails, filter by photos or videos, preview full-size images, and drag pictures straight into Finder.
- **SMS Conversations:** Read SMS threads and send replies right from your Mac *(requires the Direct Android APK build and SMS permission)*.
- **Private & Local-First:** Devices pair using an expiring QR code and verify a matching 6-digit security code. Everything stays on your local Wi-Fi network or USB cable—encrypted end-to-end, with zero cloud servers or sign-ins.

---

## 5-Minute Getting Started Guide

### 1. Install Conduit on Your Mac

1. Download **`Conduit-macOS-Universal.dmg`** from the [Latest Release](https://github.com/Harshshah6/conduit/releases/latest) (works on both **Intel** and **Apple Silicon** Macs running macOS 12 Monterey or newer).
2. Open the DMG and drag **Conduit.app** into your **Applications** folder.
3. **First-time launch tip:** Because Conduit is an open-source build that is not yet Apple-notarized, macOS Gatekeeper may ask you to confirm opening it:
   - Right-click (or Control-click) **Conduit.app** in Applications and click **Open**, **or**
   - Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.

### 2. Install Conduit on Your Android Phone

Download one of the ready-to-install APKs from the [Latest Release](https://github.com/Harshshah6/conduit/releases/latest):

- **`Conduit-Android-play-debug.apk`** — Standard build (Files, Clipboard, Notifications + inline replies, Photos).
- **`Conduit-Android-direct-debug.apk`** — Full-featured direct build (adds full **SMS inbox reading & sending** support).

Open the `.apk` file on your Android phone and allow **Install unknown apps** when prompted.

### 3. Pair Your Devices (Takes 15 Seconds)

1. Make sure your Mac and Android phone are on the **same Wi-Fi network** (or connected via USB).
2. Open **Conduit** on your Mac and click **Add Device** (top toolbar) to show a QR code.
3. Open **Conduit** on your Android phone, tap the **QR Scanner** icon, and scan the code on your Mac screen.
4. Confirm that the **6-digit verification code** matches on both screens and tap **Approve**.

### 4. Grant Recommended Permissions on Android

Open the **Settings** tab (and **Alerts** tab) inside the Android app to enable the features you want:

- **Notification Access:** Lets Conduit forward Android alerts and quick replies to your Mac.
- **Photos & Videos:** Lets you browse and download your phone's gallery from Mac.
- **Battery Optimization → Unrestricted:** Recommended on Xiaomi (MIUI/HyperOS), Samsung, OnePlus, and Oppo phones so Android doesn't pause Conduit when your screen turns off.
- **SMS Permissions** *(Direct APK only)*: Required to browse SMS threads and send texts from Mac.

---

## Everyday Tips & Troubleshooting

- **Sharing clipboard from Android to Mac:** Android restricts apps from silently reading the clipboard in the background on Android 10+. Whenever you want to push something you copied on Android to your Mac:
  - Tap **Send Clipboard** inside the Conduit Android app, **or**
  - Add Conduit's **Send Clipboard** tile to your Android Quick Settings shade, **or**
  - Use Android's **Share** menu on any link, text, or image and choose **Conduit**.
- **Notifications appear in Conduit's list, but no macOS banner pops up:**
  1. Click **Enable macOS Alerts** (or **Test Banner**) in Conduit's **Notifications** view.
  2. Open **System Settings → Notifications → Conduit** and verify **Allow Notifications** is turned **On** and alert style is set to **Banners** or **Alerts**.
- **Using USB instead of Wi-Fi:** Connect your phone with a USB cable. Basic ADB-tunneled connections work automatically when **USB Debugging** is turned on in Android Developer Options; Wi-Fi works with zero Developer Options setup.

---

## Roadmap

- [x] **Phase 0 — Architecture & Protocol Design**
- [x] **Phase 1 — Pairing, Wi-Fi Discovery, USB/ADB & Encrypted Link**
- [x] **Phase 2 — Two-Way File Transfers, Finder Drag-and-Drop & Universal Clipboard**
- [x] **Phase 3 — Notification Mirroring, Photo Gallery & SMS Integration**
- [x] **Phase 4 — Screen Mirroring, Remote Mouse/Keyboard Control, Media & Call Controls, Camera Preview**
- [ ] **Phase 5 — Floating Quick Ring Launcher, Menu Bar Controls & Performance Polish**
- [ ] **Phase 6 — Signed & Notarized Release Builds & Auto-Updates**

---

## For Developers (Build From Source)

### Requirements
- **macOS:** Xcode 15+ / Swift 5.10+ (`macOS 12+` target, builds Universal 2 `x86_64` + `arm64`)
- **Android:** JDK 17+, Android SDK (`minSdk 26`, `compileSdk 37`)

### Build & Test Commands

```bash
# macOS: Run unit tests and build Universal 2 Conduit.app
cd macos
swift test
swift build -c release --arch x86_64 --arch arm64
./scripts/package_app.sh

# Android: Run unit tests and build Play + Direct APKs
cd android
./gradlew :core:protocol:test :app:testPlayDebugUnitTest :app:assemblePlayDebug :app:assembleDirectDebug
```

### Documentation & Architecture
- [Architecture Overview](docs/architecture.md) · [Protocol v1 Spec](protocol/specification/protocol-v1.md) · [Security Model](docs/security.md)
- [Permissions Matrix](docs/permissions.md) · [Intel vs. Apple Silicon Notes](docs/intel-apple-silicon-matrix.md) · [Roadmap](docs/roadmap.md)

---

## License

Conduit is open source under the [MIT License](LICENSE).
