package com.conduit.app.clipboard

import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Base64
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
    private val json = Json { ignoreUnknownKeys = true }
    private val historyFile = File(context.filesDir, "clipboard_history.json")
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
                // Save image preview into history; Android clipboard image paste requires FileProvider URI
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
            val bytes = runCatching {
                context.contentResolver.openInputStream(imageUri)?.use { it.readBytes() }
            }.getOrNull() ?: return
            if (bytes.size > 2 * 1024 * 1024) {
                ConduitLinkService.sendFilesToMac(listOf(imageUri))
                return
            }
            val hash = bytes.sha256Hex()
            val entry = AndroidClipboardEntry(
                itemId = UUID.randomUUID().toString().lowercase(),
                contentHash = hash,
                kind = ClipboardContentKind.IMAGE,
                mimeType = context.contentResolver.getType(imageUri) ?: "image/png",
                imageBase64 = Base64.encodeToString(bytes, Base64.NO_WRAP),
                sourceDeviceName = deviceName,
                createdAtMs = System.currentTimeMillis()
            )
            insertOrPromote(entry)
            sendEntry(entry)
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
