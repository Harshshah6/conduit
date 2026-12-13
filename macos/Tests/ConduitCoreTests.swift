import CryptoKit
import Foundation
import Security
import XCTest
@testable import ConduitCore

final class ConduitCoreTests: XCTestCase {
    func testFrameEncodeDecodeRoundtrip() throws {
        let payload = Data("{\"hello\":\"world\"}".utf8)
        let frame = try ConduitFrame(
            frameType: .jsonControl,
            streamId: 42,
            sequenceNo: 7,
            payload: payload
        )
        let encoded = frame.encode()
        XCTAssertEqual(encoded.count, ConduitProtocolConstants.headerSize + payload.count)
        XCTAssertEqual(encoded[0], 0x43)
        XCTAssertEqual(encoded[1], 0x4E)
        XCTAssertEqual(encoded[2], 0x01)
        XCTAssertEqual(encoded[3], ConduitFrameType.jsonControl.rawValue)

        var decoder = ConduitFrameDecoder()
        decoder.append(encoded)
        let decoded = try decoder.nextFrame()
        XCTAssertEqual(decoded, frame)
        XCTAssertNil(try decoder.nextFrame())
    }

    func testFragmentedStreamDecoding() throws {
        let f1 = try ConduitFrame(frameType: .heartbeat, streamId: 0, sequenceNo: 1, payload: Data("PING".utf8))
        let f2 = try ConduitFrame(frameType: .fileChunk, streamId: 5, sequenceNo: 99, payload: Data(repeating: 0xAB, count: 1024))
        let combined = f1.encode() + f2.encode()

        var decoder = ConduitFrameDecoder()
        var results: [ConduitFrame] = []
        // Feed 7 bytes at a time to simulate fragmented reads
        var idx = 0
        while idx < combined.count {
            let end = min(combined.count, idx + 7)
            decoder.append(combined.subdata(in: idx..<end))
            while let frame = try decoder.nextFrame() {
                results.append(frame)
            }
            idx = end
        }
        XCTAssertEqual(results, [f1, f2])
    }

    func testRejectOversizedAndInvalidMagicFrames() throws {
        let huge = Data(count: ConduitProtocolConstants.maxPayloadLength + 1)
        XCTAssertThrowsError(try ConduitFrame(frameType: .fileChunk, streamId: 1, sequenceNo: 0, payload: huge))

        var decoder = ConduitFrameDecoder()
        decoder.append(Data([0xDE, 0xAD, 0x01, 0x01] + Array(repeating: 0, count: 12)))
        XCTAssertThrowsError(try decoder.nextFrame())
    }

    func testEnvelopeCodecRoundtrip() throws {
        let hello = SessionHelloPayload(
            deviceId: "abc123",
            deviceName: "Pixel 9",
            platform: "android",
            osVersion: "15",
            appVersion: "1.0.0",
            transport: .wifi,
            capabilities: ["files.chunked"],
            featurePermissions: ["notifications": true]
        )
        let env = ConduitEnvelope(type: ConduitMessageType.sessionHello, payload: hello)
        let frame = try ConduitCodec.encodeFrame(env, streamId: 0, sequenceNo: 1)
        let header = try ConduitCodec.decodeHeader(from: frame.payload)
        XCTAssertEqual(header.type, ConduitMessageType.sessionHello)

        let decoded = try ConduitCodec.decodeEnvelope(SessionHelloPayload.self, from: frame.payload)
        XCTAssertEqual(decoded.payload, hello)
        XCTAssertEqual(decoded.id, env.id)
    }

    func testX509CertificateAndPairingSASParity() throws {
        let macIdentity = try EphemeralDeviceIdentityStore().loadOrCreateIdentity(deviceName: "Test Mac")
        let androidIdentity = try EphemeralDeviceIdentityStore().loadOrCreateIdentity(deviceName: "Test Android")

        let macCert = try XCTUnwrap(macIdentity.makeSecCertificate())
        XCTAssertEqual(X509CertificateBuilder.spkiFingerprintHex(for: macCert), macIdentity.deviceId)

        let pairing = EphemeralPairingSession(
            macIdentity: macIdentity,
            endpoints: ["192.168.1.10:55555"],
            ttlSeconds: 90
        )
        let uri = pairing.invitation.toURI()
        let parsed = try PairingInvitation.parse(uri: uri)
        XCTAssertEqual(parsed, pairing.invitation)

        // Simulate Android side scanning QR and generating PairRequestPayload
        let androidEph = Curve25519.KeyAgreement.PrivateKey()
        let macEphPub = try Curve25519.KeyAgreement.PublicKey(
            rawRepresentation: XCTUnwrap(Data(base64OrBase64URLEncoded: parsed.ephemeralPublicKeyBase64))
        )
        let nonce = try XCTUnwrap(Data(base64OrBase64URLEncoded: parsed.nonceBase64))
        let transcript = nonce + macEphPub.rawRepresentation + androidEph.publicKey.rawRepresentation
        let sig = try androidIdentity.privateKey.signature(for: transcript)

        let req = PairRequestPayload(
            deviceId: androidIdentity.deviceId,
            deviceName: "Pixel 9 Pro",
            platform: "android",
            osVersion: "15",
            certificateDerBase64: androidIdentity.certificateDER.base64EncodedString(),
            ephemeralPublicKeyBase64: androidEph.publicKey.rawRepresentation.base64EncodedString(),
            nonceBase64: parsed.nonceBase64,
            signatureBase64: sig.derRepresentation.base64EncodedString()
        )

        let (macSAS, certDER) = try pairing.verifyAndDeriveSAS(request: req)
        XCTAssertEqual(certDER, androidIdentity.certificateDER)

        let androidShared = try androidEph.sharedSecretFromKeyAgreement(with: macEphPub)
        let androidSAS = EphemeralPairingSession.deriveSixDigitSAS(sharedSecret: androidShared, nonce: nonce)
        XCTAssertEqual(macSAS, androidSAS)
        XCTAssertEqual(macSAS.count, 6)

        // Replay must be rejected
        XCTAssertThrowsError(try pairing.verifyAndDeriveSAS(request: req))
    }

    func testTrustedDeviceStorePersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeURL = tempDir.appendingPathComponent("trusted.json")
        let store1 = TrustedDeviceStore(storageURL: storeURL)
        let device = TrustedDevice(
            deviceId: "deadbeef",
            displayName: "Pixel 9",
            platform: "android",
            osVersion: "15",
            certificateDerBase64: "AAAA"
        )
        store1.save(device)

        let store2 = TrustedDeviceStore(storageURL: storeURL)
        XCTAssertTrue(store2.isTrusted(deviceId: "deadbeef"))
        XCTAssertEqual(store2.allDevices().first?.displayName, "Pixel 9")
        store2.remove(deviceId: "deadbeef")
        XCTAssertFalse(store2.isTrusted(deviceId: "deadbeef"))
    }

    func testADBDevicesParser() {
        let sample = """
        List of devices attached
        43041FDJH00123         device usb:1-1 product:komodo model:Pixel_9_Pro device:komodo transport_id:2
        192.168.1.55:5555      unauthorized transport_id:4
        emulator-5554          offline
        """
        let parsed = ADBBridge.parseDevicesOutput(sample)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].serial, "43041FDJH00123")
        XCTAssertEqual(parsed[0].state, .device)
        XCTAssertEqual(parsed[0].model, "Pixel 9 Pro")
        XCTAssertEqual(parsed[1].state, .unauthorized)
        XCTAssertEqual(parsed[2].state, .offline)
    }

    func testAppPrivateKeychainResolvesSecIdentity() throws {
        let sub = "ConduitTest-\(UUID().uuidString)"
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let testDir = appSupport.appendingPathComponent(sub, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: testDir) }

        let store = KeychainDeviceIdentityStore(appSupportSubdirectory: sub)
        let identity = try store.loadOrCreateIdentity(deviceName: "UnitTestMac")
        let secIdentity = store.resolveSecIdentity(for: identity)
        XCTAssertNotNil(secIdentity)
    }

    func testFileChunkPayloadAndDigestVerification() {
        let payload = Data("Conduit chunk payload bytes".utf8)
        let chunk = FileChunkPayload(offset: 1_048_576, data: payload)
        let encoded = chunk.encode()
        XCTAssertEqual(encoded.count, FileChunkPayload.headerSize + payload.count)

        let decoded = FileChunkPayload.decode(from: encoded)
        XCTAssertEqual(decoded, chunk)
        XCTAssertTrue(decoded?.verifyDigest() == true)

        // Tamper 1 byte of data -> digest verification must fail
        var tampered = encoded
        tampered[encoded.count - 1] ^= 0xFF
        let badChunk = FileChunkPayload.decode(from: tampered)
        XCTAssertFalse(badChunk?.verifyDigest() == true)
    }

    func testDuplicateFilenameResolutionAndHistoryStores() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let existing = dir.appendingPathComponent("report.pdf")
        try Data("v1".utf8).write(to: existing)

        XCTAssertNil(FileTransferManager.resolveDestinationURL(directory: dir, fileName: "report.pdf", policy: .skip))
        XCTAssertEqual(FileTransferManager.resolveDestinationURL(directory: dir, fileName: "report.pdf", policy: .replace), existing)
        XCTAssertEqual(
            FileTransferManager.resolveDestinationURL(directory: dir, fileName: "report.pdf", policy: .keepBoth)?.lastPathComponent,
            "report (2).pdf"
        )

        let clipStore = ClipboardHistoryStore(storageURL: dir.appendingPathComponent("clip.json"))
        let item1 = clipStore.insertOrPromote(
            ClipboardEntry(contentHash: "h1", kind: .url, mimeType: "text/plain", text: "https://example.com", sourceDeviceName: "Mac")
        )
        _ = clipStore.insertOrPromote(
            ClipboardEntry(contentHash: "h2", kind: .text, mimeType: "text/plain", text: "secret", sourceDeviceName: "Android")
        )
        clipStore.togglePin(itemId: item1.itemId)
        clipStore.clear(keepPinned: true)

        let reloaded = ClipboardHistoryStore(storageURL: dir.appendingPathComponent("clip.json")).all()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded.first?.text, "https://example.com")
        XCTAssertTrue(ClipboardSyncManager.looksLikeURL("https://github.com/Harshshah6/conduit"))
        XCTAssertFalse(ClipboardSyncManager.looksLikeURL("not a url"))
    }

    func testClipboardImageCompressionAndHistory() throws {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 2400,
            pixelsHigh: 1200,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let tiff = rep.tiffRepresentation else {
            XCTFail("Failed to build bitmap rep")
            return
        }

        guard let (compressed, mime) = ClipboardSyncManager.compressImageData(tiff, isPNG: false, maxBytes: 1_400_000, maxDimension: 1600) else {
            XCTFail("Expected compressed image output")
            return
        }
        XCTAssertLessThanOrEqual(compressed.count, 1_400_000)
        XCTAssertTrue(mime == "image/png" || mime == "image/jpeg")

        let decodedRep = NSBitmapImageRep(data: compressed)
        XCTAssertEqual(decodedRep?.pixelsWide, 1600)
        XCTAssertEqual(decodedRep?.pixelsHigh, 800)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conduit-img-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let clipStore = ClipboardHistoryStore(storageURL: dir.appendingPathComponent("clip.json"))
        let imgEntry = ClipboardEntry(
            contentHash: ClipboardSyncManager.sha256Hex(compressed),
            kind: .image,
            mimeType: mime,
            imageBase64: compressed.base64EncodedString(),
            sourceDeviceName: "Mac"
        )
        clipStore.insertOrPromote(imgEntry)
        let reloaded = ClipboardHistoryStore(storageURL: dir.appendingPathComponent("clip.json")).all()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded.first?.kind, .image)
        XCTAssertEqual(reloaded.first?.imageBase64, compressed.base64EncodedString())
    }

    @MainActor
    func testPhase3ProtocolAndSyncManagers() throws {
        let notif = NotificationPostPayload(
            notifKey: "0|com.msg|42",
            packageName: "com.msg",
            appName: "Messenger",
            title: "Sam",
            text: "See you at 5!",
            timestampMs: 1_797_000_000_000,
            actions: [NotificationActionItem(actionId: "act_0", title: "Reply", hasRemoteInput: true, replyLabel: "Message")]
        )
        let notifFrame = try ConduitCodec.encodeFrame(ConduitEnvelope(type: ConduitMessageType.notificationsPost, payload: notif))
        let decodedNotif = try ConduitCodec.decodeEnvelope(NotificationPostPayload.self, from: notifFrame.payload)
        XCTAssertEqual(decodedNotif.payload, notif)

        let notifMgr = NotificationSyncManager()
        notifMgr.handleIncomingNotification(notif)
        XCTAssertEqual(notifMgr.notifications.count, 1)
        notifMgr.handleRemovedNotification(NotificationRemovedPayload(notifKey: notif.notifKey))
        XCTAssertEqual(notifMgr.notifications.count, 0)

        let photoItem = RemotePhotoItem(
            mediaId: 12,
            fileName: "IMG_0012.jpg",
            remotePath: "content://media/external/images/media/12",
            mimeType: "image/jpeg",
            isVideo: false,
            width: 1200,
            height: 900,
            sizeBytes: 345_000,
            dateTakenMs: 1_797_000_000_000,
            bucketName: "Camera"
        )
        let photoMgr = PhotoLibrarySyncManager()
        photoMgr.handleQueryResponse(PhotosQueryRespPayload(offset: 0, totalCount: 1, hasMore: false, permissionGranted: true, items: [photoItem]))
        XCTAssertEqual(photoMgr.photos.count, 1)
        XCTAssertEqual(photoMgr.makeRemoteFileEntry(for: photoItem).path, photoItem.remotePath)

        let msgMgr = MessagesSyncManager()
        let thread = SmsThreadSummary(threadId: 5, address: "+15550199", displayName: "Sam", snippet: "Hey", timestampMs: 1000, unreadCount: 1)
        let incoming = SmsMessageItem(messageId: 99, threadId: 5, address: "+15550199", displayName: "Sam", body: "Ready?", isIncoming: true, timestampMs: 2000, read: false)
        msgMgr.handleThreadsResponse(MessagesThreadsRespPayload(threads: [thread], permissionGranted: true, canSend: true))
        msgMgr.handleIncomingMessage(MessagesIncomingPayload(message: incoming, thread: thread))
        XCTAssertEqual(msgMgr.messagesByThread[5]?.last?.body, "Ready?")
    }

    @MainActor
    func testPhase4VideoPacketNalSplitAndManagers() throws {
        let annexB = Data([
            0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E,
            0x00, 0x00, 0x00, 0x01, 0x68, 0xCE, 0x3C, 0x80,
            0x00, 0x00, 0x01, 0x65, 0x88, 0x84
        ])
        let packet = VideoFramePacket(
            flags: VideoFramePacket.flagConfig | VideoFramePacket.flagKeyframe,
            ptsUs: 987_654,
            annexBData: annexB
        )
        let encoded = packet.encode()
        let decoded = VideoFramePacket.decode(from: encoded)
        XCTAssertEqual(decoded, packet)

        let nals = H264SampleBufferDecoder.splitAnnexBNALUnits(annexB)
        XCTAssertEqual(nals.count, 3)
        XCTAssertEqual(nals[0].first, 0x67)
        XCTAssertEqual(nals[1].first, 0x68)
        XCTAssertEqual(nals[2].first, 0x65)

        let mediaMgr = MediaControlSyncManager()
        mediaMgr.handleMediaState(MediaStatePayload(hasActiveSession: true, title: "Demo", artist: "Artist", isPlaying: true))
        XCTAssertTrue(mediaMgr.mediaState.hasActiveSession)
        XCTAssertEqual(mediaMgr.mediaState.title, "Demo")
        mediaMgr.handleSessionEnded()
        XCTAssertFalse(mediaMgr.mediaState.hasActiveSession)

        let callMgr = CallSyncManager()
        callMgr.handleCallState(CallStatePayload(state: .ringing, phoneNumber: "+15551234", canAnswer: true, canDecline: true))
        XCTAssertEqual(callMgr.callState.state, .ringing)
        callMgr.handleSessionEnded()
        XCTAssertEqual(callMgr.callState.state, .idle)
    }

    @MainActor
    func testPhase5ActivityLogAndAutoConnectSettings() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conduit-phase5-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = TrustedDeviceStore(storageURL: dir.appendingPathComponent("trusted.json"))
        let mgr = ConduitLinkManager(trustedStore: store)
        mgr.recordActivity(category: .connection, title: "Connected Test", detail: "Wi-Fi mTLS 1.3")
        XCTAssertEqual(mgr.activityLog.first?.title, "Connected Test")

        let device = TrustedDevice(
            deviceId: "abc123456789",
            displayName: "Test Phone",
            platform: "android",
            osVersion: "15",
            certificateDerBase64: "AAAA",
            preferredTransport: "auto",
            autoConnect: true
        )
        store.save(device)
        mgr.setAutoConnect(false, for: device)
        mgr.setPreferredTransport("usb", for: store.allDevices().first!)
        let reloaded = store.allDevices().first
        XCTAssertEqual(reloaded?.autoConnect, false)
        XCTAssertEqual(reloaded?.preferredTransport, "usb")

        mgr.clearActivityLog()
        XCTAssertTrue(mgr.activityLog.isEmpty)
    }

    @MainActor
    func testCameraControlPayloadAndSyncManagerState() throws {
        let req = CameraControlPayload(
            torchEnabled: true,
            zoomRatio: 2.5,
            exposureCompensation: -3,
            triggerAutoFocus: true
        )
        let reqFrame = try ConduitCodec.encodeFrame(ConduitEnvelope(type: ConduitMessageType.cameraControl, payload: req))
        let decodedReq = try ConduitCodec.decodeEnvelope(CameraControlPayload.self, from: reqFrame.payload)
        XCTAssertEqual(decodedReq.payload, req)

        let resp = CameraStartRespPayload(
            started: true,
            lens: .back,
            streamId: 3,
            width: 1920,
            height: 1080,
            hasTorch: true,
            torchEnabled: false,
            maxZoom: 8.0,
            zoomRatio: 1.0,
            minExposure: -12,
            maxExposure: 12,
            exposureCompensation: 0,
            message: "Streaming"
        )
        let respFrame = try ConduitCodec.encodeFrame(ConduitEnvelope(type: ConduitMessageType.cameraStartResp, payload: resp))
        let decodedResp = try ConduitCodec.decodeEnvelope(CameraStartRespPayload.self, from: respFrame.payload)
        XCTAssertEqual(decodedResp.payload, resp)

        let camMgr = CameraSyncManager()
        camMgr.handleStartResponse(resp)
        XCTAssertTrue(camMgr.isStreaming)
        XCTAssertTrue(camMgr.hasTorch)
        XCTAssertEqual(camMgr.videoSize, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(camMgr.maxZoom, 8.0)

        camMgr.setTorch(true)
        XCTAssertTrue(camMgr.torchEnabled)
        camMgr.setZoom(12.0)
        XCTAssertEqual(camMgr.zoomRatio, 8.0)
        camMgr.setZoom(0.2)
        XCTAssertEqual(camMgr.zoomRatio, 1.0)
        camMgr.setExposure(20)
        XCTAssertEqual(camMgr.exposureCompensation, 12)
        camMgr.setExposure(-20)
        XCTAssertEqual(camMgr.exposureCompensation, -12)

        camMgr.rotate90()
        camMgr.rotate90()
        XCTAssertEqual(camMgr.rotationDegrees, 180)
        camMgr.toggleMirrorFlip()
        XCTAssertTrue(camMgr.isMirrored)

        let layer = CALayer()
        camMgr.broadcaster.registerLayer(layer)
        XCTAssertNil(camMgr.broadcaster.latestImage)
        XCTAssertNil(camMgr.broadcaster.snapshotPNGData())
        camMgr.broadcaster.unregisterLayer(layer)

        camMgr.handleSessionEnded()
        XCTAssertFalse(camMgr.isStreaming)
        XCTAssertFalse(camMgr.hasTorch)
        XCTAssertFalse(camMgr.torchEnabled)
        XCTAssertEqual(camMgr.zoomRatio, 1.0)
        XCTAssertEqual(camMgr.exposureCompensation, 0)
    }
}
