package com.conduit.app.security

import android.content.Context
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File

@Serializable
data class TrustedMacDevice(
    val deviceId: String,
    val displayName: String,
    val certificateDerBase64: String,
    val pairedAtMs: Long,
    val lastConnectedAtMs: Long? = null
)

class TrustedMacStore(private val context: Context) {
    private val json = Json { ignoreUnknownKeys = true; prettyPrint = false }
    private val file = File(context.filesDir, "trusted_macs.json")

    @Synchronized
    fun allDevices(): List<TrustedMacDevice> {
        if (!file.exists()) return emptyList()
        return runCatching {
            json.decodeFromString<List<TrustedMacDevice>>(file.readText())
                .sortedByDescending { it.lastConnectedAtMs ?: it.pairedAtMs }
        }.getOrDefault(emptyList())
    }

    @Synchronized
    fun isTrusted(deviceId: String): Boolean = allDevices().any { it.deviceId == deviceId }

    @Synchronized
    fun save(device: TrustedMacDevice) {
        val updated = allDevices().filterNot { it.deviceId == device.deviceId } + device
        file.writeText(json.encodeToString(updated))
    }

    @Synchronized
    fun remove(deviceId: String) {
        val updated = allDevices().filterNot { it.deviceId == deviceId }
        file.writeText(json.encodeToString(updated))
    }

    @Synchronized
    fun updateLastConnected(deviceId: String, timestampMs: Long = System.currentTimeMillis()) {
        val updated = allDevices().map {
            if (it.deviceId == deviceId) it.copy(lastConnectedAtMs = timestampMs) else it
        }
        file.writeText(json.encodeToString(updated))
    }
}
