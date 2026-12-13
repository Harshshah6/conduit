package com.conduit.app.mirror

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.DisplayMetrics
import android.util.Log
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.app.NotificationCompat
import com.conduit.app.ConduitApplication
import com.conduit.app.video.H264SurfaceEncoder
import com.conduit.core.protocol.ConduitFrame
import com.conduit.core.protocol.MirrorStartReqPayload
import com.conduit.core.protocol.MirrorStartRespPayload
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

object ScreenMirrorController {
    private const val CONSENT_CHANNEL_ID = "conduit_mirror_prompt_channel"
    private const val CONSENT_NOTIF_ID = 1005
    private val _isMirroring = MutableStateFlow(false)
    val isMirroring: StateFlow<Boolean> = _isMirroring.asStateFlow()

    @Volatile
    var frameSink: ((ConduitFrame) -> Unit)? = null

    @Volatile
    var startResponseSink: ((MirrorStartRespPayload) -> Unit)? = null

    @Volatile
    var pendingRequest: MirrorStartReqPayload = MirrorStartReqPayload()

    fun requestStart(context: Context, req: MirrorStartReqPayload) {
        pendingRequest = req
        if (ConduitMediaProjectionService.isRunning) {
            stopMirroring(context)
        }
        val intent = Intent(context, ScreenCaptureConsentActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && !ConduitApplication.isAppInForeground) {
            Log.i("ConduitMirror", "App backgrounded; posting consent notification for MediaProjection")
            postMirrorPromptNotification(context, intent)
            startResponseSink?.invoke(
                MirrorStartRespPayload(
                    started = false,
                    awaitingConsent = true,
                    streamId = 2u,
                    message = "Tap the Conduit notification on Android to approve screen capture…"
                )
            )
            return
        }
        startResponseSink?.invoke(
            MirrorStartRespPayload(
                started = false,
                awaitingConsent = true,
                streamId = 2u,
                message = "Approve screen capture prompt on Android…"
            )
        )
        runCatching {
            context.startActivity(intent)
        }.onFailure { err ->
            postMirrorPromptNotification(context, intent)
            startResponseSink?.invoke(
                MirrorStartRespPayload(
                    started = false,
                    awaitingConsent = true,
                    message = "Tap the Conduit notification on Android to approve screen capture: ${err.message}"
                )
            )
        }
    }

    private fun postMirrorPromptNotification(context: Context, launchIntent: Intent) {
        val mgr = context.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && mgr.getNotificationChannel(CONSENT_CHANNEL_ID) == null) {
            mgr.createNotificationChannel(
                NotificationChannel(CONSENT_CHANNEL_ID, "Screen Mirror Approval", NotificationManager.IMPORTANCE_HIGH)
            )
        }
        val pi = PendingIntent.getActivity(
            context,
            46,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val notif = NotificationCompat.Builder(context, CONSENT_CHANNEL_ID)
            .setSmallIcon(android.R.drawable.presence_video_online)
            .setContentTitle("Mac Requested Screen Mirroring")
            .setContentText("Tap to approve Android screen capture")
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(pi)
            .build()
        mgr.notify(CONSENT_NOTIF_ID, notif)
    }

    fun onConsentResult(context: Context, resultCode: Int, data: Intent?) {
        runCatching { context.getSystemService(NotificationManager::class.java).cancel(CONSENT_NOTIF_ID) }
        if (resultCode != Activity.RESULT_OK || data == null) {
            startResponseSink?.invoke(
                MirrorStartRespPayload(
                    started = false,
                    awaitingConsent = false,
                    message = "Screen capture permission was cancelled on Android."
                )
            )
            return
        }
        val intent = Intent(context, ConduitMediaProjectionService::class.java).apply {
            action = ConduitMediaProjectionService.ACTION_START
            putExtra(ConduitMediaProjectionService.EXTRA_RESULT_CODE, resultCode)
            putExtra(ConduitMediaProjectionService.EXTRA_RESULT_DATA, data)
            putExtra(ConduitMediaProjectionService.EXTRA_MAX_WIDTH, pendingRequest.maxWidth)
            putExtra(ConduitMediaProjectionService.EXTRA_MAX_HEIGHT, pendingRequest.maxHeight)
            putExtra(ConduitMediaProjectionService.EXTRA_FPS, pendingRequest.fps)
            putExtra(ConduitMediaProjectionService.EXTRA_BITRATE, pendingRequest.bitrateBps)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            context.startForegroundService(intent)
        } else {
            context.startService(intent)
        }
    }

    fun stopMirroring(context: Context) {
        _isMirroring.value = false
        val intent = Intent(context, ConduitMediaProjectionService::class.java).apply {
            action = ConduitMediaProjectionService.ACTION_STOP
        }
        runCatching { context.stopService(intent) }
    }

    internal fun setMirroringActive(active: Boolean) {
        _isMirroring.value = active
    }
}

class ScreenCaptureConsentActivity : ComponentActivity() {
    private val launcher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        ScreenMirrorController.onConsentResult(applicationContext, result.resultCode, result.data)
        finish()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val mgr = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        launcher.launch(mgr.createScreenCaptureIntent())
    }
}

class ConduitMediaProjectionService : Service() {
    companion object {
        const val ACTION_START = "com.conduit.app.MIRROR_START"
        const val ACTION_STOP = "com.conduit.app.MIRROR_STOP"
        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_RESULT_DATA = "result_data"
        const val EXTRA_MAX_WIDTH = "max_width"
        const val EXTRA_MAX_HEIGHT = "max_height"
        const val EXTRA_FPS = "fps"
        const val EXTRA_BITRATE = "bitrate"
        private const val CHANNEL_ID = "conduit_mirror_channel"
        private const val NOTIF_ID = 1002

        @Volatile
        var isRunning: Boolean = false
            private set
    }

    private var projection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var encoder: H264SurfaceEncoder? = null

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            teardown()
            stopSelf()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            teardown()
            stopSelf()
            return START_NOT_STICKY
        }

        ensureNotificationChannel()
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIF_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(NOTIF_ID, notification)
        }

        val resultCode = intent?.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED) ?: Activity.RESULT_CANCELED
        val resultData: Intent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent?.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent?.getParcelableExtra(EXTRA_RESULT_DATA)
        }
        if (resultCode != Activity.RESULT_OK || resultData == null) {
            ScreenMirrorController.startResponseSink?.invoke(
                MirrorStartRespPayload(started = false, message = "Missing MediaProjection grant.")
            )
            stopSelf()
            return START_NOT_STICKY
        }

        val maxW = intent?.getIntExtra(EXTRA_MAX_WIDTH, 1280) ?: 1280
        val maxH = intent?.getIntExtra(EXTRA_MAX_HEIGHT, 720) ?: 720
        val fps = intent?.getIntExtra(EXTRA_FPS, 30) ?: 30
        val bitrate = intent?.getIntExtra(EXTRA_BITRATE, 4_000_000) ?: 4_000_000

        startCapture(resultCode, resultData, maxW, maxH, fps, bitrate)
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        teardown()
        super.onDestroy()
    }

    private fun startCapture(
        resultCode: Int,
        resultData: Intent,
        maxWidth: Int,
        maxHeight: Int,
        fps: Int,
        bitrate: Int
    ) {
        teardown()
        runCatching {
            val mgr = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            val mp = mgr.getMediaProjection(resultCode, resultData)
            if (mp == null) {
                ScreenMirrorController.startResponseSink?.invoke(
                    MirrorStartRespPayload(started = false, message = "Android denied MediaProjection token.")
                )
                stopSelf()
                return
            }
            projection = mp
            mp.registerCallback(projectionCallback, Handler(Looper.getMainLooper()))

            val (targetW, targetH, dpi) = computeScaledDisplayMetrics(maxWidth, maxHeight)
            val enc = H264SurfaceEncoder(
                streamId = 2u,
                requestedWidth = targetW,
                requestedHeight = targetH,
                fps = fps,
                bitrateBps = bitrate,
                onFrame = { frame -> ScreenMirrorController.frameSink?.invoke(frame) },
                onError = { err ->
                    ScreenMirrorController.startResponseSink?.invoke(
                        MirrorStartRespPayload(started = false, message = err)
                    )
                }
            )
            val surface = enc.start()
            encoder = enc

            virtualDisplay = mp.createVirtualDisplay(
                "ConduitMirror",
                enc.width,
                enc.height,
                dpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                surface,
                null,
                null
            )

            isRunning = true
            ScreenMirrorController.setMirroringActive(true)
            ScreenMirrorController.startResponseSink?.invoke(
                MirrorStartRespPayload(
                    started = true,
                    awaitingConsent = false,
                    streamId = 2u,
                    width = enc.width,
                    height = enc.height
                )
            )
        }.onFailure { err ->
            teardown()
            ScreenMirrorController.startResponseSink?.invoke(
                MirrorStartRespPayload(started = false, message = err.message ?: "Failed to start screen mirroring")
            )
            stopSelf()
        }
    }

    private fun computeScaledDisplayMetrics(maxW: Int, maxH: Int): Triple<Int, Int, Int> {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val dm = DisplayMetrics()
        @Suppress("DEPRECATION")
        wm.defaultDisplay.getRealMetrics(dm)
        val rawW = dm.widthPixels.coerceAtLeast(720)
        val rawH = dm.heightPixels.coerceAtLeast(1280)
        val maxDim = maxOf(maxW, maxH).coerceIn(480, 1920)
        val scale = minOf(1f, maxDim.toFloat() / maxOf(rawW, rawH).toFloat())
        val outW = ((rawW * scale).toInt() / 2) * 2
        val outH = ((rawH * scale).toInt() / 2) * 2
        return Triple(outW.coerceAtLeast(320), outH.coerceAtLeast(320), dm.densityDpi.coerceAtLeast(160))
    }

    private fun teardown() {
        isRunning = false
        ScreenMirrorController.setMirroringActive(false)
        runCatching { virtualDisplay?.release() }
        virtualDisplay = null
        runCatching { encoder?.stop() }
        encoder = null
        runCatching {
            projection?.unregisterCallback(projectionCallback)
            projection?.stop()
        }
        projection = null
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val mgr = getSystemService(NotificationManager::class.java)
            if (mgr.getNotificationChannel(CHANNEL_ID) == null) {
                mgr.createNotificationChannel(
                    NotificationChannel(CHANNEL_ID, "Screen Mirroring", NotificationManager.IMPORTANCE_LOW)
                )
            }
        }
    }

    private fun buildNotification(): Notification =
        NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.presence_video_online)
            .setContentTitle("Conduit Screen Mirroring Active")
            .setContentText("Streaming H.264 display to paired Mac")
            .setOngoing(true)
            .build()
}
