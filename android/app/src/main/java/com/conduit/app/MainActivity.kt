package com.conduit.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.PowerManager
import android.provider.Settings
import android.util.Base64
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.*
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.conduit.app.clipboard.AndroidClipboardEntry
import com.conduit.app.clipboard.ClipboardStateHolder
import com.conduit.app.files.AndroidTransferRecord
import com.conduit.app.files.AndroidTransferStatus
import com.conduit.app.files.TransferStateHolder
import com.conduit.app.networking.AndroidLinkState
import com.conduit.app.networking.ConduitLinkService
import com.conduit.app.networking.ConduitLinkStateHolder
import com.conduit.app.networking.DiscoveredMacPeer
import com.conduit.app.notifications.NotificationSyncBridge
import com.conduit.app.photos.AndroidPhotoLibraryManager
import com.conduit.app.security.DeviceIdentityManager
import com.conduit.app.security.PairingClient
import com.conduit.app.security.PairingVerificationState
import com.conduit.app.security.TrustedMacDevice
import com.conduit.app.security.TrustedMacStore
import com.conduit.core.protocol.ClipboardContentKind
import com.conduit.core.protocol.FilesListRespPayload
import com.conduit.core.protocol.RemoteFileEntry
import com.conduit.core.protocol.TransferDirection
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        ConduitLinkService.start(applicationContext)
        handleShareIntent(intent)

        setContent {
            val darkTheme = isSystemInDarkTheme()
            val colorScheme = when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> {
                    val ctx = LocalContext.current
                    if (darkTheme) dynamicDarkColorScheme(ctx) else dynamicLightColorScheme(ctx)
                }
                darkTheme -> darkColorScheme()
                else -> lightColorScheme()
            }
            MaterialTheme(colorScheme = colorScheme) {
                ConduitRootScreen()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleShareIntent(intent)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        ConduitLinkService.setClipboardForegroundActive(hasFocus)
        if (hasFocus && ConduitLinkStateHolder.linkState.value is AndroidLinkState.Connected) {
            // Android 10+ allows reading primaryClip while focused; sync new clipboard items automatically.
            ConduitLinkService.pushClipboardNow(applicationContext, force = false)
        }
    }

    @Suppress("DEPRECATION")
    private fun handleShareIntent(intent: Intent?) {
        intent ?: return
        when (intent.action) {
            Intent.ACTION_SEND -> {
                val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)
                val streamUri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
                val isConnected = ConduitLinkStateHolder.linkState.value is AndroidLinkState.Connected
                if (!sharedText.isNullOrBlank()) {
                    ConduitLinkService.sendSharedClipboard(sharedText, null)
                    Toast.makeText(
                        this,
                        if (isConnected) "Sent shared text to Mac" else "Queued text — will send when connected to Mac",
                        Toast.LENGTH_SHORT
                    ).show()
                } else if (streamUri != null) {
                    val mime = contentResolver.getType(streamUri).orEmpty()
                    if (mime.startsWith("image/")) {
                        ConduitLinkService.sendSharedClipboard(null, streamUri)
                    } else {
                        ConduitLinkService.sendFilesToMac(listOf(streamUri))
                    }
                    Toast.makeText(
                        this,
                        if (isConnected) "Sending shared item to Mac" else "Queued — will send when connected to Mac",
                        Toast.LENGTH_SHORT
                    ).show()
                }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val uris = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
                }
                if (!uris.isNullOrEmpty()) {
                    ConduitLinkService.sendFilesToMac(uris)
                    Toast.makeText(this, "Sending ${uris.size} files to Mac", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }
}

private enum class AndroidTab(val label: String) {
    Home("Home"),
    Devices("Devices"),
    Files("Files"),
    Clipboard("Clip"),
    Notifications("Alerts"),
    Settings("Settings")
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ConduitRootScreen() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    val identityManager = remember { DeviceIdentityManager(context) }
    val trustedStore = remember { TrustedMacStore(context) }
    val pairingClient = remember { PairingClient(identityManager, trustedStore) }

    val localIdentity = remember { identityManager.loadOrCreateIdentity() }
    var trustedMacs by remember { mutableStateOf(trustedStore.allDevices()) }
    val linkState by ConduitLinkStateHolder.linkState.collectAsState()
    val discoveredMacs by ConduitLinkStateHolder.discoveredMacs.collectAsState()
    val transferRecords by TransferStateHolder.records.collectAsState()
    val clipboardEntries by ClipboardStateHolder.entries.collectAsState()
    val destTreeUri by TransferStateHolder.customDestinationTreeUri.collectAsState()

    var selectedTab by remember { mutableStateOf(AndroidTab.Home) }
    var showScanner by remember { mutableStateOf(false) }
    var manualUri by remember { mutableStateOf("") }
    var pairingState by remember { mutableStateOf<PairingVerificationState?>(null) }
    var pairingStatusMessage by remember { mutableStateOf<String?>(null) }
    var isPairingInProgress by remember { mutableStateOf(false) }
    var pairingErrorDialog by remember { mutableStateOf<String?>(null) }

    val cameraPermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) showScanner = true
        else pairingStatusMessage = "Camera permission is required to scan QR codes (you can also paste a pairing URI)."
    }

    val notificationPermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { }

    val filePickerLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isNotEmpty()) {
            for (u in uris) {
                runCatching {
                    context.contentResolver.takePersistableUriPermission(u, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            }
            ConduitLinkService.sendFilesToMac(uris)
            selectedTab = AndroidTab.Files
        }
    }

    val folderGrantLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocumentTree()
    ) { treeUri ->
        if (treeUri != null) {
            val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            runCatching {
                context.contentResolver.takePersistableUriPermission(treeUri, flags)
            }
            ConduitLinkService.activeService?.fileTransferManager?.setDestinationTreeUri(treeUri)
            Toast.makeText(context, "Folder granted for browsing & receiving files", Toast.LENGTH_SHORT).show()
        }
    }

    LaunchedEffect(Unit) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
    }

    fun startPairingWithUri(uri: String) {
        selectedTab = AndroidTab.Devices
        isPairingInProgress = true
        pairingErrorDialog = null
        scope.launch {
            pairingStatusMessage = "Connecting to Mac…"
            runCatching {
                val verification = pairingClient.initiatePairing(uri)
                isPairingInProgress = false
                pairingState = verification
                pairingStatusMessage = null
                val paired = pairingClient.awaitMacConfirmation(verification)
                trustedMacs = trustedStore.allDevices()
                pairingState = null
                pairingStatusMessage = "Paired with ${paired.displayName}"
            }.onFailure { err ->
                isPairingInProgress = false
                pairingState = null
                val msg = err.message ?: err.javaClass.simpleName
                pairingStatusMessage = "Pairing failed: $msg"
                pairingErrorDialog = msg
            }
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Conduit") },
                actions = {
                    IconButton(onClick = {
                        val hasCam = ContextCompat.checkSelfPermission(
                            context,
                            Manifest.permission.CAMERA
                        ) == PackageManager.PERMISSION_GRANTED
                        if (hasCam) showScanner = true
                        else cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
                    }) {
                        Icon(Icons.Default.QrCodeScanner, contentDescription = "Scan Mac QR")
                    }
                }
            )
        },
        bottomBar = {
            NavigationBar {
                AndroidTab.entries.forEach { tab ->
                    val icon = when (tab) {
                        AndroidTab.Home -> Icons.Default.Home
                        AndroidTab.Devices -> Icons.Default.Devices
                        AndroidTab.Files -> Icons.Default.Folder
                        AndroidTab.Clipboard -> Icons.Default.ContentPaste
                        AndroidTab.Notifications -> Icons.Default.Notifications
                        AndroidTab.Settings -> Icons.Default.Settings
                    }
                    NavigationBarItem(
                        selected = selectedTab == tab,
                        onClick = { selectedTab = tab },
                        icon = { Icon(icon, contentDescription = tab.label) },
                        label = {
                            Text(
                                tab.label,
                                maxLines = 1,
                                softWrap = false,
                                overflow = TextOverflow.Clip
                            )
                        }
                    )
                }
            }
        }
    ) { padding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
        ) {
            when (selectedTab) {
                AndroidTab.Home -> HomeTab(
                    linkState = linkState,
                    trustedCount = trustedMacs.size,
                    recentTransfers = transferRecords.take(3),
                    onGoToDevices = { selectedTab = AndroidTab.Devices },
                    onPickFiles = { filePickerLauncher.launch(arrayOf("*/*")) },
                    onPushClipboard = {
                        val ok = ConduitLinkService.pushClipboardNow(context)
                        Toast.makeText(
                            context,
                            if (ok) "Clipboard sent to Mac" else "Nothing new in clipboard (or not connected)",
                            Toast.LENGTH_SHORT
                        ).show()
                    }
                )
                AndroidTab.Devices -> DevicesTab(
                    linkState = linkState,
                    trustedMacs = trustedMacs,
                    discoveredMacs = discoveredMacs,
                    manualUri = manualUri,
                    onManualUriChange = { manualUri = it },
                    pairingStatusMessage = pairingStatusMessage,
                    onScanQR = {
                        val hasCam = ContextCompat.checkSelfPermission(
                            context,
                            Manifest.permission.CAMERA
                        ) == PackageManager.PERMISSION_GRANTED
                        if (hasCam) showScanner = true
                        else cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
                    },
                    onPairUri = { startPairingWithUri(manualUri) },
                    onConnectPeer = { peer ->
                        peer.host?.let { host ->
                            ConduitLinkService.connectToMac(context, peer.serviceName, host, peer.port)
                        }
                    },
                    onRemoveMac = { mac ->
                        trustedStore.remove(mac.deviceId)
                        trustedMacs = trustedStore.allDevices()
                    }
                )
                AndroidTab.Files -> FilesTab(
                    isConnected = linkState is AndroidLinkState.Connected,
                    records = transferRecords,
                    destTreeUri = destTreeUri,
                    onPickFiles = { filePickerLauncher.launch(arrayOf("*/*")) },
                    onSendUris = { uris -> ConduitLinkService.sendFilesToMac(uris) },
                    onGrantFolder = { folderGrantLauncher.launch(null) },
                    onClearHistory = { ConduitLinkService.activeService?.fileTransferManager?.clearHistory() }
                )
                AndroidTab.Clipboard -> ClipboardTab(
                    isConnected = linkState is AndroidLinkState.Connected,
                    entries = clipboardEntries,
                    onSendCurrentClipboard = {
                        val ok = ConduitLinkService.pushClipboardNow(context)
                        Toast.makeText(
                            context,
                            if (ok) "Clipboard sent to Mac" else "Clipboard is empty or restricted",
                            Toast.LENGTH_SHORT
                        ).show()
                    },
                    onTogglePin = { id -> ConduitLinkService.activeService?.clipboardManager?.togglePin(id) },
                    onCopyLocal = { entry ->
                        ConduitLinkService.activeService?.clipboardManager?.writeToAndroidClipboard(entry)
                        Toast.makeText(context, "Copied to Android clipboard", Toast.LENGTH_SHORT).show()
                    },
                    onPushEntry = { entry ->
                        ConduitLinkService.activeService?.clipboardManager?.sendEntry(entry)
                        Toast.makeText(context, "Sent to Mac", Toast.LENGTH_SHORT).show()
                    },
                    onClearUnpinned = { ConduitLinkService.activeService?.clipboardManager?.clearUnpinned() }
                )
                AndroidTab.Notifications -> NotificationsTab()
                AndroidTab.Settings -> SettingsTab(localDeviceId = localIdentity.deviceId)
            }
        }
    }

    if (showScanner) {
        AlertDialog(
            onDismissRequest = { showScanner = false },
            title = { Text("Scan Mac QR Code") },
            text = {
                QRScannerPreview(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(300.dp),
                    onQRCodeScanned = { uri ->
                        showScanner = false
                        startPairingWithUri(uri)
                    }
                )
            },
            confirmButton = {
                TextButton(onClick = { showScanner = false }) { Text("Cancel") }
            }
        )
    }

    if (isPairingInProgress) {
        AlertDialog(
            onDismissRequest = { },
            title = { Text("Pairing with Mac") },
            text = {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    CircularProgressIndicator(modifier = Modifier.size(28.dp))
                    Text("Connecting to Mac over local network…")
                }
            },
            confirmButton = {
                TextButton(onClick = { isPairingInProgress = false }) { Text("Hide") }
            }
        )
    }

    pairingErrorDialog?.let { errorMsg ->
        AlertDialog(
            onDismissRequest = { pairingErrorDialog = null },
            title = { Text("Pairing Failed") },
            text = { Text(errorMsg) },
            confirmButton = {
                TextButton(onClick = { pairingErrorDialog = null }) { Text("OK") }
            }
        )
    }

    pairingState?.let { state ->
        AlertDialog(
            onDismissRequest = { },
            title = { Text("Confirm Pairing Code") },
            text = {
                Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
                    Text("Verify this 6-digit code matches the confirmation dialog on your Mac:")
                    Spacer(Modifier.height(12.dp))
                    Text(
                        text = "${state.sasCode.take(3)} ${state.sasCode.takeLast(3)}",
                        style = MaterialTheme.typography.headlineLarge.copy(
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.Bold
                        )
                    )
                    Spacer(Modifier.height(8.dp))
                    Text("Waiting for you to click Confirm on Mac…", style = MaterialTheme.typography.bodySmall)
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    runCatching { state.socket.close() }
                    pairingState = null
                }) { Text("Cancel") }
            }
        )
    }
}

@Composable
private fun HomeTab(
    linkState: AndroidLinkState,
    trustedCount: Int,
    recentTransfers: List<AndroidTransferRecord>,
    onGoToDevices: () -> Unit,
    onPickFiles: () -> Unit,
    onPushClipboard: () -> Unit
) {
    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        item {
            ElevatedCard(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text("Link Status", style = MaterialTheme.typography.labelLarge)
                    when (linkState) {
                        is AndroidLinkState.Connected -> {
                            Text("Connected to ${linkState.macName}", style = MaterialTheme.typography.titleMedium)
                            Text("Transport: ${linkState.transport.name} • mTLS 1.3 Verified", style = MaterialTheme.typography.bodySmall)
                        }
                        is AndroidLinkState.Listening -> {
                            Text("Ready & Listening (Port ${linkState.port})", style = MaterialTheme.typography.titleMedium)
                            Text("$trustedCount paired Mac(s) • Waiting on Wi-Fi or USB", style = MaterialTheme.typography.bodySmall)
                        }
                        is AndroidLinkState.Connecting -> {
                            Text("Connecting to ${linkState.targetName}…", style = MaterialTheme.typography.titleMedium)
                        }
                        is AndroidLinkState.Error -> {
                            Text("Connection Error", style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.error)
                            Text(linkState.message, style = MaterialTheme.typography.bodySmall)
                        }
                        AndroidLinkState.Disconnected -> {
                            Text("Disconnected", style = MaterialTheme.typography.titleMedium)
                        }
                    }
                    Spacer(Modifier.height(4.dp))
                    Button(onClick = onGoToDevices) {
                        Text(if (trustedCount == 0) "Pair a Mac" else "Manage Macs")
                    }
                }
            }
        }

        item {
            Text("Quick Actions", style = MaterialTheme.typography.titleMedium)
            Spacer(Modifier.height(8.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                FilledTonalButton(
                    onClick = onPickFiles,
                    enabled = linkState is AndroidLinkState.Connected,
                    modifier = Modifier.weight(1f)
                ) {
                    Icon(Icons.Default.UploadFile, contentDescription = null)
                    Spacer(Modifier.width(6.dp))
                    Text("Send Files")
                }
                FilledTonalButton(
                    onClick = onPushClipboard,
                    enabled = linkState is AndroidLinkState.Connected,
                    modifier = Modifier.weight(1f)
                ) {
                    Icon(Icons.Default.ContentPasteGo, contentDescription = null)
                    Spacer(Modifier.width(6.dp))
                    Text("Send Clipboard")
                }
            }
        }

        if (recentTransfers.isNotEmpty()) {
            item { Text("Recent Transfers", style = MaterialTheme.typography.titleMedium) }
            items(recentTransfers, key = { it.transferId }) { rec ->
                TransferRowCard(rec)
            }
        }
    }
}

@Composable
private fun FilesTab(
    isConnected: Boolean,
    records: List<AndroidTransferRecord>,
    destTreeUri: String?,
    onPickFiles: () -> Unit,
    onSendUris: (List<Uri>) -> Unit,
    onGrantFolder: () -> Unit,
    onClearHistory: () -> Unit
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val scope = rememberCoroutineScope()
    val fallbackManager = remember {
        com.conduit.app.files.AndroidFileTransferManager(context.applicationContext, scope) {}
    }
    fun activeFileManager() = ConduitLinkService.activeService?.fileTransferManager ?: fallbackManager

    var subMode by remember { mutableStateOf(0) } // 0 = Browse Storage, 1 = Transfers
    var currentPath by remember { mutableStateOf("") }
    var listing by remember { mutableStateOf<FilesListRespPayload?>(null) }
    var isLoadingDir by remember { mutableStateOf(false) }
    var selectedPaths by remember { mutableStateOf(setOf<String>()) }
    var allFilesGranted by remember { mutableStateOf(activeFileManager().hasAllFilesAccess()) }

    fun loadDir(path: String) {
        currentPath = path
        selectedPaths = emptySet()
        isLoadingDir = true
        scope.launch {
            val resp = withContext(Dispatchers.IO) {
                activeFileManager().listDirectory(path)
            }
            listing = resp
            isLoadingDir = false
        }
    }

    LaunchedEffect(Unit) {
        loadDir("")
    }

    DisposableEffect(lifecycleOwner) {
        val obs = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                allFilesGranted = activeFileManager().hasAllFilesAccess()
                loadDir(currentPath)
            }
        }
        lifecycleOwner.lifecycle.addObserver(obs)
        onDispose { lifecycleOwner.lifecycle.removeObserver(obs) }
    }

    fun navigateUp() {
        val cur = currentPath
        when {
            cur.isBlank() -> Unit
            cur.startsWith("mediastore://tree/") -> {
                val rel = cur.removePrefix("mediastore://tree/").trim('/')
                if (rel.isEmpty()) loadDir("")
                else {
                    val parent = rel.substringBeforeLast('/', "")
                    loadDir(if (parent.isEmpty()) "mediastore://tree/" else "mediastore://tree/$parent")
                }
            }
            cur.startsWith("mediastore://") || cur.startsWith("saf://") -> loadDir("")
            cur.startsWith("file://") -> {
                val fsPath = cur.removePrefix("file://")
                @Suppress("DEPRECATION")
                val sdRoot = Environment.getExternalStorageDirectory().absolutePath
                if (fsPath == sdRoot || fsPath == "/sdcard") loadDir("")
                else {
                    val parent = fsPath.substringBeforeLast('/', "")
                    loadDir(if (parent.length <= 1) "" else "file://$parent")
                }
            }
            else -> loadDir("")
        }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        SingleChoiceSegmentedButtonRow(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 10.dp)
        ) {
            SegmentedButton(
                selected = subMode == 0,
                onClick = { subMode = 0 },
                shape = SegmentedButtonDefaults.itemShape(index = 0, count = 2)
            ) {
                Text("Browse Storage")
            }
            SegmentedButton(
                selected = subMode == 1,
                onClick = { subMode = 1 },
                shape = SegmentedButtonDefaults.itemShape(index = 1, count = 2)
            ) {
                Text("Transfers (${records.size})")
            }
        }

        if (subMode == 0) {
            LazyColumn(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                item {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Button(onClick = onPickFiles, enabled = isConnected) {
                            Icon(Icons.Default.UploadFile, contentDescription = null)
                            Spacer(Modifier.width(6.dp))
                            Text("Pick Files")
                        }
                        OutlinedButton(onClick = onGrantFolder) {
                            Icon(Icons.Default.CreateNewFolder, contentDescription = null)
                            Spacer(Modifier.width(6.dp))
                            Text("Grant Folder")
                        }
                        if (BuildConfig.IS_DIRECT_FLAVOR && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && !allFilesGranted) {
                            OutlinedButton(onClick = {
                                runCatching {
                                    context.startActivity(
                                        Intent(
                                            Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                            Uri.fromParts("package", context.packageName, null)
                                        )
                                    )
                                }
                            }) {
                                Text("All Files")
                            }
                        }
                    }
                }

                item {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        if (currentPath.isNotBlank()) {
                            IconButton(onClick = { navigateUp() }) {
                                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Up")
                            }
                        }
                        Text(
                            text = currentPath.ifBlank { "Android Storage Root" },
                            style = MaterialTheme.typography.titleSmall,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                        IconButton(onClick = { loadDir(currentPath) }) {
                            Icon(Icons.Default.Refresh, contentDescription = "Refresh")
                        }
                    }
                }

                if (selectedPaths.isNotEmpty()) {
                    item {
                        Button(
                            onClick = {
                                val uris = selectedPaths.mapNotNull { p ->
                                    when {
                                        p.startsWith("content://") -> Uri.parse(p)
                                        p.startsWith("file://") -> Uri.fromFile(java.io.File(p.removePrefix("file://")))
                                        else -> null
                                    }
                                }
                                if (uris.isNotEmpty()) {
                                    onSendUris(uris)
                                    selectedPaths = emptySet()
                                    subMode = 1
                                    Toast.makeText(context, "Sending ${uris.size} item(s) to Mac", Toast.LENGTH_SHORT).show()
                                }
                            },
                            enabled = isConnected,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Icon(Icons.AutoMirrored.Filled.Send, contentDescription = null)
                            Spacer(Modifier.width(8.dp))
                            Text(if (isConnected) "Send Selected (${selectedPaths.size}) to Mac" else "Connect to Mac to Send")
                        }
                    }
                }

                listing?.notice?.let { msg ->
                    item {
                        OutlinedCard(modifier = Modifier.fillMaxWidth()) {
                            Text(msg, modifier = Modifier.padding(10.dp), style = MaterialTheme.typography.bodySmall)
                        }
                    }
                }

                if (isLoadingDir) {
                    item {
                        LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                    }
                } else {
                    val entries = listing?.entries.orEmpty()
                    if (entries.isEmpty()) {
                        item {
                            Text("Folder is empty.", style = MaterialTheme.typography.bodySmall)
                        }
                    } else {
                        items(entries, key = { it.path }) { entry ->
                            LocalStorageEntryRow(
                                entry = entry,
                                isSelected = selectedPaths.contains(entry.path),
                                onOpenDir = { loadDir(entry.path) },
                                onToggleSelect = {
                                    selectedPaths = if (selectedPaths.contains(entry.path)) {
                                        selectedPaths - entry.path
                                    } else {
                                        selectedPaths + entry.path
                                    }
                                }
                            )
                        }
                    }
                }
                item { Spacer(Modifier.height(16.dp)) }
            }
        } else {
            LazyColumn(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 16.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                item {
                    Text(
                        text = if (destTreeUri != null) {
                            "Receiving folder: Granted SAF tree"
                        } else {
                            "Receiving folder: Downloads/Conduit (or browsed folder)"
                        },
                        style = MaterialTheme.typography.bodySmall
                    )
                }

                item {
                    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                        Text("Transfer History", style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
                        if (records.isNotEmpty()) {
                            TextButton(onClick = onClearHistory) { Text("Clear") }
                        }
                    }
                }

                if (records.isEmpty()) {
                    item {
                        Text("No transfers yet. Browse storage above or drag files in Conduit on Mac.", style = MaterialTheme.typography.bodySmall)
                    }
                } else {
                    items(records, key = { it.transferId }) { rec ->
                        TransferRowCard(rec)
                    }
                }
                item { Spacer(Modifier.height(16.dp)) }
            }
        }
    }
}

@Composable
private fun LocalStorageEntryRow(
    entry: RemoteFileEntry,
    isSelected: Boolean,
    onOpenDir: () -> Unit,
    onToggleSelect: () -> Unit
) {
    OutlinedCard(
        modifier = Modifier
            .fillMaxWidth()
            .clickable {
                if (entry.isDir) onOpenDir() else onToggleSelect()
            }
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(
                imageVector = if (entry.isDir) Icons.Default.Folder else Icons.Default.InsertDriveFile,
                contentDescription = null,
                tint = if (entry.isDir) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.secondary
            )
            Spacer(Modifier.width(10.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(entry.name, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (!entry.isDir) {
                    Text(formatBytes(entry.sizeBytes), style = MaterialTheme.typography.bodySmall)
                }
            }
            if (entry.isDir) {
                Icon(Icons.Default.ChevronRight, contentDescription = null)
            } else {
                Checkbox(checked = isSelected, onCheckedChange = { onToggleSelect() })
            }
        }
    }
}

@Composable
private fun TransferRowCard(rec: AndroidTransferRecord) {
    val isDone = rec.status == AndroidTransferStatus.COMPLETED
    val isFailed = rec.status == AndroidTransferStatus.FAILED
    OutlinedCard(modifier = Modifier.fillMaxWidth()) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    imageVector = when {
                        isDone -> Icons.Default.CheckCircle
                        isFailed -> Icons.Default.ErrorOutline
                        rec.direction == TransferDirection.UPLOAD -> Icons.Default.ArrowUpward
                        else -> Icons.Default.ArrowDownward
                    },
                    contentDescription = null,
                    tint = when {
                        isDone -> MaterialTheme.colorScheme.primary
                        isFailed -> MaterialTheme.colorScheme.error
                        else -> MaterialTheme.colorScheme.secondary
                    }
                )
                Spacer(Modifier.width(8.dp))
                Text(rec.fileName, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                if (isDone && rec.sha256 != null) {
                    Text("SHA-256 ✓", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
                }
            }
            if (rec.status == AndroidTransferStatus.TRANSFERRING || rec.status == AndroidTransferStatus.QUEUED) {
                val progress = if (rec.totalBytes > 0) (rec.bytesTransferred.toFloat() / rec.totalBytes.toFloat()).coerceIn(0f, 1f) else 0f
                LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth())
            }
            Text(
                text = "${rec.status.name.lowercase().replaceFirstChar { it.uppercase() }} • ${formatBytes(rec.bytesTransferred)} / ${formatBytes(rec.totalBytes)}",
                style = MaterialTheme.typography.bodySmall,
                color = if (isFailed) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant
            )
            if (rec.errorMessage != null) {
                Text(rec.errorMessage, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
            }
        }
    }
}

@Composable
private fun ClipboardTab(
    isConnected: Boolean,
    entries: List<AndroidClipboardEntry>,
    onSendCurrentClipboard: () -> Unit,
    onTogglePin: (String) -> Unit,
    onCopyLocal: (AndroidClipboardEntry) -> Unit,
    onPushEntry: (AndroidClipboardEntry) -> Unit,
    onClearUnpinned: () -> Unit
) {
    var query by remember { mutableStateOf("") }
    val filtered = remember(entries, query) {
        if (query.isBlank()) entries
        else entries.filter { (it.text ?: "").contains(query, ignoreCase = true) || it.sourceDeviceName.contains(query, ignoreCase = true) }
    }

    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Button(onClick = onSendCurrentClipboard, enabled = isConnected) {
                    Icon(Icons.Default.ContentPasteGo, contentDescription = null)
                    Spacer(Modifier.width(8.dp))
                    Text("Send Clipboard to Mac")
                }
                if (entries.isNotEmpty()) {
                    TextButton(onClick = onClearUnpinned) { Text("Clear") }
                }
            }
        }

        item {
            Text(
                "Android 10+ restricts silent background clipboard reads. Conduit auto-syncs whenever you open/return to Conduit, or via the Quick Settings tile, notification action, and Share Sheet.",
                style = MaterialTheme.typography.bodySmall
            )
        }

        item {
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                label = { Text("Search clipboard history") },
                modifier = Modifier.fillMaxWidth(),
                singleLine = true
            )
        }

        if (filtered.isEmpty()) {
            item { Text("No clipboard history yet.", style = MaterialTheme.typography.bodySmall) }
        } else {
            items(filtered, key = { it.itemId }) { entry ->
                OutlinedCard(modifier = Modifier.fillMaxWidth()) {
                    Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        if (entry.kind == ClipboardContentKind.IMAGE && !entry.imageBase64.isNullOrEmpty()) {
                            val bmp = remember(entry.contentHash) {
                                runCatching {
                                    val bytes = Base64.decode(entry.imageBase64, Base64.DEFAULT)
                                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
                                }.getOrNull()
                            }
                            if (bmp != null) {
                                Image(
                                    bitmap = bmp,
                                    contentDescription = "Clipboard image",
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .heightIn(max = 180.dp),
                                    contentScale = ContentScale.Fit
                                )
                            } else {
                                Text("[Image ${entry.mimeType}]", style = MaterialTheme.typography.bodyMedium)
                            }
                        } else {
                            Text(
                                text = entry.text.orEmpty(),
                                maxLines = 4,
                                overflow = TextOverflow.Ellipsis,
                                style = MaterialTheme.typography.bodyMedium
                            )
                        }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(entry.sourceDeviceName, style = MaterialTheme.typography.labelSmall, modifier = Modifier.weight(1f))
                            IconButton(onClick = { onTogglePin(entry.itemId) }) {
                                Icon(
                                    imageVector = if (entry.isPinned) Icons.Default.PushPin else Icons.Default.BookmarkBorder,
                                    contentDescription = "Pin"
                                )
                            }
                            IconButton(onClick = { onCopyLocal(entry) }) {
                                Icon(Icons.Default.ContentCopy, contentDescription = "Copy")
                            }
                            if (isConnected) {
                                IconButton(onClick = { onPushEntry(entry) }) {
                                    Icon(Icons.AutoMirrored.Filled.Send, contentDescription = "Send to Mac")
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun DevicesTab(
    linkState: AndroidLinkState,
    trustedMacs: List<TrustedMacDevice>,
    discoveredMacs: List<DiscoveredMacPeer>,
    manualUri: String,
    onManualUriChange: (String) -> Unit,
    pairingStatusMessage: String?,
    onScanQR: () -> Unit,
    onPairUri: () -> Unit,
    onConnectPeer: (DiscoveredMacPeer) -> Unit,
    onRemoveMac: (TrustedMacDevice) -> Unit
) {
    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = onScanQR) {
                    Icon(Icons.Default.QrCodeScanner, contentDescription = null)
                    Spacer(Modifier.width(8.dp))
                    Text("Scan Mac QR Code")
                }
            }
        }

        item {
            when (linkState) {
                is AndroidLinkState.Connected -> Text(
                    "Connected to ${linkState.macName} (${linkState.transport.name})",
                    color = MaterialTheme.colorScheme.primary,
                    style = MaterialTheme.typography.bodyMedium
                )
                is AndroidLinkState.Connecting -> Text(
                    "Connecting to ${linkState.targetName}…",
                    style = MaterialTheme.typography.bodyMedium
                )
                is AndroidLinkState.Error -> Text(
                    "Connection error: ${linkState.message}",
                    color = MaterialTheme.colorScheme.error,
                    style = MaterialTheme.typography.bodyMedium
                )
                else -> Unit
            }
        }

        if (pairingStatusMessage != null) {
            item {
                Text(pairingStatusMessage, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.primary)
            }
        }

        item {
            OutlinedTextField(
                value = manualUri,
                onValueChange = onManualUriChange,
                label = { Text("Manual Pairing URI (conduit://pair?...)") },
                modifier = Modifier.fillMaxWidth(),
                singleLine = true,
                trailingIcon = {
                    TextButton(onClick = onPairUri, enabled = manualUri.startsWith("conduit://pair")) {
                        Text("Pair")
                    }
                }
            )
        }

        item { Text("Paired Macs", style = MaterialTheme.typography.titleMedium) }
        if (trustedMacs.isEmpty()) {
            item { Text("No paired Macs yet.", style = MaterialTheme.typography.bodySmall) }
        } else {
            items(trustedMacs, key = { it.deviceId }) { mac ->
                OutlinedCard(modifier = Modifier.fillMaxWidth()) {
                    Row(modifier = Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(mac.displayName, style = MaterialTheme.typography.titleSmall)
                            Text("ID: ${mac.deviceId.take(16)}…", style = MaterialTheme.typography.bodySmall)
                        }
                        TextButton(onClick = { onRemoveMac(mac) }) { Text("Forget") }
                    }
                }
            }
        }

        item {
            Spacer(Modifier.height(4.dp))
            Text("Nearby on Wi-Fi", style = MaterialTheme.typography.titleMedium)
        }
        if (discoveredMacs.isEmpty()) {
            item { Text("Scanning local network (_conduit._tcp)…", style = MaterialTheme.typography.bodySmall) }
        } else {
            items(discoveredMacs, key = { it.serviceName }) { peer ->
                OutlinedCard(modifier = Modifier.fillMaxWidth()) {
                    Row(modifier = Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(peer.serviceName, style = MaterialTheme.typography.titleSmall)
                            Text("${peer.host ?: "resolving"}:${peer.port}", style = MaterialTheme.typography.bodySmall)
                        }
                        if (trustedMacs.isEmpty()) {
                            OutlinedButton(onClick = onScanQR) { Text("Pair (QR)") }
                        } else {
                            Button(onClick = { onConnectPeer(peer) }, enabled = peer.host != null) { Text("Connect") }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun NotificationsTab() {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    var accessEnabled by remember { mutableStateOf(NotificationSyncBridge.isNotificationAccessEnabled(context)) }
    val listenerConnected by NotificationSyncBridge.listenerConnected.collectAsState()
    val mirroredCount by NotificationSyncBridge.mirroredCount.collectAsState()
    val appFilters by NotificationSyncBridge.appFilters.collectAsState()
    val syncOngoing by NotificationSyncBridge.syncOngoing.collectAsState()

    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                accessEnabled = NotificationSyncBridge.isNotificationAccessEnabled(context)
                NotificationSyncBridge.refreshAppFilters(context)
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    LaunchedEffect(Unit) {
        NotificationSyncBridge.refreshAppFilters(context)
    }

    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        item {
            Text("Notification Mirroring", style = MaterialTheme.typography.titleMedium)
        }
        item {
            OutlinedCard(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text("Notification Listener Access", style = MaterialTheme.typography.titleSmall)
                            Text(
                                when {
                                    listenerConnected -> "Active ($mirroredCount forwarded)"
                                    accessEnabled -> "Permitted — waiting for service bind"
                                    else -> "Disabled — grant Notification Access to mirror alerts & inline replies"
                                },
                                style = MaterialTheme.typography.bodySmall
                            )
                        }
                        Button(onClick = { NotificationSyncBridge.openNotificationAccessSettings(context) }) {
                            Text(if (accessEnabled) "Settings" else "Grant")
                        }
                    }
                    HorizontalDivider()
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text("Sync ongoing notifications", style = MaterialTheme.typography.bodyMedium)
                            Text("Include persistent media/progress notifications", style = MaterialTheme.typography.bodySmall)
                        }
                        Switch(
                            checked = syncOngoing,
                            onCheckedChange = { NotificationSyncBridge.setSyncOngoing(context, it) }
                        )
                    }
                }
            }
        }
        item {
            Text("Per-App Mirroring Filters", style = MaterialTheme.typography.titleSmall)
        }
        if (appFilters.isEmpty()) {
            item {
                OutlinedCard(modifier = Modifier.fillMaxWidth()) {
                    Text(
                        "Apps appear here as notifications arrive. Toggle switches to exclude sensitive apps.",
                        modifier = Modifier.padding(14.dp),
                        style = MaterialTheme.typography.bodySmall
                    )
                }
            }
        } else {
            items(appFilters, key = { it.packageName }) { app ->
                OutlinedCard(modifier = Modifier.fillMaxWidth()) {
                    Row(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(app.appName, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                            Text(app.packageName, style = MaterialTheme.typography.labelSmall)
                        }
                        Switch(
                            checked = !app.excluded,
                            onCheckedChange = { enabled ->
                                NotificationSyncBridge.setPackageExcluded(context, app.packageName, excluded = !enabled)
                            }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun SettingsTab(localDeviceId: String) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val pm = remember { context.getSystemService(PowerManager::class.java) }
    val photoManager = remember { AndroidPhotoLibraryManager(context) }

    var ignoringBattery by remember { mutableStateOf(pm?.isIgnoringBatteryOptimizations(context.packageName) ?: false) }
    var notifAccessGranted by remember { mutableStateOf(NotificationSyncBridge.isNotificationAccessEnabled(context)) }
    var mediaGranted by remember { mutableStateOf(photoManager.hasMediaPermission()) }
    var contactsGranted by remember {
        mutableStateOf(ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED)
    }
    var smsGranted by remember {
        mutableStateOf(
            BuildConfig.IS_DIRECT_FLAVOR &&
                ContextCompat.checkSelfPermission(context, Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED &&
                ContextCompat.checkSelfPermission(context, Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED
        )
    }
    var phoneGranted by remember {
        mutableStateOf(
            ContextCompat.checkSelfPermission(context, Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED &&
                ContextCompat.checkSelfPermission(context, Manifest.permission.ANSWER_PHONE_CALLS) == PackageManager.PERMISSION_GRANTED
        )
    }

    val refreshPermissions = {
        ignoringBattery = pm?.isIgnoringBatteryOptimizations(context.packageName) ?: false
        notifAccessGranted = NotificationSyncBridge.isNotificationAccessEnabled(context)
        mediaGranted = photoManager.hasMediaPermission()
        contactsGranted = ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED
        smsGranted = BuildConfig.IS_DIRECT_FLAVOR &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED
        phoneGranted = ContextCompat.checkSelfPermission(context, Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.ANSWER_PHONE_CALLS) == PackageManager.PERMISSION_GRANTED
    }

    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) refreshPermissions()
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    val permissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) {
        refreshPermissions()
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text("Device Identity & Diagnostics", style = MaterialTheme.typography.titleMedium)
        OutlinedCard(modifier = Modifier.fillMaxWidth()) {
            Column(modifier = Modifier.padding(12.dp)) {
                Text("Local SPKI Fingerprint", style = MaterialTheme.typography.labelMedium)
                Text(localDeviceId, style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace)
            }
        }
        OutlinedCard(modifier = Modifier.fillMaxWidth()) {
            Row(modifier = Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Battery Optimization", style = MaterialTheme.typography.titleSmall)
                    Text(
                        if (ignoringBattery) "Unrestricted (recommended)" else "Optimized — OEM may kill link in background",
                        style = MaterialTheme.typography.bodySmall
                    )
                }
                TextButton(onClick = {
                    runCatching { context.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) }
                }) { Text("Configure") }
            }
        }

        Text("Integration Permissions", style = MaterialTheme.typography.titleMedium)
        OutlinedCard(modifier = Modifier.fillMaxWidth()) {
            Row(modifier = Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Notification Access", style = MaterialTheme.typography.titleSmall)
                    Text(
                        if (notifAccessGranted) "Enabled — notifications & replies sync to Mac" else "Required for Notification Mirroring",
                        style = MaterialTheme.typography.bodySmall
                    )
                }
                TextButton(onClick = { NotificationSyncBridge.openNotificationAccessSettings(context) }) {
                    Text(if (notifAccessGranted) "Open" else "Enable")
                }
            }
        }

        OutlinedCard(modifier = Modifier.fillMaxWidth()) {
            Row(modifier = Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Photos & Videos", style = MaterialTheme.typography.titleSmall)
                    Text(
                        if (mediaGranted) "Granted — Mac Photos browser active" else "Grant Media access to browse Android photos on Mac",
                        style = MaterialTheme.typography.bodySmall
                    )
                }
                TextButton(onClick = {
                    val perms = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                        arrayOf(
                            Manifest.permission.READ_MEDIA_IMAGES,
                            Manifest.permission.READ_MEDIA_VIDEO,
                            Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED
                        )
                    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO)
                    } else {
                        arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
                    }
                    permissionLauncher.launch(perms)
                }) { Text(if (mediaGranted) "Granted" else "Grant") }
            }
        }

        OutlinedCard(modifier = Modifier.fillMaxWidth()) {
            Row(modifier = Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Contacts Lookup", style = MaterialTheme.typography.titleSmall)
                    Text(
                        if (contactsGranted) "Granted — resolves contact names in SMS & Calls" else "Optional — resolves phone numbers to contact names",
                        style = MaterialTheme.typography.bodySmall
                    )
                }
                TextButton(onClick = {
                    permissionLauncher.launch(arrayOf(Manifest.permission.READ_CONTACTS))
                }) { Text(if (contactsGranted) "Granted" else "Grant") }
            }
        }

        OutlinedCard(modifier = Modifier.fillMaxWidth()) {
            Row(modifier = Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("SMS Inbox & Replies", style = MaterialTheme.typography.titleSmall)
                    Text(
                        when {
                            !BuildConfig.IS_DIRECT_FLAVOR -> "Play build uses Notification Access inline replies; Direct APK enables full SMS inbox"
                            smsGranted -> "Granted — full SMS browsing & sending active"
                            else -> "Grant SMS permissions to browse & send SMS from Mac"
                        },
                        style = MaterialTheme.typography.bodySmall
                    )
                }
                if (BuildConfig.IS_DIRECT_FLAVOR) {
                    TextButton(onClick = {
                        permissionLauncher.launch(
                            arrayOf(
                                Manifest.permission.READ_SMS,
                                Manifest.permission.RECEIVE_SMS,
                                Manifest.permission.SEND_SMS,
                                Manifest.permission.READ_CONTACTS
                            )
                        )
                    }) { Text(if (smsGranted) "Granted" else "Grant") }
                }
            }
        }

        OutlinedCard(modifier = Modifier.fillMaxWidth()) {
            Row(modifier = Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Incoming Call Controls", style = MaterialTheme.typography.titleSmall)
                    Text(
                        if (phoneGranted) "Granted — caller alerts & answer/decline controls active" else "Grant Phone permissions for incoming call alerts & controls",
                        style = MaterialTheme.typography.bodySmall
                    )
                }
                TextButton(onClick = {
                    permissionLauncher.launch(
                        arrayOf(
                            Manifest.permission.READ_PHONE_STATE,
                            Manifest.permission.ANSWER_PHONE_CALLS,
                            Manifest.permission.READ_CONTACTS
                        )
                    )
                }) { Text(if (phoneGranted) "Granted" else "Grant") }
            }
        }

        if (BuildConfig.IS_DIRECT_FLAVOR && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            var allFiles by remember { mutableStateOf(Environment.isExternalStorageManager()) }
            DisposableEffect(lifecycleOwner) {
                val obs = LifecycleEventObserver { _, ev ->
                    if (ev == Lifecycle.Event.ON_RESUME) allFiles = Environment.isExternalStorageManager()
                }
                lifecycleOwner.lifecycle.addObserver(obs)
                onDispose { lifecycleOwner.lifecycle.removeObserver(obs) }
            }
            OutlinedCard(modifier = Modifier.fillMaxWidth()) {
                Row(modifier = Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text("All Files Access (/sdcard)", style = MaterialTheme.typography.titleSmall)
                        Text(
                            if (allFiles) "Granted — full Internal Storage browser active" else "Optional — browse every folder in /storage/emulated/0",
                            style = MaterialTheme.typography.bodySmall
                        )
                    }
                    TextButton(onClick = {
                        runCatching {
                            context.startActivity(
                                Intent(
                                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                    Uri.fromParts("package", context.packageName, null)
                                )
                            )
                        }
                    }) { Text(if (allFiles) "Granted" else "Configure") }
                }
            }
        }

        Text(
            "Distribution Flavor: ${if (BuildConfig.IS_DIRECT_FLAVOR) "Direct APK" else "Play-Compliant"}",
            style = MaterialTheme.typography.bodySmall
        )
    }
}

private fun formatBytes(bytes: Long): String {
    if (bytes < 1024) return "$bytes B"
    val kb = bytes / 1024.0
    if (kb < 1024) return "%.1f KB".format(kb)
    val mb = kb / 1024.0
    if (mb < 1024) return "%.1f MB".format(mb)
    return "%.2f GB".format(mb / 1024.0)
}
