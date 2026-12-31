package com.relaybox.android.core

import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

enum class DownloadState { DOWNLOADING, COMPLETED, FAILED, CANCELLED }

data class DownloadRecord(
    val id: String,
    val messageId: Long,
    val serverId: String,
    val fileName: String,
    val mimeType: String,
    val isImage: Boolean,
    val isVideo: Boolean,
    val state: DownloadState,
    val receivedBytes: Long,
    val totalBytes: Long,
    val localPath: String? = null,
    val savedHint: String? = null,
    val errorMessage: String? = null,
    val updatedAt: Long = System.currentTimeMillis()
) {
    val progress: Float
        get() = if (totalBytes > 0L) (receivedBytes.toFloat() / totalBytes.toFloat()).coerceIn(0f, 1f)
        else if (state == DownloadState.COMPLETED) 1f else 0f

    val formattedProgress: String
        get() {
            val got = formatBytes(receivedBytes)
            return if (totalBytes > 0L) "$got / ${formatBytes(totalBytes)} · ${(progress * 100).toInt()}%" else got
        }

    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("message_id", messageId)
        put("server_id", serverId)
        put("file_name", fileName)
        put("mime_type", mimeType)
        put("is_image", isImage)
        put("is_video", isVideo)
        put("state", state.name)
        put("received_bytes", receivedBytes)
        put("total_bytes", totalBytes)
        put("local_path", localPath ?: "")
        put("saved_hint", savedHint ?: "")
        put("error_message", errorMessage ?: "")
        put("updated_at", updatedAt)
    }

    companion object {
        fun fromJson(obj: JSONObject): DownloadRecord = DownloadRecord(
            id = obj.getString("id"),
            messageId = obj.getLong("message_id"),
            serverId = obj.getString("server_id"),
            fileName = obj.optString("file_name", "file"),
            mimeType = obj.optString("mime_type", "application/octet-stream"),
            isImage = obj.optBoolean("is_image", false),
            isVideo = obj.optBoolean("is_video", false),
            state = runCatching { DownloadState.valueOf(obj.getString("state")) }.getOrDefault(DownloadState.CANCELLED),
            receivedBytes = obj.optLong("received_bytes", 0L),
            totalBytes = obj.optLong("total_bytes", 0L),
            localPath = obj.optString("local_path").takeIf { it.isNotBlank() },
            savedHint = obj.optString("saved_hint").takeIf { it.isNotBlank() },
            errorMessage = obj.optString("error_message").takeIf { it.isNotBlank() },
            updatedAt = obj.optLong("updated_at", System.currentTimeMillis())
        )
    }
}

fun formatBytes(bytes: Long): String {
    if (bytes <= 0L) return "0 B"
    val units = arrayOf("B", "KB", "MB", "GB")
    var n = bytes.toDouble()
    var i = 0
    while (n >= 1024.0 && i < units.lastIndex) {
        n /= 1024.0
        i++
    }
    return if (i == 0) "${n.toLong()} B" else String.format("%.1f %s", n, units[i])
}

class DownloadManager(private val context: Context, private val api: RelayBoxApi) {
    private val prefs = context.applicationContext.getSharedPreferences("relaybox_downloads", Context.MODE_PRIVATE)
    private val downloadsDir = File(context.applicationContext.filesDir, "downloads").apply { mkdirs() }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val jobs = ConcurrentHashMap<String, Job>()
    private val httpClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(120, TimeUnit.SECONDS)
        .build()

    private val _records = MutableStateFlow<List<DownloadRecord>>(loadHistory())
    val records: StateFlow<List<DownloadRecord>> = _records.asStateFlow()

    fun startDownload(
        server: ServerProfile,
        msg: RelayMessage,
        onCompleted: ((File, String) -> Unit)? = null
    ) {
        val key = "${server.id}-${msg.id}"
        jobs.remove(key)?.cancel()

        val safeName = msg.fileName.ifBlank { "relaybox-${msg.id}" }.replace("/", "_")
        val finalFile = File(downloadsDir, "${msg.id}-$safeName")
        val partFile = File(downloadsDir, "${msg.id}-$safeName.part")
        val existingOffset = if (partFile.exists()) partFile.length() else 0L

        val initial = DownloadRecord(
            id = key,
            messageId = msg.id,
            serverId = server.id,
            fileName = safeName,
            mimeType = msg.mimeType.ifBlank { "application/octet-stream" },
            isImage = msg.isImage,
            isVideo = msg.isVideo,
            state = DownloadState.DOWNLOADING,
            receivedBytes = existingOffset,
            totalBytes = msg.fileSize,
            updatedAt = System.currentTimeMillis()
        )
        upsert(initial)

        val job = scope.launch {
            try {
                streamDownload(
                    url = api.fileUrl(server, msg.id),
                    partFile = partFile,
                    finalFile = finalFile,
                    existingOffset = existingOffset,
                    expectedTotal = msg.fileSize
                ) { received, total ->
                    updateRecord(key) { it.copy(receivedBytes = received, totalBytes = if (total > 0) total else it.totalBytes, updatedAt = System.currentTimeMillis()) }
                }

                val hint = exportToSystemMedia(finalFile, msg)
                updateRecord(key) {
                    it.copy(
                        state = DownloadState.COMPLETED,
                        receivedBytes = if (it.totalBytes > 0) it.totalBytes else finalFile.length(),
                        totalBytes = if (it.totalBytes > 0) it.totalBytes else finalFile.length(),
                        localPath = finalFile.absolutePath,
                        savedHint = hint,
                        errorMessage = null,
                        updatedAt = System.currentTimeMillis()
                    )
                }
                saveHistory()
                onCompleted?.invoke(finalFile, hint)
            } catch (_: CancellationException) {
                updateRecord(key) {
                    if (it.state == DownloadState.DOWNLOADING) {
                        it.copy(state = DownloadState.CANCELLED, errorMessage = "已暂停（支持断点续传）", updatedAt = System.currentTimeMillis())
                    } else it
                }
                saveHistory()
            } catch (e: Exception) {
                updateRecord(key) {
                    it.copy(state = DownloadState.FAILED, errorMessage = e.message ?: "下载失败", updatedAt = System.currentTimeMillis())
                }
                saveHistory()
            } finally {
                jobs.remove(key)
            }
        }
        jobs[key] = job
    }

    fun cancel(id: String) {
        jobs.remove(id)?.cancel()
        updateRecord(id) {
            if (it.state == DownloadState.DOWNLOADING) {
                it.copy(state = DownloadState.CANCELLED, errorMessage = "已暂停（支持断点续传）", updatedAt = System.currentTimeMillis())
            } else it
        }
        saveHistory()
    }

    fun removeRecord(id: String) {
        jobs.remove(id)?.cancel()
        _records.update { list -> list.filterNot { it.id == id } }
        saveHistory()
    }

    fun clearCompleted() {
        _records.update { list -> list.filterNot { it.state == DownloadState.COMPLETED } }
        saveHistory()
    }

    private fun streamDownload(
        url: String,
        partFile: File,
        finalFile: File,
        existingOffset: Long,
        expectedTotal: Long,
        onProgress: (Long, Long) -> Unit
    ) {
        var offset = existingOffset
        val reqBuilder = Request.Builder().url(url).get()
        if (offset > 0L) {
            reqBuilder.header("Range", "bytes=$offset-")
        }

        httpClient.newCall(reqBuilder.build()).execute().use { resp ->
            var totalBytes = expectedTotal
            when (resp.code) {
                206 -> {
                    val cr = resp.header("Content-Range")
                    val slash = cr?.lastIndexOf('/') ?: -1
                    if (slash >= 0) {
                        cr?.substring(slash + 1)?.toLongOrNull()?.let { totalBytes = it }
                    }
                }
                200 -> {
                    offset = 0L
                    partFile.delete()
                    val len = resp.body?.contentLength() ?: -1L
                    if (len > 0L) totalBytes = len
                }
                416 -> {
                    partFile.delete()
                    throw IOException("断点已失效，请点继续重试")
                }
                else -> throw IOException("HTTP ${resp.code}")
            }

            val input = resp.body?.byteStream() ?: throw IOException("Empty response")
            FileOutputStream(partFile, offset > 0L).use { out ->
                val buf = ByteArray(64 * 1024)
                var received = offset
                var lastEmit = 0L
                while (true) {
                    if (!scope.isActive) throw CancellationException()
                    val n = input.read(buf)
                    if (n <= 0) break
                    out.write(buf, 0, n)
                    received += n
                    val now = System.currentTimeMillis()
                    if (now - lastEmit >= 120L) {
                        lastEmit = now
                        onProgress(received, totalBytes)
                    }
                }
                out.flush()
                onProgress(received, totalBytes)
            }
        }

        if (finalFile.exists()) finalFile.delete()
        if (!partFile.renameTo(finalFile)) {
            partFile.copyTo(finalFile, overwrite = true)
            partFile.delete()
        }
    }

    private fun exportToSystemMedia(file: File, msg: RelayMessage): String {
        val resolver = context.contentResolver
        val fileName = msg.fileName.ifBlank { file.name }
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

        val destUri = resolver.insert(collection, values) ?: return "已保存至应用目录"
        resolver.openOutputStream(destUri)?.use { out ->
            file.inputStream().use { it.copyTo(out) }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(destUri, values, null, null)
        }
        return if (msg.isImage || msg.isVideo) "已存相册 (RelayBox)" else "已存 Downloads/RelayBox"
    }

    private fun upsert(record: DownloadRecord) {
        _records.update { list ->
            val mut = list.toMutableList()
            val idx = mut.indexOfFirst { it.id == record.id }
            if (idx >= 0) mut[idx] = record else mut.add(0, record)
            mut
        }
        saveHistory()
    }

    private fun updateRecord(id: String, transform: (DownloadRecord) -> DownloadRecord) {
        _records.update { list ->
            list.map { if (it.id == id) transform(it) else it }
        }
    }

    private fun loadHistory(): List<DownloadRecord> {
        val raw = prefs.getString("history", null) ?: return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            (0 until arr.length()).map {
                val rec = DownloadRecord.fromJson(arr.getJSONObject(it))
                if (rec.state == DownloadState.DOWNLOADING) {
                    rec.copy(state = DownloadState.CANCELLED, errorMessage = "上次下载未完成（可断点续传）")
                } else rec
            }.sortedByDescending { it.updatedAt }
        }.getOrDefault(emptyList())
    }

    private fun saveHistory() {
        val arr = JSONArray()
        _records.value.forEach { arr.put(it.toJson()) }
        prefs.edit().putString("history", arr.toString()).apply()
    }
}
