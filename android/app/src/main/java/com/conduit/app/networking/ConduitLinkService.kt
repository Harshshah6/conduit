package com.conduit.app.networking

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.IBinder
import android.os.StatFs
import androidx.core.app.NotificationCompat
import com.conduit.app.MainActivity
import com.conduit.app.calls.AndroidCallManager
import com.conduit.app.camera.CameraStreamController
import com.conduit.app.clipboard.AndroidClipboardManager
import com.conduit.app.clipboard.ClipboardTrampolineActivity
import com.conduit.app.files.AndroidFileTransferManager
import com.conduit.app.media.AndroidMediaSessionManager
import com.conduit.app.messages.AndroidSmsManager
import com.conduit.app.messages.SmsSyncBridge
import com.conduit.app.mirror.ScreenMirrorController
import com.conduit.app.notifications.NotificationSyncBridge
import com.conduit.app.photos.AndroidPhotoLibraryManager
import com.conduit.app.security.DeviceIdentityManager
import com.conduit.app.security.LocalDeviceIdentity
import com.conduit.app.security.TrustedMacStore
import com.conduit.app.security.X509CertificateGenerator
import com.conduit.core.protocol.CallActionPayload
import com.conduit.core.protocol.CameraControlPayload
import com.conduit.core.protocol.CameraStartReqPayload
import com.conduit.core.protocol.CameraSwitchLensPayload
import com.conduit.core.protocol.ClipboardSyncPayload
import com.conduit.core.protocol.ConduitCodec
import com.conduit.core.protocol.ConduitEnvelope
import com.conduit.core.protocol.ConduitFrame
import com.conduit.core.protocol.ConduitFrameDecoder
import com.conduit.core.protocol.ConduitFrameType
import com.conduit.core.protocol.ConduitMessageType
import com.conduit.core.protocol.ConduitProtocolConstants
import com.conduit.core.protocol.DeviceStatusPayload
import com.conduit.core.protocol.FileTransferAcceptPayload
import com.conduit.core.protocol.FileTransferCompletePayload
import com.conduit.core.protocol.FileTransferControlPayload
import com.conduit.core.protocol.FileTransferOfferPayload
import com.conduit.core.protocol.FilesListReqPayload
import com.conduit.core.protocol.MediaControlPayload
import com.conduit.core.protocol.MessagesIncomingPayload
import com.conduit.core.protocol.MessagesSendReqPayload
import com.conduit.core.protocol.MessagesThreadDetailReqPayload
import com.conduit.core.protocol.MessagesThreadsReqPayload
import com.conduit.core.protocol.MirrorStartReqPayload
import com.conduit.core.protocol.NotificationActionReqPayload
import com.conduit.core.protocol.NotificationDismissPayload
import com.conduit.core.protocol.NotificationFilterSyncPayload
import com.conduit.core.protocol.NotificationIconReqPayload
import com.conduit.core.protocol.NotificationIconRespPayload
import com.conduit.core.protocol.NotificationPostPayload
import com.conduit.core.protocol.NotificationRemovedPayload
import com.conduit.core.protocol.PhotosQueryReqPayload
import com.conduit.core.protocol.PhotosThumbReqPayload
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
import java.util.concurrent.Executors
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

        @Volatile
        var activeService: ConduitLinkService? = null
            private set

        private val pendingClipboardTexts = mutableListOf<String>()
        private val pendingFileUris = mutableListOf<Uri>()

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

        fun pushClipboardNow(context: Context, force: Boolean = true): Boolean {
            val svc = activeService ?: run {
                start(context)
                return false
            }
            return svc.clipboardManager.readAndSendCurrentClipboard(force = force)
        }

        fun setClipboardForegroundActive(active: Boolean) {
            activeService?.clipboardManager?.setForegroundListening(active)
        }

        fun sendFilesToMac(uris: List<Uri>) {
            val svc = activeService
            if (svc != null && ConduitLinkStateHolder.linkState.value is AndroidLinkState.Connected) {
                svc.fileTransferManager.sendUrisToMac(uris)
            } else {
                synchronized(pendingFileUris) { pendingFileUris.addAll(uris) }
            }
        }

        fun sendSharedClipboard(text: String?, imageUri: Uri?) {
            val svc = activeService
            if (svc != null && ConduitLinkStateHolder.linkState.value is AndroidLinkState.Connected) {
                svc.clipboardManager.sendSharedTextOrImage(text, imageUri)
            } else if (!text.isNullOrBlank()) {
                synchronized(pendingClipboardTexts) { pendingClipboardTexts.add(text) }
            } else if (imageUri != null) {
                synchronized(pendingFileUris) { pendingFileUris.add(imageUri) }
            }
        }
    }

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private lateinit var identityManager: DeviceIdentityManager
    private lateinit var trustedMacStore: TrustedMacStore
    private lateinit var identity: LocalDeviceIdentity
    lateinit var fileTransferManager: AndroidFileTransferManager
        private set
    lateinit var clipboardManager: AndroidClipboardManager
        private set
    lateinit var photoLibraryManager: AndroidPhotoLibraryManager
        private set
    lateinit var smsManager: AndroidSmsManager
        private set
    lateinit var mediaSessionManager: AndroidMediaSessionManager
        private set
    lateinit var callManager: AndroidCallManager
        private set

    private var outgoingSeq: UInt = 1u

    private var nsdManager: NsdManager? = null
    private var registrationListener: NsdManager.RegistrationListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var tlsServerSocket: SSLServerSocket? = null
    private var activeCloseable: AutoCloseable? = null
    private val writeLock = Any()
    private val frameWriteExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "ConduitFrameWriter").apply { isDaemon = true }
    }
    @Volatile
    private var activeOutputStream: OutputStream? = null

    override fun onCreate() {
        super.onCreate()
        activeService = this
        identityManager = DeviceIdentityManager(applicationContext)
        trustedMacStore = TrustedMacStore(applicationContext)
        identity = identityManager.loadOrCreateIdentity()
        nsdManager = getSystemService(Context.NSD_SERVICE) as? NsdManager

        fileTransferManager = AndroidFileTransferManager(applicationContext, serviceScope) { frame ->
            sendFrameSafe(frame)
        }
        clipboardManager = AndroidClipboardManager(applicationContext) { frame ->
            sendFrameSafe(frame)
        }
        photoLibraryManager = AndroidPhotoLibraryManager(applicationContext)
        smsManager = AndroidSmsManager(applicationContext)
        mediaSessionManager = AndroidMediaSessionManager(applicationContext) { state ->
            sendPhaseEnvelope(ConduitMessageType.MEDIA_STATE, state, streamId = 1u)
        }
        callManager = AndroidCallManager(applicationContext) { state ->
            sendPhaseEnvelope(ConduitMessageType.CALLS_STATE, state, streamId = 1u)
        }
        CameraStreamController.frameSink = { frame -> sendFrameSafe(frame) }
        CameraStreamController.startResponseSink = { resp ->
            sendPhaseEnvelope(ConduitMessageType.CAMERA_START_RESP, resp, streamId = 0u)
        }
        ScreenMirrorController.frameSink = { frame -> sendFrameSafe(frame) }
        ScreenMirrorController.startResponseSink = { resp ->
            sendPhaseEnvelope(ConduitMessageType.MIRROR_START_RESP, resp, streamId = 0u)
        }

        mediaSessionManager.startObserving()
        callManager.startObserving()

        NotificationSyncBridge.transportSink = object : NotificationSyncBridge.TransportSink {
            override fun onNotificationPosted(payload: NotificationPostPayload) {
                sendPhaseEnvelope(ConduitMessageType.NOTIFICATIONS_POST, payload, streamId = 1u)
            }

            override fun onNotificationRemoved(payload: NotificationRemovedPayload) {
                sendPhaseEnvelope(ConduitMessageType.NOTIFICATIONS_REMOVED, payload, streamId = 1u)
            }

            override fun onFilterSyncUpdated(payload: NotificationFilterSyncPayload) {
                sendPhaseEnvelope(ConduitMessageType.NOTIFICATIONS_FILTER_SYNC, payload, streamId = 0u)
            }

            override fun onIconResponse(payload: NotificationIconRespPayload) {
                sendPhaseEnvelope(ConduitMessageType.NOTIFICATIONS_ICON_RESP, payload, streamId = 0u)
            }
        }
        SmsSyncBridge.onIncomingSms = { payload ->
            sendPhaseEnvelope(ConduitMessageType.MESSAGES_INCOMING, payload, streamId = 1u)
        }

        createNotificationChannel()
        startForegroundWithType("Listening for paired Macs")

        startTLSServer()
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
        if (activeService === this) {
            activeService = null
        }
        NotificationSyncBridge.transportSink = null
        SmsSyncBridge.onIncomingSms = null
        ScreenMirrorController.frameSink = null
        ScreenMirrorController.startResponseSink = null
        ScreenMirrorController.stopMirroring(applicationContext)
        CameraStreamController.frameSink = null
        CameraStreamController.startResponseSink = null
        CameraStreamController.stop(applicationContext)
        mediaSessionManager.stopObserving()
        callManager.stopObserving()
        runCatching { registrationListener?.let { nsdManager?.unregisterService(it) } }
        runCatching { discoveryListener?.let { nsdManager?.stopServiceDiscovery(it) } }
        runCatching { tlsServerSocket?.close() }
        runCatching { activeCloseable?.close() }
        ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Disconnected)
        frameWriteExecutor.shutdownNow()
        serviceScope.cancel()
    }

    private fun sendFrameSafe(frame: ConduitFrame) {
        val bytes = frame.encode()
        if (frameWriteExecutor.isShutdown) return
        runCatching {
            frameWriteExecutor.execute {
                synchronized(writeLock) {
                    val out = activeOutputStream ?: return@synchronized
                    runCatching {
                        out.write(bytes)
                        out.flush()
                    }
                }
            }
        }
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
        val clipIntent = PendingIntent.getActivity(
            this,
            2,
            Intent(this, ClipboardTrampolineActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            },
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
            .addAction(0, "Send Clipboard", clipIntent)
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
                val server = runCatching {
                    (ctx.serverSocketFactory.createServerSocket() as SSLServerSocket).apply {
                        reuseAddress = true
                        bind(InetSocketAddress(ConduitProtocolConstants.DEFAULT_PORT))
                        needClientAuth = true
                    }
                }.getOrElse {
                    (ctx.serverSocketFactory.createServerSocket(0) as SSLServerSocket).apply {
                        needClientAuth = true
                    }
                }
                tlsServerSocket = server
                val port = server.localPort
                ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Listening(port))
                registerNSDService(port)

                while (isActive && !server.isClosed) {
                    val client = server.accept() as SSLSocket
                    val transport = if (client.inetAddress?.isLoopbackAddress == true) {
                        TransportKind.USB_ADB
                    } else {
                        TransportKind.WIFI
                    }
                    launch {
                        handleSessionStreams(
                            closeable = client,
                            input = client.inputStream,
                            output = client.outputStream,
                            transport = transport,
                            isOutbound = false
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

    private fun connectOutboundToMac(name: String, host: String, port: Int) {
        serviceScope.launch {
            ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Connecting(name))
            if (trustedMacStore.allDevices().isEmpty()) {
                ConduitLinkStateHolder.updateLinkState(
                    AndroidLinkState.Error("No paired Macs yet. Scan the Mac's QR code first.")
                )
                return@launch
            }
            runCatching {
                val ctx = createMutualTLSContext()
                val socket = ctx.socketFactory.createSocket() as SSLSocket
                socket.connect(InetSocketAddress(host, port), 5_000)
                socket.startHandshake()
                handleSessionStreams(
                    closeable = socket,
                    input = socket.inputStream,
                    output = socket.outputStream,
                    transport = TransportKind.WIFI,
                    isOutbound = true
                )
            }.onFailure { err ->
                ConduitLinkStateHolder.updateLinkState(
                    AndroidLinkState.Error(err.message ?: "Connection failed")
                )
            }
        }
    }

    private fun handleSessionStreams(
        closeable: AutoCloseable,
        input: InputStream,
        output: OutputStream,
        transport: TransportKind,
        isOutbound: Boolean
    ) {
        activeCloseable?.let { runCatching { it.close() } }
        activeCloseable = closeable
        activeOutputStream = output

        val deviceName = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
        val featurePerms = mapOf(
            "notifications" to NotificationSyncBridge.isNotificationAccessEnabled(applicationContext),
            "photos" to photoLibraryManager.hasMediaPermission(),
            "sms" to smsManager.hasReadSmsPermission(),
            "smsSend" to smsManager.hasSendSmsPermission(),
            "contacts" to smsManager.hasContactsPermission(),
            "phoneState" to callManager.hasPhoneStatePermission(),
            "answerCalls" to callManager.hasAnswerPermission(),
            "camera" to CameraStreamController.hasCameraPermission(applicationContext)
        )
        val hello = SessionHelloPayload(
            deviceId = identity.deviceId,
            deviceName = deviceName,
            platform = "android",
            osVersion = Build.VERSION.RELEASE ?: Build.VERSION.SDK_INT.toString(),
            appVersion = "0.4.0",
            transport = transport,
            capabilities = listOf(
                "files.chunked",
                "clipboard.v1",
                "notifications.v1",
                "photos.mediastore",
                "messages.sms",
                "mirror.h264",
                "media.session",
                "calls.telecom",
                "camera.stream"
            ),
            featurePermissions = featurePerms
        )
        val decoder = ConduitFrameDecoder()
        val buffer = ByteArray(65_536)
        var seqOut = 1u

        try {
            if (closeable is SSLSocket) {
                closeable.startHandshake()
            }
            writeEncoded(
                output,
                ConduitCodec.encodeFrame(
                    ConduitEnvelope(type = ConduitMessageType.SESSION_HELLO, payload = hello),
                    streamId = 0u,
                    sequenceNo = 0u
                )
            )

            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                decoder.append(buffer, 0, read)
                while (true) {
                    val frame = decoder.nextFrame() ?: break
                    when (frame.frameType) {
                        ConduitFrameType.HEARTBEAT -> {
                            if (frame.payload.decodeToString() == "PING") {
                                writeEncoded(
                                    output,
                                    ConduitFrame(
                                        frameType = ConduitFrameType.HEARTBEAT,
                                        streamId = 0u,
                                        sequenceNo = seqOut++,
                                        payload = "PONG".encodeToByteArray()
                                    )
                                )
                            }
                        }
                        ConduitFrameType.FILE_CHUNK -> {
                            fileTransferManager.handleIncomingChunk(frame)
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
                                    writeEncoded(
                                        output,
                                        ConduitCodec.encodeFrame(
                                            ConduitEnvelope(
                                                type = ConduitMessageType.SESSION_HELLO_ACK,
                                                replyTo = header.id,
                                                payload = ack
                                            ),
                                            streamId = 0u,
                                            sequenceNo = seqOut++
                                        )
                                    )
                                    sendDeviceStatus(output, seqOut++)
                                }
                                ConduitMessageType.SESSION_HELLO_ACK -> {
                                    val ack = ConduitCodec.decodePayload<SessionHelloAckPayload>(header)
                                    onAuthenticatedSession(ack.deviceName, ack.deviceId, transport)
                                    sendDeviceStatus(output, seqOut++)
                                }
                                ConduitMessageType.SESSION_UNPAIR -> {
                                    val current = ConduitLinkStateHolder.linkState.value
                                    if (current is AndroidLinkState.Connected) {
                                        trustedMacStore.remove(current.macDeviceId)
                                    }
                                    return
                                }
                                ConduitMessageType.FILES_LIST_REQ -> {
                                    val req = ConduitCodec.decodePayload<FilesListReqPayload>(header)
                                    val resp = fileTransferManager.listDirectory(req.path)
                                    writeEncoded(
                                        output,
                                        ConduitCodec.encodeFrame(
                                            ConduitEnvelope(
                                                type = ConduitMessageType.FILES_LIST_RESP,
                                                replyTo = header.id,
                                                payload = resp
                                            ),
                                            streamId = 0u,
                                            sequenceNo = seqOut++
                                        )
                                    )
                                }
                                ConduitMessageType.FILES_TRANSFER_OFFER -> {
                                    val offer = ConduitCodec.decodePayload<FileTransferOfferPayload>(header)
                                    fileTransferManager.handleTransferOffer(offer)
                                }
                                ConduitMessageType.FILES_TRANSFER_ACCEPT -> {
                                    val accept = ConduitCodec.decodePayload<FileTransferAcceptPayload>(header)
                                    fileTransferManager.handleTransferAccept(accept)
                                }
                                ConduitMessageType.FILES_TRANSFER_COMPLETE -> {
                                    val complete = ConduitCodec.decodePayload<FileTransferCompletePayload>(header)
                                    fileTransferManager.handleTransferComplete(complete)
                                }
                                ConduitMessageType.FILES_TRANSFER_CONTROL -> {
                                    val ctrl = ConduitCodec.decodePayload<FileTransferControlPayload>(header)
                                    fileTransferManager.handleTransferControl(ctrl)
                                }
                                ConduitMessageType.CLIPBOARD_SYNC -> {
                                    val clip = ConduitCodec.decodePayload<ClipboardSyncPayload>(header)
                                    clipboardManager.handleIncomingClipboard(clip)
                                }
                                ConduitMessageType.NOTIFICATIONS_DISMISS -> {
                                    val req = ConduitCodec.decodePayload<NotificationDismissPayload>(header)
                                    NotificationSyncBridge.handleDismiss(req.notifKey)
                                }
                                ConduitMessageType.NOTIFICATIONS_ACTION -> {
                                    val req = ConduitCodec.decodePayload<NotificationActionReqPayload>(header)
                                    NotificationSyncBridge.handleAction(req)
                                }
                                ConduitMessageType.NOTIFICATIONS_ICON_REQ -> {
                                    val req = ConduitCodec.decodePayload<NotificationIconReqPayload>(header)
                                    serviceScope.launch(Dispatchers.IO) {
                                        NotificationSyncBridge.handleIconRequest(applicationContext, req)
                                    }
                                }
                                ConduitMessageType.NOTIFICATIONS_FILTER_SYNC -> {
                                    val req = ConduitCodec.decodePayload<NotificationFilterSyncPayload>(header)
                                    NotificationSyncBridge.applyRemoteFilterSync(applicationContext, req)
                                }
                                ConduitMessageType.PHOTOS_QUERY_REQ -> {
                                    val req = ConduitCodec.decodePayload<PhotosQueryReqPayload>(header)
                                    serviceScope.launch(Dispatchers.IO) {
                                        val resp = photoLibraryManager.queryMedia(req)
                                        sendPhaseEnvelope(
                                            ConduitMessageType.PHOTOS_QUERY_RESP,
                                            resp,
                                            replyTo = header.id,
                                            streamId = 0u
                                        )
                                    }
                                }
                                ConduitMessageType.PHOTOS_THUMB_REQ -> {
                                    val req = ConduitCodec.decodePayload<PhotosThumbReqPayload>(header)
                                    serviceScope.launch(Dispatchers.IO) {
                                        val resp = photoLibraryManager.generateThumbnails(req)
                                        sendPhaseEnvelope(
                                            ConduitMessageType.PHOTOS_THUMB_RESP,
                                            resp,
                                            replyTo = header.id,
                                            streamId = 0u
                                        )
                                    }
                                }
                                ConduitMessageType.MESSAGES_THREADS_REQ -> {
                                    val req = ConduitCodec.decodePayload<MessagesThreadsReqPayload>(header)
                                    serviceScope.launch(Dispatchers.IO) {
                                        val resp = smsManager.queryThreads(req)
                                        sendPhaseEnvelope(
                                            ConduitMessageType.MESSAGES_THREADS_RESP,
                                            resp,
                                            replyTo = header.id,
                                            streamId = 0u
                                        )
                                    }
                                }
                                ConduitMessageType.MESSAGES_THREAD_DETAIL_REQ -> {
                                    val req = ConduitCodec.decodePayload<MessagesThreadDetailReqPayload>(header)
                                    serviceScope.launch(Dispatchers.IO) {
                                        val resp = smsManager.queryThreadDetail(req)
                                        sendPhaseEnvelope(
                                            ConduitMessageType.MESSAGES_THREAD_DETAIL_RESP,
                                            resp,
                                            replyTo = header.id,
                                            streamId = 0u
                                        )
                                    }
                                }
                                ConduitMessageType.MESSAGES_SEND_REQ -> {
                                    val req = ConduitCodec.decodePayload<MessagesSendReqPayload>(header)
                                    serviceScope.launch(Dispatchers.IO) {
                                        val resp = smsManager.sendSms(req)
                                        sendPhaseEnvelope(
                                            ConduitMessageType.MESSAGES_SEND_RESP,
                                            resp,
                                            replyTo = header.id,
                                            streamId = 0u
                                        )
                                    }
                                }
                                ConduitMessageType.MIRROR_START_REQ -> {
                                    val req = ConduitCodec.decodePayload<MirrorStartReqPayload>(header)
                                    ScreenMirrorController.requestStart(applicationContext, req)
                                }
                                ConduitMessageType.MIRROR_STOP -> {
                                    ScreenMirrorController.stopMirroring(applicationContext)
                                }
                                ConduitMessageType.MEDIA_CONTROL -> {
                                    val ctrl = ConduitCodec.decodePayload<MediaControlPayload>(header)
                                    mediaSessionManager.handleControl(ctrl)
                                }
                                ConduitMessageType.CALLS_ACTION -> {
                                    val act = ConduitCodec.decodePayload<CallActionPayload>(header)
                                    callManager.handleAction(act)
                                }
                                ConduitMessageType.CAMERA_START_REQ -> {
                                    val req = ConduitCodec.decodePayload<CameraStartReqPayload>(header)
                                    CameraStreamController.requestStart(applicationContext, req)
                                }
                                ConduitMessageType.CAMERA_SWITCH_LENS -> {
                                    val req = ConduitCodec.decodePayload<CameraSwitchLensPayload>(header)
                                    CameraStreamController.switchLens(applicationContext, req.lens)
                                }
                                ConduitMessageType.CAMERA_CONTROL -> {
                                    val ctrl = ConduitCodec.decodePayload<CameraControlPayload>(header)
                                    CameraStreamController.applyControl(ctrl)
                                }
                                ConduitMessageType.CAMERA_STOP -> {
                                    CameraStreamController.stop(applicationContext)
                                }
                            }
                        }
                        else -> Unit
                    }
                }
            }
        } catch (err: Exception) {
            if (isOutbound || ConduitLinkStateHolder.linkState.value is AndroidLinkState.Connected) {
                val message = err.message ?: "TLS session error"
                ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Error(message))
            }
        } finally {
            if (activeOutputStream === output) {
                activeOutputStream = null
                ScreenMirrorController.stopMirroring(applicationContext)
                CameraStreamController.stop(applicationContext)
            }
            runCatching { closeable.close() }
            if (ConduitLinkStateHolder.linkState.value is AndroidLinkState.Connected) {
                val port = tlsServerSocket?.localPort
                if (port != null && tlsServerSocket?.isClosed == false) {
                    ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Listening(port))
                } else {
                    ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Disconnected)
                }
                updateNotification("Disconnected — Tap to reconnect")
            }
        }
    }

    private fun writeEncoded(output: OutputStream, frame: ConduitFrame) {
        val bytes = frame.encode()
        synchronized(writeLock) {
            output.write(bytes)
            output.flush()
        }
    }

    private inline fun <reified T> sendPhaseEnvelope(
        type: String,
        payload: T,
        replyTo: String? = null,
        streamId: UInt = 0u
    ) {
        val frame = ConduitCodec.encodeFrame(
            ConduitEnvelope(type = type, replyTo = replyTo, payload = payload),
            streamId = streamId,
            sequenceNo = outgoingSeq++
        )
        sendFrameSafe(frame)
    }

    private fun onAuthenticatedSession(macName: String, macId: String, transport: TransportKind) {
        trustedMacStore.updateLastConnected(macId)
        ConduitLinkStateHolder.updateLinkState(AndroidLinkState.Connected(macName, macId, transport))
        updateNotification("Connected to $macName")
        serviceScope.launch {
            NotificationSyncBridge.pushCurrentNotificationsAndFilters(applicationContext)
            mediaSessionManager.refreshSessions()
            callManager.publishCurrentState()
        }

        val queuedTexts = synchronized(pendingClipboardTexts) {
            pendingClipboardTexts.toList().also { pendingClipboardTexts.clear() }
        }
        for (txt in queuedTexts) {
            clipboardManager.sendSharedTextOrImage(txt, null)
        }
        val queuedUris = synchronized(pendingFileUris) {
            pendingFileUris.toList().also { pendingFileUris.clear() }
        }
        if (queuedUris.isNotEmpty()) {
            fileTransferManager.sendUrisToMac(queuedUris)
        }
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
        writeEncoded(
            output,
            ConduitCodec.encodeFrame(
                ConduitEnvelope(type = ConduitMessageType.DEVICE_STATUS, payload = status),
                streamId = 0u,
                sequenceNo = seq
            )
        )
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
