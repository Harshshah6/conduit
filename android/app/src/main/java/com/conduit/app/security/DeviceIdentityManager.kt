package com.conduit.app.security

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec

data class LocalDeviceIdentity(
    val deviceId: String,
    val privateKey: PrivateKey,
    val certificate: X509Certificate,
    val certificateDER: ByteArray
) {
    val shortFingerprint: String get() = deviceId.take(16)
}

/**
 * Hardware-backed Android Keystore ECDSA P-256 device identity manager (API 26+).
 */
class DeviceIdentityManager(private val context: Context) {
    companion object {
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val KEY_ALIAS = "conduit_device_identity_p256_v2"
        private const val CERT_FILE_NAME = "conduit_identity_cert_v2.der"
    }

    @Synchronized
    fun loadOrCreateIdentity(): LocalDeviceIdentity {
        val keyStore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        val certFile = File(context.filesDir, CERT_FILE_NAME)

        if (keyStore.containsAlias(KEY_ALIAS) && certFile.exists()) {
            val privateKey = keyStore.getKey(KEY_ALIAS, null) as? PrivateKey
            if (privateKey != null) {
                val certDER = certFile.readBytes()
                val cert = X509CertificateGenerator.parseCertificate(certDER)
                return LocalDeviceIdentity(
                    deviceId = X509CertificateGenerator.spkiFingerprintHex(cert),
                    privateKey = privateKey,
                    certificate = cert,
                    certificateDER = certDER
                )
            }
        }

        val kpg = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, KEYSTORE_PROVIDER)
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY
        )
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(
                KeyProperties.DIGEST_NONE,
                KeyProperties.DIGEST_SHA256,
                KeyProperties.DIGEST_SHA384,
                KeyProperties.DIGEST_SHA512
            )
            .build()
        kpg.initialize(spec)
        val kp = kpg.generateKeyPair()

        val fp = kp.public.encoded.sha256Hex()
        val certDER = X509CertificateGenerator.createSelfSignedCertificateDER(
            privateKey = kp.private,
            publicKey = kp.public,
            commonName = "Conduit-${fp.take(12)}"
        )
        certFile.writeBytes(certDER)
        val cert = X509CertificateGenerator.parseCertificate(certDER)

        return LocalDeviceIdentity(
            deviceId = fp,
            privateKey = kp.private,
            certificate = cert,
            certificateDER = certDER
        )
    }

    fun signTranscript(identity: LocalDeviceIdentity, data: ByteArray): ByteArray {
        val signature = Signature.getInstance("SHA256withECDSA")
        signature.initSign(identity.privateKey)
        signature.update(data)
        return signature.sign()
    }
}
