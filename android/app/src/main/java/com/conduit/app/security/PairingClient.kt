package com.conduit.app.security

import android.net.Uri
import android.os.Build
import android.util.Base64
import android.util.Log
import com.conduit.core.protocol.ConduitCodec
import com.conduit.core.protocol.ConduitEnvelope
import com.conduit.core.protocol.ConduitFrameDecoder
import com.conduit.core.protocol.ConduitFrameType
import com.conduit.core.protocol.ConduitMessageType
import com.conduit.core.protocol.PairAcceptPayload
import com.conduit.core.protocol.PairRequestPayload
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.InetSocketAddress
import java.security.SecureRandom
import java.security.Signature
import java.security.cert.X509Certificate
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

data class ParsedPairingInvitation(
    val version: Int,
    val macFingerprintPrefix: String,
    val ephemeralPublicKey: ByteArray,
    val nonce: ByteArray,
    val endpoints: List<Pair<String, Int>>,
    val expiresAtEpochSec: Long
)

data class PairingVerificationState(
    val sasCode: String,
    val invitation: ParsedPairingInvitation,
    val socket: SSLSocket,
    val transcript: ByteArray
)

object PairingURIParser {
    fun parse(rawUri: String): ParsedPairingInvitation {
        val uri = Uri.parse(rawUri.trim())
        require(uri.scheme == "conduit" && uri.host == "pair") { "Invalid Conduit pairing QR URI" }

        val version = uri.getQueryParameter("v")?.toIntOrNull() ?: error("Missing version")
        val fp = uri.getQueryParameter("fp") ?: error("Missing fingerprint")
        val epkB64 = uri.getQueryParameter("epk") ?: error("Missing ephemeral key")
        val nonceB64 = uri.getQueryParameter("n") ?: error("Missing nonce")
        val addrs = uri.getQueryParameter("addrs") ?: error("Missing addresses")
        val exp = uri.getQueryParameter("exp")?.toLongOrNull() ?: error("Missing expiry")

        val endpoints = addrs.split(",").mapNotNull { entry ->
            val lastColon = entry.lastIndexOf(':')
            if (lastColon <= 0) null
            else {
                val host = entry.substring(0, lastColon)
                val port = entry.substring(lastColon + 1).toIntOrNull() ?: return@mapNotNull null
                host to port
            }
        }
        require(endpoints.isNotEmpty()) { "No reachable endpoints in QR code" }

        return ParsedPairingInvitation(
            version = version,
            macFingerprintPrefix = fp,
            ephemeralPublicKey = decodeBase64Flexible(epkB64),
            nonce = decodeBase64Flexible(nonceB64),
            endpoints = endpoints,
            expiresAtEpochSec = exp
        )
    }

    private fun decodeBase64Flexible(raw: String): ByteArray {
        // Handle URL-safe Base64 (-, _) as well as legacy query strings where '+' became ' '
        val normalized = raw.trim()
            .replace(' ', '+')
            .replace('-', '+')
            .replace('_', '/')
        val padded = when (normalized.length % 4) {
            2 -> "$normalized=="
            3 -> "$normalized="
            else -> normalized
        }
        return Base64.decode(padded, Base64.DEFAULT)
    }
}

class PairingClient(
    private val identityManager: DeviceIdentityManager,
    private val trustedMacStore: TrustedMacStore
) {
    companion object {
        private const val TAG = "ConduitPairing"
    }

    suspend fun initiatePairing(rawUri: String): PairingVerificationState = withContext(Dispatchers.IO) {
        Log.i(TAG, "initiatePairing: parsing URI length=${rawUri.length}")
        val invitation = PairingURIParser.parse(rawUri)
        val nowSec = System.currentTimeMillis() / 1000L
        require(nowSec <= invitation.expiresAtEpochSec) { "Pairing QR code has expired." }

        val identity = identityManager.loadOrCreateIdentity()
        val androidEphPriv = X25519.generatePrivateKey()
        val androidEphPub = X25519.publicFromPrivate(androidEphPriv)

        val sharedSecret = X25519.sharedSecret(androidEphPriv, invitation.ephemeralPublicKey)
        val sasCode = HKDF.deriveSixDigitSAS(sharedSecret, invitation.nonce)

        // Transcript: nonce || macEphemeralPub || androidEphemeralPub
        val transcript = invitation.nonce + invitation.ephemeralPublicKey + androidEphPub
        val signatureDer = identityManager.signTranscript(identity, transcript)

        Log.i(TAG, "Connecting to Mac endpoints=${invitation.endpoints}")
        val socket = connectPinnedPairingSocket(invitation)
        Log.i(TAG, "TLS connected to Mac for pairing; sending pair.request")
        val deviceName = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
        val req = PairRequestPayload(
            deviceId = identity.deviceId,
            deviceName = deviceName,
            platform = "android",
            osVersion = Build.VERSION.RELEASE ?: Build.VERSION.SDK_INT.toString(),
            certificateDerBase64 = Base64.encodeToString(identity.certificateDER, Base64.NO_WRAP),
            ephemeralPublicKeyBase64 = Base64.encodeToString(androidEphPub, Base64.NO_WRAP),
            nonceBase64 = Base64.encodeToString(invitation.nonce, Base64.NO_WRAP),
            signatureBase64 = Base64.encodeToString(signatureDer, Base64.NO_WRAP)
        )
        val frame = ConduitCodec.encodeFrame(
            ConduitEnvelope(type = ConduitMessageType.PAIR_REQUEST, payload = req),
            streamId = 0u,
            sequenceNo = 0u
        )
        socket.outputStream.write(frame.encode())
        socket.outputStream.flush()

        PairingVerificationState(
            sasCode = sasCode,
            invitation = invitation,
            socket = socket,
            transcript = transcript
        )
    }

    suspend fun awaitMacConfirmation(state: PairingVerificationState): TrustedMacDevice = withContext(Dispatchers.IO) {
        val decoder = ConduitFrameDecoder()
        val buf = ByteArray(16_384)
        val input = state.socket.inputStream
        try {
            while (true) {
                val read = input.read(buf)
                if (read <= 0) throw IllegalStateException("Mac closed pairing connection.")
                decoder.append(buf, 0, read)
                val frame = decoder.nextFrame() ?: continue
                if (frame.frameType == ConduitFrameType.HEARTBEAT && frame.payload.decodeToString() == "PING") {
                    val pong = com.conduit.core.protocol.ConduitFrame(
                        frameType = ConduitFrameType.HEARTBEAT,
                        streamId = 0u,
                        sequenceNo = 0u,
                        payload = "PONG".encodeToByteArray()
                    )
                    state.socket.outputStream.write(pong.encode())
                    state.socket.outputStream.flush()
                    continue
                }
                if (frame.frameType == ConduitFrameType.JSON_CONTROL) {
                    val header = ConduitCodec.decodeHeader(frame.payload)
                    when (header.type) {
                        ConduitMessageType.PAIR_ACCEPT -> {
                            val accept = ConduitCodec.decodePayload<PairAcceptPayload>(header)
                            val macCertDER = Base64.decode(accept.certificateDerBase64, Base64.DEFAULT)
                            val macCert = X509CertificateGenerator.parseCertificate(macCertDER)
                            val macFp = X509CertificateGenerator.spkiFingerprintHex(macCert)
                            require(macFp == accept.deviceId && macFp.startsWith(state.invitation.macFingerprintPrefix)) {
                                "Mac certificate fingerprint mismatch!"
                            }

                            val sigBytes = Base64.decode(accept.signatureBase64, Base64.DEFAULT)
                            val verifier = Signature.getInstance("SHA256withECDSA")
                            verifier.initVerify(macCert.publicKey)
                            verifier.update(state.transcript)
                            require(verifier.verify(sigBytes)) { "Mac pairing signature verification failed!" }

                            val trusted = TrustedMacDevice(
                                deviceId = accept.deviceId,
                                displayName = accept.deviceName,
                                certificateDerBase64 = Base64.encodeToString(macCertDER, Base64.NO_WRAP),
                                pairedAtMs = System.currentTimeMillis(),
                                lastConnectedAtMs = System.currentTimeMillis()
                            )
                            trustedMacStore.save(trusted)
                            return@withContext trusted
                        }

                        ConduitMessageType.PAIR_REJECT -> {
                            error("Pairing rejected on Mac.")
                        }
                    }
                }
            }
        } finally {
            runCatching { state.socket.close() }
        }
        @Suppress("UNREACHABLE_CODE")
        error("Unreachable")
    }

    private fun connectPinnedPairingSocket(invitation: ParsedPairingInvitation): SSLSocket {
        val expectedPrefix = invitation.macFingerprintPrefix
        val trustManager = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull() ?: throw SecurityException("Missing server certificate")
                val spkiHex = X509CertificateGenerator.spkiFingerprintHex(leaf)
                if (!spkiHex.startsWith(expectedPrefix)) {
                    throw SecurityException("Server SPKI does not match QR fingerprint")
                }
            }

            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }

        val sslContext = SSLContext.getInstance("TLS")
        sslContext.init(null, arrayOf<TrustManager>(trustManager), SecureRandom())

        var lastError: Exception? = null
        for ((host, port) in invitation.endpoints) {
            try {
                Log.i(TAG, "Trying pairing endpoint $host:$port")
                val socket = sslContext.socketFactory.createSocket() as SSLSocket
                socket.connect(InetSocketAddress(host, port), 2_500)
                socket.startHandshake()
                return socket
            } catch (e: Exception) {
                Log.w(TAG, "Failed pairing endpoint $host:$port: ${e.message}")
                lastError = e
            }
        }
        throw lastError ?: IllegalStateException("Could not reach any Mac endpoint in QR code")
    }
}
