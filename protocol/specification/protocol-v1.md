# Deliverable 4 — Conduit Communication Protocol Specification (`ConduitProtocol v1`)

**Protocol Version:** `1.0`  
**ALPN Identifier:** `conduit/1`  
**Bonjour Service Type:** `_conduit._tcp` (domain `local.`)  
**Default Discovery TXT Record Keys:** `ver=1`, `id=<shortDeviceFingerprint>`, `caps=<bitmask>` (never exposes sensitive user names or PII pre-auth!)

---

## 1. Design Principles

1. **Transport-Agnostic Framing:** The exact same wire protocol runs over:
   - Wi-Fi Direct LAN TCP (`Network.framework` ↔ `SSLServerSocket`/`SSLSocket`)
   - USB ADB Tunnel (`adb forward` TCP loopback ↔ `LocalServerSocket`)
   - USB AOA Bulk Stream (framed over `IOKit` ↔ `UsbManager` accessory endpoints)
2. **Always Encrypted & Mutually Authenticated:** Every post-pairing byte travels inside a mutually authenticated TLS 1.3 (or TLS 1.2 ECDHE-ECDSA-AES256-GCM fallback on API 26–28 without Conscrypt) tunnel with pinned peer certificates. Pairing itself runs over TLS 1.3 with an ephemeral X25519 PAKE/SAS binding.
3. **Head-of-Line Avoidance via Multiplexed Streams:** A compact 16-byte binary header routes frames into typed channels so small control/clipboard/call packets preempt bulk file transfers.

---

## 2. Binary Frame Format

Every message on the encrypted stream is encoded as a **Conduit Frame**:

```text
 0                   1                   2                   3
 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|      Magic (0x434E)           |  Version (1)  |  Frame Type   |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                          Stream ID                            |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                         Sequence No                           |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                        Payload Length                         |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                                                               |
~                    Payload (0 .. 4 MiB)                       ~
|                                                               |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```

### Header Fields (16 bytes, Big-Endian / Network Byte Order)
| Offset | Size | Field | Description |
|---|---|---|---|
| `0` | 2 bytes | `Magic` | Constant `0x434E` (`"CN"`), validates framing alignment. |
| `2` | 1 byte | `Version` | Protocol major version (`0x01`). |
| `3` | 1 byte | `FrameType` | `0x01` = JSON Control/Event, `0x02` = Binary File Chunk, `0x03` = Binary Media/Video Frame, `0x04` = Ping/Pong Heartbeat, `0x05` = Window Flow-Control Credit. |
| `4` | 4 bytes | `StreamID` | `0` = Control/Session, `1` = Real-time Events, `2..0x7FFFFFFF` = Concurrent Bulk/Media Streams. |
| `8` | 4 bytes | `SequenceNo` | Per-stream monotonic `UInt32` sequence number for ordering and ack tracking. |
| `12` | 4 bytes | `PayloadLength` | Byte length of payload (`0 <= len <= 4_194_304` = 4 MiB). Exceeding 4 MiB immediately closes the connection with `ERR_FRAME_TOO_LARGE`. |

---

## 3. Session Lifecycle & Handshake

1. **TLS 1.3 Mutual Auth:** Both sides present their persistent P-256 / Ed25519 X.509 self-signed device identity certificate. Each side verifies the peer certificate's **SHA-256 SPKI fingerprint** against its local trusted-device store (Keychain / Android Keystore). Unrecognized peers are dropped immediately unless in active Pairing Mode.
2. **`HELLO` Exchange (Stream 0):**
   ```json
   {
     "type": "session.hello",
     "id": "uuid-v4",
     "timestampMs": 1797095566000,
     "payload": {
       "protocolVersion": 1,
       "minSupportedVersion": 1,
       "deviceId": "sha256-of-spki",
       "deviceName": "Pixel 9 Pro",
       "platform": "android",
       "osVersion": "15",
       "appVersion": "1.0.0",
       "transport": "wifi",
       "capabilities": [
         "files.chunked", "clipboard.v1", "notifications.v1",
         "photos.mediastore", "mirror.h264", "media.session", "calls.telecom"
       ],
       "featurePermissions": {
         "notifications": true,
         "sms": false,
         "adbControl": false,
         "allFiles": false
       }
     }
   }
   ```
3. **`HELLO_ACK`:** Peer responds with matching negotiated protocol version, its own capabilities, and active session ID.
4. **Heartbeat (`FrameType = 0x04`):** Sent every `10s` when idle; if `3` consecutive heartbeats (`30s`) time out without any frame, the connection transitions to `Reconnecting`.

---

## 4. Core Message Domains (`FrameType = 0x01`)

All JSON envelopes follow `protocol/schemas/envelope.schema.json`:
```json
{
  "type": "<domain>.<action>",
  "id": "<uuid>",
  "replyTo": "<optional-uuid>",
  "timestampMs": 1797095566123,
  "payload": { }
}
```

### 4.1 Device Telemetry & Status (`device.*`)
- `device.status`: Battery %, charging state, Wi-Fi RSSI / link speed, storage free/total bytes, screen lock state.
- `device.capabilities_updated`: Sent immediately when user grants/revokes an Android permission (e.g., Notification Listener or ADB Control).

### 4.2 File Transfer & Storage Browser (`files.*`)
- `files.list_req` / `files.list_resp`: Path/SAF URI listing with `name`, `isDir`, `size`, `mimeType`, `modifiedMs`, `canWrite`.
- `files.transfer_offer`: Initiates upload/download with `transferId`, `streamId`, `fileName`, `relativePath`, `totalBytes`, `chunkSize` (default `524288` = 512 KiB), `sha256` (optional precomputed or streamed at completion), `duplicatePolicy`.
- `files.transfer_accept`: Grants transfer + optional `resumeFromOffset` (chunk-aligned byte offset for interrupted recovery!).
- **Binary Chunks (`FrameType = 0x02`):**
  - Payload layout: `[8B uint64 offset][32B SHA-256 chunk digest][N bytes raw file data]`
- `files.transfer_ack`: Periodic window credit (`FrameType = 0x05`) + `files.transfer_complete` containing full-file SHA-256 verification result.
- `files.transfer_control`: `pause`, `resume`, `cancel`.

### 4.3 Universal Clipboard (`clipboard.*`)
- `clipboard.sync`: `itemId`, `contentHash` (SHA-256 for loop/duplicate suppression), `kind` (`text` | `url` | `rtf` | `image`), `mimeType`, `textPreview` / `utf8Text`, or `streamId` for large images (`> 64 KiB`).
- Loop suppression: Receivers store `lastReceivedHash` for 5 seconds and never echo an incoming clipboard write back to the sender.

### 4.4 Notifications (`notifications.*`)
- `notifications.post`: `notifKey`, `packageName`, `appName`, `title`, `text`, `subText`, `timestampMs`, `canDismiss`, `actions[]` (`actionId`, `title`, `hasRemoteInput`), `iconHash`.
- `notifications.icon_req` / `notifications.icon_resp`: Fetches PNG app icon once per `(packageName, iconHash)` and caches on macOS.
- `notifications.dismiss` (bidirectional) & `notifications.action` (button tap or `inlineReplyText`).

### 4.5 Photos (`photos.*`)
- `photos.query_req` / `photos.query_resp`: Cursor-paginated `MediaStore` query (`offset`, `limit` max 100, `mediaType`: `all|image|video`, `bucketId`, `sortBy`).
- `photos.thumb_req` / `photos.thumb_resp`: Batch thumbnail request (max 24 IDs/batch, `sizePx` e.g. `256`), returns WebP bytes.
- Full photo/video downloads reuse `files.transfer_*` chunked pipeline!

### 4.6 SMS & Messaging (`messages.*`)
- `messages.threads_req` / `messages.threads_resp`: Paginated SMS conversations (`threadId`, `address`, `displayName`, `snippet`, `timestampMs`, `unreadCount`).
- `messages.thread_detail_req` / `messages.thread_detail_resp`: Messages inside a thread.
- `messages.send_req` / `messages.send_resp`: Send SMS (`address`, `body`, `clientMessageId`) -> returns delivery/sent status or `ERR_PERMISSION_DENIED`.
- `messages.incoming`: Real-time incoming SMS event.

### 4.7 Screen Mirroring & Remote Input (`mirror.*`)
- `mirror.start_req` / `mirror.start_resp`: `maxWidth`, `maxHeight`, `fps`, `bitrateBps`, `codec` (`h264`).
- `mirror.stop`: Cleanly tears down `MediaProjection` + `MediaCodec`.
- `mirror.config_update`: Orientation change (`width`, `height`, `rotationDeg`) or adaptive bitrate hint.
- **Video Frames (`FrameType = 0x03`):** `[1B flags (0x01=SPS/PPS config, 0x02=keyframe)][8B uint64 ptsUs][N bytes Annex-B H.264 NAL]`.
- `mirror.input`: `kind` (`touch_down`, `touch_move`, `touch_up`, `scroll`, `key_event`, `text`, `nav_action`), normalized coordinates `[0.0, 1.0]` relative to active video dimensions. Executed only if ADB Input Agent is authorized.

### 4.8 Calls & Media (`calls.*`, `media.*`)
- `calls.state`: `callId`, `state` (`ringing|offhook|idle`), `phoneNumber`, `contactName`, `canAnswer`, `canDecline`.
- `calls.action`: `answer` | `decline` | `mute_ringer`.
- `media.state`: `packageName`, `appName`, `title`, `artist`, `album`, `durationMs`, `positionMs`, `isPlaying`, `artworkHash`.
- `media.control`: `play` | `pause` | `next` | `previous` | `seek`.

### 4.9 Virtual Webcam (`camera.*`)
- `camera.start_req` / `camera.start_resp`: `lens` (`front|back`), `width`, `height`, `fps`.
- `camera.switch_lens` / `camera.stop`.
- Video frames use `FrameType = 0x03` on the dedicated camera `StreamID`.

---

## 5. Error Codes
Every failure uses a standardized structured error:
- `ERR_UNAUTHORIZED` (`401`): Session not authenticated or peer revoked.
- `ERR_PERMISSION_DENIED` (`403`): Android user denied runtime/special permission (e.g., SMS, Notification Listener, MediaProjection).
- `ERR_UNSUPPORTED_FEATURE` (`404`): Peer OS version or build flavor does not support requested capability.
- `ERR_CHECKSUM_MISMATCH` (`422`): Chunk or file SHA-256 verification failed; triggers automatic retry.
- `ERR_STORAGE_FULL` (`507`): Insufficient disk space on receiver.
- `ERR_TRANSPORT_BUSY` (`503`): Backpressure / stream limit reached.
