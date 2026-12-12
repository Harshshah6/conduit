package com.conduit.app.files

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import com.conduit.core.protocol.ConduitCodec
import com.conduit.core.protocol.ConduitEnvelope
import com.conduit.core.protocol.ConduitFrame
import com.conduit.core.protocol.ConduitFrameType
import com.conduit.core.protocol.ConduitMessageType
import com.conduit.core.protocol.DuplicateFilePolicy
import com.conduit.core.protocol.FileChunkPayload
import com.conduit.core.protocol.FileTransferAcceptPayload
import com.conduit.core.protocol.FileTransferCompletePayload
import com.conduit.core.protocol.FileTransferControlPayload
import com.conduit.core.protocol.FileTransferOfferPayload
import com.conduit.core.protocol.FilesListRespPayload
import com.conduit.core.protocol.RemoteFileEntry
import com.conduit.core.protocol.TransferControlAction
import com.conduit.core.protocol.TransferDirection
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.security.MessageDigest
import java.util.UUID

@Serializable
enum class AndroidTransferStatus {
    QUEUED, TRANSFERRING, PAUSED, COMPLETED, SKIPPED, CANCELLED, FAILED
}

@Serializable
data class AndroidTransferRecord(
    val transferId: String,
    val fileName: String,
    val direction: TransferDirection,
    val totalBytes: Long,
    val bytesTransferred: Long = 0L,
    val status: AndroidTransferStatus = AndroidTransferStatus.QUEUED,
    val sha256: String? = null,
    val localUriOrPath: String? = null,
    val errorMessage: String? = null,
    val updatedAtMs: Long = System.currentTimeMillis()
)

object TransferStateHolder {
    private val _records = MutableStateFlow<List<AndroidTransferRecord>>(emptyList())
    val records: StateFlow<List<AndroidTransferRecord>> = _records.asStateFlow()

    private val _customDestinationTreeUri = MutableStateFlow<String?>(null)
    val customDestinationTreeUri: StateFlow<String?> = _customDestinationTreeUri.asStateFlow()

    internal fun setRecords(list: List<AndroidTransferRecord>) {
        _records.value = list
    }

    internal fun setCustomDestinationTreeUri(uri: String?) {
        _customDestinationTreeUri.value = uri
    }
}

class AndroidFileTransferManager(
    private val context: Context,
    private val scope: CoroutineScope,
    private val sendFrame: (ConduitFrame) -> Unit
) {
    private val json = Json { ignoreUnknownKeys = true }
    private val historyFile = File(context.filesDir, "transfer_history.json")
    private val prefs = context.getSharedPreferences("conduit_files", Context.MODE_PRIVATE)

    private data class InboundState(
        val transferId: String,
        val streamId: UInt,
        val fileName: String,
        val mimeType: String,
        val duplicatePolicy: DuplicateFilePolicy,
        val targetRemotePath: String,
        val tempFile: File,
        val outStream: FileOutputStream,
        val hasher: MessageDigest,
        var bytesReceived: Long = 0L
    )

    private data class OutboundState(
        val transferId: String,
        val streamId: UInt,
        val uri: Uri,
        val chunkSize: Int,
        var isPaused: Boolean = false,
        var job: Job? = null
    )

    private val inboundByStream = mutableMapOf<UInt, InboundState>()
    private val inboundStreamByTransfer = mutableMapOf<String, UInt>()
    private val outboundByTransfer = mutableMapOf<String, OutboundState>()
    private val recordsLock = Any()
    private var nextStreamId: UInt = 1000u
    private var seqCounter: UInt = 1u

    init {
        loadHistory()
        TransferStateHolder.setCustomDestinationTreeUri(prefs.getString("dest_tree_uri", null))
    }

    fun setDestinationTreeUri(uri: Uri?) {
        prefs.edit().putString("dest_tree_uri", uri?.toString()).apply()
        TransferStateHolder.setCustomDestinationTreeUri(uri?.toString())
    }

    fun clearHistory() {
        val active = TransferStateHolder.records.value.filter {
            it.status == AndroidTransferStatus.QUEUED ||
                it.status == AndroidTransferStatus.TRANSFERRING ||
                it.status == AndroidTransferStatus.PAUSED
        }
        saveHistory(active)
    }

    fun hasAllFilesAccess(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && Environment.isExternalStorageManager())

    fun defaultBrowsePath(): String {
        if (hasAllFilesAccess()) {
            @Suppress("DEPRECATION")
            val sdcard = Environment.getExternalStorageDirectory()
            if (sdcard.exists() && sdcard.canRead()) {
                return "file://${sdcard.absolutePath}"
            }
        }
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) "mediastore://tree/" else ""
    }

    fun listDirectory(path: String): FilesListRespPayload {
        if (path.isBlank()) {
            val roots = mutableListOf<RemoteFileEntry>()

            if (hasAllFilesAccess()) {
                @Suppress("DEPRECATION")
                val sdcard = Environment.getExternalStorageDirectory()
                if (sdcard.exists() && sdcard.canRead()) {
                    roots += RemoteFileEntry(
                        name = "Internal Storage",
                        path = "file://${sdcard.absolutePath}",
                        isDir = true,
                        sizeBytes = 0,
                        mimeType = "inode/directory",
                        modifiedMs = sdcard.lastModified(),
                        canWrite = sdcard.canWrite()
                    )
                }
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                roots += RemoteFileEntry(
                    name = "Internal Storage (MediaStore Folders)",
                    path = "mediastore://tree/",
                    isDir = true,
                    sizeBytes = 0,
                    mimeType = "inode/directory",
                    modifiedMs = System.currentTimeMillis(),
                    canWrite = false
                )
            }

            roots += RemoteFileEntry(
                name = "Downloads (MediaStore)",
                path = "mediastore://downloads",
                isDir = true,
                sizeBytes = 0,
                mimeType = "inode/directory",
                modifiedMs = System.currentTimeMillis(),
                canWrite = true
            )
            roots += RemoteFileEntry(
                name = "Pictures (MediaStore)",
                path = "mediastore://images",
                isDir = true,
                sizeBytes = 0,
                mimeType = "inode/directory",
                modifiedMs = System.currentTimeMillis(),
                canWrite = false
            )
            roots += RemoteFileEntry(
                name = "Videos (MediaStore)",
                path = "mediastore://videos",
                isDir = true,
                sizeBytes = 0,
                mimeType = "inode/directory",
                modifiedMs = System.currentTimeMillis(),
                canWrite = false
            )

            // Include user-granted SAF folders
            for (perm in context.contentResolver.persistedUriPermissions) {
                if (perm.isReadPermission) {
                    val treeDocId = DocumentsContract.getTreeDocumentId(perm.uri)
                    val label = treeDocId.substringAfterLast(':').ifBlank { "Granted Folder" }
                    roots += RemoteFileEntry(
                        name = "$label (Folder Grant)",
                        path = "saf://${Uri.encode(perm.uri.toString())}::${Uri.encode(treeDocId)}",
                        isDir = true,
                        sizeBytes = 0,
                        mimeType = "inode/directory",
                        modifiedMs = System.currentTimeMillis(),
                        canWrite = perm.isWritePermission
                    )
                }
            }

            val notice = when {
                hasAllFilesAccess() -> null
                context.contentResolver.persistedUriPermissions.isEmpty() ->
                    "Browse Internal Storage folders via MediaStore, grant a folder via SAF, or grant All Files Access in Direct APK for raw /sdcard access."
                else -> null
            }

            return FilesListRespPayload(path = "", entries = roots, notice = notice)
        }

        return when {
            path.startsWith("mediastore://tree/") -> listMediaStoreTree(path.removePrefix("mediastore://tree/"))
            path == "mediastore://downloads" -> queryMediaStoreDownloads()
            path == "mediastore://images" -> queryMediaStoreMedia(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, "image/*")
            path == "mediastore://videos" -> queryMediaStoreMedia(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, "video/*")
            path.startsWith("saf://") -> listSAFFolder(path)
            path.startsWith("file://") -> listLocalFileDir(path.removePrefix("file://"))
            else -> FilesListRespPayload(path = path, entries = emptyList(), notice = "Unknown storage path")
        }
    }

    fun sendUrisToMac(uris: List<Uri>) {
        for (uri in uris) {
            val meta = queryUriMetadata(uri)
            val transferId = UUID.randomUUID().toString().lowercase()
            val streamId = nextStreamId++

            upsertRecord(
                AndroidTransferRecord(
                    transferId = transferId,
                    fileName = meta.name,
                    direction = TransferDirection.UPLOAD,
                    totalBytes = meta.size,
                    status = AndroidTransferStatus.QUEUED,
                    localUriOrPath = uri.toString()
                )
            )

            outboundByTransfer[transferId] = OutboundState(
                transferId = transferId,
                streamId = streamId,
                uri = uri,
                chunkSize = 524_288
            )

            val offer = FileTransferOfferPayload(
                transferId = transferId,
                streamId = streamId,
                direction = TransferDirection.UPLOAD,
                fileName = meta.name,
                remotePath = "",
                totalBytes = meta.size,
                chunkSize = 524_288,
                mimeType = meta.mimeType,
                duplicatePolicy = DuplicateFilePolicy.KEEP_BOTH
            )
            sendEnvelope(ConduitMessageType.FILES_TRANSFER_OFFER, offer)
        }
    }

    fun handleTransferOffer(offer: FileTransferOfferPayload) {
        if (offer.direction == TransferDirection.DOWNLOAD) {
            val uri = resolveRemotePathToUri(offer.remotePath)
            if (uri == null) {
                sendEnvelope(
                    ConduitMessageType.FILES_TRANSFER_ACCEPT,
                    FileTransferAcceptPayload(
                        transferId = offer.transferId,
                        streamId = offer.streamId,
                        accepted = false,
                        reason = "Cannot read requested file on Android"
                    )
                )
                return
            }
            val meta = queryUriMetadata(uri)
            upsertRecord(
                AndroidTransferRecord(
                    transferId = offer.transferId,
                    fileName = offer.fileName,
                    direction = TransferDirection.UPLOAD,
                    totalBytes = meta.size,
                    status = AndroidTransferStatus.TRANSFERRING,
                    localUriOrPath = uri.toString()
                )
            )
            outboundByTransfer[offer.transferId] = OutboundState(
                transferId = offer.transferId,
                streamId = offer.streamId,
                uri = uri,
                chunkSize = offer.chunkSize.coerceIn(65_536, 1_048_576)
            )
            sendEnvelope(
                ConduitMessageType.FILES_TRANSFER_ACCEPT,
                FileTransferAcceptPayload(
                    transferId = offer.transferId,
                    streamId = offer.streamId,
                    accepted = true,
                    resumeFromOffset = 0L,
                    totalBytes = meta.size
                )
            )
            startSendingChunks(offer.transferId, 0L)
            return
        }

        // Mac is uploading a file to Android
        val tempFile = File(context.cacheDir, "conduit_${offer.transferId}.part")
        val out = runCatching { FileOutputStream(tempFile) }.getOrNull()
        if (out == null) {
            sendEnvelope(
                ConduitMessageType.FILES_TRANSFER_ACCEPT,
                FileTransferAcceptPayload(
                    transferId = offer.transferId,
                    streamId = offer.streamId,
                    accepted = false,
                    reason = "Unable to allocate cache file on Android"
                )
            )
            return
        }

        inboundByStream[offer.streamId] = InboundState(
            transferId = offer.transferId,
            streamId = offer.streamId,
            fileName = offer.fileName,
            mimeType = offer.mimeType,
            duplicatePolicy = offer.duplicatePolicy,
            targetRemotePath = offer.remotePath,
            tempFile = tempFile,
            outStream = out,
            hasher = MessageDigest.getInstance("SHA-256")
        )
        inboundStreamByTransfer[offer.transferId] = offer.streamId

        upsertRecord(
            AndroidTransferRecord(
                transferId = offer.transferId,
                fileName = offer.fileName,
                direction = TransferDirection.DOWNLOAD,
                totalBytes = offer.totalBytes,
                status = AndroidTransferStatus.TRANSFERRING
            )
        )

        sendEnvelope(
            ConduitMessageType.FILES_TRANSFER_ACCEPT,
            FileTransferAcceptPayload(
                transferId = offer.transferId,
                streamId = offer.streamId,
                accepted = true,
                resumeFromOffset = 0L,
                totalBytes = offer.totalBytes,
                resolvedFileName = offer.fileName
            )
        )
    }

    fun handleTransferAccept(accept: FileTransferAcceptPayload) {
        if (!accept.accepted) {
            outboundByTransfer.remove(accept.transferId)
            updateStatus(accept.transferId, AndroidTransferStatus.FAILED, error = accept.reason ?: "Rejected")
            return
        }
        if (outboundByTransfer.containsKey(accept.transferId)) {
            updateStatus(accept.transferId, AndroidTransferStatus.TRANSFERRING)
            startSendingChunks(accept.transferId, accept.resumeFromOffset)
        }
    }

    fun handleIncomingChunk(frame: ConduitFrame) {
        val chunk = FileChunkPayload.decode(frame.payload) ?: return
        val state = inboundByStream[frame.streamId] ?: return

        if (!chunk.verifyDigest()) {
            runCatching { state.outStream.close() }
            state.tempFile.delete()
            inboundByStream.remove(frame.streamId)
            inboundStreamByTransfer.remove(state.transferId)
            updateStatus(state.transferId, AndroidTransferStatus.FAILED, error = "Chunk SHA-256 mismatch")
            sendEnvelope(
                ConduitMessageType.FILES_TRANSFER_COMPLETE,
                FileTransferCompletePayload(
                    transferId = state.transferId,
                    fileSha256 = "",
                    verified = false,
                    bytesTransferred = state.bytesReceived,
                    errorMessage = "Chunk SHA-256 mismatch"
                )
            )
            return
        }

        runCatching {
            state.outStream.write(chunk.data)
            state.hasher.update(chunk.data)
            state.bytesReceived += chunk.data.size
            updateProgress(state.transferId, state.bytesReceived)
        }.onFailure { err ->
            updateStatus(state.transferId, AndroidTransferStatus.FAILED, error = err.message)
        }
    }

    fun handleTransferComplete(complete: FileTransferCompletePayload) {
        val streamId = inboundStreamByTransfer.remove(complete.transferId)
        if (streamId != null) {
            val state = inboundByStream.remove(streamId) ?: return
            runCatching { state.outStream.close() }
            val actualHex = state.hasher.digest().joinToString("") { "%02x".format(it) }

            if (!complete.verified || (complete.fileSha256.isNotEmpty() && complete.fileSha256 != actualHex)) {
                state.tempFile.delete()
                updateStatus(state.transferId, AndroidTransferStatus.FAILED, error = "Whole-file SHA-256 mismatch")
                sendEnvelope(
                    ConduitMessageType.FILES_TRANSFER_COMPLETE,
                    FileTransferCompletePayload(
                        transferId = state.transferId,
                        fileSha256 = actualHex,
                        verified = false,
                        bytesTransferred = state.bytesReceived,
                        errorMessage = "Whole-file SHA-256 mismatch"
                    )
                )
                return
            }

            val savedUri = commitReceivedFileToStorage(state.tempFile, state.fileName, state.mimeType, state.targetRemotePath)
            state.tempFile.delete()

            if (savedUri != null) {
                updateCompleted(state.transferId, state.bytesReceived, actualHex, savedUri.toString())
                sendEnvelope(
                    ConduitMessageType.FILES_TRANSFER_COMPLETE,
                    FileTransferCompletePayload(
                        transferId = state.transferId,
                        fileSha256 = actualHex,
                        verified = true,
                        bytesTransferred = state.bytesReceived
                    )
                )
            } else {
                updateStatus(state.transferId, AndroidTransferStatus.FAILED, error = "Failed to save file to Downloads")
                sendEnvelope(
                    ConduitMessageType.FILES_TRANSFER_COMPLETE,
                    FileTransferCompletePayload(
                        transferId = state.transferId,
                        fileSha256 = actualHex,
                        verified = false,
                        bytesTransferred = state.bytesReceived,
                        errorMessage = "Failed to save file to Android Downloads"
                    )
                )
            }
            return
        }

        // Ack for outbound upload
        outboundByTransfer.remove(complete.transferId)
        if (complete.verified) {
            updateCompleted(complete.transferId, complete.bytesTransferred, complete.fileSha256, null)
        } else {
            updateStatus(complete.transferId, AndroidTransferStatus.FAILED, error = complete.errorMessage)
        }
    }

    fun handleTransferControl(control: FileTransferControlPayload) {
        when (control.action) {
            TransferControlAction.PAUSE -> {
                outboundByTransfer[control.transferId]?.let {
                    it.isPaused = true
                    it.job?.cancel()
                }
                updateStatus(control.transferId, AndroidTransferStatus.PAUSED)
            }
            TransferControlAction.RESUME -> {
                val rec = TransferStateHolder.records.value.firstOrNull { it.transferId == control.transferId }
                outboundByTransfer[control.transferId]?.let {
                    it.isPaused = false
                    updateStatus(control.transferId, AndroidTransferStatus.TRANSFERRING)
                    startSendingChunks(control.transferId, rec?.bytesTransferred ?: 0L)
                }
            }
            TransferControlAction.CANCEL -> {
                outboundByTransfer.remove(control.transferId)?.job?.cancel()
                inboundStreamByTransfer.remove(control.transferId)?.let { sid ->
                    inboundByStream.remove(sid)?.let { st ->
                        runCatching { st.outStream.close() }
                        st.tempFile.delete()
                    }
                }
                updateStatus(control.transferId, AndroidTransferStatus.CANCELLED)
            }
        }
    }

    private fun startSendingChunks(transferId: String, fromOffset: Long) {
        val state = outboundByTransfer[transferId] ?: return
        state.job?.cancel()
        state.job = scope.launch(Dispatchers.IO) {
            val input: InputStream? = runCatching { context.contentResolver.openInputStream(state.uri) }.getOrNull()
            if (input == null) {
                updateStatus(transferId, AndroidTransferStatus.FAILED, error = "Cannot open file stream")
                return@launch
            }
            input.use { stream ->
                val hasher = MessageDigest.getInstance("SHA-256")
                val buf = ByteArray(state.chunkSize)
                var offset = 0L

                while (offset < fromOffset) {
                    val toRead = minOf(buf.size.toLong(), fromOffset - offset).toInt()
                    val r = stream.read(buf, 0, toRead)
                    if (r <= 0) break
                    hasher.update(buf, 0, r)
                    offset += r
                }

                var seq = 0u
                while (isActive) {
                    val read = stream.read(buf)
                    if (read <= 0) break
                    val slice = if (read == buf.size) buf.copyOf() else buf.copyOf(read)
                    hasher.update(slice)
                    val chunk = FileChunkPayload.create(offset, slice)
                    sendFrame(
                        ConduitFrame(
                            frameType = ConduitFrameType.FILE_CHUNK,
                            streamId = state.streamId,
                            sequenceNo = seq++,
                            payload = chunk.encode()
                        )
                    )
                    offset += read
                    updateProgress(transferId, offset)
                    delay(2)
                }

                if (!isActive) return@launch
                val digestHex = hasher.digest().joinToString("") { "%02x".format(it) }
                sendEnvelope(
                    ConduitMessageType.FILES_TRANSFER_COMPLETE,
                    FileTransferCompletePayload(
                        transferId = transferId,
                        fileSha256 = digestHex,
                        verified = true,
                        bytesTransferred = offset
                    )
                )
            }
        }
    }

    private fun commitReceivedFileToStorage(
        tempFile: File,
        fileName: String,
        mimeType: String,
        targetRemotePath: String = ""
    ): Uri? {
        // 0. If Mac uploaded into a specific writable folder in the remote browser, save right there
        if (targetRemotePath.startsWith("file://")) {
            val targetDir = File(targetRemotePath.removePrefix("file://"))
            if (targetDir.isDirectory && targetDir.canWrite()) {
                val savedDirect = runCatching {
                    val dest = resolveUniqueLocalFile(targetDir, fileName)
                    tempFile.inputStream().use { input ->
                        FileOutputStream(dest).use { output -> input.copyTo(output) }
                    }
                    Uri.fromFile(dest)
                }.getOrNull()
                if (savedDirect != null) return savedDirect
            }
        } else if (targetRemotePath.startsWith("saf://")) {
            val raw = targetRemotePath.removePrefix("saf://")
            val parts = raw.split("::", limit = 2)
            if (parts.size == 2) {
                val treeUri = Uri.parse(Uri.decode(parts[0]))
                val docId = Uri.decode(parts[1])
                val savedInFolder = runCatching {
                    val parentDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                    val destUri = DocumentsContract.createDocument(context.contentResolver, parentDocUri, mimeType, fileName)
                    if (destUri != null) {
                        context.contentResolver.openOutputStream(destUri)?.use { out ->
                            tempFile.inputStream().use { it.copyTo(out) }
                        }
                    }
                    destUri
                }.getOrNull()
                if (savedInFolder != null) return savedInFolder
            }
        }

        // 1. Prefer user-chosen SAF destination folder if set
        val treeStr = TransferStateHolder.customDestinationTreeUri.value
        if (!treeStr.isNullOrBlank()) {
            val savedSaf = runCatching {
                val treeUri = Uri.parse(treeStr)
                val parentDocUri = DocumentsContract.buildDocumentUriUsingTree(
                    treeUri,
                    DocumentsContract.getTreeDocumentId(treeUri)
                )
                val destUri = DocumentsContract.createDocument(context.contentResolver, parentDocUri, mimeType, fileName)
                if (destUri != null) {
                    context.contentResolver.openOutputStream(destUri)?.use { out ->
                        tempFile.inputStream().use { it.copyTo(out) }
                    }
                }
                destUri
            }.getOrNull()
            if (savedSaf != null) return savedSaf
        }

        // 2. Standard MediaStore Downloads/Conduit on Android 10+ (API 29+)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                put(MediaStore.Downloads.MIME_TYPE, mimeType)
                put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/Conduit")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val resolver = context.contentResolver
            val itemUri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: return null
            return runCatching {
                resolver.openOutputStream(itemUri)?.use { out ->
                    tempFile.inputStream().use { it.copyTo(out) }
                }
                values.clear()
                values.put(MediaStore.Downloads.IS_PENDING, 0)
                resolver.update(itemUri, values, null, null)
                itemUri
            }.getOrElse {
                runCatching { resolver.delete(itemUri, null, null) }
                null
            }
        }

        // 3. Legacy API 26–28 Downloads/Conduit
        @Suppress("DEPRECATION")
        val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "Conduit")
        dir.mkdirs()
        val dest = File(dir, fileName)
        tempFile.copyTo(dest, overwrite = true)
        return Uri.fromFile(dest)
    }

    private fun resolveUniqueLocalFile(dir: File, name: String): File {
        var candidate = File(dir, name)
        if (!candidate.exists()) return candidate
        val dot = name.lastIndexOf('.')
        val base = if (dot > 0) name.substring(0, dot) else name
        val ext = if (dot > 0) name.substring(dot) else ""
        var index = 2
        while (candidate.exists()) {
            candidate = File(dir, "$base ($index)$ext")
            index++
        }
        return candidate
    }

    private fun listMediaStoreTree(relDirRaw: String): FilesListRespPayload {
        val cleanRel = relDirRaw.trim('/').let { if (it.isEmpty()) "" else "$it/" }
        val folders = LinkedHashMap<String, Long>()
        val files = mutableListOf<RemoteFileEntry>()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val collection = MediaStore.Files.getContentUri("external")
            val projection = arrayOf(
                MediaStore.Files.FileColumns._ID,
                MediaStore.Files.FileColumns.DISPLAY_NAME,
                MediaStore.Files.FileColumns.MIME_TYPE,
                MediaStore.Files.FileColumns.SIZE,
                MediaStore.Files.FileColumns.DATE_MODIFIED,
                MediaStore.MediaColumns.RELATIVE_PATH
            )
            val selection = if (cleanRel.isEmpty()) null else "${MediaStore.MediaColumns.RELATIVE_PATH} LIKE ?"
            val args = if (cleanRel.isEmpty()) null else arrayOf("$cleanRel%")

            runCatching {
                context.contentResolver.query(
                    collection,
                    projection,
                    selection,
                    args,
                    "${MediaStore.Files.FileColumns.DATE_MODIFIED} DESC"
                )?.use { cursor ->
                    val idIdx = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns._ID)
                    val nameIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns.DISPLAY_NAME)
                    val mimeIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns.MIME_TYPE)
                    val sizeIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns.SIZE)
                    val dateIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns.DATE_MODIFIED)
                    val relIdx = cursor.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)

                    while (cursor.moveToNext()) {
                        val rel = if (relIdx >= 0) cursor.getString(relIdx).orEmpty() else ""
                        if (!rel.startsWith(cleanRel)) continue
                        val remainder = rel.removePrefix(cleanRel).trim('/')
                        val modMs = if (dateIdx >= 0) cursor.getLong(dateIdx) * 1000L else 0L

                        if (remainder.isNotEmpty()) {
                            val topFolder = remainder.substringBefore('/')
                            val prev = folders[topFolder] ?: 0L
                            if (modMs > prev) folders[topFolder] = modMs
                        } else if (files.size < 300) {
                            val id = cursor.getLong(idIdx)
                            val name = if (nameIdx >= 0) cursor.getString(nameIdx) ?: "file_$id" else "file_$id"
                            val mime = if (mimeIdx >= 0) cursor.getString(mimeIdx) ?: "application/octet-stream" else "application/octet-stream"
                            val size = if (sizeIdx >= 0) cursor.getLong(sizeIdx) else 0L
                            val itemUri = Uri.withAppendedPath(collection, id.toString())
                            files += RemoteFileEntry(
                                name = name,
                                path = itemUri.toString(),
                                isDir = false,
                                sizeBytes = size,
                                mimeType = mime,
                                modifiedMs = modMs,
                                canWrite = false
                            )
                        }
                    }
                }
            }
        }

        val dirEntries = folders.entries
            .sortedBy { it.key.lowercase() }
            .map { (folderName, modMs) ->
                RemoteFileEntry(
                    name = folderName,
                    path = "mediastore://tree/${cleanRel}$folderName",
                    isDir = true,
                    sizeBytes = 0L,
                    mimeType = "inode/directory",
                    modifiedMs = modMs,
                    canWrite = false
                )
            }
        val sortedFiles = files.sortedBy { it.name.lowercase() }
        return FilesListRespPayload(
            path = "mediastore://tree/${cleanRel.trimEnd('/')}",
            entries = dirEntries + sortedFiles
        )
    }

    private fun queryMediaStoreDownloads(): FilesListRespPayload {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            @Suppress("DEPRECATION")
            val dl = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            return listLocalFileDir(dl.absolutePath, displayPath = "mediastore://downloads")
        }
        return queryMediaStoreMedia(MediaStore.Downloads.EXTERNAL_CONTENT_URI, "application/octet-stream", "mediastore://downloads")
    }

    private fun queryMediaStoreMedia(
        collection: Uri,
        defaultMime: String,
        pathLabel: String = if (defaultMime.startsWith("image")) "mediastore://images" else "mediastore://videos"
    ): FilesListRespPayload {
        val entries = mutableListOf<RemoteFileEntry>()
        val projection = arrayOf(
            MediaStore.MediaColumns._ID,
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.MIME_TYPE,
            MediaStore.MediaColumns.DATE_MODIFIED
        )
        runCatching {
            context.contentResolver.query(
                collection,
                projection,
                null,
                null,
                "${MediaStore.MediaColumns.DATE_MODIFIED} DESC"
            )?.use { cursor ->
                val idCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
                val nameCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME)
                val sizeCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.SIZE)
                val mimeCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.MIME_TYPE)
                val dateCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_MODIFIED)

                while (cursor.moveToNext() && entries.size < 250) {
                    val id = cursor.getLong(idCol)
                    val itemUri = Uri.withAppendedPath(collection, id.toString())
                    entries += RemoteFileEntry(
                        name = cursor.getString(nameCol) ?: "item_$id",
                        path = itemUri.toString(),
                        isDir = false,
                        sizeBytes = cursor.getLong(sizeCol),
                        mimeType = cursor.getString(mimeCol) ?: defaultMime,
                        modifiedMs = cursor.getLong(dateCol) * 1000L,
                        canWrite = false
                    )
                }
            }
        }
        val notice = if (entries.isEmpty()) "No items visible in this collection (check Storage/Photos permissions or use Send to Mac from Android)." else null
        return FilesListRespPayload(path = pathLabel, entries = entries, notice = notice)
    }

    private fun listSAFFolder(path: String): FilesListRespPayload {
        val raw = path.removePrefix("saf://")
        val parts = raw.split("::", limit = 2)
        if (parts.size != 2) return FilesListRespPayload(path, emptyList(), "Invalid SAF path")
        val treeUri = Uri.parse(Uri.decode(parts[0]))
        val docId = Uri.decode(parts[1])
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
        val entries = mutableListOf<RemoteFileEntry>()
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED
        )
        runCatching {
            context.contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                while (cursor.moveToNext()) {
                    val childId = cursor.getString(0)
                    val name = cursor.getString(1) ?: childId
                    val size = if (cursor.isNull(2)) 0L else cursor.getLong(2)
                    val mime = cursor.getString(3) ?: "application/octet-stream"
                    val mod = if (cursor.isNull(4)) 0L else cursor.getLong(4)
                    val isDir = mime == DocumentsContract.Document.MIME_TYPE_DIR
                    val childPath = if (isDir) {
                        "saf://${Uri.encode(treeUri.toString())}::${Uri.encode(childId)}"
                    } else {
                        DocumentsContract.buildDocumentUriUsingTree(treeUri, childId).toString()
                    }
                    entries += RemoteFileEntry(name, childPath, isDir, size, mime, mod, true)
                }
            }
        }
        return FilesListRespPayload(path = path, entries = entries.sortedWith(compareBy({ !it.isDir }, { it.name.lowercase() })))
    }

    private fun listLocalFileDir(absPath: String, displayPath: String = "file://$absPath"): FilesListRespPayload {
        val dir = File(absPath)
        val rawChildren = dir.listFiles()
        if (rawChildren == null) {
            return FilesListRespPayload(
                path = displayPath,
                entries = emptyList(),
                notice = "Android scoped storage blocked direct reading of $absPath. Grant All Files Access (Direct APK) or browse via MediaStore / SAF."
            )
        }
        val children = rawChildren.sortedWith(compareBy({ !it.isDirectory }, { it.name.lowercase() }))
        val entries = children.map { f ->
            RemoteFileEntry(
                name = f.name,
                path = "file://${f.absolutePath}",
                isDir = f.isDirectory,
                sizeBytes = if (f.isFile) f.length() else 0L,
                mimeType = if (f.isDirectory) "inode/directory" else "application/octet-stream",
                modifiedMs = f.lastModified(),
                canWrite = f.canWrite()
            )
        }
        return FilesListRespPayload(path = displayPath, entries = entries)
    }

    private fun resolveRemotePathToUri(remotePath: String): Uri? = when {
        remotePath.startsWith("content://") -> Uri.parse(remotePath)
        remotePath.startsWith("file://") -> Uri.fromFile(File(remotePath.removePrefix("file://")))
        else -> null
    }

    private data class UriMeta(val name: String, val size: Long, val mimeType: String)

    private fun queryUriMetadata(uri: Uri): UriMeta {
        if (uri.scheme == "file") {
            val f = File(uri.path.orEmpty())
            return UriMeta(f.name, f.length(), "application/octet-stream")
        }
        var name = "file_${System.currentTimeMillis()}"
        var size = 0L
        runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val nIdx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val sIdx = c.getColumnIndex(OpenableColumns.SIZE)
                    if (nIdx >= 0) name = c.getString(nIdx) ?: name
                    if (sIdx >= 0 && !c.isNull(sIdx)) size = c.getLong(sIdx)
                }
            }
        }
        val mime = context.contentResolver.getType(uri) ?: "application/octet-stream"
        return UriMeta(name, size, mime)
    }

    private inline fun <reified T> sendEnvelope(type: String, payload: T) {
        val frame = ConduitCodec.encodeFrame(ConduitEnvelope(type = type, payload = payload), streamId = 0u, sequenceNo = seqCounter++)
        sendFrame(frame)
    }

    private fun upsertRecord(record: AndroidTransferRecord) {
        synchronized(recordsLock) {
            val current = TransferStateHolder.records.value.filterNot { it.transferId == record.transferId }
            saveHistory(listOf(record) + current)
        }
    }

    private fun updateProgress(transferId: String, bytes: Long) {
        synchronized(recordsLock) {
            val list = TransferStateHolder.records.value.map {
                if (it.transferId == transferId && it.status != AndroidTransferStatus.COMPLETED && it.status != AndroidTransferStatus.FAILED) {
                    it.copy(bytesTransferred = bytes, status = AndroidTransferStatus.TRANSFERRING, updatedAtMs = System.currentTimeMillis())
                } else it
            }
            TransferStateHolder.setRecords(list)
        }
    }

    private fun updateStatus(transferId: String, status: AndroidTransferStatus, error: String? = null) {
        synchronized(recordsLock) {
            val list = TransferStateHolder.records.value.map {
                if (it.transferId == transferId) it.copy(status = status, errorMessage = error ?: it.errorMessage, updatedAtMs = System.currentTimeMillis())
                else it
            }
            saveHistory(list)
        }
    }

    private fun updateCompleted(transferId: String, bytes: Long, sha256: String, uri: String?) {
        synchronized(recordsLock) {
            val list = TransferStateHolder.records.value.map {
                if (it.transferId == transferId) {
                    it.copy(
                        bytesTransferred = maxOf(it.bytesTransferred, bytes),
                        status = AndroidTransferStatus.COMPLETED,
                        sha256 = sha256,
                        localUriOrPath = uri ?: it.localUriOrPath,
                        updatedAtMs = System.currentTimeMillis()
                    )
                } else it
            }
            saveHistory(list)
        }
    }

    private fun loadHistory() {
        if (!historyFile.exists()) return
        runCatching {
            val loaded = json.decodeFromString<List<AndroidTransferRecord>>(historyFile.readText())
            TransferStateHolder.setRecords(loaded)
        }
    }

    private fun saveHistory(list: List<AndroidTransferRecord>) {
        val capped = list.take(200)
        TransferStateHolder.setRecords(capped)
        runCatching { historyFile.writeText(json.encodeToString(capped)) }
    }
}
