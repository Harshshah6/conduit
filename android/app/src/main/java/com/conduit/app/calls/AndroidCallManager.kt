package com.conduit.app.calls

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.telecom.TelecomManager
import android.telephony.PhoneStateListener
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import androidx.core.content.ContextCompat
import com.conduit.app.messages.AndroidSmsManager
import com.conduit.core.protocol.CallActionPayload
import com.conduit.core.protocol.CallControlAction
import com.conduit.core.protocol.CallLifecycleState
import com.conduit.core.protocol.CallStatePayload

class AndroidCallManager(
    private val context: Context,
    private val onCallStateChanged: (CallStatePayload) -> Unit
) {
    private val telephony = context.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
    private val telecom = context.getSystemService(Context.TELECOM_SERVICE) as? TelecomManager
    private val contactLookup = AndroidSmsManager(context)

    private var currentState: CallLifecycleState = CallLifecycleState.IDLE
    private var currentNumber: String? = null
    private var legacyListener: PhoneStateListener? = null
    private var callback31: Any? = null

    fun hasPhoneStatePermission(): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED

    fun hasAnswerPermission(): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.ANSWER_PHONE_CALLS) == PackageManager.PERMISSION_GRANTED

    fun startObserving() {
        if (!hasPhoneStatePermission()) {
            publishCurrentState()
            return
        }
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val cb = object : TelephonyCallback(), TelephonyCallback.CallStateListener {
                    override fun onCallStateChanged(state: Int) {
                        handlePlatformCallState(state, null)
                    }
                }
                callback31 = cb
                telephony?.registerTelephonyCallback(context.mainExecutor, cb)
            } else {
                @Suppress("DEPRECATION")
                val listener = object : PhoneStateListener() {
                    @Deprecated("Deprecated in Java")
                    override fun onCallStateChanged(state: Int, phoneNumber: String?) {
                        handlePlatformCallState(state, phoneNumber)
                    }
                }
                legacyListener = listener
                @Suppress("DEPRECATION")
                telephony?.listen(listener, PhoneStateListener.LISTEN_CALL_STATE)
            }
        }
        publishCurrentState()
    }

    fun stopObserving() {
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                (callback31 as? TelephonyCallback)?.let { telephony?.unregisterTelephonyCallback(it) }
                callback31 = null
            } else {
                @Suppress("DEPRECATION")
                legacyListener?.let { telephony?.listen(it, PhoneStateListener.LISTEN_NONE) }
                legacyListener = null
            }
        }
    }

    @SuppressLint("MissingPermission")
    fun handleAction(payload: CallActionPayload) {
        when (payload.action) {
            CallControlAction.REFRESH -> publishCurrentState()
            CallControlAction.ANSWER -> {
                if (!hasAnswerPermission()) {
                    onCallStateChanged(
                        buildPayload(notice = "Grant Answer Phone Calls permission in Android Conduit Settings.")
                    )
                    return
                }
                runCatching {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        telecom?.acceptRingingCall()
                    }
                }
            }
            CallControlAction.DECLINE -> {
                if (!hasAnswerPermission() || Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
                    onCallStateChanged(
                        buildPayload(notice = "Declining calls requires Android 9+ and Answer Phone Calls permission.")
                    )
                    return
                }
                runCatching {
                    @Suppress("DEPRECATION")
                    telecom?.endCall()
                }
            }
        }
    }

    fun publishCurrentState() {
        onCallStateChanged(buildPayload())
    }

    private fun handlePlatformCallState(state: Int, number: String?) {
        currentState = when (state) {
            TelephonyManager.CALL_STATE_RINGING -> CallLifecycleState.RINGING
            TelephonyManager.CALL_STATE_OFFHOOK -> CallLifecycleState.OFFHOOK
            else -> CallLifecycleState.IDLE
        }
        if (currentState == CallLifecycleState.IDLE) {
            currentNumber = null
        } else if (!number.isNullOrBlank()) {
            currentNumber = number
        }
        publishCurrentState()
    }

    private fun buildPayload(notice: String? = null): CallStatePayload {
        val hasRead = hasPhoneStatePermission()
        val hasAnswer = hasAnswerPermission()
        val contactName = currentNumber?.let { contactLookup.lookupContactName(it) }
        return CallStatePayload(
            state = currentState,
            phoneNumber = currentNumber,
            contactName = contactName,
            canAnswer = hasAnswer && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O,
            canDecline = hasAnswer && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P,
            permissionGranted = hasRead,
            notice = notice ?: if (!hasRead) "Grant Phone permission on Android to mirror incoming call alerts." else null
        )
    }
}
