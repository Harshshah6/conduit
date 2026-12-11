package com.conduit.app.security

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.security.PrivateKey
import java.security.PublicKey
import java.security.SecureRandom
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Pure-Kotlin ASN.1 DER generator for self-signed ECDSA P-256 X.509 v3 certificates.
 * Works directly with Android Keystore PrivateKey handles on API 26+.
 */
object X509CertificateGenerator {
    fun createSelfSignedCertificateDER(
        privateKey: PrivateKey,
        publicKey: PublicKey,
        commonName: String,
        validityDays: Int = 3650
    ): ByteArray {
        val now = System.currentTimeMillis()
        val notBefore = Date(now - 60_000L)
        val notAfter = Date(now + validityDays.toLong() * 86_400_000L)

        val serial = ByteArray(16).also { SecureRandom().nextBytes(it) }
        serial[0] = (serial[0].toInt() and 0x7F).toByte()
        if (serial[0].toInt() == 0) serial[0] = 0x01

        // ecdsa-with-SHA256 (1.2.840.10045.4.3.2)
        val sigAlg = derSequence(derOID(intArrayOf(1, 2, 840, 10045, 4, 3, 2)))

        // Subject & Issuer CN
        val name = derSequence(
            derSet(
                derSequence(
                    derOID(intArrayOf(2, 5, 4, 3)),
                    derUTF8String(commonName)
                )
            )
        )

        val validity = derSequence(derUTCTime(notBefore), derUTCTime(notAfter))
        val spki = publicKey.encoded // JCA EC PublicKey.encoded is already DER SubjectPublicKeyInfo

        val basicConstraints = derExtension(intArrayOf(2, 5, 29, 19), critical = true, value = derSequence())
        val keyUsage = derExtension(intArrayOf(2, 5, 29, 15), critical = true, value = derBitString(byteArrayOf(0x80.toByte()), 7))
        val extKeyUsage = derExtension(
            intArrayOf(2, 5, 29, 37),
            critical = false,
            value = derSequence(
                derOID(intArrayOf(1, 3, 6, 1, 5, 5, 7, 3, 1)),
                derOID(intArrayOf(1, 3, 6, 1, 5, 5, 7, 3, 2))
            )
        )
        val extensions = derExplicitTag(3, derSequence(basicConstraints, keyUsage, extKeyUsage))

        val tbsCertificate = derSequence(
            derExplicitTag(0, derInteger(byteArrayOf(0x02))),
            derInteger(serial),
            sigAlg,
            name,
            validity,
            name,
            spki,
            extensions
        )

        val signer = Signature.getInstance("SHA256withECDSA")
        signer.initSign(privateKey)
        signer.update(tbsCertificate)
        val derSignature = signer.sign()

        val certDER = derSequence(
            tbsCertificate,
            sigAlg,
            derBitString(derSignature, 0)
        )

        // Validate via JCA CertificateFactory
        parseCertificate(certDER)
        return certDER
    }

    fun parseCertificate(der: ByteArray): X509Certificate {
        val factory = CertificateFactory.getInstance("X.509")
        return factory.generateCertificate(ByteArrayInputStream(der)) as X509Certificate
    }

    fun spkiFingerprintHex(certificate: X509Certificate): String =
        certificate.publicKey.encoded.sha256Hex()

    private fun derSequence(vararg items: ByteArray): ByteArray = wrapTag(0x30, concat(*items))
    private fun derSet(vararg items: ByteArray): ByteArray = wrapTag(0x31, concat(*items))
    private fun derExplicitTag(tag: Int, content: ByteArray): ByteArray = wrapTag(0xA0 or tag, content)
    private fun derInteger(raw: ByteArray): ByteArray = wrapTag(0x02, raw)
    private fun derOctetString(content: ByteArray): ByteArray = wrapTag(0x04, content)
    private fun derUTF8String(text: String): ByteArray = wrapTag(0x0C, text.encodeToByteArray())

    private fun derBitString(content: ByteArray, unusedBits: Int): ByteArray {
        val out = ByteArray(1 + content.size)
        out[0] = unusedBits.toByte()
        System.arraycopy(content, 0, out, 1, content.size)
        return wrapTag(0x03, out)
    }

    private fun derUTCTime(date: Date): ByteArray {
        val fmt = SimpleDateFormat("yyMMddHHmmss'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }
        return wrapTag(0x17, fmt.format(date).encodeToByteArray())
    }

    private fun derExtension(oid: IntArray, critical: Boolean, value: ByteArray): ByteArray =
        if (critical) {
            derSequence(derOID(oid), byteArrayOf(0x01, 0x01, 0xFF.toByte()), derOctetString(value))
        } else {
            derSequence(derOID(oid), derOctetString(value))
        }

    private fun derOID(arcs: IntArray): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(arcs[0] * 40 + arcs[1])
        for (i in 2 until arcs.size) {
            var v = arcs[i]
            val stack = ArrayList<Int>()
            stack.add(v and 0x7F)
            v = v ushr 7
            while (v > 0) {
                stack.add((v and 0x7F) or 0x80)
                v = v ushr 7
            }
            for (j in stack.size - 1 downTo 0) {
                out.write(stack[j])
            }
        }
        return wrapTag(0x06, out.toByteArray())
    }

    private fun wrapTag(tag: Int, content: ByteArray): ByteArray {
        val lenBytes = encodeLength(content.size)
        val out = ByteArray(1 + lenBytes.size + content.size)
        out[0] = tag.toByte()
        System.arraycopy(lenBytes, 0, out, 1, lenBytes.size)
        System.arraycopy(content, 0, out, 1 + lenBytes.size, content.size)
        return out
    }

    private fun encodeLength(length: Int): ByteArray {
        if (length < 0x80) return byteArrayOf(length.toByte())
        val tmp = ArrayList<Byte>()
        var rem = length
        while (rem > 0) {
            tmp.add((rem and 0xFF).toByte())
            rem = rem ushr 8
        }
        val out = ByteArray(1 + tmp.size)
        out[0] = (0x80 or tmp.size).toByte()
        for (i in tmp.indices) {
            out[1 + i] = tmp[tmp.size - 1 - i]
        }
        return out
    }

    private fun concat(vararg parts: ByteArray): ByteArray {
        val total = parts.sumOf { it.size }
        val out = ByteArray(total)
        var pos = 0
        for (part in parts) {
            System.arraycopy(part, 0, out, pos, part.size)
            pos += part.size
        }
        return out
    }
}
