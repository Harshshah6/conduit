package com.conduit.core.protocol

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class ConduitProtocolTest {
    @Test
    fun frameEncodeDecodeRoundtrip() {
        val payload = "{\"hello\":\"world\"}".encodeToByteArray()
        val frame = ConduitFrame(
            frameType = ConduitFrameType.JSON_CONTROL,
            streamId = 42u,
            sequenceNo = 7u,
            payload = payload
        )
        val encoded = frame.encode()
        assertEquals(ConduitProtocolConstants.HEADER_SIZE + payload.size, encoded.size)
        assertEquals(0x43.toByte(), encoded[0])
        assertEquals(0x4E.toByte(), encoded[1])
        assertEquals(0x01.toByte(), encoded[2])

        val decoder = ConduitFrameDecoder()
        decoder.append(encoded)
        assertEquals(frame, decoder.nextFrame())
        assertNull(decoder.nextFrame())
    }

    @Test
    fun fragmentedStreamDecoding() {
        val f1 = ConduitFrame(frameType = ConduitFrameType.HEARTBEAT, streamId = 0u, sequenceNo = 1u, payload = "PING".encodeToByteArray())
        val f2 = ConduitFrame(frameType = ConduitFrameType.FILE_CHUNK, streamId = 5u, sequenceNo = 99u, payload = ByteArray(1024) { 0x5A })
        val combined = f1.encode() + f2.encode()

        val decoder = ConduitFrameDecoder()
        val decoded = mutableListOf<ConduitFrame>()
        var idx = 0
        while (idx < combined.size) {
            val end = minOf(combined.size, idx + 7)
            decoder.append(combined, idx, end - idx)
            while (true) {
                val next = decoder.nextFrame() ?: break
                decoded.add(next)
            }
            idx = end
        }
        assertEquals(listOf(f1, f2), decoded)
    }

    @Test
    fun rejectsInvalidMagicAndOversizedPayload() {
        assertThrows(ConduitFrameException.PayloadTooLarge::class.java) {
            ConduitFrame(
                frameType = ConduitFrameType.FILE_CHUNK,
                streamId = 1u,
                sequenceNo = 0u,
                payload = ByteArray(ConduitProtocolConstants.MAX_PAYLOAD_LENGTH + 1)
            )
        }

        val decoder = ConduitFrameDecoder()
        decoder.append(byteArrayOf(0xDE.toByte(), 0xAD.toByte(), 0x01, 0x01) + ByteArray(12))
        assertThrows(ConduitFrameException.InvalidMagic::class.java) {
            decoder.nextFrame()
        }
    }

    @Test
    fun envelopeCodecRoundtrip() {
        val hello = SessionHelloPayload(
            deviceId = "abc123",
            deviceName = "Pixel 9",
            platform = "android",
            osVersion = "15",
            appVersion = "0.1.0",
            transport = TransportKind.WIFI,
            capabilities = listOf("files.chunked"),
            featurePermissions = mapOf("notifications" to true)
        )
        val env = ConduitEnvelope(type = ConduitMessageType.SESSION_HELLO, payload = hello)
        val frame = ConduitCodec.encodeFrame(env, streamId = 0u, sequenceNo = 1u)
        val header = ConduitCodec.decodeHeader(frame.payload)
        assertEquals(ConduitMessageType.SESSION_HELLO, header.type)
        val decodedPayload = ConduitCodec.decodePayload<SessionHelloPayload>(header)
        assertEquals(hello, decodedPayload)
    }

    @Test
    fun fileChunkPayloadAndTamperDetection() {
        val data = "Conduit chunk payload bytes".encodeToByteArray()
        val chunk = FileChunkPayload.create(offset = 1_048_576L, data = data)
        val encoded = chunk.encode()
        assertEquals(FileChunkPayload.HEADER_SIZE + data.size, encoded.size)

        val decoded = FileChunkPayload.decode(encoded)
        assertEquals(chunk, decoded)
        assertTrue(decoded!!.verifyDigest())

        val tampered = encoded.copyOf()
        tampered[tampered.lastIndex] = (tampered[tampered.lastIndex].toInt() xor 0xFF).toByte()
        assertFalse(FileChunkPayload.decode(tampered)!!.verifyDigest())
    }

    @Test
    fun phase3NotificationsPhotosMessagesRoundtrip() {
        val notif = NotificationPostPayload(
            notifKey = "0|com.example|1",
            packageName = "com.example",
            appName = "Example",
            title = "Alex",
            text = "Lunch?",
            timestampMs = 1797000000000L,
            actions = listOf(NotificationActionItem("act_0", "Reply", hasRemoteInput = true, replyLabel = "Reply"))
        )
        val notifFrame = ConduitCodec.encodeFrame(ConduitEnvelope(type = ConduitMessageType.NOTIFICATIONS_POST, payload = notif))
        val notifHeader = ConduitCodec.decodeHeader(notifFrame.payload)
        assertEquals(notif, ConduitCodec.decodePayload<NotificationPostPayload>(notifHeader))

        val photos = PhotosQueryRespPayload(
            offset = 0,
            totalCount = 1,
            hasMore = false,
            permissionGranted = true,
            items = listOf(
                RemotePhotoItem(
                    mediaId = 99L,
                    fileName = "IMG_0099.jpg",
                    remotePath = "content://media/external/images/media/99",
                    mimeType = "image/jpeg",
                    isVideo = false,
                    width = 4032,
                    height = 3024,
                    sizeBytes = 2_400_000L,
                    dateTakenMs = 1797000000000L,
                    bucketName = "Camera"
                )
            )
        )
        val photosFrame = ConduitCodec.encodeFrame(ConduitEnvelope(type = ConduitMessageType.PHOTOS_QUERY_RESP, payload = photos))
        val photosHeader = ConduitCodec.decodeHeader(photosFrame.payload)
        assertEquals(photos, ConduitCodec.decodePayload<PhotosQueryRespPayload>(photosHeader))

        val sms = MessagesThreadsRespPayload(
            threads = listOf(SmsThreadSummary(10L, "+15551234567", "Alex", "On my way", 1797000000000L, 1)),
            permissionGranted = true,
            canSend = true
        )
        val smsFrame = ConduitCodec.encodeFrame(ConduitEnvelope(type = ConduitMessageType.MESSAGES_THREADS_RESP, payload = sms))
        val smsHeader = ConduitCodec.decodeHeader(smsFrame.payload)
        assertEquals(sms, ConduitCodec.decodePayload<MessagesThreadsRespPayload>(smsHeader))
    }

    @Test
    fun phase4MirrorMediaCallsCameraAndVideoPacketRoundtrip() {
        val sampleNal = byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E)
        val packet = VideoFramePacket(
            flags = VideoFramePacket.FLAG_CONFIG,
            ptsUs = 123_456_789L,
            annexBData = sampleNal
        )
        val encoded = packet.encode()
        assertEquals(VideoFramePacket.HEADER_SIZE + sampleNal.size, encoded.size)
        assertEquals(packet, VideoFramePacket.decode(encoded))

        val media = MediaStatePayload(
            hasActiveSession = true,
            packageName = "com.spotify.music",
            appName = "Spotify",
            title = "Track One",
            artist = "Artist",
            album = "Album",
            durationMs = 180_000L,
            positionMs = 42_000L,
            isPlaying = true
        )
        val mFrame = ConduitCodec.encodeFrame(ConduitEnvelope(type = ConduitMessageType.MEDIA_STATE, payload = media))
        assertEquals(media, ConduitCodec.decodePayload<MediaStatePayload>(ConduitCodec.decodeHeader(mFrame.payload)))

        val call = CallStatePayload(
            state = CallLifecycleState.RINGING,
            phoneNumber = "+15550001111",
            contactName = "Taylor",
            canAnswer = true,
            canDecline = true
        )
        val cFrame = ConduitCodec.encodeFrame(ConduitEnvelope(type = ConduitMessageType.CALLS_STATE, payload = call))
        assertEquals(call, ConduitCodec.decodePayload<CallStatePayload>(ConduitCodec.decodeHeader(cFrame.payload)))

        val camStart = CameraStartRespPayload(
            started = true,
            lens = CameraLens.BACK,
            streamId = 3u,
            width = 1920,
            height = 1080,
            hasTorch = true,
            torchEnabled = false,
            maxZoom = 8.0,
            zoomRatio = 1.0,
            minExposure = -12,
            maxExposure = 12,
            exposureCompensation = 0,
            message = "Streaming"
        )
        val csFrame = ConduitCodec.encodeFrame(ConduitEnvelope(type = ConduitMessageType.CAMERA_START_RESP, payload = camStart))
        assertEquals(camStart, ConduitCodec.decodePayload<CameraStartRespPayload>(ConduitCodec.decodeHeader(csFrame.payload)))

        val camControl = CameraControlPayload(
            torchEnabled = true,
            zoomRatio = 2.25,
            exposureCompensation = 4,
            triggerAutoFocus = true
        )
        val ccFrame = ConduitCodec.encodeFrame(ConduitEnvelope(type = ConduitMessageType.CAMERA_CONTROL, payload = camControl))
        assertEquals(camControl, ConduitCodec.decodePayload<CameraControlPayload>(ConduitCodec.decodeHeader(ccFrame.payload)))
    }
}
