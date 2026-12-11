package com.conduit.core.protocol

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import java.util.UUID

object ConduitMessageType {
    const val SESSION_HELLO = "session.hello"
    const val SESSION_HELLO_ACK = "session.hello_ack"
    const val SESSION_UNPAIR = "session.unpair"
    const val DEVICE_STATUS = "device.status"
    const val PAIR_REQUEST = "pair.request"
    const val PAIR_ACCEPT = "pair.accept"
    const val PAIR_REJECT = "pair.reject"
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
