package com.conduit.app.media

import android.content.ComponentName
import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper
import android.util.Base64
import com.conduit.app.notifications.ConduitNotificationListenerService
import com.conduit.app.notifications.NotificationSyncBridge
import com.conduit.core.protocol.MediaControlAction
import com.conduit.core.protocol.MediaControlPayload
import com.conduit.core.protocol.MediaStatePayload
import java.io.ByteArrayOutputStream

class AndroidMediaSessionManager(
    private val context: Context,
    private val onStateChanged: (MediaStatePayload) -> Unit
) {
    private val manager = context.getSystemService(Context.MEDIA_SESSION_SERVICE) as? MediaSessionManager
    private val component = ComponentName(context, ConduitNotificationListenerService::class.java)
    private val mainHandler = Handler(Looper.getMainLooper())

    private var activeController: MediaController? = null
    private var attached = false

    private val controllerCallback = object : MediaController.Callback() {
        override fun onPlaybackStateChanged(state: PlaybackState?) {
            publishCurrentState()
        }

        override fun onMetadataChanged(metadata: MediaMetadata?) {
            publishCurrentState()
        }

        override fun onSessionDestroyed() {
            refreshSessions()
        }
    }

    private val sessionsListener = MediaSessionManager.OnActiveSessionsChangedListener { controllers ->
        bindPrimaryController(controllers.orEmpty())
    }

    fun startObserving() {
        if (!NotificationSyncBridge.isNotificationAccessEnabled(context)) {
            onStateChanged(MediaStatePayload(hasActiveSession = false))
            return
        }
        runCatching {
            if (!attached) {
                manager?.addOnActiveSessionsChangedListener(sessionsListener, component, mainHandler)
                attached = true
            }
            refreshSessions()
        }.onFailure {
            onStateChanged(MediaStatePayload(hasActiveSession = false))
        }
    }

    fun stopObserving() {
        runCatching {
            activeController?.unregisterCallback(controllerCallback)
            activeController = null
            if (attached) {
                manager?.removeOnActiveSessionsChangedListener(sessionsListener)
                attached = false
            }
        }
    }

    fun refreshSessions() {
        if (!NotificationSyncBridge.isNotificationAccessEnabled(context)) {
            onStateChanged(MediaStatePayload(hasActiveSession = false))
            return
        }
        val list = runCatching { manager?.getActiveSessions(component) }.getOrNull().orEmpty()
        bindPrimaryController(list)
    }

    fun handleControl(control: MediaControlPayload) {
        if (control.action == MediaControlAction.REFRESH) {
            refreshSessions()
            return
        }
        val ctrl = activeController ?: run {
            refreshSessions()
            activeController
        } ?: return

        val transport = ctrl.transportControls
        when (control.action) {
            MediaControlAction.PLAY -> transport.play()
            MediaControlAction.PAUSE -> transport.pause()
            MediaControlAction.TOGGLE -> {
                val playing = ctrl.playbackState?.state == PlaybackState.STATE_PLAYING
                if (playing) transport.pause() else transport.play()
            }
            MediaControlAction.NEXT -> transport.skipToNext()
            MediaControlAction.PREVIOUS -> transport.skipToPrevious()
            MediaControlAction.SEEK -> control.positionMs?.let { transport.seekTo(it) }
            MediaControlAction.REFRESH -> Unit
        }
        mainHandler.postDelayed({ publishCurrentState() }, 250)
    }

    private fun bindPrimaryController(controllers: List<MediaController>) {
        val preferred = controllers.firstOrNull {
            it.playbackState?.state == PlaybackState.STATE_PLAYING
        } ?: controllers.firstOrNull()

        if (preferred?.sessionToken != activeController?.sessionToken) {
            activeController?.unregisterCallback(controllerCallback)
            activeController = preferred
            preferred?.registerCallback(controllerCallback, mainHandler)
        }
        publishCurrentState()
    }

    fun publishCurrentState() {
        val ctrl = activeController
        if (ctrl == null) {
            onStateChanged(MediaStatePayload(hasActiveSession = false))
            return
        }
        val meta = ctrl.metadata
        val playback = ctrl.playbackState
        val pkg = ctrl.packageName
        val appName = runCatching {
            val ai = context.packageManager.getApplicationInfo(pkg, 0)
            context.packageManager.getApplicationLabel(ai).toString()
        }.getOrDefault(pkg)

        val title = meta?.getString(MediaMetadata.METADATA_KEY_TITLE).orEmpty()
        val artist = meta?.getString(MediaMetadata.METADATA_KEY_ARTIST).orEmpty()
        val album = meta?.getString(MediaMetadata.METADATA_KEY_ALBUM).orEmpty()
        val duration = meta?.getLong(MediaMetadata.METADATA_KEY_DURATION) ?: 0L
        val pos = playback?.position ?: 0L
        val isPlaying = playback?.state == PlaybackState.STATE_PLAYING || playback?.state == PlaybackState.STATE_BUFFERING

        val artBmp = meta?.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)
            ?: meta?.getBitmap(MediaMetadata.METADATA_KEY_ART)
        val artB64 = artBmp?.let { encodeArtworkBase64(it) }

        onStateChanged(
            MediaStatePayload(
                hasActiveSession = true,
                packageName = pkg,
                appName = appName,
                title = title.ifBlank { "Playing Media" },
                artist = artist,
                album = album,
                durationMs = duration,
                positionMs = pos,
                isPlaying = isPlaying,
                artworkBase64 = artB64
            )
        )
    }

    private fun encodeArtworkBase64(bmp: Bitmap): String? = runCatching {
        val maxDim = 256
        val scale = minOf(1f, maxDim.toFloat() / maxOf(bmp.width, bmp.height).coerceAtLeast(1))
        val target = if (scale < 1f) {
            Bitmap.createScaledBitmap(bmp, (bmp.width * scale).toInt().coerceAtLeast(1), (bmp.height * scale).toInt().coerceAtLeast(1), true)
        } else {
            bmp
        }
        ByteArrayOutputStream().use { out ->
            target.compress(Bitmap.CompressFormat.JPEG, 80, out)
            Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
        }
    }.getOrNull()
}
