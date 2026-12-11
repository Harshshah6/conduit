# Deliverable 5 — Device Pairing, Authentication & Privacy Design

## 1. Security Objectives
1. **Zero Embedded Secrets:** No static passwords, shared PSKs, or hardcoded API keys in either binary.
2. **Mutual Cryptographic Identity:** Each installation generates its own asymmetric device identity keypair bound to OS secure hardware (macOS Keychain / Android Keystore).
3. **MITM-Resistant QR Pairing:** QR invitations bind ephemeral session parameters, an expiry timestamp, and the Mac's public identity fingerprint so neither passive sniffing nor active LAN interception can hijack pairing.
4. **Local-First Privacy:** Zero mandatory cloud accounts, zero telemetry, zero disk logging of clipboard or notification contents.

---

## 2. Device Identity Keypairs

| Platform | Key Algorithm | Storage Mechanism | Compatibility Notes |
|---|---|---|---|
| **macOS 12+** | **ECDSA P-256** (X.509 identity for TLS 1.3 `SecIdentity`) + **Ed25519 / X25519** (`CryptoKit`) | macOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) | `SecIdentity` works directly with `Network.framework` (`NWProtocolTLS`) on macOS 12+ Intel & Apple Silicon. |
| **Android API 26+** | **ECDSA P-256** inside **Android Keystore** (`KeyProperties.PURPOSE_SIGN`) | Hardware-backed Keystore (TEE/StrongBox where available) + `EncryptedSharedPreferences` for peer pins | Using ECDSA P-256 for the TLS X.509 device cert ensures hardware-backed Keystore support all the way back to **API 23** (unlike Keystore `Ed25519` which requires API 33+). |

Each device's canonical `deviceId` is the lowercase hex **SHA-256 digest of its SubjectPublicKeyInfo (SPKI)** DER bytes.

---

## 3. Ephemeral QR Pairing Protocol

```mermaid
sequenceDiagram
    participant User
    participant Mac as macOS Conduit
    participant QR as QR Invitation (90s TTL)
    participant And as Android Conduit

    User->>Mac: Click "Add Device"
    Mac->>Mac: Generate ephemeral X25519 keypair (eSK_M, ePK_M) + 128-bit nonce N
    Mac->>Mac: Start temporary Pairing TLS Listener on ephemeral port P
    Mac->>QR: Render URI: conduit://pair?v=1&fp=<MacSPKI_16B>&epk=<ePK_M>&n=<N>&addrs=<LAN_IPs:P>&exp=<ts>
    User->>And: Scan QR Code with CameraX + ZXing
    And->>And: Verify exp > now; select reachable LAN IP:P
    And->>Mac: Connect TLS 1.3 (check server leaf cert SPKI matches qr.fp)
    And->>And: Generate ephemeral X25519 (eSK_A, ePK_A)
    And->>Mac: PAIR_REQUEST(deviceId_A, cert_A, ePK_A, nonce=N, signature_A)
    Mac->>Mac: Verify nonce N unused & not expired; verify signature_A over (N || ePK_M || ePK_A)
    Mac->>Mac: Derive SAS = Truncate6Digits(HKDF-SHA256(X25519(eSK_M, ePK_A), salt=N, "conduit-pair-v1"))
    And->>And: Derive identical 6-digit SAS
    Mac-->>User: Show "Confirm pairing with Pixel 9 Pro — Code: 482 915"
    And-->>User: Show "Confirm pairing with MacBook Pro — Code: 482 915"
    User->>Mac: Click Confirm
    User->>And: Tap Confirm
    Mac->>And: PAIR_ACCEPT(cert_M, signature_M)
    Mac->>Mac: Persist cert_A SPKI fingerprint in Keychain Trusted Devices
    And->>And: Persist cert_M SPKI fingerprint in EncryptedSharedPrefs + Room
    Mac->>Mac: Close pairing listener; open normal mTLS session
```

### Why This Pairing Flow Is Secure
- **Server-Side Pinning from Byte 1:** The QR code carries the Mac's exact SPKI fingerprint (`fp`), so Android refuses any TLS endpoint whose certificate doesn't match the QR code—blocking active LAN MITM during pairing.
- **Short-Lived & Single-Use:** Pairing tokens expire after **90 seconds**, are bound to a single-use 128-bit cryptographic nonce `N`, and the pairing listener immediately shuts down after completion or timeout.
- **Human-Verified SAS Binding:** The 6-digit Short Authentication String (`SAS`) is derived from the ephemeral X25519 shared secret + nonce + both public keys, giving explicit user confirmation before trust is persisted.
- **No Multicast Required:** Including the Mac's active LAN IPv4/IPv6 addresses + port directly in the QR payload guarantees pairing works even on corporate/campus networks where mDNS/Bonjour multicast is blocked!

---

## 4. Ongoing Session Authentication & Revocation
- **Mutual TLS 1.3:** After pairing, every Wi-Fi or USB connection performs mutual TLS authentication. Both sides reject any certificate whose SPKI SHA-256 is not in the local trusted-devices store.
- **Immediate Revocation:** Removing a device on macOS or Android deletes its pinned SPKI fingerprint from Keychain / EncryptedSharedPreferences and sends a best-effort `session.unpair` notice if currently connected, terminating all active streams immediately.

---

## 5. Privacy Controls & Data Hygiene
1. **Zero Sensitive Logging:** Production logs redact or omit clipboard text/images, SMS bodies, phone numbers, filenames (optional hash/extension only in diagnostics), and notification titles/bodies.
2. **Scoped Permissions:** Android features remain dormant until explicitly enabled by the user. Denying SMS or Notification access never blocks file transfer, clipboard, or photos.
3. **Clipboard Privacy Mode:** Users can pause clipboard sync with one click from the Menu Bar or Android Quick Settings Tile, and configure automatic exclusion of password managers / concealed clipboard types (`ClipDescription.EXTRA_IS_SENSITIVE` on Android 13+ and `org.nspasteboard.ConcealedType` on macOS!).
4. **Future Remote Transport Guardrail:** The transport interface isolates discovery/tunneling so an optional future E2E-encrypted relay could only carry already-authenticated mTLS payloads—local LAN/USB remains the zero-account default.
