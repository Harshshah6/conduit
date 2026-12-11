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
