package com.conduit.app.video

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Build
import android.util.Log
import android.view.Surface
import com.conduit.core.protocol.ConduitFrame
import com.conduit.core.protocol.ConduitFrameType
import com.conduit.core.protocol.VideoFramePacket
import java.util.concurrent.atomic.AtomicBoolean

class H264SurfaceEncoder(
    private val streamId: UInt,
    requestedWidth: Int,
    requestedHeight: Int,
    private val fps: Int,
    private val bitrateBps: Int,
    private val onFrame: (ConduitFrame) -> Unit,
    private val onError: (String) -> Unit = {}
) {
    val width: Int = (((requestedWidth.coerceIn(320, 1920) + 8) / 16) * 16).coerceIn(320, 1920)
    val height: Int = (((requestedHeight.coerceIn(240, 1920) + 8) / 16) * 16).coerceIn(240, 1920)

    private var codec: MediaCodec? = null
    private var surface: Surface? = null
    private var drainThread: Thread? = null
    private val running = AtomicBoolean(false)
    private var sequenceNo: UInt = 1u

    fun start(): Surface {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, bitrateBps.coerceIn(500_000, 12_000_000))
            setInteger(MediaFormat.KEY_FRAME_RATE, fps.coerceIn(10, 60))
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            setLong(MediaFormat.KEY_REPEAT_PREVIOUS_FRAME_AFTER, 200_000L)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR)
            }
        }

        val enc = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        enc.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val inputSurface = enc.createInputSurface()
        enc.start()
        Log.i("ConduitH264", "Started encoder stream=$streamId ${width}x$height @ ${fps}fps")

        this.codec = enc
        this.surface = inputSurface
        running.set(true)

        drainThread = Thread({
            drainLoop(enc)
        }, "ConduitH264Drain-$streamId").apply { start() }

        return inputSurface
    }

    fun requestKeyFrame() {
        val enc = codec ?: return
        runCatching {
            val params = android.os.Bundle().apply {
                putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
            }
            enc.setParameters(params)
        }
    }

    fun stop() {
        if (!running.getAndSet(false)) return
        runCatching { codec?.signalEndOfInputStream() }
        runCatching { drainThread?.join(1500) }
        drainThread = null
        runCatching { codec?.stop() }
        runCatching { codec?.release() }
        codec = null
        runCatching { surface?.release() }
        surface = null
    }

    private fun drainLoop(enc: MediaCodec) {
        val info = MediaCodec.BufferInfo()
        try {
            while (running.get()) {
                val outIndex = enc.dequeueOutputBuffer(info, 25_000)
                if (outIndex >= 0) {
                    val outBuf = enc.getOutputBuffer(outIndex)
                    if (outBuf != null && info.size > 0) {
                        val bytes = ByteArray(info.size)
                        outBuf.position(info.offset)
                        outBuf.limit(info.offset + info.size)
                        outBuf.get(bytes)

                        var flags: Byte = 0
                        if ((info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) {
                            flags = (flags.toInt() or VideoFramePacket.FLAG_CONFIG.toInt()).toByte()
                        }
                        if ((info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0) {
                            flags = (flags.toInt() or VideoFramePacket.FLAG_KEYFRAME.toInt()).toByte()
                        }
                        val packet = VideoFramePacket(
                            flags = flags,
                            ptsUs = info.presentationTimeUs,
                            annexBData = bytes
                        )
                        onFrame(
                            ConduitFrame(
                                frameType = ConduitFrameType.MEDIA_FRAME,
                                streamId = streamId,
                                sequenceNo = sequenceNo++,
                                payload = packet.encode()
                            )
                        )
                    }
                    enc.releaseOutputBuffer(outIndex, false)
                    if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) break
                }
            }
        } catch (err: Exception) {
            if (running.get()) {
                onError(err.message ?: "H.264 encoder error")
            }
        }
    }
}
