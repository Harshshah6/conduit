package com.conduit.app.clipboard

import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Base64
import androidx.core.content.FileProvider
import com.conduit.app.networking.ConduitLinkService
import com.conduit.app.security.sha256Hex
import com.conduit.core.protocol.ClipboardContentKind
import com.conduit.core.protocol.ClipboardSyncPayload
import com.conduit.core.protocol.ConduitCodec
import com.conduit.core.protocol.ConduitEnvelope
import com.conduit.core.protocol.ConduitFrame
import com.conduit.core.protocol.ConduitMessageType
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID

@Serializable
data class AndroidClipboardEntry(
    val itemId: String,
    val contentHash: String,
    val kind: ClipboardContentKind,
    val mimeType: String,
    val text: String? = null,
    val imageBase64: String? = null,
    val sourceDeviceName: String,
    val createdAtMs: Long,
    val isPinned: Boolean = false
)

object ClipboardStateHolder {
    private val _entries = MutableStateFlow<List<AndroidClipboardEntry>>(emptyList())
    val entries: StateFlow<List<AndroidClipboardEntry>> = _entries.asStateFlow()

    internal fun setEntries(list: List<AndroidClipboardEntry>) {
        _entries.value = list
    }
}

class AndroidClipboardManager(
    private val context: Context,
    private val sendFrame: (ConduitFrame) -> Unit
) {
    companion object {
        private const val MAX_INLINE_IMAGE_BYTES = 1_400_000
    }

    private val json = Json { ignoreUnknownKeys = true }
    private val historyFile = File(context.filesDir, "clipboard_history.json")
    private val imageCacheDir = File(context.filesDir, "clipboard_images").apply { mkdirs() }
    private val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
    private var seqCounter = 1u
    private var lastRemoteHash: String? = null
    private var lastRemoteTimeMs = 0L
    private var lastSentOrKnownHash: String? = null
    private var clipListenerRegistered = false

    private val primaryClipListener = ClipboardManager.OnPrimaryClipChangedListener {
        readAndSendCurrentClipboard(force = false)
    }

    init {
        loadHistory()
        lastSentOrKnownHash = ClipboardStateHolder.entries.value.firstOrNull()?.contentHash
    }

    fun setForegroundListening(enabled: Boolean) {
        if (enabled && !clipListenerRegistered) {
            runCatching { clipboard.addPrimaryClipChangedListener(primaryClipListener) }
            clipListenerRegistered = true
        } else if (!enabled && clipListenerRegistered) {
            runCatching { clipboard.removePrimaryClipChangedListener(primaryClipListener) }
            clipListenerRegistered = false
        }
    }

    fun handleIncomingClipboard(payload: ClipboardSyncPayload) {
        val entry = AndroidClipboardEntry(
            itemId = payload.itemId,
            contentHash = payload.contentHash,
            kind = payload.kind,
            mimeType = payload.mimeType,
            text = payload.text,
            imageBase64 = payload.imageBase64,
            sourceDeviceName = payload.sourceDeviceName,
            createdAtMs = payload.createdAtMs
        )
        insertOrPromote(entry)
        writeToAndroidClipboard(entry)
    }

    fun writeToAndroidClipboard(entry: AndroidClipboardEntry) {
        lastRemoteHash = entry.contentHash
        lastSentOrKnownHash = entry.contentHash
        lastRemoteTimeMs = System.currentTimeMillis()
        when (entry.kind) {
            ClipboardContentKind.TEXT, ClipboardContentKind.URL -> {
                val text = entry.text ?: return
                clipboard.setPrimaryClip(ClipData.newPlainText("Conduit", text))
            }
            ClipboardContentKind.IMAGE -> {
                val b64 = entry.imageBase64 ?: return
                val bytes = runCatching { Base64.decode(b64, Base64.DEFAULT) }.getOrNull() ?: return
                val ext = if (entry.mimeType.contains("jpeg", ignoreCase = true) || entry.mimeType.contains("jpg", ignoreCase = true)) {
                    "jpg"
                } else {
                    "png"
                }
                imageCacheDir.mkdirs()
                val file = File(imageCacheDir, "${entry.itemId}.$ext")
                runCatching {
                    file.writeBytes(bytes)
                    trimImageCache()
                    val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
                    clipboard.setPrimaryClip(ClipData.newUri(context.contentResolver, "Conduit Image", uri))
                }
            }
        }
    }

    fun readAndSendCurrentClipboard(force: Boolean = true): Boolean {
        val clip = runCatching { clipboard.primaryClip }.getOrNull() ?: return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val isSensitive = clip.description.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false) ?: false
            if (isSensitive) return false
        }
        val item = clip.getItemAt(0) ?: return false

        // 1. Check image URI first so copied images aren't coerced into "content://..." strings.
        val uri = item.uri
        if (uri != null) {
            val mime = context.contentResolver.getType(uri).orEmpty()
            val isImageClip = mime.startsWith("image/") || clip.description.hasMimeType("image/*")
            if (isImageClip) {
                return encodeAndSendImageUri(uri, force = force)
            }
        }

        // 2. Plain text or URL.
        val text = item.coerceToText(context)?.toString()?.trim()?.takeIf { it.isNotEmpty() } ?: return false
        val limited = text.take(262_144)
        val hash = limited.encodeToByteArray().sha256Hex()
        if (hash == lastRemoteHash && System.currentTimeMillis() - lastRemoteTimeMs < 5000L) {
            return false
        }
        if (!force && hash == lastSentOrKnownHash) {
            return false
        }
        lastSentOrKnownHash = hash

        val kind = if (looksLikeUrl(limited)) ClipboardContentKind.URL else ClipboardContentKind.TEXT
        val deviceName = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
        val entry = AndroidClipboardEntry(
            itemId = UUID.randomUUID().toString().lowercase(),
            contentHash = hash,
            kind = kind,
            mimeType = "text/plain",
            text = limited,
            sourceDeviceName = deviceName,
            createdAtMs = System.currentTimeMillis()
        )
        insertOrPromote(entry)
        sendEntry(entry)
        return true
    }

    fun sendSharedTextOrImage(text: String?, imageUri: Uri?) {
        val deviceName = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
        if (!text.isNullOrBlank()) {
            val limited = text.trim().take(262_144)
            val hash = limited.encodeToByteArray().sha256Hex()
            lastSentOrKnownHash = hash
            val kind = if (looksLikeUrl(limited)) ClipboardContentKind.URL else ClipboardContentKind.TEXT
            val entry = AndroidClipboardEntry(
                itemId = UUID.randomUUID().toString().lowercase(),
                contentHash = hash,
                kind = kind,
                mimeType = "text/plain",
                text = limited,
                sourceDeviceName = deviceName,
                createdAtMs = System.currentTimeMillis()
            )
            insertOrPromote(entry)
            sendEntry(entry)
            return
        }

        if (imageUri != null) {
            encodeAndSendImageUri(imageUri, force = true)
        }
    }

    private fun encodeAndSendImageUri(imageUri: Uri, force: Boolean): Boolean {
        val encoded = encodeImageUnderLimit(imageUri) ?: return false
        val (bytes, mimeType) = encoded
        val hash = bytes.sha256Hex()
        if (hash == lastRemoteHash && System.currentTimeMillis() - lastRemoteTimeMs < 5000L) {
            return false
        }
        if (!force && hash == lastSentOrKnownHash) {
            return false
        }
        lastSentOrKnownHash = hash

        val deviceName = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
        val entry = AndroidClipboardEntry(
            itemId = UUID.randomUUID().toString().lowercase(),
            contentHash = hash,
            kind = ClipboardContentKind.IMAGE,
            mimeType = mimeType,
            imageBase64 = Base64.encodeToString(bytes, Base64.NO_WRAP),
            sourceDeviceName = deviceName,
            createdAtMs = System.currentTimeMillis()
        )
        insertOrPromote(entry)
        sendEntry(entry)
        return true
    }

    private fun encodeImageUnderLimit(uri: Uri): Pair<ByteArray, String>? {
        val rawBytes = runCatching {
            context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
        }.getOrNull() ?: return null

        val origMime = context.contentResolver.getType(uri) ?: "image/png"
        if (rawBytes.size <= MAX_INLINE_IMAGE_BYTES && (origMime == "image/png" || origMime == "image/jpeg")) {
            return rawBytes to origMime
        }

        // Decode & downscale cleanly to fit inline clipboard frame budget (< 1.4 MiB)
        val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, boundsOpts)
        var sampleSize = 1
        while (maxOf(boundsOpts.outWidth / sampleSize, boundsOpts.outHeight / sampleSize) > 1600) {
            sampleSize *= 2
        }
        val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
        val bitmap = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, decodeOpts) ?: return null

        return try {
            val out = ByteArrayOutputStream()
            var quality = 88
            bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
            while (out.size() > MAX_INLINE_IMAGE_BYTES && quality > 45) {
                out.reset()
                quality -= 12
                bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
            }
            if (out.size() > MAX_INLINE_IMAGE_BYTES) null else out.toByteArray() to "image/jpeg"
        } finally {
            bitmap.recycle()
        }
    }

    fun sendEntry(entry: AndroidClipboardEntry) {
        val payload = ClipboardSyncPayload(
            itemId = entry.itemId,
            contentHash = entry.contentHash,
            kind = entry.kind,
            mimeType = entry.mimeType,
            text = entry.text,
            imageBase64 = entry.imageBase64,
            sourceDeviceName = entry.sourceDeviceName,
            createdAtMs = entry.createdAtMs
        )
        val frame = ConduitCodec.encodeFrame(
            ConduitEnvelope(type = ConduitMessageType.CLIPBOARD_SYNC, payload = payload),
            streamId = 1u,
            sequenceNo = seqCounter++
        )
        sendFrame(frame)
    }

    fun togglePin(itemId: String) {
        val updated = ClipboardStateHolder.entries.value.map {
            if (it.itemId == itemId) it.copy(isPinned = !it.isPinned) else it
        }
        saveHistory(updated)
    }

    fun clearUnpinned() {
        saveHistory(ClipboardStateHolder.entries.value.filter { it.isPinned })
    }

    private fun trimImageCache() {
        val files = imageCacheDir.listFiles()?.sortedByDescending { it.lastModified() } ?: return
        files.drop(40).forEach { it.delete() }
    }

    private fun insertOrPromote(entry: AndroidClipboardEntry) {
        val existing = ClipboardStateHolder.entries.value.firstOrNull { it.contentHash == entry.contentHash }
        val remaining = ClipboardStateHolder.entries.value.filterNot { it.contentHash == entry.contentHash }
        val merged = entry.copy(
            itemId = existing?.itemId ?: entry.itemId,
            isPinned = existing?.isPinned ?: false
        )
        saveHistory(listOf(merged) + remaining)
    }

    private fun loadHistory() {
        if (!historyFile.exists()) return
        runCatching {
            val loaded = json.decodeFromString<List<AndroidClipboardEntry>>(historyFile.readText())
            ClipboardStateHolder.setEntries(loaded)
        }
    }

    private fun saveHistory(list: List<AndroidClipboardEntry>) {
        val sorted = list.sortedWith(compareByDescending<AndroidClipboardEntry> { it.isPinned }.thenByDescending { it.createdAtMs }).take(200)
        ClipboardStateHolder.setEntries(sorted)
        runCatching { historyFile.writeText(json.encodeToString(sorted)) }
    }

    private fun looksLikeUrl(text: String): Boolean {
        if (text.contains(' ')) return false
        return text.startsWith("https://", ignoreCase = true) || text.startsWith("http://", ignoreCase = true)
    }
}

/**
 * Brief transparent trampoline activity so Android 10+ grants window focus to read [ClipboardManager]
 * when triggered from the Quick Settings Tile or persistent notification action.
 */
class ClipboardTrampolineActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            ConduitLinkService.pushClipboardNow(applicationContext)
            finish()
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }
    }
}

/**
 * Quick Settings Tile for 1-tap Android -> Mac clipboard push.
 */
class ConduitClipboardTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        qsTile?.apply {
            state = Tile.STATE_INACTIVE
            label = "Send Clipboard"
            updateTile()
        }
    }

    override fun onClick() {
        super.onClick()
        val intent = android.content.Intent(this, ClipboardTrampolineActivity::class.java).apply {
            addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pi = android.app.PendingIntent.getActivity(this, 99, intent, android.app.PendingIntent.FLAG_IMMUTABLE)
            startActivityAndCollapse(pi)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }
}
