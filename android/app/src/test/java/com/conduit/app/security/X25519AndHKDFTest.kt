package com.conduit.app.security

import org.junit.Assert.assertEquals
import org.junit.Test
import java.security.KeyPairGenerator
import java.security.spec.ECGenParameterSpec

class X25519AndHKDFTest {
    @Test
    fun rfc7748TestVectorMatches() {
        // Official RFC 7748 Section 6.1 test vector
        val alicePriv = hexToBytes("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
        val bobPub = hexToBytes("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f")
        val expectedShared = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"

        val actual = X25519.sharedSecret(alicePriv, bobPub)
        assertEquals(expectedShared, actual.joinToString("") { "%02x".format(it) })
    }

    @Test
    fun selfSignedX509CertGeneratesAndParses() {
        val kpg = KeyPairGenerator.getInstance("EC")
        kpg.initialize(ECGenParameterSpec("secp256r1"))
        val kp = kpg.generateKeyPair()

        val der = X509CertificateGenerator.createSelfSignedCertificateDER(
            privateKey = kp.private,
            publicKey = kp.public,
            commonName = "Conduit-Test"
        )
        val cert = X509CertificateGenerator.parseCertificate(der)
        assertEquals(kp.public.encoded.sha256Hex(), X509CertificateGenerator.spkiFingerprintHex(cert))
    }

    private fun hexToBytes(hex: String): ByteArray =
        ByteArray(hex.length / 2) { i ->
            hex.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
}
