# Deliverable 2 — Complete System Architecture

## 1. High-Level Component Architecture

Conduit is structured around three independent layers:
1. **macOS Client (`Conduit.app` + optional `ConduitCameraExtension.appex`)**
2. **Android Companion (`Conduit.apk` + optional ADB-launched `ConduitInputAgent`)**
3. **Shared Protocol & Transport Abstraction (`ConduitProtocol v1`)**

Every feature module talks exclusively to a unified **Session & Multiplexer Facade**, never opening raw sockets or implementing custom crypto.

```mermaid
flowchart TB
    subgraph MAC["macOS Client (Universal 2: x86_64 + arm64, macOS 12+)"]
        MAC_UI["SwiftUI + AppKit Views<br/>(Sidebar Shell, Conduit Ring, MenuBar, Mirror Window)"]
        MAC_FEAT["Feature Modules<br/>(Dashboard, Files, Photos, Clipboard, Notifications, Messages, Mirroring, Calls, Media, Camera)"]
        MAC_STORE["Local Storage<br/>(CoreData History + Keychain Identities + LRU Thumbnail Cache)"]
        MAC_PROTO["Protocol Engine<br/>(Binary/JSON Frame Codec + Stream Multiplexer + Chunk Manager)"]
        MAC_SEC["Security Layer<br/>(CryptoKit Ed25519/X25519 + TLS 1.3 Pinning + SAS Pairing)"]
        MAC_TRANS["Transport Layer"]
        MAC_WIFI["Wi-Fi Transport<br/>(Network.framework + Bonjour _conduit._tcp)"]
        MAC_USB["USB Transport<br/>(IOKit AOA Driver + ADB Forward Bridge)"]
        MAC_CMIO["CoreMediaIO Camera Extension<br/>(macOS 12.3+ Virtual Webcam)"]

        MAC_UI --> MAC_FEAT
        MAC_FEAT --> MAC_STORE
        MAC_FEAT --> MAC_PROTO
        MAC_FEAT --> MAC_CMIO
        MAC_PROTO --> MAC_SEC
        MAC_SEC --> MAC_TRANS
        MAC_TRANS --> MAC_WIFI
        MAC_TRANS --> MAC_USB
    end

    subgraph WIRE["Shared Conduit Protocol v1 (TLS 1.3 + Framed Streams)"]
        CHAN_CTRL["Channel 0: Control / Heartbeat / Capabilities"]
        CHAN_EVENT["Channel 1: Events (Notifications, Clipboard, Calls, Media, SMS)"]
        CHAN_BULK["Channel 2..N: Chunked Bulk Streams (Files, Photos, Thumbnails)"]
        CHAN_MEDIA["Channel M: Low-Latency Media (H.264 Mirroring, Webcam, Input)"]
    end

    subgraph AND["Android Companion (Kotlin + Jetpack Compose, API 26+)"]
        AND_UI["Jetpack Compose UI<br/>(Home, Devices, Files, Clipboard, Notifications, Settings)"]
        AND_SVC["Foreground Services<br/>(ConduitLinkService, MediaProjectionSvc, CameraSvc, NotificationListenerSvc)"]
        AND_FEAT["Feature Providers<br/>(SAF/MediaStore, Clipboard, Telephony/SMS, MediaSessionManager, CameraX)"]
        AND_STORE["Local Storage<br/>(Room DB + Android Keystore + EncryptedSharedPrefs)"]
        AND_PROTO["Protocol Engine<br/>(Kotlinx Serialization Codec + Stream Multiplexer + Chunk Worker)"]
        AND_SEC["Security Layer<br/>(Keystore Ed25519/X25519 + TLS 1.3 Pinning + CameraX QR Pairing)"]
        AND_TRANS["Transport Layer"]
        AND_WIFI["Wi-Fi Transport<br/>(NSD + TLS Socket Server/Client + NetworkCallback)"]
        AND_USB["USB Transport<br/>(UsbManager AOA Accessory + LocalAbstractSocket for ADB)"]
        AND_ADB["Optional ADB Helper<br/>(app_process InputManager / Control Agent)"]

        AND_UI --> AND_SVC
        AND_SVC --> AND_FEAT
        AND_FEAT --> AND_STORE
        AND_FEAT --> AND_PROTO
        AND_PROTO --> AND_SEC
        AND_SEC --> AND_TRANS
        AND_TRANS --> AND_WIFI
        AND_TRANS --> AND_USB
        AND_ADB -. "Authorized ADB Socket" .- MAC_USB
    end

    MAC_WIFI <== "Direct LAN TLS 1.3" ==> WIRE
    MAC_USB <== "USB AOA / ADB Tunnel + TLS 1.3" ==> WIRE
    WIRE <== "Direct LAN TLS 1.3" ==> AND_WIFI
    WIRE <== "USB AOA / ADB Tunnel + TLS 1.3" ==> AND_USB
```

---

## 2. Transport & Connection State Machine

Conduit strictly separates **transport selection** from **authenticated session state** so switching from Wi-Fi to USB preserves paired identity and allows seamless reconnection.

```mermaid
stateDiagram-v2
    [*] --> Disconnected
    Disconnected --> Discovering : Bonjour/NSD or USB Attach
    Discovering --> Connecting : Candidate Endpoint Found
    Connecting --> TLSHandshake : TCP / AOA / ADB Stream Open
    TLSHandshake --> MutualAuth : TLS 1.3 + Peer Cert Pinning OK
    TLSHandshake --> AuthFailed : Unknown/Revoked Peer Cert
    AuthFailed --> Disconnected : Notify User & Block Auto-Retry
    MutualAuth --> Active : HELLO_ACK & Capability Negotiation
    Active --> Reconnecting : Network Drop / Sleep / Cable Unplug
    Reconnecting --> Connecting : Alternate Transport Available (USB <-> Wi-Fi)
    Reconnecting --> Disconnected : Timeout / User Disconnect
```

---

## 3. Data Flow Architecture

### 3.1 Multiplexed Frame Pipeline
- **Control & Event Streams** share priority-queued JSON/CBOR-free length-prefixed UTF-8 envelopes so small clipboard updates or incoming call alerts are never blocked behind a 4 GB video transfer.
- **Bulk Streams** (files, photo downloads) run on bounded flow-controlled stream IDs (`256 KiB`–`1 MiB` chunks, max 4 in-flight chunks per stream) with SHA-256 checksums per chunk and per file.
- **Real-Time Media Streams** (Screen Mirroring & Webcam) use drop-oldest bounded queues (`max 3 frames`) so latency never balloons on Wi-Fi congestion.

### 3.2 USB Dual-Path Strategy
1. **Path A — Standard USB (No Developer Options Required): Android Open Accessory (AOA 2.0)**
   - macOS `USBTransport` watches `IOKit` USB attach notifications.
   - If the user enables "USB Without Debugging (AOA)" or connects an Android device without ADB, macOS sends the standard AOA handshake control requests (`51` Get Protocol, `52` Send Identifying Strings `manufacturer="Conduit"`, `model="MacBridge"`, `53` Start Accessory Mode).
   - Android displays the system prompt once ("Open Conduit when this USB accessory is attached?") and opens `ParcelFileDescriptor` via `UsbManager.openAccessory()`.
   - Conduit wraps the AOA bulk byte stream inside the exact same TLS 1.3 + Framed Protocol engine!
2. **Path B — Enhanced USB (Developer Options + USB Debugging Enabled): ADB Forwarding**
   - When ADB is authorized, macOS runs `adb forward tcp:<ephemeral> localabstract:conduit_bridge` (using bundled/system `adb` or libusb ADB client) and connects over loopback into the Android `LocalServerSocket`.
   - Provides maximum USB throughput and enables launching the lightweight `ConduitInputAgent` via `adb shell app_process` for mouse, keyboard, and gesture injection during screen mirroring.

### 3.3 Virtual Webcam Data Flow (macOS)
```mermaid
sequenceDiagram
    participant Cam as Android CameraX + MediaCodec
    participant Proto as TLS 1.3 Media Stream
    participant Host as Conduit.app (VideoToolbox)
    participant Mach as App Group Shared Memory / XPC
    participant CMIO as ConduitCameraExtension (.appex)
    participant Zoom as macOS Apps (Zoom/Meet/OBS)

    Zoom->>CMIO: Start Video Stream (1080p30 NV12/BGRA)
    CMIO->>Host: Request Camera Stream (XPC / Mach)
    Host->>Proto: CAMERA_START(lens=rear, 1920x1080, 30fps)
    Proto->>Cam: Start CameraX + H.264 Encoder
    loop Video Frames
        Cam->>Proto: H.264 NAL Units + PTS
        Proto->>Host: MEDIA_FRAME(stream=webcam)
        Host->>Host: VideoToolbox Decode -> CVPixelBuffer (NV12)
        Host->>Mach: Write CVPixelBuffer IOSurface / RingBuffer
        Mach->>CMIO: Enqueue CMSampleBuffer
        CMIO->>Zoom: Deliver Live Frame
    end
```

---

## 4. Modularity & Future Extensibility
- **Transport Abstraction (`ConduitTransport`):** Defines `open()`, `send(frame)`, `receive()`, `close()`, `metrics`. Implementations: `WiFiTLSTransport`, `ADBTunnelTransport`, `AOAUSBTransport`, and a future `RelayTransport` stub (not enabled in v1.0).
- **Zero-Trust Feature Isolation:** Every Android feature provider validates both **session authentication** and **local user permission/toggle** (e.g., even an authenticated Mac cannot read notifications if the user disabled Notification Sync or excluded that app on Android).
