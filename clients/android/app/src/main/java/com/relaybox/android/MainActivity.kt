package com.relaybox.android

import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.foundation.isSystemInDarkTheme
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import com.relaybox.android.core.RelayBoxClient
import com.relaybox.android.core.ServerProfile
import com.relaybox.android.ui.RelayBoxScreen

class MainActivity : ComponentActivity() {
    private lateinit var client: RelayBoxClient

    private val qrLauncher = registerForActivityResult(ScanContract()) { result ->
        val raw = result.contents ?: return@registerForActivityResult
        val parsed = ServerProfile.parsePairingUri(raw)
        if (parsed != null) {
            client.addOrUpdateProfile(parsed)
            Toast.makeText(this, "已配对：${parsed.name}", Toast.LENGTH_SHORT).show()
        } else {
            Toast.makeText(this, "无法识别的配对二维码", Toast.LENGTH_SHORT).show()
        }
    }

    private val mediaPickerLauncher = registerForActivityResult(
        ActivityResultContracts.PickMultipleVisualMedia(10)
    ) { uris ->
        if (uris.isNotEmpty()) {
            client.uploadUris(uris) { count ->
                if (count > 0) Toast.makeText(this, "已发送 $count 项媒体", Toast.LENGTH_SHORT).show()
            }
        }
    }

    private val filePickerLauncher = registerForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isNotEmpty()) {
            client.uploadUris(uris) { count ->
                if (count > 0) Toast.makeText(this, "已上传 $count 个文件", Toast.LENGTH_SHORT).show()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        client = RelayBoxClient(applicationContext)
        handlePairingIntent(intent)
        client.start()

        setContent {
            MaterialTheme(
                colorScheme = if (isSystemInDarkTheme()) darkColorScheme() else lightColorScheme()
            ) {
                RelayBoxScreen(
                    client = client,
                    onScanQr = {
                        val opts = ScanOptions().apply {
                            setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                            setPrompt("扫描 RelayBox 服务端配对二维码")
                            setBeepEnabled(false)
                            setOrientationLocked(true)
                        }
                        qrLauncher.launch(opts)
                    },
                    onPickMedia = {
                        mediaPickerLauncher.launch(
                            PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)
                        )
                    },
                    onPickFiles = {
                        filePickerLauncher.launch(arrayOf("*/*"))
                    }
                )
            }
        }
    }

    override fun onResume() {
        super.onResume()
        client.refreshConnection()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handlePairingIntent(intent)
    }

    override fun onDestroy() {
        super.onDestroy()
        client.stop()
    }

    private fun handlePairingIntent(intent: Intent?) {
        val data = intent?.dataString ?: return
        ServerProfile.parsePairingUri(data)?.let {
            client.addOrUpdateProfile(it)
            Toast.makeText(this, "已配对：${it.name}", Toast.LENGTH_SHORT).show()
        }
    }
}
