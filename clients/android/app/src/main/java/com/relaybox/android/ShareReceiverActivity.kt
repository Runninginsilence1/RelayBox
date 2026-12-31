package com.relaybox.android

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.relaybox.android.core.RelayBoxClient
import kotlinx.coroutines.delay

/**
 * Handles Android system Share Sheet (ACTION_SEND / ACTION_SEND_MULTIPLE) for text, URLs,
 * images, videos, and arbitrary files — automatically routing to whichever Home/Office
 * RelayBox server is reachable on the current LAN.
 */
class ShareReceiverActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val client = RelayBoxClient(applicationContext)

        setContent {
            MaterialTheme(
                colorScheme = if (isSystemInDarkTheme()) darkColorScheme() else lightColorScheme()
            ) {
                var status by remember { mutableStateOf("正在检测当前局域网 RelayBox 服务端...") }
                var done by remember { mutableStateOf(false) }
                var error by remember { mutableStateOf(false) }

                LaunchedEffect(Unit) {
                    val profiles = client.store.loadProfiles()
                    if (profiles.isEmpty()) {
                        error = true
                        status = "请先打开 RelayBox 主应用扫码配置服务端"
                        return@LaunchedEffect
                    }
                    val server = client.api.findReachableServer(profiles)
                    if (server == null) {
                        error = true
                        status = "当前局域网未检测到可用的 RelayBox 服务端"
                        return@LaunchedEffect
                    }

                    status = "正在发送到「${server.name}」..."
                    var sent = 0

                    when (intent?.action) {
                        Intent.ACTION_SEND -> {
                            val streamUri = getParcelableUri(intent, Intent.EXTRA_STREAM)
                            val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)
                            if (streamUri != null) {
                                val (name, mime) = client.queryMeta(streamUri)
                                runCatching {
                                    client.api.uploadUri(
                                        contentResolver, server, streamUri, name, mime,
                                        caption = sharedText.orEmpty(),
                                        deviceName = client.deviceName
                                    )
                                }.onSuccess { sent++ }
                            } else if (!sharedText.isNullOrBlank()) {
                                runCatching {
                                    client.api.sendText(server, sharedText, client.deviceName)
                                }.onSuccess { sent++ }
                            }
                        }
                        Intent.ACTION_SEND_MULTIPLE -> {
                            val uris = getParcelableUriList(intent, Intent.EXTRA_STREAM)
                            for (uri in uris) {
                                val (name, mime) = client.queryMeta(uri)
                                runCatching {
                                    client.api.uploadUri(
                                        contentResolver, server, uri, name, mime,
                                        deviceName = client.deviceName
                                    )
                                }.onSuccess { sent++ }
                            }
                        }
                    }

                    if (sent > 0) {
                        done = true
                        status = "已发送 $sent 项到「${server.name}」"
                        delay(800)
                        finish()
                    } else {
                        error = true
                        status = "未能读取或上传分享的内容"
                    }
                }

                Surface(modifier = Modifier.fillMaxSize()) {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(32.dp),
                        verticalArrangement = Arrangement.Center,
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        if (!done && !error) {
                            CircularProgressIndicator()
                            Spacer(Modifier.height(16.dp))
                        }
                        Text(status, style = MaterialTheme.typography.titleMedium)
                        if (error || done) {
                            Spacer(Modifier.height(20.dp))
                            Button(onClick = { finish() }) { Text("关闭") }
                        }
                    }
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun getParcelableUri(intent: Intent, key: String): Uri? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(key, Uri::class.java)
        } else {
            intent.getParcelableExtra(key)
        }
    }

    @Suppress("DEPRECATION")
    private fun getParcelableUriList(intent: Intent, key: String): List<Uri> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableArrayListExtra(key, Uri::class.java) ?: emptyList()
        } else {
            intent.getParcelableArrayListExtra<Uri>(key) ?: emptyList()
        }
    }
}
