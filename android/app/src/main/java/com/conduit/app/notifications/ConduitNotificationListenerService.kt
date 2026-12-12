package com.conduit.app.notifications

import android.app.Notification
import android.app.RemoteInput
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Base64
import com.conduit.core.protocol.NotificationActionItem
import com.conduit.core.protocol.NotificationActionReqPayload
import com.conduit.core.protocol.NotificationAppFilterItem
import com.conduit.core.protocol.NotificationFilterSyncPayload
import com.conduit.core.protocol.NotificationIconReqPayload
import com.conduit.core.protocol.NotificationIconRespPayload
import com.conduit.core.protocol.NotificationPostPayload
import com.conduit.core.protocol.NotificationRemovedPayload
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap

object NotificationFilterStore {
    private const val PREFS_NAME = "conduit_notification_filters"
    private const val KEY_EXCLUDED = "excluded_packages"
    private const val KEY_SYNC_ONGOING = "sync_ongoing"

    fun loadExcludedPackages(context: Context): Set<String> {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return prefs.getStringSet(KEY_EXCLUDED, emptySet())?.toSet() ?: emptySet()
    }

    fun isSyncOngoing(context: Context): Boolean {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return prefs.getBoolean(KEY_SYNC_ONGOING, false)
    }

    fun saveFilters(context: Context, excludedPackages: Set<String>, syncOngoing: Boolean) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit()
            .putStringSet(KEY_EXCLUDED, excludedPackages)
            .putBoolean(KEY_SYNC_ONGOING, syncOngoing)
            .apply()
    }
}

object NotificationSyncBridge {
    interface TransportSink {
        fun onNotificationPosted(payload: NotificationPostPayload)
        fun onNotificationRemoved(payload: NotificationRemovedPayload)
        fun onFilterSyncUpdated(payload: NotificationFilterSyncPayload)
        fun onIconResponse(payload: NotificationIconRespPayload)
    }

    private val _listenerConnected = MutableStateFlow(false)
    val listenerConnected: StateFlow<Boolean> = _listenerConnected.asStateFlow()

    private val _mirroredCount = MutableStateFlow(0)
    val mirroredCount: StateFlow<Int> = _mirroredCount.asStateFlow()

    private val _appFilters = MutableStateFlow<List<NotificationAppFilterItem>>(emptyList())
    val appFilters: StateFlow<List<NotificationAppFilterItem>> = _appFilters.asStateFlow()

    private val _syncOngoing = MutableStateFlow(false)
    val syncOngoing: StateFlow<Boolean> = _syncOngoing.asStateFlow()

    @Volatile
    var activeService: ConduitNotificationListenerService? = null

    @Volatile
    var transportSink: TransportSink? = null

    private val seenApps = ConcurrentHashMap<String, String>()

    fun isNotificationAccessEnabled(context: Context): Boolean {
        val enabled = Settings.Secure.getString(context.contentResolver, "enabled_notification_listeners") ?: return false
        val flat = ComponentName(context, ConduitNotificationListenerService::class.java).flattenToString()
        val shortFlat = ComponentName(context, ConduitNotificationListenerService::class.java).flattenToShortString()
        return enabled.split(':').any { it == flat || it == shortFlat }
    }

    fun openNotificationAccessSettings(context: Context) {
        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(intent)
    }

    internal fun setListenerConnected(context: Context, connected: Boolean) {
        _listenerConnected.value = connected
        refreshAppFilters(context)
    }

    internal fun recordSeenApp(context: Context, packageName: String, appName: String) {
        if (packageName == context.packageName) return
        val prev = seenApps.put(packageName, appName)
        if (prev != appName) {
            refreshAppFilters(context)
        }
    }

    internal fun incrementMirroredCount() {
        _mirroredCount.value += 1
    }

    fun refreshAppFilters(context: Context): NotificationFilterSyncPayload {
        val excluded = NotificationFilterStore.loadExcludedPackages(context)
        val syncOngoing = NotificationFilterStore.isSyncOngoing(context)
        _syncOngoing.value = syncOngoing

        val pm = context.packageManager
        // Merge previously seen apps with excluded packages so UI always shows excluded apps too
        excluded.forEach { pkg ->
            if (!seenApps.containsKey(pkg)) {
                val label = runCatching {
                    val ai = pm.getApplicationInfo(pkg, 0)
                    pm.getApplicationLabel(ai).toString()
                }.getOrDefault(pkg)
                seenApps[pkg] = label
            }
        }

        val items = seenApps.entries
            .map { (pkg, name) -> NotificationAppFilterItem(pkg, name, excluded.contains(pkg)) }
            .sortedWith(compareBy({ !it.excluded }, { it.appName.lowercase() }))

        _appFilters.value = items
        val payload = NotificationFilterSyncPayload(
            excludedPackages = excluded.sorted(),
            syncOngoing = syncOngoing,
            apps = items,
            listenerEnabled = _listenerConnected.value || isNotificationAccessEnabled(context)
        )
        return payload
    }

    fun setPackageExcluded(context: Context, packageName: String, excluded: Boolean) {
        val current = NotificationFilterStore.loadExcludedPackages(context).toMutableSet()
        if (excluded) current.add(packageName) else current.remove(packageName)
        NotificationFilterStore.saveFilters(context, current, NotificationFilterStore.isSyncOngoing(context))
        val synced = refreshAppFilters(context)
        transportSink?.onFilterSyncUpdated(synced)
    }

    fun setSyncOngoing(context: Context, enabled: Boolean) {
        val current = NotificationFilterStore.loadExcludedPackages(context)
        NotificationFilterStore.saveFilters(context, current, enabled)
        val synced = refreshAppFilters(context)
        transportSink?.onFilterSyncUpdated(synced)
    }

    fun applyRemoteFilterSync(context: Context, payload: NotificationFilterSyncPayload) {
        NotificationFilterStore.saveFilters(context, payload.excludedPackages.toSet(), payload.syncOngoing)
        val refreshed = refreshAppFilters(context)
        transportSink?.onFilterSyncUpdated(refreshed)
    }

    fun pushCurrentNotificationsAndFilters(context: Context) {
        transportSink?.onFilterSyncUpdated(refreshAppFilters(context))
        activeService?.pushActiveNotifications()
    }

    fun handleDismiss(notifKey: String) {
        activeService?.dismissByKey(notifKey)
    }

    fun handleAction(req: NotificationActionReqPayload) {
        activeService?.triggerAction(req)
    }

    fun handleIconRequest(context: Context, req: NotificationIconReqPayload) {
        val (hash, base64) = extractAppIconPngBase64(context, req.packageName)
        transportSink?.onIconResponse(
            NotificationIconRespPayload(
                packageName = req.packageName,
                iconHash = hash,
                iconPngBase64 = base64
            )
        )
    }

    private val iconHashCache = ConcurrentHashMap<String, String>()

    internal fun computeAppIconHash(context: Context, packageName: String): String {
        iconHashCache[packageName]?.let { return it }
        val (hash, _) = extractAppIconPngBase64(context, packageName)
        iconHashCache[packageName] = hash
        return hash
    }

    fun extractAppIconPngBase64(context: Context, packageName: String): Pair<String, String?> {
        return runCatching {
            val drawable = context.packageManager.getApplicationIcon(packageName)
            val size = 96
            val rawBitmap = if (drawable is BitmapDrawable && drawable.bitmap != null) {
                drawable.bitmap
            } else {
                val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
                val canvas = Canvas(bmp)
                drawable.setBounds(0, 0, size, size)
                drawable.draw(canvas)
                bmp
            }
            val scaled = if (rawBitmap.width > size || rawBitmap.height > size) {
                Bitmap.createScaledBitmap(rawBitmap, size, size, true)
            } else {
                rawBitmap
            }
            val out = ByteArrayOutputStream()
            scaled.compress(Bitmap.CompressFormat.PNG, 90, out)
            val bytes = out.toByteArray()
            val hash = MessageDigest.getInstance("SHA-256")
                .digest(bytes)
                .joinToString("") { "%02x".format(it) }
                .take(16)
            iconHashCache[packageName] = hash
            hash to Base64.encodeToString(bytes, Base64.NO_WRAP)
        }.getOrElse {
            "none" to null
        }
    }
}

class ConduitNotificationListenerService : NotificationListenerService() {
    private val activeActionMap = ConcurrentHashMap<String, Map<String, Notification.Action>>()

    override fun onListenerConnected() {
        super.onListenerConnected()
        NotificationSyncBridge.activeService = this
        NotificationSyncBridge.setListenerConnected(applicationContext, true)
        NotificationSyncBridge.pushCurrentNotificationsAndFilters(applicationContext)
    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        if (NotificationSyncBridge.activeService === this) {
            NotificationSyncBridge.activeService = null
        }
        NotificationSyncBridge.setListenerConnected(applicationContext, false)
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        publishStatusBarNotification(sbn, countTelemetry = true)
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        if (sbn == null) return
        activeActionMap.remove(sbn.key)
        if (sbn.packageName == packageName) return
        NotificationSyncBridge.transportSink?.onNotificationRemoved(
            NotificationRemovedPayload(notifKey = sbn.key)
        )
    }

    fun pushActiveNotifications() {
        runCatching {
            activeNotifications?.forEach { sbn ->
                publishStatusBarNotification(sbn, countTelemetry = false)
            }
        }
    }

    fun dismissByKey(notifKey: String) {
        runCatching { cancelNotification(notifKey) }
    }

    fun triggerAction(req: NotificationActionReqPayload) {
        val actions = activeActionMap[req.notifKey] ?: return
        val action = actions[req.actionId] ?: return
        val pendingIntent = action.actionIntent ?: return
        runCatching {
            val remoteInputs = action.remoteInputs
            if (!req.inlineReplyText.isNullOrBlank() && remoteInputs != null && remoteInputs.isNotEmpty()) {
                val replyIntent = Intent()
                val bundle = Bundle()
                for (input in remoteInputs) {
                    bundle.putCharSequence(input.resultKey, req.inlineReplyText)
                }
                RemoteInput.addResultsToIntent(remoteInputs, replyIntent, bundle)
                pendingIntent.send(applicationContext, 0, replyIntent)
            } else {
                pendingIntent.send()
            }
        }
    }

    private fun publishStatusBarNotification(sbn: StatusBarNotification, countTelemetry: Boolean) {
        val pkg = sbn.packageName ?: return
        if (pkg == packageName) return

        val notification = sbn.notification ?: return
        val extras = notification.extras ?: Bundle.EMPTY

        val appName = runCatching {
            val info = packageManager.getApplicationInfo(pkg, PackageManager.ApplicationInfoFlags.of(0))
            packageManager.getApplicationLabel(info).toString()
        }.getOrElse {
            runCatching {
                @Suppress("DEPRECATION")
                val info = packageManager.getApplicationInfo(pkg, 0)
                packageManager.getApplicationLabel(info).toString()
            }.getOrDefault(pkg)
        }

        NotificationSyncBridge.recordSeenApp(applicationContext, pkg, appName)

        val excluded = NotificationFilterStore.loadExcludedPackages(applicationContext)
        if (excluded.contains(pkg)) return

        val isOngoing = (notification.flags and Notification.FLAG_ONGOING_EVENT) != 0
        if (isOngoing && !NotificationFilterStore.isSyncOngoing(applicationContext)) return

        val isGroupSummary = (notification.flags and Notification.FLAG_GROUP_SUMMARY) != 0
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim().orEmpty()
        val bodyText = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim().orEmpty()
        val text = if (bigText.isNotBlank()) bigText else bodyText
        val subText = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString()?.trim()?.takeIf { it.isNotBlank() }

        if (title.isBlank() && text.isBlank()) return
        if (isGroupSummary && text.isBlank()) return

        val actionItems = mutableListOf<NotificationActionItem>()
        val actionLookup = mutableMapOf<String, Notification.Action>()

        notification.actions?.forEachIndexed { idx, action ->
            val actionTitle = action.title?.toString()?.trim().orEmpty()
            if (actionTitle.isBlank()) return@forEachIndexed
            val actionId = "act_$idx"
            val firstRemote = action.remoteInputs?.firstOrNull()
            actionLookup[actionId] = action
            actionItems += NotificationActionItem(
                actionId = actionId,
                title = actionTitle,
                hasRemoteInput = firstRemote != null,
                replyLabel = firstRemote?.label?.toString()?.takeIf { it.isNotBlank() }
            )
        }
        activeActionMap[sbn.key] = actionLookup

        val iconHash = NotificationSyncBridge.computeAppIconHash(applicationContext, pkg)
        val payload = NotificationPostPayload(
            notifKey = sbn.key,
            packageName = pkg,
            appName = appName,
            title = title.ifBlank { appName },
            text = text,
            subText = subText,
            timestampMs = sbn.postTime,
            canDismiss = sbn.isClearable && !isOngoing,
            isOngoing = isOngoing,
            category = notification.category,
            iconHash = iconHash,
            actions = actionItems
        )

        if (countTelemetry) {
            NotificationSyncBridge.incrementMirroredCount()
        }
        NotificationSyncBridge.transportSink?.onNotificationPosted(payload)
    }
}
