package com.conduit.app.photos

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.util.Base64
import android.util.Size
import androidx.core.content.ContextCompat
import com.conduit.core.protocol.PhotoMediaFilter
import com.conduit.core.protocol.PhotosQueryReqPayload
import com.conduit.core.protocol.PhotosQueryRespPayload
import com.conduit.core.protocol.PhotosThumbReqPayload
import com.conduit.core.protocol.PhotosThumbRespPayload
import com.conduit.core.protocol.RemotePhotoItem
import com.conduit.core.protocol.RemotePhotoThumbnail
import java.io.ByteArrayOutputStream

class AndroidPhotoLibraryManager(private val context: Context) {

    fun hasMediaPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            hasPerm(Manifest.permission.READ_MEDIA_IMAGES) ||
                hasPerm(Manifest.permission.READ_MEDIA_VIDEO) ||
                hasPerm(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            hasPerm(Manifest.permission.READ_MEDIA_IMAGES) ||
                hasPerm(Manifest.permission.READ_MEDIA_VIDEO)
        } else {
            hasPerm(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }

    private fun hasPerm(permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    fun queryMedia(req: PhotosQueryReqPayload): PhotosQueryRespPayload {
        if (!hasMediaPermission()) {
            return PhotosQueryRespPayload(
                offset = req.offset,
                totalCount = 0,
                hasMore = false,
                permissionGranted = false,
                items = emptyList(),
                notice = "Grant Photos & Videos permission in the Conduit Android app to browse your gallery."
            )
        }

        val limit = req.limit.coerceIn(1, 100)
        val offset = req.offset.coerceAtLeast(0)
        val sortDirection = if (req.sortDescending) "DESC" else "ASC"

        val canImages = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            hasPerm(Manifest.permission.READ_MEDIA_IMAGES) ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && hasPerm(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED))
        val canVideos = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            hasPerm(Manifest.permission.READ_MEDIA_VIDEO) ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && hasPerm(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED))

        val wantedTypes = mutableListOf<Int>()
        when (req.mediaType) {
            PhotoMediaFilter.ALL -> {
                if (canImages) wantedTypes += MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE
                if (canVideos) wantedTypes += MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO
            }
            PhotoMediaFilter.IMAGE -> {
                if (canImages) wantedTypes += MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE
            }
            PhotoMediaFilter.VIDEO -> {
                if (canVideos) wantedTypes += MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO
            }
        }

        if (wantedTypes.isEmpty()) {
            return PhotosQueryRespPayload(
                offset = offset,
                totalCount = 0,
                hasMore = false,
                permissionGranted = false,
                items = emptyList(),
                notice = "Requested media category permission has not been granted on Android."
            )
        }

        val uri = MediaStore.Files.getContentUri("external")
        val projection = arrayOf(
            MediaStore.Files.FileColumns._ID,
            MediaStore.Files.FileColumns.DISPLAY_NAME,
            MediaStore.Files.FileColumns.MIME_TYPE,
            MediaStore.Files.FileColumns.MEDIA_TYPE,
            MediaStore.MediaColumns.WIDTH,
            MediaStore.MediaColumns.HEIGHT,
            MediaStore.Video.Media.DURATION,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.DATE_TAKEN,
            MediaStore.MediaColumns.DATE_ADDED,
            MediaStore.MediaColumns.BUCKET_DISPLAY_NAME
        )

        val placeholders = wantedTypes.joinToString(",") { "?" }
        val selection = "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN ($placeholders)"
        val selectionArgs = wantedTypes.map { it.toString() }.toTypedArray()
        val sortOrder = "${MediaStore.MediaColumns.DATE_ADDED} $sortDirection, ${MediaStore.Files.FileColumns._ID} $sortDirection"

        val items = mutableListOf<RemotePhotoItem>()
        var totalCount = 0

        runCatching {
            context.contentResolver.query(uri, projection, selection, selectionArgs, sortOrder)?.use { cursor ->
                totalCount = cursor.count
                if (offset < totalCount && cursor.moveToPosition(offset)) {
                    val idIdx = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns._ID)
                    val nameIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns.DISPLAY_NAME)
                    val mimeIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns.MIME_TYPE)
                    val typeIdx = cursor.getColumnIndex(MediaStore.Files.FileColumns.MEDIA_TYPE)
                    val widthIdx = cursor.getColumnIndex(MediaStore.MediaColumns.WIDTH)
                    val heightIdx = cursor.getColumnIndex(MediaStore.MediaColumns.HEIGHT)
                    val durIdx = cursor.getColumnIndex(MediaStore.Video.Media.DURATION)
                    val sizeIdx = cursor.getColumnIndex(MediaStore.MediaColumns.SIZE)
                    val takenIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_TAKEN)
                    val addedIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_ADDED)
                    val bucketIdx = cursor.getColumnIndex(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)

                    var readCount = 0
                    do {
                        val id = cursor.getLong(idIdx)
                        val mediaType = if (typeIdx >= 0) cursor.getInt(typeIdx) else MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE
                        val isVideo = mediaType == MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO
                        val baseContentUri = if (isVideo) {
                            MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                        } else {
                            MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                        }
                        val itemUri = ContentUris.withAppendedId(baseContentUri, id)
                        val fileName = if (nameIdx >= 0) cursor.getString(nameIdx) ?: "media_$id" else "media_$id"
                        val mimeType = if (mimeIdx >= 0) cursor.getString(mimeIdx) ?: if (isVideo) "video/mp4" else "image/jpeg" else if (isVideo) "video/mp4" else "image/jpeg"
                        val width = if (widthIdx >= 0 && !cursor.isNull(widthIdx)) cursor.getInt(widthIdx) else 0
                        val height = if (heightIdx >= 0 && !cursor.isNull(heightIdx)) cursor.getInt(heightIdx) else 0
                        val durationMs = if (isVideo && durIdx >= 0 && !cursor.isNull(durIdx)) cursor.getLong(durIdx) else null
                        val sizeBytes = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) cursor.getLong(sizeIdx) else 0L
                        val takenMs = if (takenIdx >= 0 && !cursor.isNull(takenIdx) && cursor.getLong(takenIdx) > 0L) {
                            cursor.getLong(takenIdx)
                        } else if (addedIdx >= 0 && !cursor.isNull(addedIdx)) {
                            cursor.getLong(addedIdx) * 1000L
                        } else {
                            0L
                        }
                        val bucket = if (bucketIdx >= 0) cursor.getString(bucketIdx) else null

                        items += RemotePhotoItem(
                            mediaId = id,
                            fileName = fileName,
                            remotePath = itemUri.toString(),
                            mimeType = mimeType,
                            isVideo = isVideo,
                            width = width,
                            height = height,
                            durationMs = durationMs,
                            sizeBytes = sizeBytes,
                            dateTakenMs = takenMs,
                            bucketName = bucket
                        )
                        readCount++
                    } while (readCount < limit && cursor.moveToNext())
                }
            }
        }

        return PhotosQueryRespPayload(
            offset = offset,
            totalCount = totalCount,
            hasMore = offset + items.size < totalCount,
            permissionGranted = true,
            items = items
        )
    }

    fun generateThumbnails(req: PhotosThumbReqPayload): PhotosThumbRespPayload {
        if (!hasMediaPermission()) return PhotosThumbRespPayload(emptyList())
        val sizePx = req.sizePx.coerceIn(96, 384)
        val ids = req.mediaIds.distinct().take(24)
        val results = mutableListOf<RemotePhotoThumbnail>()

        for (mediaId in ids) {
            val bmp = loadThumbnailForId(mediaId, sizePx) ?: continue
            val bytes = ByteArrayOutputStream().use { out ->
                bmp.compress(Bitmap.CompressFormat.JPEG, 80, out)
                out.toByteArray()
            }
            bmp.recycle()
            if (bytes.isNotEmpty()) {
                results += RemotePhotoThumbnail(
                    mediaId = mediaId,
                    mimeType = "image/jpeg",
                    dataBase64 = Base64.encodeToString(bytes, Base64.NO_WRAP)
                )
            }
        }
        return PhotosThumbRespPayload(results)
    }

    private fun loadThumbnailForId(mediaId: Long, sizePx: Int): Bitmap? {
        val imageUri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, mediaId)
        val videoUri = ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, mediaId)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            runCatching {
                return context.contentResolver.loadThumbnail(imageUri, Size(sizePx, sizePx), null)
            }
            runCatching {
                return context.contentResolver.loadThumbnail(videoUri, Size(sizePx, sizePx), null)
            }
        }

        @Suppress("DEPRECATION")
        runCatching {
            val kind = MediaStore.Images.Thumbnails.MINI_KIND
            val imgThumb = MediaStore.Images.Thumbnails.getThumbnail(context.contentResolver, mediaId, kind, null)
            if (imgThumb != null) return imgThumb
        }
        @Suppress("DEPRECATION")
        runCatching {
            val kind = MediaStore.Video.Thumbnails.MINI_KIND
            val vidThumb = MediaStore.Video.Thumbnails.getThumbnail(context.contentResolver, mediaId, kind, null)
            if (vidThumb != null) return vidThumb
        }
        return null
    }
}
