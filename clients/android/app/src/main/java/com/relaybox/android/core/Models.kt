package com.relaybox.android.core

import android.net.Uri
import org.json.JSONObject
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

data class ServerProfile(
    val id: String,
    val name: String,
    val host: String,
    val port: Int,
    val token: String
) {
    val baseUrl: String get() = "http://$host:$port"

    fun toPairingUri(): String =
        "relaybox://pair?id=${urlEncode(id)}&name=${urlEncode(name)}&host=${urlEncode(host)}&port=$port&token=${urlEncode(token)}"

    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("name", name)
        put("host", host)
        put("port", port)
        put("token", token)
    }

    companion object {
        fun fromJson(obj: JSONObject): ServerProfile = ServerProfile(
            id = obj.getString("id"),
            name = obj.optString("name", obj.getString("host")),
            host = obj.getString("host"),
            port = obj.getInt("port"),
            token = obj.getString("token")
        )

        fun parsePairingUri(raw: String): ServerProfile? {
            val trimmed = raw.trim()
            val uri = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return null
            if (!"relaybox".equals(uri.scheme, ignoreCase = true)) return null
            val id = uri.getQueryParameter("id")?.takeIf { it.isNotBlank() } ?: return null
            val host = uri.getQueryParameter("host")?.takeIf { it.isNotBlank() } ?: return null
            val port = uri.getQueryParameter("port")?.toIntOrNull() ?: return null
            val token = uri.getQueryParameter("token")?.takeIf { it.isNotBlank() } ?: return null
            val name = uri.getQueryParameter("name")?.takeIf { it.isNotBlank() } ?: host
            return ServerProfile(id = id, name = name, host = host, port = port, token = token)
        }
    }
}

data class RelayMessage(
    val id: Long,
    val type: String, // "text", "image", "file"
    val text: String,
    val fileName: String,
    val fileSize: Long,
    val mimeType: String,
    val width: Int,
    val height: Int,
    val hasThumb: Boolean,
    val deviceName: String,
    val pinned: Boolean,
    val createdAt: String
) {
    val isImage: Boolean get() = type == "image"
    val isFile: Boolean get() = type == "file"
    val isVideo: Boolean
        get() {
            if (mimeType.lowercase().startsWith("video/")) return true
            val lower = fileName.lowercase()
            return listOf(".mp4", ".mov", ".m4v", ".mkv", ".webm", ".avi").any { lower.endsWith(it) }
        }

    val formattedSize: String
        get() {
            if (fileSize <= 0L) return ""
            val units = arrayOf("B", "KB", "MB", "GB")
            var n = fileSize.toDouble()
            var i = 0
            while (n >= 1024.0 && i < units.lastIndex) {
                n /= 1024.0
                i++
            }
            return if (i == 0) "${n.toLong()} B" else String.format("%.1f %s", n, units[i])
        }

    val formattedTime: String
        get() = runCatching {
            val instant = Instant.parse(createdAt)
            TIME_FMT.format(instant.atZone(ZoneId.systemDefault()))
        }.getOrDefault(createdAt)

    companion object {
        private val TIME_FMT = DateTimeFormatter.ofPattern("MM-dd HH:mm")

        fun fromJson(obj: JSONObject): RelayMessage = RelayMessage(
            id = obj.getLong("id"),
            type = obj.optString("type", "text"),
            text = obj.optString("text", ""),
            fileName = obj.optString("file_name", ""),
            fileSize = obj.optLong("file_size", 0L),
            mimeType = obj.optString("mime_type", ""),
            width = obj.optInt("width", 0),
            height = obj.optInt("height", 0),
            hasThumb = obj.optBoolean("has_thumb", false),
            deviceName = obj.optString("device_name", "Unknown"),
            pinned = obj.optBoolean("pinned", false),
            createdAt = obj.optString("created_at", "")
        )
    }
}

data class MessagesPage(
    val messages: List<RelayMessage>,
    val hasMore: Boolean
)

data class ServerPing(
    val serverId: String,
    val name: String,
    val version: String
)

fun urlEncode(value: String): String = URLEncoder.encode(value, StandardCharsets.UTF_8.toString())
