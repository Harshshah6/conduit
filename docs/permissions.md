# Deliverable 8 — Android Permissions & API Compatibility Matrix

**Target SDK Range:** `minSdk = 26` (Android 8.0 Oreo) through `targetSdk = 36/37` (Android 16/17).

---

## 1. Compatibility Assessment Summary (minSdk 26)
Setting `minSdk = 26` covers ~98%+ of active Android devices while providing:
- `NotificationChannel` (API 26+)
- `TelecomManager.acceptRingingCall()` (`ANSWER_PHONE_CALLS`, API 26+)
- `Autofill` / modern `JobScheduler` / foreground service channels (API 26+)
- Hardware-backed ECDSA P-256 in Android Keystore (API 23+)

Key API cliffs handled explicitly in code:
- **API 26–27 vs. 28+:** `TelecomManager.endCall()` requires **API 28**; API 26–27 hides the Decline button or marks it unsupported.
- **API 26–28 vs. 29+ (Android 10):** Scoped Storage introduced; background clipboard reads blocked; `foregroundServiceType` required for `mediaProjection`; TLS 1.3 enabled natively in platform `SSLSocket` on API 29+ (Conscrypt or TLS 1.2 AEAD fallback used on API 26–28).
- **API 30+ (Android 11):** `MANAGE_EXTERNAL_STORAGE` introduced; Wireless Debugging (`adb pair`) introduced.
- **API 33+ (Android 13):** `POST_NOTIFICATIONS` runtime permission; granular `READ_MEDIA_IMAGES`/`READ_MEDIA_VIDEO`; `ClipDescription.EXTRA_IS_SENSITIVE`.
- **API 34+ (Android 14):** Explicit `FOREGROUND_SERVICE_*` permissions (`CONNECTED_DEVICE`, `DATA_SYNC`, `MEDIA_PROJECTION`, `CAMERA`); `READ_MEDIA_VISUAL_USER_SELECTED`; single-session `MediaProjection` consent re-prompt.

---

## 2. Complete Permissions Matrix

| Permission / Special Access | API Scope | Feature | Play Store Policy Status | Behavior When Denied |
|---|---|---|---|---|
| `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE`, `CHANGE_WIFI_MULTICAST_STATE` | API 26+ (Normal) | Wi-Fi TLS + NSD mDNS | Allowed | Core networking unavailable if disabled by OS firewall. |
| `POST_NOTIFICATIONS` | API 33+ (Runtime) | Persistent link notification & foreground services | Allowed (Essential for FGS) | User guided in Settings; background FGS still runs on some OEMs but status notification is hidden. |
| `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_CONNECTED_DEVICE` + `FOREGROUND_SERVICE_DATA_SYNC` | API 28+ / 34+ (Normal + Manifest FGS type) | Persistent Mac link & background chunked transfers | Allowed | Link stays active only while app is in foreground; WorkManager handles deferred sync. |
| `FOREGROUND_SERVICE_MEDIA_PROJECTION` | API 34+ | Screen mirroring foreground service | Allowed | Mirroring disabled until granted. |
| `FOREGROUND_SERVICE_CAMERA` | API 34+ | Virtual webcam foreground service | Allowed | Webcam feature disabled. |
| `CAMERA` | API 26+ (Runtime) | QR pairing scanner & Virtual Webcam | Allowed | Manual pairing code/URI entry fallback works without Camera! Webcam unavailable. |
| `READ_MEDIA_IMAGES` & `READ_MEDIA_VIDEO` (`READ_MEDIA_VISUAL_USER_SELECTED` API 34+) | API 33+ (Runtime) | Photo & Video gallery browsing | Allowed (Photo Picker / Media gallery justification) | Photos tab prompts user or allows selecting individual photos (API 34+). |
| `READ_EXTERNAL_STORAGE` / `WRITE_EXTERNAL_STORAGE` | API 26–32 (Runtime) | Files & Photos on Android 8–12 | Allowed | Falls back to SAF `ACTION_OPEN_DOCUMENT_TREE`. |
| `MANAGE_EXTERNAL_STORAGE` | API 30+ (Special Access) | Full `/sdcard` storage browser | **Restricted on Play** (Direct APK / Sideload flavor only) | Play Store flavor uses SAF folder picker (`ACTION_OPEN_DOCUMENT_TREE`) with zero Play policy risk. |
| `BIND_NOTIFICATION_LISTENER_SERVICE` | API 26+ (Special Access) | Notification mirroring, inline reply, `MediaSessionManager` media controls | Allowed | Notifications & Media Controls tabs show guided setup card; other features work normally. |
| `READ_CONTACTS` | API 26+ (Runtime) | Resolve caller names & SMS contact names | Allowed (when SMS/Calls enabled) | Displays raw phone numbers instead of contact names. |
| `READ_PHONE_STATE` | API 26+ (Runtime) | Incoming call state detection | Allowed | Call Controls feature disabled. |
| `ANSWER_PHONE_CALLS` | API 26+ (Runtime) | Answer call (`API 26+`) / Decline call (`API 28+`) | Allowed | Incoming call alert shows read-only notification without answer/decline buttons. |
| `READ_SMS`, `RECEIVE_SMS`, `SEND_SMS` | API 26+ (Runtime) | Full SMS thread browsing & direct SMS sending | **Play-Restricted** unless Default SMS Role (`ROLE_SMS`) | Play flavor uses `NotificationListenerService` for SMS alert/reply; Direct APK requests runtime SMS permissions. |
| `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` | API 26+ (Special Intent) | Survive aggressive OEM background kills (Samsung, Xiaomi, OnePlus) | Restricted if unprompted; Conduit uses `ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS` list redirect (Play-safe!) | Shows OEM-specific battery whitelist instructions in Settings → Diagnostics. |

---

## 3. OEM Background Execution Strategy
Because Samsung (OneUI Sleeping Apps), Xiaomi (MIUI Autostart), Oppo/OnePlus (ColorOS), and Huawei aggressively terminate background services:
1. Run an explicit **`connectedDevice` Foreground Service** while linked to a Mac with a low-priority silent notification (showing connected Mac name + "Send Clipboard" / "Disconnect" quick actions).
2. Listen to `ConnectivityManager.NetworkCallback` instead of polling sockets.
3. Persist incomplete chunked file transfer states in **Room** and schedule **WorkManager** (`Expedited` / constrained on `CONNECTED`) for recovery if the process is killed.
4. Provide an interactive **Diagnostics & Battery Health** wizard in Android Settings linking directly to the OEM's battery exclusion screen (`Settings.ACTION_APPLICATION_DETAILS_SETTINGS` / `ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS`).
