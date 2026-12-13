package com.conduit.app.camera

import android.Manifest
import android.annotation.SuppressLint
import android.app.ForegroundServiceStartNotAllowedException
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Rect
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.MediaCodec
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.util.Log
import android.util.Size
import android.view.Surface
import androidx.activity.ComponentActivity
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.conduit.app.ConduitApplication
import com.conduit.app.video.H264SurfaceEncoder
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import com.conduit.core.protocol.CameraControlPayload
import com.conduit.core.protocol.CameraLens
import com.conduit.core.protocol.CameraStartReqPayload
import com.conduit.core.protocol.CameraStartRespPayload
import com.conduit.core.protocol.ConduitFrame

object CameraStreamController {
    private const val LAUNCH_CHANNEL_ID = "conduit_camera_prompt_channel"
    private const val LAUNCH_NOTIF_ID = 1004

    @Volatile
    var frameSink: ((ConduitFrame) -> Unit)? = null

    @Volatile
    var startResponseSink: ((CameraStartRespPayload) -> Unit)? = null

    @Volatile
    var pendingRequest: CameraStartReqPayload = CameraStartReqPayload()

    @Volatile
    var activeService: ConduitCameraService? = null

    fun hasCameraPermission(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    fun requestStart(context: Context, req: CameraStartReqPayload) {
        pendingRequest = req
        if (!hasCameraPermission(context)) {
            startResponseSink?.invoke(
                CameraStartRespPayload(
                    started = false,
                    lens = req.lens,
                    message = "Grant Camera permission in Conduit Android Settings."
                )
            )
            return
        }

        val existing = activeService
        if (existing != null) {
            existing.startStreamWithRequest(req)
            return
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && !ConduitApplication.isAppInForeground) {
            Log.i("ConduitCamera", "App not foreground; prompting user notification to launch Camera FGS with while-in-use privileges")
            postCameraStartPromptNotification(context)
            startResponseSink?.invoke(
                CameraStartRespPayload(
                    started = false,
                    lens = req.lens,
                    message = "Tap the Conduit notification on Android to start Camera (keeps running in background once started)."
                )
            )
            return
        }

        val intent = Intent(context, ConduitCameraService::class.java).apply {
            action = ConduitCameraService.ACTION_START
            putExtra(ConduitCameraService.EXTRA_LENS, req.lens.name)
            putExtra(ConduitCameraService.EXTRA_WIDTH, req.width)
            putExtra(ConduitCameraService.EXTRA_HEIGHT, req.height)
            putExtra(ConduitCameraService.EXTRA_FPS, req.fps)
        }

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        } catch (err: Exception) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && err is ForegroundServiceStartNotAllowedException) {
                postCameraStartPromptNotification(context)
                startResponseSink?.invoke(
                    CameraStartRespPayload(
                        started = false,
                        lens = req.lens,
                        message = "Tap the Conduit notification on Android to start Camera (Android blocks opening Camera from background; once started it keeps running when minimized)."
                    )
                )
            } else {
                startResponseSink?.invoke(
                    CameraStartRespPayload(
                        started = false,
                        lens = req.lens,
                        message = err.message ?: "Unable to start Camera foreground service"
                    )
                )
            }
        }
    }

    fun startFromForegroundActivity(activityContext: Context) {
        val req = pendingRequest
        val intent = Intent(activityContext, ConduitCameraService::class.java).apply {
            action = ConduitCameraService.ACTION_START
            putExtra(ConduitCameraService.EXTRA_LENS, req.lens.name)
            putExtra(ConduitCameraService.EXTRA_WIDTH, req.width)
            putExtra(ConduitCameraService.EXTRA_HEIGHT, req.height)
            putExtra(ConduitCameraService.EXTRA_FPS, req.fps)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            activityContext.startForegroundService(intent)
        } else {
            activityContext.startService(intent)
        }
        val mgr = activityContext.getSystemService(NotificationManager::class.java)
        mgr.cancel(LAUNCH_NOTIF_ID)
    }

    fun switchLens(context: Context, lens: CameraLens) {
        val next = pendingRequest.copy(lens = lens)
        requestStart(context, next)
    }

    fun applyControl(control: CameraControlPayload) {
        activeService?.applyControl(control)
    }

    fun stop(context: Context) {
        val intent = Intent(context, ConduitCameraService::class.java).apply {
            action = ConduitCameraService.ACTION_STOP
        }
        runCatching { context.stopService(intent) }
        activeService?.stopStream()
    }

    private fun postCameraStartPromptNotification(context: Context) {
        val mgr = context.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && mgr.getNotificationChannel(LAUNCH_CHANNEL_ID) == null) {
            mgr.createNotificationChannel(
                NotificationChannel(
                    LAUNCH_CHANNEL_ID,
                    "Camera Stream Approval",
                    NotificationManager.IMPORTANCE_HIGH
                )
            )
        }
        val launchIntent = Intent(context, CameraLaunchActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val pi = PendingIntent.getActivity(
            context,
            44,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val notif = NotificationCompat.Builder(context, LAUNCH_CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_menu_camera)
            .setContentTitle("Mac Requested Camera Preview")
            .setContentText("Tap to start Conduit background camera stream")
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(pi)
            .build()
        mgr.notify(LAUNCH_NOTIF_ID, notif)
    }
}

class CameraLaunchActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (CameraStreamController.hasCameraPermission(this)) {
            CameraStreamController.startFromForegroundActivity(this)
        } else {
            CameraStreamController.startResponseSink?.invoke(
                CameraStartRespPayload(
                    started = false,
                    lens = CameraStreamController.pendingRequest.lens,
                    message = "Grant Camera permission in Conduit Android Settings."
                )
            )
        }
        finish()
    }
}

class ConduitCameraService : Service() {
    companion object {
        const val ACTION_START = "com.conduit.app.CAMERA_START"
        const val ACTION_STOP = "com.conduit.app.CAMERA_STOP"
        const val EXTRA_LENS = "lens"
        const val EXTRA_WIDTH = "width"
        const val EXTRA_HEIGHT = "height"
        const val EXTRA_FPS = "fps"
        private const val CHANNEL_ID = "conduit_camera_fgs_channel"
        private const val NOTIF_ID = 1003
    }

    private lateinit var manager: AndroidCameraStreamManager

    override fun onCreate() {
        super.onCreate()
        CameraStreamController.activeService = this
        manager = AndroidCameraStreamManager(
            context = applicationContext,
            onFrame = { frame -> CameraStreamController.frameSink?.invoke(frame) },
            onStartResponse = { resp -> CameraStreamController.startResponseSink?.invoke(resp) }
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopStream()
            stopSelf()
            return START_NOT_STICKY
        }

        ensureChannel()
        val notif = buildNotification()
        val startedForeground = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA)
            } else {
                startForeground(NOTIF_ID, notif)
            }
        }
        if (startedForeground.isFailure) {
            CameraStreamController.startResponseSink?.invoke(
                CameraStartRespPayload(
                    started = false,
                    lens = CameraStreamController.pendingRequest.lens,
                    message = startedForeground.exceptionOrNull()?.message ?: "Camera foreground service blocked by OS"
                )
            )
            stopSelf()
            return START_NOT_STICKY
        }

        val lensName = intent?.getStringExtra(EXTRA_LENS)
        val lens = runCatching { lensName?.let { CameraLens.valueOf(it) } }.getOrNull()
            ?: CameraStreamController.pendingRequest.lens
        val w = intent?.getIntExtra(EXTRA_WIDTH, CameraStreamController.pendingRequest.width)
            ?: CameraStreamController.pendingRequest.width
        val h = intent?.getIntExtra(EXTRA_HEIGHT, CameraStreamController.pendingRequest.height)
            ?: CameraStreamController.pendingRequest.height
        val fps = intent?.getIntExtra(EXTRA_FPS, CameraStreamController.pendingRequest.fps)
            ?: CameraStreamController.pendingRequest.fps

        startStreamWithRequest(CameraStartReqPayload(lens = lens, width = w, height = h, fps = fps))
        return START_NOT_STICKY
    }

    fun startStreamWithRequest(req: CameraStartReqPayload) {
        manager.start(req)
    }

    fun applyControl(control: CameraControlPayload) {
        manager.applyControl(control)
    }

    fun stopStream() {
        manager.stop()
    }

    override fun onDestroy() {
        manager.stop()
        if (CameraStreamController.activeService === this) {
            CameraStreamController.activeService = null
        }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val mgr = getSystemService(NotificationManager::class.java)
            if (mgr.getNotificationChannel(CHANNEL_ID) == null) {
                mgr.createNotificationChannel(
                    NotificationChannel(CHANNEL_ID, "Camera Streaming", NotificationManager.IMPORTANCE_LOW)
                )
            }
        }
    }

    private fun buildNotification(): Notification {
        val stopIntent = Intent(this, ConduitCameraService::class.java).apply { action = ACTION_STOP }
        val stopPi = PendingIntent.getService(
            this,
            45,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_menu_camera)
            .setContentTitle("Conduit Camera Active")
            .setContentText("Streaming H.264 camera to paired Mac")
            .setOngoing(true)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Stop", stopPi)
            .build()
    }
}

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
    private var targetSurface: Surface? = null
    private var activeCameraId: String? = null

    private var currentLens: CameraLens = CameraLens.BACK
    private var currentReq: CameraStartReqPayload = CameraStartReqPayload()
    private var streamWidth: Int = 1280
    private var streamHeight: Int = 720
    private var hasTorch: Boolean = false
    private var torchEnabled: Boolean = false
    private var maxZoom: Float = 1.0f
    private var zoomRatio: Float = 1.0f
    private var minExposure: Int = 0
    private var maxExposure: Int = 0
    private var exposureCompensation: Int = 0
    private var activeArraySize: Rect? = null
    private val sessionGeneration = AtomicLong(0L)
    @Volatile
    private var closeLatch: CountDownLatch? = null

    fun hasCameraPermission(): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    @SuppressLint("MissingPermission")
    fun start(req: CameraStartReqPayload) {
        val gen = sessionGeneration.incrementAndGet()
        currentReq = req
        currentLens = req.lens
        if (!hasCameraPermission()) {
            onStartResponse(
                CameraStartRespPayload(
                    started = false,
                    lens = req.lens,
                    message = "Grant Camera permission in Conduit Android Settings."
                )
            )
            return
        }
        stop(bumpGeneration = false)

        val mgr = cameraManager ?: run {
            onStartResponse(CameraStartRespPayload(started = false, lens = req.lens, message = "CameraManager unavailable"))
            return
        }

        val cameraId = findCameraId(mgr, req.lens) ?: run {
            onStartResponse(CameraStartRespPayload(started = false, lens = req.lens, message = "No matching camera lens found"))
            return
        }
        activeCameraId = cameraId

        val chars = mgr.getCameraCharacteristics(cameraId)
        hasTorch = chars.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
        torchEnabled = false
        val hwMaxZoom = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            chars.get(CameraCharacteristics.CONTROL_ZOOM_RATIO_RANGE)?.upper
                ?: chars.get(CameraCharacteristics.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM)
                ?: 1.0f
        } else {
            chars.get(CameraCharacteristics.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM) ?: 1.0f
        }
        maxZoom = hwMaxZoom.coerceIn(1.0f, 8.0f)
        zoomRatio = 1.0f
        val expRange = chars.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
        minExposure = expRange?.lower ?: 0
        maxExposure = expRange?.upper ?: 0
        exposureCompensation = 0
        activeArraySize = chars.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)

        val chosenSize = chooseVideoSize(mgr, cameraId, req.width, req.height)
        Log.i("ConduitCamera", "Opening cameraId=$cameraId lens=${req.lens} target=${chosenSize.width}x${chosenSize.height} gen=$gen")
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
                    if (sessionGeneration.get() == gen) {
                        Log.e("ConduitCamera", "Encoder error gen=$gen: $err")
                        onStartResponse(CameraStartRespPayload(started = false, lens = req.lens, message = err))
                    }
                }
            )
            val surface = enc.start()
            encoder = enc
            targetSurface = surface
            streamWidth = enc.width
            streamHeight = enc.height

            val latch = CountDownLatch(1)
            closeLatch = latch

            mgr.openCamera(
                cameraId,
                object : CameraDevice.StateCallback() {
                    override fun onOpened(device: CameraDevice) {
                        if (sessionGeneration.get() != gen) {
                            Log.w("ConduitCamera", "Closing stale opened camera gen=$gen current=${sessionGeneration.get()}")
                            runCatching { device.close() }
                            return
                        }
                        cameraDevice = device
                        runCatching {
                            @Suppress("DEPRECATION")
                            device.createCaptureSession(
                                listOf(surface),
                                object : CameraCaptureSession.StateCallback() {
                                    override fun onConfigured(session: CameraCaptureSession) {
                                        if (sessionGeneration.get() != gen) {
                                            runCatching { session.close() }
                                            return
                                        }
                                        captureSession = session
                                        applyRepeatingRequest()
                                        publishState(started = true)
                                        Log.i("ConduitCamera", "Camera configured & streaming cameraId=$cameraId gen=$gen")
                                    }

                                    override fun onConfigureFailed(session: CameraCaptureSession) {
                                        if (sessionGeneration.get() != gen) return
                                        Log.e("ConduitCamera", "Camera capture session configure failed gen=$gen")
                                        onStartResponse(
                                            CameraStartRespPayload(started = false, lens = req.lens, message = "Camera capture session configuration failed")
                                        )
                                        stop()
                                    }
                                },
                                handler
                            )
                        }.onFailure { err ->
                            if (sessionGeneration.get() != gen) return
                            Log.e("ConduitCamera", "createCaptureSession threw gen=$gen: ${err.message}")
                            onStartResponse(CameraStartRespPayload(started = false, lens = req.lens, message = err.message))
                            stop()
                        }
                    }

                    override fun onDisconnected(device: CameraDevice) {
                        runCatching { device.close() }
                        if (sessionGeneration.get() != gen) return
                        Log.w("ConduitCamera", "Camera disconnected cameraId=$cameraId gen=$gen")
                        onStartResponse(
                            CameraStartRespPayload(started = false, lens = req.lens, message = "Camera disconnected by Android")
                        )
                        stop()
                    }

                    override fun onError(device: CameraDevice, error: Int) {
                        runCatching { device.close() }
                        if (sessionGeneration.get() != gen) return
                        val hint = if (error == ERROR_CAMERA_DISABLED) {
                            "Camera blocked by Android privacy policy while backgrounded — open Conduit on Android to start stream"
                        } else {
                            "Camera device error ($error)"
                        }
                        Log.e("ConduitCamera", "Camera onError=$error cameraId=$cameraId gen=$gen: $hint")
                        onStartResponse(CameraStartRespPayload(started = false, lens = req.lens, message = hint))
                        stop()
                    }

                    override fun onClosed(device: CameraDevice) {
                        latch.countDown()
                    }
                },
                handler
            )
        }.onFailure { err ->
            if (sessionGeneration.get() == gen) {
                Log.e("ConduitCamera", "openCamera failed gen=$gen: ${err.message}")
                onStartResponse(CameraStartRespPayload(started = false, lens = req.lens, message = err.message))
                stop()
            }
        }
    }

    fun applyControl(control: CameraControlPayload) {
        val session = captureSession ?: return
        val device = cameraDevice ?: return
        val surface = targetSurface ?: return

        control.torchEnabled?.let { wanted ->
            torchEnabled = hasTorch && wanted
        }
        control.zoomRatio?.let { z ->
            zoomRatio = z.toFloat().coerceIn(1.0f, maxZoom)
        }
        control.exposureCompensation?.let { ev ->
            exposureCompensation = ev.coerceIn(minExposure, maxExposure)
        }

        if (control.triggerAutoFocus == true) {
            bgHandler?.post {
                runCatching {
                    val afBuilder = buildConfiguredRequest(device, surface).apply {
                        set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
                        set(CaptureRequest.CONTROL_AF_TRIGGER, CaptureRequest.CONTROL_AF_TRIGGER_START)
                    }
                    session.capture(afBuilder.build(), null, bgHandler)
                }
                applyRepeatingRequest()
            }
        } else {
            bgHandler?.post { applyRepeatingRequest() }
        }
        publishState(started = true)
    }

    private fun applyRepeatingRequest() {
        val session = captureSession ?: return
        val device = cameraDevice ?: return
        val surface = targetSurface ?: return
        runCatching {
            val builder = buildConfiguredRequest(device, surface)
            session.setRepeatingRequest(builder.build(), null, bgHandler)
        }
    }

    private fun buildConfiguredRequest(device: CameraDevice, surface: Surface): CaptureRequest.Builder {
        return device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
            addTarget(surface)
            set(CaptureRequest.CONTROL_MODE, CaptureRequest.CONTROL_MODE_AUTO)
            set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
            set(
                CaptureRequest.FLASH_MODE,
                if (hasTorch && torchEnabled) CaptureRequest.FLASH_MODE_TORCH else CaptureRequest.FLASH_MODE_OFF
            )
            if (maxExposure > minExposure) {
                set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, exposureCompensation)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && maxZoom > 1.01f) {
                set(CaptureRequest.CONTROL_ZOOM_RATIO, zoomRatio)
            } else if (zoomRatio > 1.0f) {
                activeArraySize?.let { rect ->
                    val cx = rect.centerX()
                    val cy = rect.centerY()
                    val halfW = (rect.width() / (2f * zoomRatio)).toInt().coerceAtLeast(16)
                    val halfH = (rect.height() / (2f * zoomRatio)).toInt().coerceAtLeast(16)
                    set(CaptureRequest.SCALER_CROP_REGION, Rect(cx - halfW, cy - halfH, cx + halfW, cy + halfH))
                }
            }
        }
    }

    private fun publishState(started: Boolean, message: String? = null) {
        onStartResponse(
            CameraStartRespPayload(
                started = started,
                lens = currentLens,
                streamId = 3u,
                width = streamWidth,
                height = streamHeight,
                hasTorch = hasTorch,
                torchEnabled = torchEnabled,
                maxZoom = maxZoom.toDouble(),
                zoomRatio = zoomRatio.toDouble(),
                minExposure = minExposure,
                maxExposure = maxExposure,
                exposureCompensation = exposureCompensation,
                message = message
            )
        )
    }

    fun stop(bumpGeneration: Boolean = true) {
        if (bumpGeneration) {
            sessionGeneration.incrementAndGet()
        }
        torchEnabled = false
        val hadDevice = cameraDevice != null
        val latch = closeLatch
        runCatching { captureSession?.close() }
        captureSession = null
        runCatching { cameraDevice?.close() }
        cameraDevice = null
        if (hadDevice && latch != null) {
            runCatching { latch.await(600, TimeUnit.MILLISECONDS) }
        }
        closeLatch = null
        targetSurface = null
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
