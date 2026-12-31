package com.relaybox.android.core

import android.content.ContentResolver
import android.net.Uri
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.MultipartBody
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.BufferedSink
import okio.source
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.TimeUnit

class RelayBoxApi {
    private val httpClient = OkHttpClient.Builder()
        .connectTimeout(10, TimeUnit.SECONDS)
        .readTimeout(120, TimeUnit.SECONDS)
        .writeTimeout(300, TimeUnit.SECONDS)
        .pingInterval(25, TimeUnit.SECONDS)
        .build()

    private val pingClient = OkHttpClient.Builder()
        .connectTimeout(700, TimeUnit.MILLISECONDS)
        .readTimeout(700, TimeUnit.MILLISECONDS)
        .build()

    suspend fun ping(host: String, port: Int): ServerPing = withContext(Dispatchers.IO) {
        val req = Request.Builder().url("http://$host:$port/api/ping").get().build()
        pingClient.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) throw IOException("HTTP ${resp.code}")
            val obj = JSONObject(resp.body?.string() ?: "{}")
            ServerPing(
                serverId = obj.getString("server_id"),
                name = obj.optString("name", host),
                version = obj.optString("version", "1.0.0")
            )
        }
    }

    suspend fun findReachableServer(profiles: List<ServerProfile>): ServerProfile? = coroutineScope {
        if (profiles.isEmpty()) return@coroutineScope null
        val results = profiles.map { p ->
            async(Dispatchers.IO) {
                runCatching {
                    val res = ping(p.host, p.port)
                    if (res.serverId == p.id) p else null
                }.getOrNull()
            }
        }.awaitAll()
        results.firstOrNull { it != null }
    }

    suspend fun listMessages(
        profile: ServerProfile,
        beforeId: Long = 0L,
        afterId: Long = 0L,
        limit: Int = 50
    ): MessagesPage = withContext(Dispatchers.IO) {
        val url = buildString {
            append("${profile.baseUrl}/api/messages?limit=$limit")
            if (beforeId > 0) append("&before_id=$beforeId")
            if (afterId > 0) append("&after_id=$afterId")
        }
        val req = Request.Builder()
            .url(url)
            .header("Authorization", "Bearer ${profile.token}")
            .get()
            .build()
        httpClient.newCall(req).execute().use { resp ->
            val body = resp.body?.string() ?: throw IOException("empty body")
            if (!resp.isSuccessful) throw IOException("HTTP ${resp.code}: $body")
            val obj = JSONObject(body)
            val arr = obj.optJSONArray("messages")
            val list = mutableListOf<RelayMessage>()
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    list.add(RelayMessage.fromJson(arr.getJSONObject(i)))
                }
            }
            MessagesPage(messages = list, hasMore = obj.optBoolean("has_more", false))
        }
    }

    suspend fun sendText(profile: ServerProfile, text: String, deviceName: String): RelayMessage =
        withContext(Dispatchers.IO) {
            val payload = JSONObject().apply {
                put("text", text)
                put("device_name", deviceName)
            }.toString()
            val req = Request.Builder()
                .url("${profile.baseUrl}/api/messages/text")
                .header("Authorization", "Bearer ${profile.token}")
                .post(payload.toRequestBody("application/json; charset=utf-8".toMediaType()))
                .build()
            httpClient.newCall(req).execute().use { resp ->
                val body = resp.body?.string() ?: throw IOException("empty body")
                if (!resp.isSuccessful) throw IOException("HTTP ${resp.code}: $body")
                RelayMessage.fromJson(JSONObject(body))
            }
        }

    /**
     * Streams a content:// URI directly into the HTTP multipart body without loading it into RAM.
     */
    suspend fun uploadUri(
        contentResolver: ContentResolver,
        profile: ServerProfile,
        uri: Uri,
        fileName: String,
        mimeType: String,
        caption: String = "",
        deviceName: String
    ): RelayMessage = withContext(Dispatchers.IO) {
        val streamBody = object : RequestBody() {
            override fun contentType() = mimeType.toMediaType()
            override fun writeTo(sink: BufferedSink) {
                contentResolver.openInputStream(uri)?.use { input ->
                    sink.writeAll(input.source())
                } ?: throw IOException("Cannot open URI: $uri")
            }
        }

        val multipart = MultipartBody.Builder()
            .setType(MultipartBody.FORM)
            .addFormDataPart("device_name", deviceName)
            .apply {
                if (caption.isNotBlank()) addFormDataPart("text", caption)
            }
            .addFormDataPart("file", fileName, streamBody)
            .build()

        val req = Request.Builder()
            .url("${profile.baseUrl}/api/messages/file")
            .header("Authorization", "Bearer ${profile.token}")
            .post(multipart)
            .build()
        httpClient.newCall(req).execute().use { resp ->
            val body = resp.body?.string() ?: throw IOException("empty body")
            if (!resp.isSuccessful) throw IOException("HTTP ${resp.code}: $body")
            RelayMessage.fromJson(JSONObject(body))
        }
    }

    suspend fun setPinned(profile: ServerProfile, id: Long, pinned: Boolean): RelayMessage =
        withContext(Dispatchers.IO) {
            val payload = JSONObject().put("pinned", pinned).toString()
            val req = Request.Builder()
                .url("${profile.baseUrl}/api/messages/$id/pin")
                .header("Authorization", "Bearer ${profile.token}")
                .patch(payload.toRequestBody("application/json; charset=utf-8".toMediaType()))
                .build()
            httpClient.newCall(req).execute().use { resp ->
                val body = resp.body?.string() ?: throw IOException("empty body")
                if (!resp.isSuccessful) throw IOException("HTTP ${resp.code}: $body")
                RelayMessage.fromJson(JSONObject(body))
            }
        }

    suspend fun deleteMessage(profile: ServerProfile, id: Long) = withContext(Dispatchers.IO) {
        val req = Request.Builder()
            .url("${profile.baseUrl}/api/messages/$id")
            .header("Authorization", "Bearer ${profile.token}")
            .delete()
            .build()
        httpClient.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) throw IOException("HTTP ${resp.code}")
        }
    }

    suspend fun downloadToFile(profile: ServerProfile, id: Long, destFile: File): File =
        withContext(Dispatchers.IO) {
            val req = Request.Builder()
                .url(fileUrl(profile, id, download = false))
                .get()
                .build()
            httpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) throw IOException("HTTP ${resp.code}")
                val input = resp.body?.byteStream() ?: throw IOException("empty body")
                FileOutputStream(destFile).use { out ->
                    input.copyTo(out, bufferSize = 64 * 1024)
                }
            }
            destFile
        }

    fun fileUrl(profile: ServerProfile, id: Long, download: Boolean = false): String {
        val dl = if (download) "&download=1" else ""
        return "${profile.baseUrl}/api/files/$id?token=${urlEncode(profile.token)}$dl"
    }

    fun thumbUrl(profile: ServerProfile, id: Long): String {
        return "${profile.baseUrl}/api/files/$id/thumb?token=${urlEncode(profile.token)}"
    }

    fun openWebSocket(profile: ServerProfile, deviceName: String, listener: WebSocketListener): WebSocket {
        val wsUrl = "ws://${profile.host}:${profile.port}/api/ws?token=${urlEncode(profile.token)}&device=${urlEncode(deviceName)}"
        val req = Request.Builder().url(wsUrl).build()
        return httpClient.newWebSocket(req, listener)
    }
}
