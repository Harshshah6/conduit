package com.conduit.app.networking

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.LocalServerSocket
import android.net.LocalSocket
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.IBinder
import android.os.StatFs
import androidx.core.app.NotificationCompat
import com.conduit.app.MainActivity
import com.conduit.app.security.DeviceIdentityManager
import com.conduit.app.security.LocalDeviceIdentity
import com.conduit.app.security.TrustedMacDevice
import com.conduit.app.security.TrustedMacStore
import com.conduit.app.security.X509CertificateGenerator
import com.conduit.core.protocol.ConduitCodec
import com.conduit.core.protocol.ConduitEnvelope
import com.conduit.core.protocol.ConduitFrame
import com.conduit.core.protocol.ConduitFrameDecoder
import com.conduit.core.protocol.ConduitFrameType
import com.conduit.core.protocol.ConduitMessageType
import com.conduit.core.protocol.ConduitProtocolConstants
import com.conduit.core.protocol.DeviceStatusPayload
import com.conduit.core.protocol.SessionHelloAckPayload
import com.conduit.core.protocol.SessionHelloPayload
import com.conduit.core.protocol.TransportKind
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.security.Principal
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.UUID
import javax.net.ssl.KeyManager
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import javax.net.ssl.TrustManager
import javax.net.ssl.X509ExtendedKeyManager
import javax.net.ssl.X509TrustManager

data class DiscoveredMacPeer(
    val serviceName: String,
    val host: String?,
    val port: Int
)

sealed class AndroidLinkState {
    data object Disconnected : AndroidLinkState()
    data class Listening(val port: Int) : AndroidLinkState()
    data class Connecting(val targetName: String) : AndroidLinkState()
    data class Connected(
        val macName: String,
        val macDeviceId: String,
        val transport: TransportKind
    ) : AndroidLinkState()
    data class Error(val message: String) : AndroidLinkState()
}

object ConduitLinkStateHolder {
    private val _linkState = MutableStateFlow<AndroidLinkState>(AndroidLinkState.Disconnected)
    val linkState: StateFlow<AndroidLinkState> = _linkState.asStateFlow()

    private val _discoveredMacs = MutableStateFlow<List<DiscoveredMacPeer>>(emptyList())
    val discoveredMacs: StateFlow<List<DiscoveredMacPeer>> = _discoveredMacs.asStateFlow()

    internal fun updateLinkState(state: AndroidLinkState) {
        _linkState.value = state
    }

    internal fun updateDiscoveredMacs(peers: List<DiscoveredMacPeer>) {
        _discoveredMacs.value = peers
    }
}

class ConduitLinkService : Service() {
    companion object {
        private const val CHANNEL_ID = "conduit_link_channel"
        private const val NOTIF_ID = 1001
        private const val ACTION_STOP = "com.conduit.app.ACTION_STOP_LINK"
        private const val ACTION_CONNECT_MAC = "com.conduit.app.ACTION_CONNECT_MAC"
        private const val EXTRA_HOST = "host"
        private const val EXTRA_PORT = "port"
        private const val EXTRA_NAME = "name"

        fun start(context: Context) {
            val intent = Intent(context, ConduitLinkService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun connectToMac(context: Context, name: String, host: String, port: Int) {
            val intent = Intent(context, ConduitLinkService::class.java).apply {
                action = ACTION_CONNECT_MAC
                putExtra(EXTRA_NAME, name)
                putExtra(EXTRA_HOST, host)
                putExtra(EXTRA_PORT, port)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }
    }

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private lateinit var identityManager: DeviceIdentityManager
    private lateinit var trustedMacStore: TrustedMacStore
    private lateinit var identity: LocalDeviceIdentity

    private var nsdManager: NsdManager? = null
    private var registrationListener: NsdManager.RegistrationListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var tlsServerSocket: SSLServerSocket? = null
    private var adbLocalServer: LocalServerSocket? = null
    private var activeCloseable: AutoCloseable? = null

    override fun onCreate() {
        super.onCreate()
        identityManager = DeviceIdentityManager(applicationContext)
        trustedMacStore = TrustedMacStore(applicationContext)
        identity = identityManager.loadOrCreateIdentity()
        nsdManager = getSystemService(Context.NSD_SERVICE) as? NsdManager

        createNotificationChannel()
        startForegroundWithType("Listening for paired Macs")

        startTLSServer()
        startADBLocalServer()
        startNSDDiscovery()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_CONNECT_MAC -> {
                val host = intent.getStringExtra(EXTRA_HOST)
                val port = intent.getIntExtra(EXTRA_PORT, ConduitProtocolConstants.DEFAULT_PORT)
                val name = intent.getStringExtra(EXTRA_NAME) ?: host.orEmpty()
                if (!host.isNullOrBlank()) {
                    connectOutboundToMac(name, host, port)
                }
            }
        }
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        super.onDestroy()
        runCatching { registrationListener?.let { nsdManager?.unregisterService(it) } }
        runCatching { discoveryListener?.let { nsdManager?.stopServiceDiscovery(it) } }
        runCatching { tlsServerSocket?.close() }
        runCatching { adbLocalServer?.close() }
        runCatching { activeCloseable?.close() }
        ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Disconnected)
        serviceScope.cancel()
    }

    private fun startForegroundWithType(statusText: String) {
        val notif = buildNotification(statusText)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIF_ID,
                notif,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
            )
        } else {
            startForeground(NOTIF_ID, notif)
        }
    }

    private fun buildNotification(statusText: String): Notification {
        val openIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE
        )
        val stopIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, ConduitLinkService::class.java).apply { action = ACTION_STOP },
            PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setContentTitle("Conduit Link Active")
            .setContentText(statusText)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(openIntent)
            .addAction(0, "Stop", stopIntent)
            .build()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val mgr = getSystemService(NotificationManager::class.java)
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Conduit Background Link",
                NotificationManager.IMPORTANCE_LOW
            )
            mgr.createNotificationChannel(channel)
        }
    }

    private fun createMutualTLSContext(): SSLContext {
        val keyManager = object : X509ExtendedKeyManager() {
            override fun getClientAliases(keyType: String?, issuers: Array<out Principal>?): Array<String> = arrayOf("conduit")
            override fun chooseClientAlias(keyType: Array<out String>?, issuers: Array<out Principal>?, socket: Socket?): String = "conduit"
            override fun getServerAliases(keyType: String?, issuers: Array<out Principal>?): Array<String> = arrayOf("conduit")
            override fun chooseServerAlias(keyType: String?, issuers: Array<out Principal>?, socket: Socket?): String = "conduit"
            override fun getCertificateChain(alias: String?): Array<X509Certificate> = arrayOf(identity.certificate)
            override fun getPrivateKey(alias: String?): PrivateKey = identity.privateKey
        }

        val trustManager = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = verifyPeer(chain)
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = verifyPeer(chain)
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()

            private fun verifyPeer(chain: Array<out X509Certificate>?) {
                val leaf = chain?.firstOrNull() ?: throw SecurityException("Missing peer certificate")
                val spkiHex = X509CertificateGenerator.spkiFingerprintHex(leaf)
                if (!trustedMacStore.isTrusted(spkiHex)) {
                    throw SecurityException("Untrusted Mac device: $spkiHex")
                }
            }
        }

        return SSLContext.getInstance("TLS").apply {
            init(arrayOf<KeyManager>(keyManager), arrayOf<TrustManager>(trustManager), SecureRandom())
        }
    }

    private fun startTLSServer() {
        serviceScope.launch {
            runCatching {
                val ctx = createMutualTLSContext()
                val server = (ctx.serverSocketFactory.createServerSocket(0) as SSLServerSocket).apply {
                    needClientAuth = true
                }
                tlsServerSocket = server
                val port = server.localPort
                ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Listening(port))
                registerNSDService(port)

                while (isActive && !server.isClosed) {
                    val client = server.accept() as SSLSocket
                    launch {
                        handleSessionStreams(
                            closeable = client,
                            input = client.inputStream,
                            output = client.outputStream,
                            transport = TransportKind.WIFI
                        )
                    }
                }
            }.onFailure { err ->
                if (isActive) {
                    ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Error(err.message ?: "TLS server failed"))
                }
            }
        }
    }

    private fun startADBLocalServer() {
        serviceScope.launch {
            runCatching {
                val server = LocalServerSocket("conduit_bridge")
                adbLocalServer = server
                val ctx = createMutualTLSContext()
                while (isActive) {
                    val localSocket: LocalSocket = server.accept()
                    launch {
                        // Layer TLS over the ADB-forwarded stream socket
                        val sslSocket = ctx.socketFactory.createSocket(
                            SocketAdapter(localSocket),
                            "127.0.0.1",
                            ConduitProtocolConstants.DEFAULT_PORT,
                            true
                        ) as SSLSocket
                        sslSocket.useClientMode = false
                        sslSocket.needClientAuth = true
                        sslSocket.startHandshake()
                        handleSessionStreams(
                            closeable = sslSocket,
                            input = sslSocket.inputStream,
                            output = sslSocket.outputStream,
                            transport = TransportKind.USB_ADB
                        )
                    }
                }
            }
        }
    }

    private fun connectOutboundToMac(name: String, host: String, port: Int) {
        serviceScope.launch {
            ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Connecting(name))
            runCatching {
                val ctx = createMutualTLSContext()
                val socket = ctx.socketFactory.createSocket() as SSLSocket
                socket.connect(InetSocketAddress(host, port), 5_000)
                socket.startHandshake()
                handleSessionStreams(
                    closeable = socket,
                    input = socket.inputStream,
                    output = socket.outputStream,
                    transport = TransportKind.WIFI
                )
            }.onFailure { err ->
                ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Error(err.message ?: "Connection failed"))
            }
        }
    }

    private fun handleSessionStreams(
        closeable: AutoCloseable,
        input: InputStream,
        output: OutputStream,
        transport: TransportKind
    ) {
        activeCloseable?.let { runCatching { it.close() } }
        activeCloseable = closeable

        val deviceName = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
        val hello = SessionHelloPayload(
            deviceId = identity.deviceId,
            deviceName = deviceName,
            platform = "android",
            osVersion = Build.VERSION.RELEASE ?: Build.VERSION.SDK_INT.toString(),
            appVersion = "0.1.0",
            transport = transport,
            capabilities = listOf("files.chunked", "clipboard.v1", "notifications.v1"),
            featurePermissions = emptyMap()
        )
        val helloFrame = ConduitCodec.encodeFrame(
            ConduitEnvelope(type = ConduitMessageType.SESSION_HELLO, payload = hello),
            streamId = 0u,
            sequenceNo = 0u
        )
        output.write(helloFrame.encode())
        output.flush()

        val decoder = ConduitFrameDecoder()
        val buffer = ByteArray(32_768)
        var seqOut = 1u

        try {
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                decoder.append(buffer, 0, read)
                while (true) {
                    val frame = decoder.nextFrame() ?: break
                    when (frame.frameType) {
                        ConduitFrameType.HEARTBEAT -> {
                            if (frame.payload.decodeToString() == "PING") {
                                val pong = ConduitFrame(
                                    frameType = ConduitFrameType.HEARTBEAT,
                                    streamId = 0u,
                                    sequenceNo = seqOut++,
                                    payload = "PONG".encodeToByteArray()
                                )
                                output.write(pong.encode())
                                output.flush()
                            }
                        }
                        ConduitFrameType.JSON_CONTROL -> {
                            val header = ConduitCodec.decodeHeader(frame.payload)
                            when (header.type) {
                                ConduitMessageType.SESSION_HELLO -> {
                                    val peerHello = ConduitCodec.decodePayload<SessionHelloPayload>(header)
                                    onAuthenticatedSession(peerHello.deviceName, peerHello.deviceId, transport)
                                    val ack = SessionHelloAckPayload(
                                        sessionId = UUID.randomUUID().toString(),
                                        deviceId = identity.deviceId,
                                        deviceName = deviceName,
                                        platform = "android",
                                        osVersion = Build.VERSION.RELEASE ?: Build.VERSION.SDK_INT.toString(),
                                        capabilities = hello.capabilities
                                    )
                                    output.write(
                                        ConduitCodec.encodeFrame(
                                            ConduitEnvelope(
                                                type = ConduitMessageType.SESSION_HELLO_ACK,
                                                replyTo = header.id,
                                                payload = ack
                                            ),
                                            streamId = 0u,
                                            sequenceNo = seqOut++
                                        ).encode()
                                    )
                                    sendDeviceStatus(output, seqOut++)
                                }
                                ConduitMessageType.SESSION_HELLO_ACK -> {
                                    val ack = ConduitCodec.decodePayload<SessionHelloAckPayload>(header)
                                    onAuthenticatedSession(ack.deviceName, ack.deviceId, transport)
                                    sendDeviceStatus(output, seqOut++)
                                }
                                ConduitMessageType.SESSION_UNPAIR -> {
                                    // Mac removed trust; drop locally too.
                                    val current = ConduitLinkStateHolder.linkState.value
                                    if (current is AndroidLinkState.Connected) {
                                        trustedMacStore.remove(current.macDeviceId)
                                    }
                                    return
                                }
                            }
                        }
                        else -> Unit
                    }
                }
            }
        } finally {
            runCatching { closeable.close() }
            ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Disconnected)
            updateNotification("Disconnected — Tap to reconnect")
        }
    }

    private fun onAuthenticatedSession(macName: String, macId: String, transport: TransportKind) {
        trustedMacStore.updateLastConnected(macId)
        ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Connected(macName, macId, transport))
        updateNotification("Connected to $macName")
    }

    private fun sendDeviceStatus(output: OutputStream, seq: UInt) {
        val bm = getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        val pct = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY).coerceIn(0, 100)
        val charging = bm.isCharging

        val stat = StatFs(Environment.getDataDirectory().path)
        val total = stat.totalBytes
        val free = stat.availableBytes

        val status = DeviceStatusPayload(
            batteryPercent = pct,
            isCharging = charging,
            storageFreeBytes = free,
            storageTotalBytes = total
        )
        val frame = ConduitCodec.encodeFrame(
            ConduitEnvelope(type = ConduitMessageType.DEVICE_STATUS, payload = status),
            streamId = 0u,
            sequenceNo = seq
        )
        output.write(frame.encode())
        output.flush()
    }

    private fun updateNotification(text: String) {
        val mgr = getSystemService(NotificationManager::class.java)
        mgr.notify(NOTIF_ID, buildNotification(text))
    }

    private fun registerNSDService(port: Int) {
        val serviceInfo = NsdServiceInfo().apply {
            serviceName = "${Build.MODEL}-${identity.shortFingerprint.take(6)}"
            serviceType = ConduitProtocolConstants.BONJOUR_SERVICE_TYPE
            this.port = port
            setAttribute("ver", "1")
            setAttribute("id", identity.shortFingerprint)
        }
        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(info: NsdServiceInfo) {}
            override fun onRegistrationFailed(info: NsdServiceInfo, errorCode: Int) {}
            override fun onServiceUnregistered(info: NsdServiceInfo) {}
            override fun onUnregistrationFailed(info: NsdServiceInfo, errorCode: Int) {}
        }
        registrationListener = listener
        runCatching { nsdManager?.registerService(serviceInfo, NsdManager.PROTOCOL_DNS_SD, listener) }
    }

    private fun startNSDDiscovery() {
        val peersMap = linkedMapOf<String, DiscoveredMacPeer>()
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (serviceInfo.serviceName.contains(identity.shortFingerprint.take(6))) return
                @Suppress("DEPRECATION")
                nsdManager?.resolveService(serviceInfo, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {}
                    override fun onServiceResolved(info: NsdServiceInfo) {
                        @Suppress("DEPRECATION")
                        val host = info.host?.hostAddress
                        peersMap[info.serviceName] = DiscoveredMacPeer(
                            serviceName = info.serviceName,
                            host = host,
                            port = info.port
                        )
                        ConduitLinkStateHolder.updateDiscoveredMacs(peersMap.values.toList())
                    }
                })
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                peersMap.remove(serviceInfo.serviceName)
                ConduitLinkStateHolder.updateDiscoveredMacs(peersMap.values.toList())
            }

            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }
        discoveryListener = listener
        runCatching {
            nsdManager?.discoverServices(
                ConduitProtocolConstants.BONJOUR_SERVICE_TYPE,
                NsdManager.PROTOCOL_DNS_SD,
                listener
            )
        }
    }
}

/** Wraps an Android [LocalSocket] in a minimal [Socket] adapter for SSLSocket layering over ADB. */
private class SocketAdapter(private val local: LocalSocket) : Socket() {
    override fun getInputStream(): InputStream = local.inputStream
    override fun getOutputStream(): OutputStream = local.outputStream
    override fun close() = local.close()
    override fun isConnected(): Boolean = local.isConnected
    override fun isClosed(): Boolean = false
}
