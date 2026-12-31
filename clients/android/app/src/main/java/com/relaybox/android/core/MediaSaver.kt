package com.relaybox.android.core

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

object MediaSaver {
    suspend fun saveToGalleryOrDownloads(
        context: Context,
        api: RelayBoxApi,
        server: ServerProfile,
        msg: RelayMessage
    ): String = withContext(Dispatchers.IO) {
        val fileName = msg.fileName.ifBlank { "relaybox-${msg.id}" }
        val tmpFile = File(context.cacheDir, "dl-${msg.id}-$fileName")
        try {
            api.downloadToFile(server, msg.id, tmpFile)
            val resolver = context.contentResolver
            val (collection, relativePath, fallbackMime) = when {
                msg.isImage -> Triple(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    Environment.DIRECTORY_PICTURES + "/RelayBox",
                    "image/png"
                )
                msg.isVideo -> Triple(
                    MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                    Environment.DIRECTORY_MOVIES + "/RelayBox",
                    "video/mp4"
                )
                else -> Triple(
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        MediaStore.Downloads.EXTERNAL_CONTENT_URI
                    } else {
                        MediaStore.Files.getContentUri("external")
                    },
                    Environment.DIRECTORY_DOWNLOADS + "/RelayBox",
                    "application/octet-stream"
                )
            }

            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                put(MediaStore.MediaColumns.MIME_TYPE, msg.mimeType.ifBlank { fallbackMime })
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
            }

            val destUri = resolver.insert(collection, values)
                ?: throw IllegalStateException("无法写入系统媒体库")

            resolver.openOutputStream(destUri)?.use { out ->
                tmpFile.inputStream().use { it.copyTo(out) }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                resolver.update(destUri, values, null, null)
            }
            if (msg.isImage || msg.isVideo) "已保存到相册 (RelayBox)" else "已下载到 Downloads/RelayBox"
        } finally {
            tmpFile.delete()
        }
    }

    fun shareLocalFile(context: Context, file: File, mimeType: String) {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = mimeType.ifBlank { "*/*" }
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(Intent.createChooser(intent, "分享 ${file.name}"))
    }

    suspend fun shareMessageFile(
        context: Context,
        api: RelayBoxApi,
        server: ServerProfile,
        msg: RelayMessage
    ) {
        val fileName = msg.fileName.ifBlank { "relaybox-${msg.id}" }
        val cacheFile = File(context.cacheDir, "share-${msg.id}-$fileName")
        api.downloadToFile(server, msg.id, cacheFile)
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", cacheFile)
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = msg.mimeType.ifBlank { "*/*" }
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        withContext(Dispatchers.Main) {
            context.startActivity(Intent.createChooser(intent, "分享 $fileName"))
        }
    }
}
