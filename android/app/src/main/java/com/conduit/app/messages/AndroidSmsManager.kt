package com.conduit.app.messages

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.ContactsContract
import android.provider.Telephony
import android.telephony.SmsManager
import androidx.core.content.ContextCompat
import com.conduit.app.BuildConfig
import com.conduit.core.protocol.MessagesIncomingPayload
import com.conduit.core.protocol.MessagesSendReqPayload
import com.conduit.core.protocol.MessagesSendRespPayload
import com.conduit.core.protocol.MessagesThreadDetailReqPayload
import com.conduit.core.protocol.MessagesThreadDetailRespPayload
import com.conduit.core.protocol.MessagesThreadsReqPayload
import com.conduit.core.protocol.MessagesThreadsRespPayload
import com.conduit.core.protocol.SmsMessageItem
import com.conduit.core.protocol.SmsThreadSummary
import java.util.concurrent.ConcurrentHashMap

object SmsSyncBridge {
    var onIncomingSms: ((MessagesIncomingPayload) -> Unit)? = null
}

class SmsIncomingReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        if (!BuildConfig.IS_DIRECT_FLAVOR) return
        val smsMessages = Telephony.Sms.Intents.getMessagesFromIntent(intent)
        if (smsMessages.isEmpty()) return

        val address = smsMessages.firstOrNull()?.displayOriginatingAddress ?: return
        val body = smsMessages.joinToString(separator = "") { it.displayMessageBody.orEmpty() }
        val ts = smsMessages.firstOrNull()?.timestampMillis ?: System.currentTimeMillis()
        val mgr = AndroidSmsManager(context)
        val displayName = mgr.lookupContactName(address)
        val threadId = runCatching { Telephony.Threads.getOrCreateThreadId(context, address) }.getOrDefault(0L)

        val msg = SmsMessageItem(
            messageId = ts,
            threadId = threadId,
            address = address,
            displayName = displayName,
            body = body,
            isIncoming = true,
            timestampMs = ts,
            read = false
        )
        val thread = SmsThreadSummary(
            threadId = threadId,
            address = address,
            displayName = displayName,
            snippet = body.take(120),
            timestampMs = ts,
            unreadCount = 1
        )
        SmsSyncBridge.onIncomingSms?.invoke(MessagesIncomingPayload(message = msg, thread = thread))
    }
}

class AndroidSmsManager(private val context: Context) {
    private val contactCache = ConcurrentHashMap<String, String?>()

    fun hasReadSmsPermission(): Boolean =
        BuildConfig.IS_DIRECT_FLAVOR &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED

    fun hasSendSmsPermission(): Boolean =
        BuildConfig.IS_DIRECT_FLAVOR &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED

    fun hasContactsPermission(): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED

    fun queryThreads(req: MessagesThreadsReqPayload): MessagesThreadsRespPayload {
        if (!BuildConfig.IS_DIRECT_FLAVOR) {
            return MessagesThreadsRespPayload(
                threads = emptyList(),
                permissionGranted = false,
                canSend = false,
                notice = "Direct SMS inbox access is included in the Direct APK flavor. On this Play build, SMS notifications and inline replies sync through Notification Access."
            )
        }
        if (!hasReadSmsPermission()) {
            return MessagesThreadsRespPayload(
                threads = emptyList(),
                permissionGranted = false,
                canSend = hasSendSmsPermission(),
                notice = "Grant SMS permission on Android to browse conversations and reply from Mac."
            )
        }

        val queryFilter = req.query?.trim()?.lowercase().orEmpty()
        val limit = req.limit.coerceIn(1, 80)
        val threadsById = LinkedHashMap<Long, MutableThread>()

        val projection = arrayOf(
            Telephony.Sms._ID,
            Telephony.Sms.THREAD_ID,
            Telephony.Sms.ADDRESS,
            Telephony.Sms.BODY,
            Telephony.Sms.DATE,
            Telephony.Sms.READ
        )

        runCatching {
            context.contentResolver.query(
                Telephony.Sms.CONTENT_URI,
                projection,
                null,
                null,
                "${Telephony.Sms.DATE} DESC"
            )?.use { cursor ->
                val threadIdx = cursor.getColumnIndexOrThrow(Telephony.Sms.THREAD_ID)
                val addrIdx = cursor.getColumnIndex(Telephony.Sms.ADDRESS)
                val bodyIdx = cursor.getColumnIndex(Telephony.Sms.BODY)
                val dateIdx = cursor.getColumnIndex(Telephony.Sms.DATE)
                val readIdx = cursor.getColumnIndex(Telephony.Sms.READ)

                var scanned = 0
                while (cursor.moveToNext() && scanned < 1500 && threadsById.size < limit + req.offset) {
                    scanned++
                    val tid = cursor.getLong(threadIdx)
                    val addr = if (addrIdx >= 0) cursor.getString(addrIdx)?.trim().orEmpty() else ""
                    if (addr.isBlank()) continue
                    val body = if (bodyIdx >= 0) cursor.getString(bodyIdx).orEmpty() else ""
                    val date = if (dateIdx >= 0) cursor.getLong(dateIdx) else 0L
                    val unread = if (readIdx >= 0) cursor.getInt(readIdx) == 0 else false

                    val existing = threadsById[tid]
                    if (existing == null) {
                        val contactName = lookupContactName(addr)
                        if (queryFilter.isNotEmpty()) {
                            val matches = addr.lowercase().contains(queryFilter) ||
                                (contactName?.lowercase()?.contains(queryFilter) == true) ||
                                body.lowercase().contains(queryFilter)
                            if (!matches) continue
                        }
                        threadsById[tid] = MutableThread(
                            threadId = tid,
                            address = addr,
                            displayName = contactName,
                            snippet = body.take(120),
                            timestampMs = date,
                            unreadCount = if (unread) 1 else 0
                        )
                    } else if (unread) {
                        existing.unreadCount++
                    }
                }
            }
        }

        val paged = threadsById.values
            .drop(req.offset.coerceAtLeast(0))
            .take(limit)
            .map {
                SmsThreadSummary(
                    threadId = it.threadId,
                    address = it.address,
                    displayName = it.displayName,
                    snippet = it.snippet,
                    timestampMs = it.timestampMs,
                    unreadCount = it.unreadCount
                )
            }

        return MessagesThreadsRespPayload(
            threads = paged,
            permissionGranted = true,
            canSend = hasSendSmsPermission()
        )
    }

    fun queryThreadDetail(req: MessagesThreadDetailReqPayload): MessagesThreadDetailRespPayload {
        if (!hasReadSmsPermission()) {
            return MessagesThreadDetailRespPayload(
                threadId = req.threadId,
                address = req.address,
                messages = emptyList(),
                notice = "Grant SMS permission on Android to read conversation history."
            )
        }

        val limit = req.limit.coerceIn(1, 150)
        val projection = arrayOf(
            Telephony.Sms._ID,
            Telephony.Sms.THREAD_ID,
            Telephony.Sms.ADDRESS,
            Telephony.Sms.BODY,
            Telephony.Sms.TYPE,
            Telephony.Sms.DATE,
            Telephony.Sms.READ
        )
        val selection = "${Telephony.Sms.THREAD_ID} = ?"
        val selectionArgs = arrayOf(req.threadId.toString())
        val items = mutableListOf<SmsMessageItem>()
        val resolvedName = lookupContactName(req.address)

        runCatching {
            context.contentResolver.query(
                Telephony.Sms.CONTENT_URI,
                projection,
                selection,
                selectionArgs,
                "${Telephony.Sms.DATE} DESC"
            )?.use { cursor ->
                val idIdx = cursor.getColumnIndexOrThrow(Telephony.Sms._ID)
                val tidIdx = cursor.getColumnIndex(Telephony.Sms.THREAD_ID)
                val addrIdx = cursor.getColumnIndex(Telephony.Sms.ADDRESS)
                val bodyIdx = cursor.getColumnIndex(Telephony.Sms.BODY)
                val typeIdx = cursor.getColumnIndex(Telephony.Sms.TYPE)
                val dateIdx = cursor.getColumnIndex(Telephony.Sms.DATE)
                val readIdx = cursor.getColumnIndex(Telephony.Sms.READ)

                while (cursor.moveToNext() && items.size < limit) {
                    val id = cursor.getLong(idIdx)
                    val tid = if (tidIdx >= 0) cursor.getLong(tidIdx) else req.threadId
                    val addr = if (addrIdx >= 0) cursor.getString(addrIdx) ?: req.address else req.address
                    val body = if (bodyIdx >= 0) cursor.getString(bodyIdx).orEmpty() else ""
                    val msgType = if (typeIdx >= 0) cursor.getInt(typeIdx) else Telephony.Sms.MESSAGE_TYPE_INBOX
                    val isIncoming = msgType == Telephony.Sms.MESSAGE_TYPE_INBOX
                    val date = if (dateIdx >= 0) cursor.getLong(dateIdx) else 0L
                    val isRead = if (readIdx >= 0) cursor.getInt(readIdx) != 0 else true

                    items += SmsMessageItem(
                        messageId = id,
                        threadId = tid,
                        address = addr,
                        displayName = resolvedName,
                        body = body,
                        isIncoming = isIncoming,
                        timestampMs = date,
                        read = isRead
                    )
                }
            }
        }

        return MessagesThreadDetailRespPayload(
            threadId = req.threadId,
            address = req.address,
            messages = items.reversed()
        )
    }

    fun sendSms(req: MessagesSendReqPayload): MessagesSendRespPayload {
        if (!BuildConfig.IS_DIRECT_FLAVOR) {
            return MessagesSendRespPayload(
                clientMessageId = req.clientMessageId,
                success = false,
                errorMessage = "Direct SMS sending requires the Direct APK flavor. Use Notification inline replies on the Play flavor."
            )
        }
        if (!hasSendSmsPermission()) {
            return MessagesSendRespPayload(
                clientMessageId = req.clientMessageId,
                success = false,
                errorMessage = "SEND_SMS permission is not granted on Android."
            )
        }
        val cleanAddress = req.address.trim()
        val body = req.body.trim()
        if (cleanAddress.isEmpty() || body.isEmpty()) {
            return MessagesSendRespPayload(
                clientMessageId = req.clientMessageId,
                success = false,
                errorMessage = "Recipient address and message body are required."
            )
        }

        return runCatching {
            val smsManager: SmsManager = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                context.getSystemService(SmsManager::class.java)
            } else {
                @Suppress("DEPRECATION")
                SmsManager.getDefault()
            }
            val parts = smsManager.divideMessage(body)
            if (parts.size > 1) {
                smsManager.sendMultipartTextMessage(cleanAddress, null, parts, null, null)
            } else {
                smsManager.sendTextMessage(cleanAddress, null, body, null, null)
            }
            val now = System.currentTimeMillis()
            val tid = runCatching { Telephony.Threads.getOrCreateThreadId(context, cleanAddress) }.getOrDefault(0L)
            MessagesSendRespPayload(
                clientMessageId = req.clientMessageId,
                success = true,
                message = SmsMessageItem(
                    messageId = now,
                    threadId = tid,
                    address = cleanAddress,
                    displayName = lookupContactName(cleanAddress),
                    body = body,
                    isIncoming = false,
                    timestampMs = now,
                    read = true
                )
            )
        }.getOrElse { err ->
            MessagesSendRespPayload(
                clientMessageId = req.clientMessageId,
                success = false,
                errorMessage = err.message ?: "Failed to send SMS"
            )
        }
    }

    fun lookupContactName(phoneNumber: String): String? {
        if (phoneNumber.isBlank() || !hasContactsPermission()) return null
        contactCache[phoneNumber]?.let { return it }
        val resolved = runCatching {
            val lookupUri = Uri.withAppendedPath(
                ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
                Uri.encode(phoneNumber)
            )
            context.contentResolver.query(
                lookupUri,
                arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
        }.getOrNull()
        if (resolved != null) {
            contactCache[phoneNumber] = resolved
        }
        return resolved
    }

    private data class MutableThread(
        val threadId: Long,
        val address: String,
        val displayName: String?,
        val snippet: String,
        val timestampMs: Long,
        var unreadCount: Int
    )
}
