package com.conduit.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.conduit.app.networking.AndroidLinkState
import com.conduit.app.networking.ConduitLinkService
import com.conduit.app.networking.ConduitLinkStateHolder
import com.conduit.app.networking.DiscoveredMacPeer
import com.conduit.app.security.DeviceIdentityManager
import com.conduit.app.security.PairingClient
import com.conduit.app.security.PairingVerificationState
import com.conduit.app.security.TrustedMacDevice
import com.conduit.app.security.TrustedMacStore
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        ConduitLinkService.start(applicationContext)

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
}

private enum class AndroidTab(val label: String) {
    Home("Home"),
    Devices("Devices"),
    Files("Files"),
    Clipboard("Clipboard"),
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
                        AndroidTab.Settings -> Icons.Default.Settings
                    }
                    NavigationBarItem(
                        selected = selectedTab == tab,
                        onClick = { selectedTab = tab },
                        icon = { Icon(icon, contentDescription = tab.label) },
                        label = { Text(tab.label) }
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
                    onGoToDevices = { selectedTab = AndroidTab.Devices }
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
                AndroidTab.Files -> RoadmapTab("Files", "Phase 2: Two-way chunked file transfers and storage browser.")
                AndroidTab.Clipboard -> RoadmapTab("Clipboard", "Phase 2: Universal clipboard history, Quick Settings Tile, and Share Sheet sync.")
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
    onGoToDevices: () -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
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

        item {
            Text("Paired Macs", style = MaterialTheme.typography.titleMedium)
        }
        if (trustedMacs.isEmpty()) {
            item {
                Text("No paired Macs yet.", style = MaterialTheme.typography.bodySmall)
            }
        } else {
            items(trustedMacs, key = { it.deviceId }) { mac ->
                OutlinedCard(modifier = Modifier.fillMaxWidth()) {
                    Row(
                        modifier = Modifier.padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(mac.displayName, style = MaterialTheme.typography.titleSmall)
                            Text("ID: ${mac.deviceId.take(16)}…", style = MaterialTheme.typography.bodySmall)
                        }
                        TextButton(onClick = { onRemoveMac(mac) }) {
                            Text("Forget")
                        }
                    }
                }
            }
        }

        item {
            Spacer(Modifier.height(4.dp))
            Text("Nearby on Wi-Fi", style = MaterialTheme.typography.titleMedium)
        }
        if (discoveredMacs.isEmpty()) {
            item {
                Text("Scanning local network (_conduit._tcp)…", style = MaterialTheme.typography.bodySmall)
            }
        } else {
            items(discoveredMacs, key = { it.serviceName }) { peer ->
                OutlinedCard(modifier = Modifier.fillMaxWidth()) {
                    Row(
                        modifier = Modifier.padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(peer.serviceName, style = MaterialTheme.typography.titleSmall)
                            Text("${peer.host ?: "resolving"}:${peer.port}", style = MaterialTheme.typography.bodySmall)
                        }
                        if (trustedMacs.isEmpty()) {
                            OutlinedButton(onClick = onScanQR) {
                                Text("Pair (QR)")
                            }
                        } else {
                            Button(onClick = { onConnectPeer(peer) }, enabled = peer.host != null) {
                                Text("Connect")
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun RoadmapTab(title: String, description: String) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(24.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text(title, style = MaterialTheme.typography.titleLarge)
        Spacer(Modifier.height(8.dp))
        Text(description, style = MaterialTheme.typography.bodyMedium)
    }
}

@Composable
private fun SettingsTab(localDeviceId: String) {
    val context = LocalContext.current
    val pm = remember { context.getSystemService(PowerManager::class.java) }
    val ignoringBattery = remember { pm?.isIgnoringBatteryOptimizations(context.packageName) ?: false }

    Column(
        modifier = Modifier
            .fillMaxSize()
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
            Row(
                modifier = Modifier.padding(12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Battery Optimization", style = MaterialTheme.typography.titleSmall)
                    Text(
                        if (ignoringBattery) "Unrestricted (recommended)" else "Optimized — OEM may kill link in background",
                        style = MaterialTheme.typography.bodySmall
                    )
                }
                TextButton(onClick = {
                    runCatching {
                        context.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                    }
                }) {
                    Text("Configure")
                }
            }
        }
        Text(
            "Distribution Flavor: ${if (BuildConfig.IS_DIRECT_FLAVOR) "Direct APK" else "Play-Compliant"}",
            style = MaterialTheme.typography.bodySmall
        )
    }
}
