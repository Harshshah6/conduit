package com.conduit.core.protocol

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.UUID

object ConduitMessageType {
    const val SESSION_HELLO = "session.hello"
    const val SESSION_HELLO_ACK = "session.hello_ack"
    const val SESSION_UNPAIR = "session.unpair"
    const val DEVICE_STATUS = "device.status"
    const val PAIR_REQUEST = "pair.request"
    const val PAIR_ACCEPT = "pair.accept"
    const val PAIR_REJECT = "pair.reject"

    // Phase 2: Files & Storage Browser
    const val FILES_LIST_REQ = "files.list_req"
    const val FILES_LIST_RESP = "files.list_resp"
    const val FILES_TRANSFER_OFFER = "files.transfer_offer"
    const val FILES_TRANSFER_ACCEPT = "files.transfer_accept"
    const val FILES_TRANSFER_COMPLETE = "files.transfer_complete"
    const val FILES_TRANSFER_CONTROL = "files.transfer_control"

    // Phase 2: Universal Clipboard
    const val CLIPBOARD_SYNC = "clipboard.sync"

    // Phase 3: Notifications, Photos, SMS
    const val NOTIFICATIONS_POST = "notifications.post"
    const val NOTIFICATIONS_REMOVED = "notifications.removed"
    const val NOTIFICATIONS_ICON_REQ = "notifications.icon_req"
    const val NOTIFICATIONS_ICON_RESP = "notifications.icon_resp"
    const val NOTIFICATIONS_DISMISS = "notifications.dismiss"
    const val NOTIFICATIONS_ACTION = "notifications.action"
    const val NOTIFICATIONS_FILTER_SYNC = "notifications.filter_sync"

    const val PHOTOS_QUERY_REQ = "photos.query_req"
    const val PHOTOS_QUERY_RESP = "photos.query_resp"
    const val PHOTOS_THUMB_REQ = "photos.thumb_req"
    const val PHOTOS_THUMB_RESP = "photos.thumb_resp"

    const val MESSAGES_THREADS_REQ = "messages.threads_req"
    const val MESSAGES_THREADS_RESP = "messages.threads_resp"
    const val MESSAGES_THREAD_DETAIL_REQ = "messages.thread_detail_req"
    const val MESSAGES_THREAD_DETAIL_RESP = "messages.thread_detail_resp"
    const val MESSAGES_SEND_REQ = "messages.send_req"
    const val MESSAGES_SEND_RESP = "messages.send_resp"
    const val MESSAGES_INCOMING = "messages.incoming"

    // Phase 4: Mirroring, Media, Calls, Camera
    const val MIRROR_START_REQ = "mirror.start_req"
    const val MIRROR_START_RESP = "mirror.start_resp"
    const val MIRROR_STOP = "mirror.stop"
    const val MIRROR_CONFIG_UPDATE = "mirror.config_update"

    const val MEDIA_STATE = "media.state"
    const val MEDIA_CONTROL = "media.control"

    const val CALLS_STATE = "calls.state"
    const val CALLS_ACTION = "calls.action"

    const val CAMERA_START_REQ = "camera.start_req"
    const val CAMERA_START_RESP = "camera.start_resp"
    const val CAMERA_SWITCH_LENS = "camera.switch_lens"
    const val CAMERA_CONTROL = "camera.control"
    const val CAMERA_STOP = "camera.stop"
}

@Serializable
enum class TransportKind {
    @SerialName("wifi") WIFI,
    @SerialName("usb_adb") USB_ADB,
    @SerialName("usb_aoa") USB_AOA
}

@Serializable
data class ConduitProtocolErrorPayload(
    val code: String,
    val message: String,
    val recoverable: Boolean = true
)

@Serializable
data class ConduitEnvelope<T>(
    val type: String,
    val id: String = UUID.randomUUID().toString().lowercase(),
    val replyTo: String? = null,
    val timestampMs: Long = System.currentTimeMillis(),
    val error: ConduitProtocolErrorPayload? = null,
    val payload: T
)

@Serializable
data class ConduitEnvelopeHeader(
    val type: String,
    val id: String,
    val replyTo: String? = null,
    val timestampMs: Long,
    val error: ConduitProtocolErrorPayload? = null,
    val payload: JsonObject
)

@Serializable
data class SessionHelloPayload(
    val protocolVersion: Int = 1,
    val minSupportedVersion: Int = 1,
    val deviceId: String,
    val deviceName: String,
    val platform: String,
    val osVersion: String,
    val appVersion: String,
    val transport: TransportKind,
    val capabilities: List<String>,
    val featurePermissions: Map<String, Boolean>
)

@Serializable
data class SessionHelloAckPayload(
    val negotiatedVersion: Int = 1,
    val sessionId: String,
    val deviceId: String,
    val deviceName: String,
    val platform: String,
    val osVersion: String,
    val capabilities: List<String>
)

@Serializable
data class DeviceStatusPayload(
    val batteryPercent: Int,
    val isCharging: Boolean,
    val storageFreeBytes: Long,
    val storageTotalBytes: Long,
    val wifiRssiDbm: Int? = null,
    val isScreenLocked: Boolean? = null
)

@Serializable
data class PairRequestPayload(
    val deviceId: String,
    val deviceName: String,
    val platform: String,
    val osVersion: String,
    val certificateDerBase64: String,
    val ephemeralPublicKeyBase64: String,
    val nonceBase64: String,
    val signatureBase64: String
)

@Serializable
data class PairAcceptPayload(
    val deviceId: String,
    val deviceName: String,
    val certificateDerBase64: String,
    val signatureBase64: String
)

// MARK: - Phase 2: Files & Storage Browser

@Serializable
data class RemoteFileEntry(
    val name: String,
    val path: String,
    val isDir: Boolean,
    val sizeBytes: Long,
    val mimeType: String,
    val modifiedMs: Long,
    val canWrite: Boolean
)

@Serializable
data class FilesListReqPayload(
    val path: String
)

@Serializable
data class FilesListRespPayload(
    val path: String,
    val entries: List<RemoteFileEntry>,
    val notice: String? = null
)

@Serializable
enum class DuplicateFilePolicy {
    @SerialName("keep_both") KEEP_BOTH,
    @SerialName("replace") REPLACE,
    @SerialName("skip") SKIP
}

@Serializable
enum class TransferDirection {
    @SerialName("upload") UPLOAD,
    @SerialName("download") DOWNLOAD
}

@Serializable
data class FileTransferOfferPayload(
    val transferId: String,
    val streamId: UInt,
    val direction: TransferDirection,
    val fileName: String,
    val remotePath: String,
    val totalBytes: Long,
    val chunkSize: Int = 524_288,
    val mimeType: String = "application/octet-stream",
    val duplicatePolicy: DuplicateFilePolicy = DuplicateFilePolicy.KEEP_BOTH,
    val resumeOffset: Long = 0L
)

@Serializable
data class FileTransferAcceptPayload(
    val transferId: String,
    val streamId: UInt,
    val accepted: Boolean,
    val resumeFromOffset: Long = 0L,
    val totalBytes: Long = 0L,
    val resolvedFileName: String? = null,
    val reason: String? = null
)

@Serializable
data class FileTransferCompletePayload(
    val transferId: String,
    val fileSha256: String,
    val verified: Boolean,
    val bytesTransferred: Long,
    val errorMessage: String? = null
)

@Serializable
enum class TransferControlAction {
    @SerialName("pause") PAUSE,
    @SerialName("resume") RESUME,
    @SerialName("cancel") CANCEL
}

@Serializable
data class FileTransferControlPayload(
    val transferId: String,
    val action: TransferControlAction
)

/**
 * Binary payload layout for [ConduitFrameType.FILE_CHUNK] (0x02):
 * [8B uint64 offset][32B SHA-256 chunk digest][N bytes raw file data]
 */
data class FileChunkPayload(
    val offset: Long,
    val sha256Digest: ByteArray,
    val data: ByteArray
) {
    companion object {
        const val HEADER_SIZE = 40

        fun create(offset: Long, data: ByteArray): FileChunkPayload {
            val digest = MessageDigest.getInstance("SHA-256").digest(data)
            return FileChunkPayload(offset, digest, data)
        }

        fun decode(payload: ByteArray): FileChunkPayload? {
            if (payload.size < HEADER_SIZE) return null
            val buf = ByteBuffer.wrap(payload, 0, HEADER_SIZE).order(ByteOrder.BIG_ENDIAN)
            val offset = buf.getLong()
            val digest = payload.copyOfRange(8, 40)
            val data = payload.copyOfRange(40, payload.size)
            return FileChunkPayload(offset, digest, data)
        }
    }

    fun encode(): ByteArray {
        val out = ByteArray(HEADER_SIZE + data.size)
        val header = ByteBuffer.wrap(out, 0, HEADER_SIZE).order(ByteOrder.BIG_ENDIAN)
        header.putLong(offset)
        System.arraycopy(sha256Digest, 0, out, 8, 32)
        System.arraycopy(data, 0, out, HEADER_SIZE, data.size)
        return out
    }

    fun verifyDigest(): Boolean =
        sha256Digest.size == 32 &&
            MessageDigest.getInstance("SHA-256").digest(data).contentEquals(sha256Digest)

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is FileChunkPayload) return false
        return offset == other.offset &&
            sha256Digest.contentEquals(other.sha256Digest) &&
            data.contentEquals(other.data)
    }

    override fun hashCode(): Int {
        var result = offset.hashCode()
        result = 31 * result + sha256Digest.contentHashCode()
        result = 31 * result + data.contentHashCode()
        return result
    }
}

// MARK: - Phase 2: Universal Clipboard

@Serializable
enum class ClipboardContentKind {
    @SerialName("text") TEXT,
    @SerialName("url") URL,
    @SerialName("image") IMAGE
}

@Serializable
data class ClipboardSyncPayload(
    val itemId: String = UUID.randomUUID().toString().lowercase(),
    val contentHash: String,
    val kind: ClipboardContentKind,
    val mimeType: String,
    val text: String? = null,
    val imageBase64: String? = null,
    val sourceDeviceName: String,
    val createdAtMs: Long = System.currentTimeMillis()
)

// MARK: - Phase 3: Notifications, Photos, SMS

@Serializable
data class NotificationActionItem(
    val actionId: String,
    val title: String,
    val hasRemoteInput: Boolean = false,
    val replyLabel: String? = null
)

@Serializable
data class NotificationPostPayload(
    val notifKey: String,
    val packageName: String,
    val appName: String,
    val title: String,
    val text: String,
    val subText: String? = null,
    val timestampMs: Long,
    val canDismiss: Boolean = true,
    val isOngoing: Boolean = false,
    val category: String? = null,
    val iconHash: String? = null,
    val actions: List<NotificationActionItem> = emptyList()
)

@Serializable
data class NotificationRemovedPayload(
    val notifKey: String
)

@Serializable
data class NotificationIconReqPayload(
    val packageName: String,
    val iconHash: String? = null
)

@Serializable
data class NotificationIconRespPayload(
    val packageName: String,
    val iconHash: String,
    val iconPngBase64: String? = null
)

@Serializable
data class NotificationDismissPayload(
    val notifKey: String
)

@Serializable
data class NotificationActionReqPayload(
    val notifKey: String,
    val actionId: String,
    val inlineReplyText: String? = null
)

@Serializable
data class NotificationAppFilterItem(
    val packageName: String,
    val appName: String,
    val excluded: Boolean
)

@Serializable
data class NotificationFilterSyncPayload(
    val excludedPackages: List<String>,
    val syncOngoing: Boolean = false,
    val apps: List<NotificationAppFilterItem> = emptyList(),
    val listenerEnabled: Boolean = true
)

@Serializable
enum class PhotoMediaFilter {
    @SerialName("all") ALL,
    @SerialName("image") IMAGE,
    @SerialName("video") VIDEO
}

@Serializable
data class PhotosQueryReqPayload(
    val offset: Int = 0,
    val limit: Int = 60,
    val mediaType: PhotoMediaFilter = PhotoMediaFilter.ALL,
    val sortDescending: Boolean = true
)

@Serializable
data class RemotePhotoItem(
    val mediaId: Long,
    val fileName: String,
    val remotePath: String,
    val mimeType: String,
    val isVideo: Boolean,
    val width: Int,
    val height: Int,
    val durationMs: Long? = null,
    val sizeBytes: Long,
    val dateTakenMs: Long,
    val bucketName: String? = null
)

@Serializable
data class PhotosQueryRespPayload(
    val offset: Int,
    val totalCount: Int,
    val hasMore: Boolean,
    val permissionGranted: Boolean,
    val items: List<RemotePhotoItem>,
    val notice: String? = null
)

@Serializable
data class PhotosThumbReqPayload(
    val mediaIds: List<Long>,
    val sizePx: Int = 256
)

@Serializable
data class RemotePhotoThumbnail(
    val mediaId: Long,
    val mimeType: String,
    val dataBase64: String
)

@Serializable
data class PhotosThumbRespPayload(
    val thumbnails: List<RemotePhotoThumbnail>
)

@Serializable
data class SmsThreadSummary(
    val threadId: Long,
    val address: String,
    val displayName: String? = null,
    val snippet: String,
    val timestampMs: Long,
    val unreadCount: Int = 0
)

@Serializable
data class SmsMessageItem(
    val messageId: Long,
    val threadId: Long,
    val address: String,
    val displayName: String? = null,
    val body: String,
    val isIncoming: Boolean,
    val timestampMs: Long,
    val read: Boolean = true
)

@Serializable
data class MessagesThreadsReqPayload(
    val offset: Int = 0,
    val limit: Int = 40,
    val query: String? = null
)

@Serializable
data class MessagesThreadsRespPayload(
    val threads: List<SmsThreadSummary>,
    val permissionGranted: Boolean,
    val canSend: Boolean,
    val notice: String? = null
)

@Serializable
data class MessagesThreadDetailReqPayload(
    val threadId: Long,
    val address: String,
    val limit: Int = 80
)

@Serializable
data class MessagesThreadDetailRespPayload(
    val threadId: Long,
    val address: String,
    val messages: List<SmsMessageItem>,
    val notice: String? = null
)

@Serializable
data class MessagesSendReqPayload(
    val address: String,
    val body: String,
    val clientMessageId: String = UUID.randomUUID().toString().lowercase()
)

@Serializable
data class MessagesSendRespPayload(
    val clientMessageId: String,
    val success: Boolean,
    val errorMessage: String? = null,
    val message: SmsMessageItem? = null
)

@Serializable
data class MessagesIncomingPayload(
    val message: SmsMessageItem,
    val thread: SmsThreadSummary
)

// MARK: - Phase 4: Mirroring, Media, Calls, Camera

@Serializable
data class MirrorStartReqPayload(
    val maxWidth: Int = 1280,
    val maxHeight: Int = 720,
    val fps: Int = 30,
    val bitrateBps: Int = 4_000_000
)

@Serializable
data class MirrorStartRespPayload(
    val started: Boolean,
    val awaitingConsent: Boolean = false,
    val streamId: UInt = 2u,
    val width: Int = 0,
    val height: Int = 0,
    val message: String? = null
)

@Serializable
data class MirrorConfigUpdatePayload(
    val width: Int,
    val height: Int,
    val rotationDeg: Int = 0
)

@Serializable
data class MediaStatePayload(
    val hasActiveSession: Boolean,
    val packageName: String? = null,
    val appName: String? = null,
    val title: String = "",
    val artist: String = "",
    val album: String = "",
    val durationMs: Long = 0L,
    val positionMs: Long = 0L,
    val isPlaying: Boolean = false,
    val artworkBase64: String? = null
)

@Serializable
enum class MediaControlAction {
    @SerialName("play") PLAY,
    @SerialName("pause") PAUSE,
    @SerialName("toggle") TOGGLE,
    @SerialName("next") NEXT,
    @SerialName("previous") PREVIOUS,
    @SerialName("seek") SEEK,
    @SerialName("refresh") REFRESH
}

@Serializable
data class MediaControlPayload(
    val action: MediaControlAction,
    val positionMs: Long? = null
)

@Serializable
enum class CallLifecycleState {
    @SerialName("idle") IDLE,
    @SerialName("ringing") RINGING,
    @SerialName("offhook") OFFHOOK
}

@Serializable
data class CallStatePayload(
    val state: CallLifecycleState,
    val phoneNumber: String? = null,
    val contactName: String? = null,
    val canAnswer: Boolean = false,
    val canDecline: Boolean = false,
    val permissionGranted: Boolean = true,
    val notice: String? = null
)

@Serializable
enum class CallControlAction {
    @SerialName("answer") ANSWER,
    @SerialName("decline") DECLINE,
    @SerialName("refresh") REFRESH
}

@Serializable
data class CallActionPayload(
    val action: CallControlAction
)

@Serializable
enum class CameraLens {
    @SerialName("back") BACK,
    @SerialName("front") FRONT
}

@Serializable
data class CameraStartReqPayload(
    val lens: CameraLens = CameraLens.BACK,
    val width: Int = 1280,
    val height: Int = 720,
    val fps: Int = 30
)

@Serializable
data class CameraStartRespPayload(
    val started: Boolean,
    val lens: CameraLens = CameraLens.BACK,
    val streamId: UInt = 3u,
    val width: Int = 0,
    val height: Int = 0,
    val hasTorch: Boolean = false,
    val torchEnabled: Boolean = false,
    val maxZoom: Double = 1.0,
    val zoomRatio: Double = 1.0,
    val minExposure: Int = 0,
    val maxExposure: Int = 0,
    val exposureCompensation: Int = 0,
    val message: String? = null
)

@Serializable
data class CameraControlPayload(
    val torchEnabled: Boolean? = null,
    val zoomRatio: Double? = null,
    val exposureCompensation: Int? = null,
    val triggerAutoFocus: Boolean? = null
)

@Serializable
data class CameraSwitchLensPayload(
    val lens: CameraLens
)

/**
 * Binary payload layout for [ConduitFrameType.VIDEO_FRAME] (0x03):
 * [1B flags (0x01=SPS/PPS config, 0x02=keyframe)][8B uint64 ptsUs][N bytes Annex-B H.264 NAL]
 */
data class VideoFramePacket(
    val flags: Byte,
    val ptsUs: Long,
    val annexBData: ByteArray
) {
    companion object {
        const val HEADER_SIZE = 9
        const val FLAG_CONFIG: Byte = 0x01
        const val FLAG_KEYFRAME: Byte = 0x02

        fun decode(payload: ByteArray): VideoFramePacket? {
            if (payload.size < HEADER_SIZE) return null
            val flags = payload[0]
            val ptsUs = ByteBuffer.wrap(payload, 1, 8).order(ByteOrder.BIG_ENDIAN).getLong()
            val body = payload.copyOfRange(HEADER_SIZE, payload.size)
            return VideoFramePacket(flags, ptsUs, body)
        }
    }

    fun encode(): ByteArray {
        val out = ByteArray(HEADER_SIZE + annexBData.size)
        out[0] = flags
        ByteBuffer.wrap(out, 1, 8).order(ByteOrder.BIG_ENDIAN).putLong(ptsUs)
        System.arraycopy(annexBData, 0, out, HEADER_SIZE, annexBData.size)
        return out
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is VideoFramePacket) return false
        return flags == other.flags && ptsUs == other.ptsUs && annexBData.contentEquals(other.annexBData)
    }

    override fun hashCode(): Int {
        var result = flags.toInt()
        result = 31 * result + ptsUs.hashCode()
        result = 31 * result + annexBData.contentHashCode()
        return result
    }
}

@Serializable
class EmptyPayload

object ConduitCodec {
    val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    inline fun <reified T> encodeFrame(
        envelope: ConduitEnvelope<T>,
        streamId: UInt = 0u,
        sequenceNo: UInt = 0u
    ): ConduitFrame {
        val raw = json.encodeToString(ConduitEnvelope.serializer(kotlinx.serialization.serializer<T>()), envelope)
        return ConduitFrame(
            frameType = ConduitFrameType.JSON_CONTROL,
            streamId = streamId,
            sequenceNo = sequenceNo,
            payload = raw.encodeToByteArray()
        )
    }

    fun decodeHeader(payload: ByteArray): ConduitEnvelopeHeader =
        json.decodeFromString(ConduitEnvelopeHeader.serializer(), payload.decodeToString())

    inline fun <reified T> decodePayload(header: ConduitEnvelopeHeader): T =
        json.decodeFromJsonElement(header.payload)

    inline fun <reified T> encodeToJsonObject(value: T): JsonObject =
        json.encodeToJsonElement(value) as JsonObject
}
