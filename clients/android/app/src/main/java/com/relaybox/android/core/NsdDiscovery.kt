package com.relaybox.android.core

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import java.nio.charset.StandardCharsets

data class DiscoveredServer(
    val serverId: String,
    val name: String,
    val host: String,
    val port: Int
)

class NsdDiscovery(context: Context) {
    private val nsdManager = context.applicationContext.getSystemService(Context.NSD_SERVICE) as NsdManager
    private var listener: NsdManager.DiscoveryListener? = null

    fun start(onDiscover: (DiscoveredServer) -> Unit) {
        stop()
        val discListener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) { stop() }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onServiceLost(service: NsdServiceInfo) {}

            override fun onServiceFound(service: NsdServiceInfo) {
                if (!service.serviceType.contains("_relaybox._tcp")) return
                @Suppress("DEPRECATION")
                nsdManager.resolveService(service, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
                    override fun onServiceResolved(info: NsdServiceInfo) {
                        val host = info.host?.hostAddress ?: return
                        val port = info.port
                        if (port <= 0) return
                        val attrs = info.attributes
                        val id = attrs["id"]?.let { String(it, StandardCharsets.UTF_8) } ?: return
                        val name = attrs["name"]?.let { String(it, StandardCharsets.UTF_8) } ?: host
                        if (id.isNotBlank()) {
                            onDiscover(DiscoveredServer(id, name, host, port))
                        }
                    }
                })
            }
        }
        listener = discListener
        runCatching {
            nsdManager.discoverServices("_relaybox._tcp.", NsdManager.PROTOCOL_DNS_SD, discListener)
        }
    }

    fun stop() {
        listener?.let {
            runCatching { nsdManager.stopServiceDiscovery(it) }
        }
        listener = null
    }
}
