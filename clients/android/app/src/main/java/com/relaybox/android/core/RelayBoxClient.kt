package com.relaybox.android.core

import android.content.Context
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject

data class RelayUiState(
    val profiles: List<ServerProfile> = emptyList(),
    val activeServer: ServerProfile? = null,
    val isConnected: Boolean = false,
    val isUploading: Boolean = false,
    val messages: List<RelayMessage> = emptyList(),
    val hasMore: Boolean = false,
    val statusMessage: String? = null,
    val collapseLongText: Boolean = true
)

class RelayBoxClient(private val context: Context) {
    val api = RelayBoxApi()
    val downloads = DownloadManager(context, api)
    val store = ServerStore(context)
    val deviceName: String = "${Build.MANUFACTURER} ${Build.MODEL}".trim()

    private val discovery = NsdDiscovery(context)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val _state = MutableStateFlow(
        RelayUiState(
            profiles = store.loadProfiles(),
            collapseLongText = store.collapseLongText
        )
    )
    val state: StateFlow<RelayUiState> = _state.asStateFlow()

    fun setCollapseLongText(enabled: Boolean) {
        store.collapseLongText = enabled
        _state.update { it.copy(collapseLongText = enabled) }
    }

    private var ws: WebSocket? = null
    private var reconnectJob: Job? = null

    fun start() {
        startDiscovery()
        scope.launch { autoConnect() }
    }

    fun stop() {
        discovery.stop()
        disconnectWs()
    }

    fun refreshConnection() {
        scope.launch { autoConnect() }
    }

    fun addOrUpdateProfile(profile: ServerProfile, switchImmediately: Boolean = true) {
        val updated = store.upsert(profile)
        _state.update { it.copy(profiles = updated) }
        if (switchImmediately) selectServer(profile)
    }

    fun removeProfile(id: String) {
        val updated = store.remove(id)
        val wasActive = _state.value.activeServer?.id == id
        _state.update { it.copy(profiles = updated) }
        if (wasActive) {
            disconnectWs()
            _state.update { it.copy(activeServer = null, messages = emptyList(), isConnected = false) }
            scope.launch { autoConnect() }
        }
    }

    fun selectServer(profile: ServerProfile) {
        store.preferredServerId = profile.id
        val cur = _state.value.activeServer
        if (cur?.id != profile.id || cur.host != profile.host || cur.port != profile.port) {
            disconnectWs()
            _state.update { it.copy(activeServer = profile, messages = emptyList(), hasMore = false) }
        }
        scope.launch {
            loadInitialMessages()
            connectWs()
        }
    }

    suspend fun autoConnect() {
        val profiles = _state.value.profiles
        if (profiles.isEmpty()) {
            _state.update { it.copy(activeServer = null, isConnected = false) }
            return
        }
        val ordered = profiles.toMutableList()
        val prefId = store.preferredServerId
        if (prefId != null) {
            val idx = ordered.indexOfFirst { it.id == prefId }
            if (idx > 0) {
                val pref = ordered.removeAt(idx)
                ordered.add(0, pref)
            }
        }
        val reachable = api.findReachableServer(ordered)
        if (reachable != null) {
            val cur = _state.value.activeServer
            if (cur?.id != reachable.id || cur.host != reachable.host || !_state.value.isConnected) {
                selectServer(reachable)
            } else {
                syncIncremental()
            }
        } else {
            _state.update { it.copy(isConnected = false, statusMessage = "当前局域网未检测到可用的服务端") }
        }
    }

    suspend fun loadInitialMessages() {
        val server = _state.value.activeServer ?: return
        runCatching { api.listMessages(server, limit = 50) }
            .onSuccess { page ->
                _state.update { it.copy(messages = page.messages, hasMore = page.hasMore, statusMessage = null) }
            }
            .onFailure { err ->
                _state.update { it.copy(statusMessage = err.message) }
            }
    }

    fun loadOlderMessages() {
        val server = _state.value.activeServer ?: return
        val first = _state.value.messages.firstOrNull() ?: return
        if (!_state.value.hasMore) return
        scope.launch {
            runCatching { api.listMessages(server, beforeId = first.id, limit = 50) }
                .onSuccess { page ->
                    _state.update { st ->
                        st.copy(messages = page.messages + st.messages, hasMore = page.hasMore)
                    }
                }
        }
    }

    private suspend fun syncIncremental() {
        val server = _state.value.activeServer ?: return
        val lastId = _state.value.messages.lastOrNull()?.id ?: run {
            loadInitialMessages()
            return
        }
        runCatching { api.listMessages(server, afterId = lastId, limit = 200) }
            .onSuccess { page ->
                page.messages.forEach { upsertMessage(it) }
            }
    }

    fun sendText(text: String) {
        val trimmed = text.trim()
        val server = _state.value.activeServer ?: return
        if (trimmed.isEmpty()) return
        scope.launch {
            runCatching { api.sendText(server, trimmed, deviceName) }
                .onSuccess { upsertMessage(it) }
                .onFailure { err -> _state.update { it.copy(statusMessage = "发送失败: ${err.message}") } }
        }
    }

    fun uploadUris(uris: List<Uri>, onDone: (Int) -> Unit = {}) {
        val server = _state.value.activeServer ?: return
        if (uris.isEmpty()) return
        scope.launch {
            _state.update { it.copy(isUploading = true) }
            var count = 0
            for (uri in uris) {
                val (name, mime) = queryMeta(uri)
                runCatching {
                    api.uploadUri(context.contentResolver, server, uri, name, mime, deviceName = deviceName)
                }.onSuccess {
                    upsertMessage(it)
                    count++
                }.onFailure { err ->
                    _state.update { it.copy(statusMessage = "上传失败: ${err.message}") }
                }
            }
            _state.update { it.copy(isUploading = false) }
            onDone(count)
        }
    }

    fun togglePin(msg: RelayMessage) {
        val server = _state.value.activeServer ?: return
        scope.launch {
            runCatching { api.setPinned(server, msg.id, !msg.pinned) }
                .onSuccess { upsertMessage(it) }
        }
    }

    fun deleteMessage(msg: RelayMessage) {
        val server = _state.value.activeServer ?: return
        scope.launch {
            runCatching { api.deleteMessage(server, msg.id) }
                .onSuccess {
                    _state.update { st -> st.copy(messages = st.messages.filterNot { it.id == msg.id }) }
                }
        }
    }

    fun queryMeta(uri: Uri): Pair<String, String> {
        val cr = context.contentResolver
        var name = "file-${System.currentTimeMillis()}"
        cr.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) c.getString(idx)?.takeIf { it.isNotBlank() }?.let { name = it }
            }
        }
        val mime = cr.getType(uri) ?: "application/octet-stream"
        return name to mime
    }

    private fun startDiscovery() {
        discovery.start { found ->
            scope.launch {
                val list = _state.value.profiles
                val existing = list.firstOrNull { it.id == found.serverId } ?: return@launch
                if (existing.host != found.host || existing.port != found.port || existing.name != found.name) {
                    val updated = existing.copy(host = found.host, port = found.port, name = found.name)
                    addOrUpdateProfile(updated, switchImmediately = (_state.value.activeServer?.id == updated.id || !_state.value.isConnected))
                } else if (!_state.value.isConnected) {
                    selectServer(existing)
                }
            }
        }
    }

    private fun connectWs() {
        disconnectWs()
        val server = _state.value.activeServer ?: return
        ws = api.openWebSocket(server, deviceName, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                scope.launch {
                    _state.update { it.copy(isConnected = true, statusMessage = null) }
                    syncIncremental()
                }
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                scope.launch { handleWsMessage(text) }
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                scope.launch {
                    if (ws === webSocket) {
                        _state.update { it.copy(isConnected = false) }
                        scheduleReconnect()
                    }
                }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                scope.launch {
                    if (ws === webSocket) {
                        _state.update { it.copy(isConnected = false) }
                        scheduleReconnect()
                    }
                }
            }
        })
    }

    private fun disconnectWs() {
        reconnectJob?.cancel()
        reconnectJob = null
        ws?.close(1000, "switch")
        ws = null
    }

    private fun scheduleReconnect() {
        reconnectJob?.cancel()
        reconnectJob = scope.launch {
            delay(2500)
            autoConnect()
        }
    }

    private fun handleWsMessage(raw: String) {
        val env = runCatching { JSONObject(raw) }.getOrNull() ?: return
        when (env.optString("event")) {
            "message.created", "message.updated" -> {
                env.optJSONObject("data")?.let { upsertMessage(RelayMessage.fromJson(it)) }
            }
            "message.deleted" -> {
                val id = env.optJSONObject("data")?.optLong("id", -1L) ?: -1L
                if (id > 0) {
                    _state.update { st -> st.copy(messages = st.messages.filterNot { it.id == id }) }
                }
            }
        }
    }

    private fun upsertMessage(msg: RelayMessage) {
        _state.update { st ->
            val list = st.messages.toMutableList()
            val idx = list.indexOfFirst { it.id == msg.id }
            if (idx >= 0) list[idx] = msg else list.add(msg)
            list.sortBy { it.id }
            st.copy(messages = list)
        }
    }
}
