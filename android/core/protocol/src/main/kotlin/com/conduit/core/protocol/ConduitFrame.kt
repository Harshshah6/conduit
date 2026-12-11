package com.conduit.core.protocol

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

object ConduitProtocolConstants {
    const val MAGIC: Int = 0x434E // "CN"
    const val VERSION: Byte = 0x01
    const val HEADER_SIZE: Int = 16
    const val MAX_PAYLOAD_LENGTH: Int = 4 * 1024 * 1024 // 4 MiB
    const val ALPN_IDENTIFIER: String = "conduit/1"
    const val BONJOUR_SERVICE_TYPE: String = "_conduit._tcp."
    const val DEFAULT_PORT: Int = 52740
}

enum class ConduitFrameType(val rawValue: Byte) {
    JSON_CONTROL(0x01),
    FILE_CHUNK(0x02),
    MEDIA_FRAME(0x03),
    HEARTBEAT(0x04),
    FLOW_CONTROL_CREDIT(0x05);

    companion object {
        fun fromRaw(raw: Byte): ConduitFrameType? = entries.firstOrNull { it.rawValue == raw }
    }
}

sealed class ConduitFrameException(message: String) : Exception(message) {
    class InvalidMagic(magic: Int) : ConduitFrameException("Invalid Conduit frame magic: 0x%04X".format(magic))
    class UnsupportedVersion(version: Int) : ConduitFrameException("Unsupported Conduit protocol version: $version")
    class UnknownFrameType(raw: Int) : ConduitFrameException("Unknown Conduit frame type: 0x%02X".format(raw))
    class PayloadTooLarge(length: Int) : ConduitFrameException("Frame payload exceeds 4 MiB limit ($length bytes)")
}

data class ConduitFrame(
    val version: Byte = ConduitProtocolConstants.VERSION,
    val frameType: ConduitFrameType,
    val streamId: UInt,
    val sequenceNo: UInt,
    val payload: ByteArray
) {
    init {
        if (payload.size > ConduitProtocolConstants.MAX_PAYLOAD_LENGTH) {
            throw ConduitFrameException.PayloadTooLarge(payload.size)
        }
    }

    fun encode(): ByteArray {
        val buf = ByteBuffer.allocate(ConduitProtocolConstants.HEADER_SIZE + payload.size)
            .order(ByteOrder.BIG_ENDIAN)
        buf.putShort(ConduitProtocolConstants.MAGIC.toShort())
        buf.put(version)
        buf.put(frameType.rawValue)
        buf.putInt(streamId.toInt())
        buf.putInt(sequenceNo.toInt())
        buf.putInt(payload.size)
        buf.put(payload)
        return buf.array()
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is ConduitFrame) return false
        return version == other.version &&
            frameType == other.frameType &&
            streamId == other.streamId &&
            sequenceNo == other.sequenceNo &&
            payload.contentEquals(other.payload)
    }

    override fun hashCode(): Int {
        var result = version.toInt()
        result = 31 * result + frameType.hashCode()
        result = 31 * result + streamId.hashCode()
        result = 31 * result + sequenceNo.hashCode()
        result = 31 * result + payload.contentHashCode()
        return result
    }
}

/**
 * Incremental streaming frame decoder safe against fragmented TCP/USB reads.
 */
class ConduitFrameDecoder {
    private val buffer = ByteArrayOutputStream()

    fun append(chunk: ByteArray, offset: Int = 0, length: Int = chunk.size) {
        if (length > 0) {
            buffer.write(chunk, offset, length)
        }
    }

    fun nextFrame(): ConduitFrame? {
        val data = buffer.toByteArray()
        if (data.size < ConduitProtocolConstants.HEADER_SIZE) {
            return null
        }

        val header = ByteBuffer.wrap(data, 0, ConduitProtocolConstants.HEADER_SIZE)
            .order(ByteOrder.BIG_ENDIAN)

        val magic = header.getShort().toInt() and 0xFFFF
        if (magic != ConduitProtocolConstants.MAGIC) {
            buffer.reset()
            throw ConduitFrameException.InvalidMagic(magic)
        }

        val version = header.get()
        if (version != ConduitProtocolConstants.VERSION) {
            buffer.reset()
            throw ConduitFrameException.UnsupportedVersion(version.toInt() and 0xFF)
        }

        val rawType = header.get()
        val frameType = ConduitFrameType.fromRaw(rawType)
            ?: run {
                buffer.reset()
                throw ConduitFrameException.UnknownFrameType(rawType.toInt() and 0xFF)
            }

        val streamId = header.getInt().toUInt()
        val sequenceNo = header.getInt().toUInt()
        val payloadLength = header.getInt()

        if (payloadLength < 0 || payloadLength > ConduitProtocolConstants.MAX_PAYLOAD_LENGTH) {
            buffer.reset()
            throw ConduitFrameException.PayloadTooLarge(payloadLength)
        }

        val totalLength = ConduitProtocolConstants.HEADER_SIZE + payloadLength
        if (data.size < totalLength) {
            return null
        }

        val payload = data.copyOfRange(ConduitProtocolConstants.HEADER_SIZE, totalLength)
        val remaining = data.size - totalLength
        buffer.reset()
        if (remaining > 0) {
            buffer.write(data, totalLength, remaining)
        }

        return ConduitFrame(
            version = version,
            frameType = frameType,
            streamId = streamId,
            sequenceNo = sequenceNo,
            payload = payload
        )
    }

    fun reset() {
        buffer.reset()
    }
}
