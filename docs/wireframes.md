# Deliverable 9 — UI Wireframes (macOS & Android)

## 1. macOS Aesthetic & Layout Philosophy
- **Native macOS Chrome:** Translucent `NSVisualEffectView` sidebar (`behindWindow` material), unified titlebar/toolbar, SF Symbols, system accent colors, zero unnecessary heavy drop shadows or web-dashboard cards.
- **Every View Has Explicit States:** Loading, Connected/Populated, Empty, Disconnected (with fast reconnect CTA), and Error (actionable remediation).

### 1.1 Main macOS Window & Dashboard Wireframe

```text
+---------------------------------------------------------------------------------------------------+
| ● ● ●   Conduit                                  [ ● Pixel 9 Pro • Wi-Fi 5GHz (12ms) ▾ ]  [ + ]   |
+---------------------+-----------------------------------------------------------------------------+
|  DEVICE             |  Dashboard                                                                  |
|  [■] Dashboard      |  -------------------------------------------------------------------------  |
|  [📱] Devices       |  Pixel 9 Pro                              Android 15 • Wi-Fi • 12 ms RTT   |
|                     |  Battery: 84% (Charging)                  Storage: 142 GB free / 256 GB     |
|  WORKSPACE          |  [ Send Files ]  [ Mirror Screen ]  [ Send Clipboard ]  [ Switch to USB ]   |
|  [📁] Files         |                                                                             |
|  [🖼] Photos        |  RECENT NOTIFICATIONS                     RECENT TRANSFERS                  |
|  [🔔] Notifications |  +-----------------------------------+   +-------------------------------+  |
|  [💬] Messages      |  | 💬 Signal · Maya          2m ago  |   | ↑ design-deck.pdf      18 MB  |  |
|  [📋] Clipboard     |  | "Sent the updated keynote slides" |   |   Completed · SHA-256 OK      |  |
|                     |  | [ Reply ]  [ Dismiss ]            |   | ↓ IMG_4821.jpg        4.2 MB  |  |
|  LIVE CONTROL       |  +-----------------------------------+   |   Completed · Downloads/      |  |
|  [📺] Mirroring     |  | 📦 Package Delivered     18m ago  |   +-------------------------------+  |
|  [📞] Calls         |  | "Left at front porch"             |                                      |
|  [🎵] Media         |  +-----------------------------------+   CLIPBOARD HISTORY                  |
|  [📷] Camera        |                                          | +-----------------------------+  |
|                     |  MEDIA NOW PLAYING                       | | 🔗 https://developer.apple..|  |
|  SYSTEM             |  [♪] Midnight City — M83                 | | 📋 "xcodebuild -arch x86_64" |  |
|  [⚡] Activity      |      [ ⏮ ]  [ ⏸ ]  [ ⏭ ]               | +-----------------------------+  |
|  [⚙] Settings       |                                                                             |
+---------------------+-----------------------------------------------------------------------------+
```

### 1.2 QR Pairing Modal (Devices → Add Device)

```text
+---------------------------------------------------------------+
|  Pair an Android Device                                   [✕] |
|                                                               |
|     +-------------------+    1. Open Conduit on Android       |
|     | ▄▄▄▄▄ ▄▄  ▄ ▄▄▄▄▄ |    2. Tap Devices → Scan QR Code    |
|     | █   █ ▀▄█ █ █   █ |    3. Verify code matches:          |
|     | █▄▄▄█ ▄▀▄ █ █▄▄▄█ |                                     |
|     | ▄▄ ▄▀▄ ▄▄█▄ ▄▄ ▄  |       Confirmation Code: 482 915    |
|     | ▄▄▄▄▄ ▀▄▀▄ ▀▄ ▄█  |       Expires in: 01:18             |
|     +-------------------+                                     |
|                                                               |
|  Can't scan? [ Copy Manual Pairing URI ]   [ Regenerate QR ]  |
+---------------------------------------------------------------+
```

### 1.3 Conduit Ring (Floating Quick-Action Launcher — `⌥Space`)

```text
               +------------------------------------------+
               |  🔍 Search actions, files, clipboard...  |
               +------------------------------------------+
               |   [📁 Send Files]      [🖼 Photos]       |
               |   [📋 Clipboard]       [🔔 Alerts (3)]   |
               |   [📺 Mirror Screen]   [💬 Messages]     |
               |   [🎵 Media Controls]  [📱 Pixel 9 ▾]    |
               +------------------------------------------+
```
*(Compact translucent `NSPanel` centered on the active display, keyboard-navigable with arrow keys, `1–8` shortcuts, and `Esc` to dismiss.)*

### 1.4 Screen Mirroring Window

```text
+-------------------------------------------------------------------+
| ● ● ●   Pixel 9 Pro — Mirroring     [1080p • 60fps ▾] [↻] [⛶]     |
+-------------------------------------------------------------------+
|                   +---------------------------+                   |
|                   | 9:41         📶 🔋 84%    |                   |
|                   |                           |                   |
|                   |    Live Android Screen    |                   |
|                   |    (VideoToolbox H.264)   |                   |
|                   |                           |                   |
|                   |                           |                   |
|                   +---------------------------+                   |
|  [ ◁ Back ]  [ ○ Home ]  [ □ Recents ]  |  ADB Control: Active ✓ |
+-------------------------------------------------------------------+
```

---

## 2. Android Companion UI (Jetpack Compose / Material 3)

Adaptive layout: Bottom Navigation Bar on phones (`Compact`), Navigation Rail on foldables/tablets (`Medium`/`Expanded`).

```text
+---------------------------------------+     +---------------------------------------+
|  Conduit                   [QR] [⚙]   |     |  Devices                              |
|---------------------------------------|     |---------------------------------------|
|  +---------------------------------+  |     |  PAIRED MACS                          |
|  | ● Connected to MacBook Pro      |  |     |  +---------------------------------+  |
|  |   Wi-Fi 5 GHz · TLS 1.3 · 11ms  |  |     |  | 💻 MacBook Pro (Intel x86_64)   |  |
|  |   [ Switch Transport ]          |  |     |  |    Connected via Wi-Fi          |  |
|  +---------------------------------+  |     |  |    [ Disconnect ]   [ Forget ]    |  |
|                                       |     |  +---------------------------------+  |
|  QUICK ACTIONS                        |     |                                       |
|  [ Send Files ]   [ Send Clipboard ]  |     |  NEARBY ON WI-FI                      |
|  [ Share Screen ] [ Mac Webcam ]      |     |  • Studio Mac (Bonjour)    [ Pair ]   |
|                                       |     |                                       |
|  RECENT TRANSFERS                     |     |  +---------------------------------+  |
|  ↑ IMG_4821.jpg · 4.2 MB · Done       |     |  |       [ 📷 Scan Mac QR Code ]   |  |
|  ↓ design-deck.pdf · 18 MB · Done     |     |  +---------------------------------+  |
|                                       |     |                                       |
|  [Home] [Devices] [Files] [Clip] [🔔] |     |  [Home] [Devices] [Files] [Clip] [🔔] |
+---------------------------------------+     +---------------------------------------+
```

### Android Settings & Permissions Checklist Screen
Shows explicit status chips (`Granted`, `Action Needed`, `Optional — ADB`) for:
1. Notifications Permission (`POST_NOTIFICATIONS`)
2. Notification Access (`NotificationListenerService`)
3. Photos & Storage Access (`MediaStore` / SAF Folder Grants)
4. Background Reliability (Battery Optimization exclusion status + OEM guide)
5. USB & ADB Diagnostics (AOA mode status + ADB Wireless/USB status)
