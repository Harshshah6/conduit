package com.conduit.app.camera

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.MediaCodec
import android.os.Handler
import android.os.HandlerThread
import android.util.Size
import androidx.core.content.ContextCompat
import com.conduit.app.video.H264SurfaceEncoder
import com.conduit.core.protocol.CameraLens
import com.conduit.core.protocol.CameraStartReqPayload
import com.conduit.core.protocol.CameraStartRespPayload
import com.conduit.core.protocol.ConduitFrame

class AndroidCameraStreamManager(
    private val context: Context,
    private val onFrame: (ConduitFrame) -> Unit,
    private val onStartResponse: (CameraStartRespPayload) -> Unit
) {
    private val cameraManager = context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
    private var bgThread: HandlerThread? = null
    private var bgHandler: Handler? = null
    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var encoder: H264SurfaceEncoder? = null

    private var currentLens: CameraLens = CameraLens.BACK
    private var currentReq: CameraStartReqPayload = CameraStartReqPayload()

    fun hasCameraPermission(): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    @SuppressLint("MissingPermission")
    fun start(req: CameraStartReqPayload) {
        currentReq = req
        currentLens = req.lens
        if (!hasCameraPermission()) {
            onStartResponse(
                CameraStartRespPayload(
                    started = false,
                    lens = req.lens,
                    message = "Grant Camera permission in Conduit Android to stream camera."
                )
            )
            return
        }
        stop()

        val mgr = cameraManager ?: run {
            onStartResponse(CameraStartRespPayload(started = false, lens = req.lens, message = "CameraManager unavailable"))
            return
        }

        val cameraId = findCameraId(mgr, req.lens) ?: run {
            onStartResponse(CameraStartRespPayload(started = false, lens = req.lens, message = "No matching camera lens found"))
            return
        }

        val chosenSize = chooseVideoSize(mgr, cameraId, req.width, req.height)
        val thread = HandlerThread("ConduitCameraThread").apply { start() }
        val handler = Handler(thread.looper)
        bgThread = thread
        bgHandler = handler

        runCatching {
            val enc = H264SurfaceEncoder(
                streamId = 3u,
                requestedWidth = chosenSize.width,
                requestedHeight = chosenSize.height,
                fps = req.fps,
                bitrateBps = 2_500_000,
                onFrame = onFrame,
                onError = { err ->
                    onStartResponse(CameraStartRespPayload(started = false, lens = req.lens, message = err))
                }
            )
            val surface = enc.start()
            encoder = enc

            mgr.openCamera(
                cameraId,
                object : CameraDevice.StateCallback() {
                    override fun onOpened(device: CameraDevice) {
                        cameraDevice = device
                        runCatching {
                            @Suppress("DEPRECATION")
                            device.createCaptureSession(
                                listOf(surface),
                                object : CameraCaptureSession.StateCallback() {
                                    override fun onConfigured(session: CameraCaptureSession) {
                                        captureSession = session
                                        runCatching {
                                            val builder = device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                                                addTarget(surface)
                                                set(CaptureRequest.CONTROL_MODE, CaptureRequest.CONTROL_MODE_AUTO)
                                            }
                                            session.setRepeatingRequest(builder.build(), null, handler)
                                            onStartResponse(
                                                CameraStartRespPayload(
                                                    started = true,
                                                    lens = req.lens,
                                                    streamId = 3u,
                                                    width = enc.width,
                                                    height = enc.height
                                                )
                                            )
                                        }.onFailure { err ->
                                            onStartResponse(CameraStartRespPayload(started = false, lens = req.lens, message = err.message))
                                            stop()
                                        }
                                    }

                                    override fun onConfigureFailed(session: CameraCaptureSession) {
                                        onStartResponse(
                                            CameraStartRespPayload(started = false, lens = req.lens, message = "Camera capture session configuration failed")
                                        )
                                        stop()
                                    }
                                },
                                handler
                            )
                        }.onFailure { err ->
                            onStartResponse(CameraStartRespPayload(started = false, lens = req.lens, message = err.message))
                            stop()
                        }
                    }

                    override fun onDisconnected(device: CameraDevice) {
                        stop()
                    }

                    override fun onError(device: CameraDevice, error: Int) {
                        onStartResponse(
                            CameraStartRespPayload(started = false, lens = req.lens, message = "Camera device error ($error)")
                        )
                        stop()
                    }
                },
                handler
            )
        }.onFailure { err ->
            onStartResponse(CameraStartRespPayload(started = false, lens = req.lens, message = err.message))
            stop()
        }
    }

    fun switchLens(lens: CameraLens) {
        start(currentReq.copy(lens = lens))
    }

    fun stop() {
        runCatching { captureSession?.close() }
        captureSession = null
        runCatching { cameraDevice?.close() }
        cameraDevice = null
        runCatching { encoder?.stop() }
        encoder = null
        runCatching { bgThread?.quitSafely() }
        bgThread = null
        bgHandler = null
    }

    private fun findCameraId(mgr: CameraManager, lens: CameraLens): String? {
        val wantedFacing = if (lens == CameraLens.FRONT) {
            CameraCharacteristics.LENS_FACING_FRONT
        } else {
            CameraCharacteristics.LENS_FACING_BACK
        }
        return mgr.cameraIdList.firstOrNull { id ->
            val chars = mgr.getCameraCharacteristics(id)
            chars.get(CameraCharacteristics.LENS_FACING) == wantedFacing
        } ?: mgr.cameraIdList.firstOrNull()
    }

    private fun chooseVideoSize(mgr: CameraManager, cameraId: String, targetW: Int, targetH: Int): Size {
        val chars = mgr.getCameraCharacteristics(cameraId)
        val map = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
        val sizes = map?.getOutputSizes(MediaCodec::class.java).orEmpty()
        return sizes.minByOrNull { sz ->
            kotlin.math.abs(sz.width - targetW) + kotlin.math.abs(sz.height - targetH)
        } ?: Size(targetW, targetH)
    }
}
