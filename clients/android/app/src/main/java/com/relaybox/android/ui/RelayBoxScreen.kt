package com.relaybox.android.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.widget.Toast
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.ui.graphics.asImageBitmap
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeEncoder
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Send
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Star
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil.compose.AsyncImage
import com.relaybox.android.core.DownloadRecord
import com.relaybox.android.core.DownloadState
import com.relaybox.android.core.MediaSaver
import com.relaybox.android.core.RelayBoxClient
import com.relaybox.android.core.RelayMessage
import com.relaybox.android.core.ServerProfile
import com.relaybox.android.core.formatBytes
import java.io.File
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RelayBoxScreen(
    client: RelayBoxClient,
    onScanQr: () -> Unit,
    onPickMedia: () -> Unit,
    onPickFiles: () -> Unit
) {
    val uiState by client.state.collectAsStateWithLifecycle()
    val downloadRecords by client.downloads.records.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val listState = rememberLazyListState()

    var inputText by remember { mutableStateOf("") }
    var showServerMenu by remember { mutableStateOf(false) }
    var showServerDialog by remember { mutableStateOf(false) }
    var showDownloadsDialog by remember { mutableStateOf(false) }

    LaunchedEffect(uiState.messages.lastOrNull()?.id) {
        if (uiState.messages.isNotEmpty()) {
            listState.animateScrollToItem(uiState.messages.lastIndex)
        }
    }

    Scaffold(
        modifier = Modifier
            .fillMaxSize()
            .imePadding()
            .semantics { testTagsAsResourceId = true },
        topBar = {
            TopAppBar(
                title = {
                    Box {
                        TextButton(onClick = { showServerMenu = true }) {
                            Box(
                                modifier = Modifier
                                    .size(9.dp)
                                    .clip(CircleShape)
                                    .background(if (uiState.isConnected) Color(0xFF22C55E) else Color(0xFFF59E0B))
                            )
                            Spacer(Modifier.width(8.dp))
                            Text(
                                text = uiState.activeServer?.name ?: "RelayBox",
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        DropdownMenu(
                            expanded = showServerMenu,
                            onDismissRequest = { showServerMenu = false }
                        ) {
                            uiState.profiles.forEach { p ->
                                DropdownMenuItem(
                                    text = {
                                        Text(
                                            text = if (p.id == uiState.activeServer?.id) "✓ ${p.name} (${p.host})" else "${p.name} (${p.host})"
                                        )
                                    },
                                    onClick = {
                                        showServerMenu = false
                                        client.selectServer(p)
                                    }
                                )
                            }
                            if (uiState.profiles.isNotEmpty()) HorizontalDivider()
                            DropdownMenuItem(
                                text = { Text("自动检测局域网") },
                                leadingIcon = { Icon(Icons.Default.Refresh, contentDescription = null) },
                                onClick = {
                                    showServerMenu = false
                                    client.refreshConnection()
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("管理服务端") },
                                leadingIcon = { Icon(Icons.Default.Settings, contentDescription = null) },
                                onClick = {
                                    showServerMenu = false
                                    showServerDialog = true
                                }
                            )
                        }
                    }
                },
                actions = {
                    val activeDlCount = downloadRecords.count { it.state == DownloadState.DOWNLOADING }
                    TextButton(onClick = { showDownloadsDialog = true }) {
                        Text(if (activeDlCount > 0) "⬇️$activeDlCount" else "⬇️")
                    }
                    TextButton(onClick = {
                        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                        val clip = cm.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString()?.trim()
                        if (!clip.isNullOrEmpty()) {
                            client.sendText(clip)
                            Toast.makeText(context, "已发送剪贴板文字", Toast.LENGTH_SHORT).show()
                        } else {
                            Toast.makeText(context, "剪贴板为空", Toast.LENGTH_SHORT).show()
                        }
                    }) {
                        Text("贴发")
                    }
                    IconButton(onClick = onScanQr) {
                        Text("📷", style = MaterialTheme.typography.titleMedium)
                    }
                    IconButton(onClick = { showServerDialog = true }) {
                        Icon(Icons.Default.Settings, contentDescription = "服务端管理")
                    }
                }
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
        ) {
            if (uiState.isUploading) {
                LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
            }
            uiState.statusMessage?.let { status ->
                Surface(
                    color = MaterialTheme.colorScheme.secondaryContainer,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = status,
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 6.dp)
                    )
                }
            }

            if (uiState.profiles.isEmpty()) {
                EmptySetupView(
                    onScanQr = onScanQr,
                    onManualAdd = { showServerDialog = true }
                )
            } else {
                LazyColumn(
                    state = listState,
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth(),
                    contentPadding = PaddingValues(12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    if (uiState.hasMore) {
                        item(key = "load_more") {
                            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                                TextButton(onClick = { client.loadOlderMessages() }) {
                                    Text("加载更早消息")
                                }
                            }
                        }
                    }

                    items(uiState.messages, key = { it.id }) { msg ->
                        val dlRecord = uiState.activeServer?.let { srv ->
                            downloadRecords.firstOrNull { it.id == "${srv.id}-${msg.id}" }
                        }
                        MessageCard(
                            msg = msg,
                            server = uiState.activeServer,
                            downloadRecord = dlRecord,
                            collapseLongText = uiState.collapseLongText,
                            client = client,
                            onToast = { Toast.makeText(context, it, Toast.LENGTH_SHORT).show() },
                            onSave = {
                                val srv = uiState.activeServer ?: return@MessageCard
                                client.downloads.startDownload(srv, msg) { _, hint ->
                                    scope.launch {
                                        Toast.makeText(context, "${msg.fileName}：$hint", Toast.LENGTH_SHORT).show()
                                    }
                                }
                            },
                            onShare = {
                                val srv = uiState.activeServer ?: return@MessageCard
                                val existingPath = dlRecord?.localPath
                                if (existingPath != null && File(existingPath).exists()) {
                                    MediaSaver.shareLocalFile(context, File(existingPath), msg.mimeType)
                                } else {
                                    client.downloads.startDownload(srv, msg) { file, _ ->
                                        scope.launch {
                                            MediaSaver.shareLocalFile(context, file, msg.mimeType)
                                        }
                                    }
                                }
                            }
                        )
                    }
                }

                HorizontalDivider()

                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 8.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.Bottom,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    IconButton(onClick = onPickMedia) {
                        Text("🖼️", style = MaterialTheme.typography.titleMedium)
                    }
                    IconButton(onClick = onPickFiles) {
                        Text("📎", style = MaterialTheme.typography.titleMedium)
                    }
                    OutlinedTextField(
                        value = inputText,
                        onValueChange = { inputText = it },
                        placeholder = { Text("输入文字发送...") },
                        maxLines = 4,
                        modifier = Modifier.weight(1f),
                        shape = RoundedCornerShape(12.dp)
                    )
                    IconButton(
                        onClick = {
                            if (inputText.isNotBlank()) {
                                client.sendText(inputText)
                                inputText = ""
                            }
                        },
                        enabled = inputText.isNotBlank() && uiState.isConnected
                    ) {
                        Icon(
                            Icons.Default.Send,
                            contentDescription = "发送",
                            tint = if (inputText.isNotBlank() && uiState.isConnected)
                                MaterialTheme.colorScheme.primary
                            else MaterialTheme.colorScheme.outline
                        )
                    }
                }
            }
        }
    }

    if (showServerDialog) {
        ServerManagerDialog(
            client = client,
            profiles = uiState.profiles,
            activeId = uiState.activeServer?.id,
            collapseLongText = uiState.collapseLongText,
            onDismiss = { showServerDialog = false },
            onScanQr = {
                showServerDialog = false
                onScanQr()
            }
        )
    }

    if (showDownloadsDialog) {
        DownloadsManagerDialog(
            client = client,
            profiles = uiState.profiles,
            records = downloadRecords,
            onDismiss = { showDownloadsDialog = false },
            onShareFile = { file, mime ->
                MediaSaver.shareLocalFile(context, file, mime)
            }
        )
    }
}

@Composable
private fun EmptySetupView(
    onScanQr: () -> Unit,
    onManualAdd: () -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(32.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text("📦", style = MaterialTheme.typography.displayMedium)
        Spacer(Modifier.height(12.dp))
        Text("连接你的 RelayBox 服务端", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(8.dp))
        Text(
            "公司和家里各扫一次二维码，以后打开 App 会自动切到当前局域网可用的服务端。",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Spacer(Modifier.height(20.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Button(onClick = onScanQr) { Text("扫码配对") }
            OutlinedButton(onClick = onManualAdd) { Text("手动添加") }
        }
    }
}

@Composable
private fun MessageCard(
    msg: RelayMessage,
    server: ServerProfile?,
    downloadRecord: DownloadRecord?,
    collapseLongText: Boolean,
    client: RelayBoxClient,
    onToast: (String) -> Unit,
    onSave: () -> Unit,
    onShare: () -> Unit
) {
    val context = LocalContext.current
    val borderColor = if (msg.pinned) Color(0xFFF59E0B) else MaterialTheme.colorScheme.outlineVariant

    Surface(
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f),
        modifier = Modifier
            .fillMaxWidth()
            .border(1.dp, borderColor, RoundedCornerShape(14.dp))
    ) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Surface(
                    shape = CircleShape,
                    color = MaterialTheme.colorScheme.primaryContainer
                ) {
                    Text(
                        text = msg.deviceName,
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onPrimaryContainer,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp)
                    )
                }
                Text(
                    text = msg.formattedTime,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            if (msg.isImage && server != null) {
                val url = if (msg.hasThumb) client.api.thumbUrl(server, msg.id) else client.api.fileUrl(server, msg.id)
                AsyncImage(
                    model = url,
                    contentDescription = msg.fileName,
                    contentScale = ContentScale.Fit,
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 280.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .background(Color.Black.copy(alpha = 0.08f))
                )
            } else if (msg.isFile) {
                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = MaterialTheme.colorScheme.surface.copy(alpha = 0.7f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier.padding(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text(if (msg.isVideo) "🎬" else "📄", style = MaterialTheme.typography.headlineSmall)
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = msg.fileName.ifBlank { "文件" },
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = FontWeight.Medium,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                            if (msg.formattedSize.isNotEmpty()) {
                                Text(
                                    text = msg.formattedSize,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                }
            }

            if (msg.text.isNotEmpty()) {
                val isLongText = remember(msg.text) {
                    msg.text.length > 160 || msg.text.count { it == '\n' } >= 4
                }
                var isExpanded by remember(msg.id) { mutableStateOf(false) }
                val shouldCollapse = collapseLongText && isLongText && !isExpanded

                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    SelectionContainer {
                        Text(
                            text = msg.text,
                            style = MaterialTheme.typography.bodyLarge,
                            maxLines = if (shouldCollapse) 4 else Int.MAX_VALUE,
                            overflow = if (shouldCollapse) TextOverflow.Ellipsis else TextOverflow.Clip
                        )
                    }
                    if (collapseLongText && isLongText) {
                        TextButton(
                            contentPadding = PaddingValues(horizontal = 4.dp, vertical = 0.dp),
                            onClick = { isExpanded = !isExpanded }
                        ) {
                            Text(
                                text = if (isExpanded) "收起" else "展开全文",
                                style = MaterialTheme.typography.labelMedium
                            )
                        }
                    }
                }
            }

            if (downloadRecord != null) {
                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = MaterialTheme.colorScheme.surface.copy(alpha = 0.8f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            when (downloadRecord.state) {
                                DownloadState.DOWNLOADING -> {
                                    Text(
                                        text = "下载中 · ${downloadRecord.formattedProgress}",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.primary
                                    )
                                    TextButton(
                                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                                        onClick = { client.downloads.cancel(downloadRecord.id) }
                                    ) { Text("暂停", style = MaterialTheme.typography.labelSmall) }
                                }
                                DownloadState.COMPLETED -> {
                                    Text(
                                        text = "✓ ${downloadRecord.savedHint ?: "已下载"} (${formatBytes(downloadRecord.totalBytes.coerceAtLeast(downloadRecord.receivedBytes))})",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = Color(0xFF22C55E),
                                        modifier = Modifier.weight(1f),
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                                DownloadState.FAILED, DownloadState.CANCELLED -> {
                                    Text(
                                        text = "⚠ ${downloadRecord.errorMessage ?: "下载中断"}",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = Color(0xFFF59E0B),
                                        modifier = Modifier.weight(1f),
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                    TextButton(
                                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                                        onClick = onSave
                                    ) { Text("继续下载", style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold) }
                                }
                            }
                        }
                        if (downloadRecord.state == DownloadState.DOWNLOADING) {
                            LinearProgressIndicator(
                                progress = { downloadRecord.progress },
                                modifier = Modifier.fillMaxWidth()
                            )
                        }
                    }
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (msg.text.isNotEmpty()) {
                    FilledTonalButton(
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp),
                        onClick = {
                            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                            cm.setPrimaryClip(ClipData.newPlainText("RelayBox", msg.text))
                            onToast("已复制文字")
                        }
                    ) { Text("复制文字", style = MaterialTheme.typography.labelMedium) }
                }
                if (msg.isImage || msg.isFile) {
                    FilledTonalButton(
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp),
                        onClick = onSave
                    ) {
                        Text(
                            if (msg.isImage || msg.isVideo) "存相册" else "下载文件",
                            style = MaterialTheme.typography.labelMedium
                        )
                    }
                    OutlinedButton(
                        contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp),
                        onClick = onShare
                    ) {
                        Icon(Icons.Default.Share, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("分享", style = MaterialTheme.typography.labelMedium)
                    }
                }
                IconButton(onClick = { client.togglePin(msg) }) {
                    Icon(
                        Icons.Default.Star,
                        contentDescription = "收藏",
                        tint = if (msg.pinned) Color(0xFFF59E0B) else MaterialTheme.colorScheme.outline
                    )
                }
                IconButton(onClick = { client.deleteMessage(msg) }) {
                    Icon(Icons.Default.Delete, contentDescription = "删除", tint = MaterialTheme.colorScheme.outline)
                }
            }
        }
    }
}

@Composable
private fun ServerManagerDialog(
    client: RelayBoxClient,
    profiles: List<ServerProfile>,
    activeId: String?,
    collapseLongText: Boolean,
    onDismiss: () -> Unit,
    onScanQr: () -> Unit
) {
    val scope = rememberCoroutineScope()
    var pairUri by remember { mutableStateOf("") }
    var name by remember { mutableStateOf("Office") }
    var host by remember { mutableStateOf("") }
    var port by remember { mutableStateOf("9527") }
    var token by remember { mutableStateOf("") }
    var errorMsg by remember { mutableStateOf<String?>(null) }
    var sharingProfile by remember { mutableStateOf<ServerProfile?>(null) }
    val context = LocalContext.current

    Dialog(onDismissRequest = onDismiss) {
        Box(Modifier.semantics { testTagsAsResourceId = true }) {
            Surface(
                shape = RoundedCornerShape(16.dp),
                tonalElevation = 6.dp,
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier.padding(18.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text("服务端管理", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        TextButton(onClick = onDismiss) { Text("完成") }
                    }

                    profiles.forEach { p ->
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(p.name, fontWeight = FontWeight.Medium)
                                Text("${p.host}:${p.port}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            if (p.id == activeId) {
                                Text("当前", color = Color(0xFF22C55E), style = MaterialTheme.typography.labelSmall)
                            } else {
                                TextButton(onClick = { client.selectServer(p); onDismiss() }) { Text("切换") }
                            }
                            TextButton(
                                contentPadding = PaddingValues(horizontal = 6.dp),
                                onClick = { sharingProfile = p }
                            ) { Text("二维码", style = MaterialTheme.typography.labelSmall) }
                            IconButton(onClick = { client.removeProfile(p.id) }) {
                                Icon(Icons.Default.Delete, contentDescription = "删除")
                            }
                        }
                    }

                    Button(onClick = onScanQr, modifier = Modifier.fillMaxWidth()) {
                        Icon(Icons.Default.Add, contentDescription = null)
                        Spacer(Modifier.width(6.dp))
                        Text("扫描配对二维码")
                    }

                    OutlinedTextField(
                        value = pairUri,
                        onValueChange = { pairUri = it },
                        label = { Text("或粘贴 relaybox://pair?... 链接") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    if (pairUri.isNotBlank()) {
                        Button(
                            onClick = {
                                val parsed = ServerProfile.parsePairingUri(pairUri)
                                if (parsed != null) {
                                    client.addOrUpdateProfile(parsed)
                                    onDismiss()
                                } else {
                                    errorMsg = "无法解析该配对链接"
                                }
                            },
                            modifier = Modifier.fillMaxWidth()
                        ) { Text("解析并添加") }
                    }

                    HorizontalDivider()
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text("折叠长文字", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                            Text("超过 4 行默认收起，点开可查看全文", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Switch(
                            checked = collapseLongText,
                            onCheckedChange = { client.setCollapseLongText(it) }
                        )
                    }

                    HorizontalDivider()
                    Text("手动添加", style = MaterialTheme.typography.labelMedium)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedTextField(
                            value = name,
                            onValueChange = { name = it },
                            label = { Text("名称") },
                            singleLine = true,
                            modifier = Modifier.weight(1f)
                        )
                        OutlinedTextField(
                            value = port,
                            onValueChange = { port = it },
                            label = { Text("端口") },
                            singleLine = true,
                            modifier = Modifier.width(90.dp)
                        )
                    }
                    OutlinedTextField(
                        value = host,
                        onValueChange = { host = it },
                        label = { Text("局域网 IP（如 192.168.1.50）") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    OutlinedTextField(
                        value = token,
                        onValueChange = { token = it },
                        label = { Text("Access Token") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    errorMsg?.let {
                        Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                    }
                    FilledTonalButton(
                        onClick = {
                            val p = port.toIntOrNull()
                            if (p == null || host.isBlank() || token.isBlank()) {
                                errorMsg = "请填写完整的主机、端口和 Token"
                                return@FilledTonalButton
                            }
                            scope.launch {
                                runCatching { client.api.ping(host.trim(), p) }
                                    .onSuccess { ping ->
                                        client.addOrUpdateProfile(
                                            ServerProfile(
                                                id = ping.serverId,
                                                name = name.trim().ifEmpty { ping.name },
                                                host = host.trim(),
                                                port = p,
                                                token = token.trim()
                                            )
                                        )
                                        onDismiss()
                                    }
                                    .onFailure { err ->
                                        errorMsg = "连接失败：${err.message}"
                                    }
                            }
                        },
                        modifier = Modifier.fillMaxWidth()
                    ) { Text("测试并添加") }
                }
            }
        }
    }

    sharingProfile?.let { prof ->
        val qrBitmap = remember(prof) {
            runCatching {
                BarcodeEncoder().encodeBitmap(prof.toPairingUri(), BarcodeFormat.QR_CODE, 600, 600)
            }.getOrNull()
        }
        Dialog(onDismissRequest = { sharingProfile = null }) {
            Surface(shape = RoundedCornerShape(16.dp), tonalElevation = 6.dp) {
                Column(
                    modifier = Modifier.padding(20.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Text("分享配置：${prof.name}", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text("${prof.host}:${prof.port}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (qrBitmap != null) {
                        Surface(color = Color.White, shape = RoundedCornerShape(12.dp)) {
                            Image(
                                bitmap = qrBitmap.asImageBitmap(),
                                contentDescription = "配对二维码",
                                modifier = Modifier
                                    .size(220.dp)
                                    .padding(10.dp)
                            )
                        }
                    }
                    Text(
                        "用另一台设备的 RelayBox 扫码即可直接配对",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Button(onClick = {
                            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                            cm.setPrimaryClip(ClipData.newPlainText("RelayBox Pair", prof.toPairingUri()))
                            Toast.makeText(context, "已复制配对链接", Toast.LENGTH_SHORT).show()
                        }) { Text("复制配对链接") }
                        OutlinedButton(onClick = { sharingProfile = null }) { Text("关闭") }
                    }
                }
            }
        }
    }
}

@Composable
private fun DownloadsManagerDialog(
    client: RelayBoxClient,
    profiles: List<ServerProfile>,
    records: List<DownloadRecord>,
    onDismiss: () -> Unit,
    onShareFile: (File, String) -> Unit
) {
    Dialog(onDismissRequest = onDismiss) {
        Box(Modifier.semantics { testTagsAsResourceId = true }) {
            Surface(
                shape = RoundedCornerShape(16.dp),
                tonalElevation = 6.dp,
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 520.dp)
            ) {
                Column(
                    modifier = Modifier.padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text("下载管理", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        Row {
                            if (records.any { it.state == DownloadState.COMPLETED }) {
                                TextButton(onClick = { client.downloads.clearCompleted() }) { Text("清已完成") }
                            }
                            TextButton(onClick = onDismiss) { Text("完成") }
                        }
                    }

                    if (records.isEmpty()) {
                        Text(
                            "暂无下载记录。下载大文件/视频的进度和历史都会保存在这里，中断后支持断点续传。",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(vertical = 24.dp)
                        )
                    } else {
                        LazyColumn(
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier.weight(1f, fill = false)
                        ) {
                            items(records, key = { it.id }) { rec ->
                                Surface(
                                    shape = RoundedCornerShape(10.dp),
                                    color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f),
                                    modifier = Modifier.fillMaxWidth()
                                ) {
                                    Column(
                                        modifier = Modifier.padding(10.dp),
                                        verticalArrangement = Arrangement.spacedBy(6.dp)
                                    ) {
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            verticalAlignment = Alignment.CenterVertically
                                        ) {
                                            Text(
                                                text = rec.fileName,
                                                style = MaterialTheme.typography.bodyMedium,
                                                fontWeight = FontWeight.Medium,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                                modifier = Modifier.weight(1f)
                                            )
                                            IconButton(
                                                onClick = { client.downloads.removeRecord(rec.id) },
                                                modifier = Modifier.size(28.dp)
                                            ) {
                                                Icon(Icons.Default.Delete, contentDescription = "删除记录", modifier = Modifier.size(16.dp))
                                            }
                                        }

                                        when (rec.state) {
                                            DownloadState.DOWNLOADING -> {
                                                LinearProgressIndicator(
                                                    progress = { rec.progress },
                                                    modifier = Modifier.fillMaxWidth()
                                                )
                                                Row(
                                                    modifier = Modifier.fillMaxWidth(),
                                                    horizontalArrangement = Arrangement.SpaceBetween,
                                                    verticalAlignment = Alignment.CenterVertically
                                                ) {
                                                    Text(rec.formattedProgress, style = MaterialTheme.typography.labelSmall)
                                                    TextButton(onClick = { client.downloads.cancel(rec.id) }) { Text("暂停") }
                                                }
                                            }
                                            DownloadState.COMPLETED -> {
                                                Row(
                                                    modifier = Modifier.fillMaxWidth(),
                                                    horizontalArrangement = Arrangement.SpaceBetween,
                                                    verticalAlignment = Alignment.CenterVertically
                                                ) {
                                                    Text(
                                                        "✓ ${rec.savedHint ?: "已完成"} · ${formatBytes(rec.totalBytes.coerceAtLeast(rec.receivedBytes))}",
                                                        style = MaterialTheme.typography.labelSmall,
                                                        color = Color(0xFF22C55E),
                                                        modifier = Modifier.weight(1f),
                                                        maxLines = 1,
                                                        overflow = TextOverflow.Ellipsis
                                                    )
                                                    val path = rec.localPath
                                                    if (path != null && File(path).exists()) {
                                                        TextButton(onClick = { onShareFile(File(path), rec.mimeType) }) {
                                                            Text("打开/分享")
                                                        }
                                                    }
                                                }
                                            }
                                            DownloadState.FAILED, DownloadState.CANCELLED -> {
                                                Row(
                                                    modifier = Modifier.fillMaxWidth(),
                                                    horizontalArrangement = Arrangement.SpaceBetween,
                                                    verticalAlignment = Alignment.CenterVertically
                                                ) {
                                                    Text(
                                                        "⚠ ${rec.errorMessage ?: "已中断"}",
                                                        style = MaterialTheme.typography.labelSmall,
                                                        color = Color(0xFFF59E0B),
                                                        modifier = Modifier.weight(1f),
                                                        maxLines = 1,
                                                        overflow = TextOverflow.Ellipsis
                                                    )
                                                    val srv = profiles.firstOrNull { it.id == rec.serverId }
                                                    if (srv != null) {
                                                        TextButton(onClick = {
                                                            val stub = RelayMessage(
                                                                id = rec.messageId,
                                                                type = if (rec.isImage) "image" else "file",
                                                                text = "",
                                                                fileName = rec.fileName,
                                                                fileSize = rec.totalBytes,
                                                                mimeType = rec.mimeType,
                                                                width = 0,
                                                                height = 0,
                                                                hasThumb = false,
                                                                deviceName = "",
                                                                pinned = false,
                                                                createdAt = ""
                                                            )
                                                            client.downloads.startDownload(srv, stub)
                                                        }) { Text("继续下载") }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
