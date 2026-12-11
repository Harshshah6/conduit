package com.conduit.app.security

import java.math.BigInteger
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * Pure-Kotlin RFC 7748 X25519 key agreement and RFC 5869 HKDF-SHA256.
 * Guarantees uniform support on Android API 26–37 (since JCA X25519 requires API 33+).
 */
object X25519 {
    private val P: BigInteger = BigInteger.ONE.shiftLeft(255).subtract(BigInteger.valueOf(19))
    private val A24: BigInteger = BigInteger.valueOf(121665)
    private val BASE_POINT = ByteArray(32).apply { this[0] = 9 }

    fun generatePrivateKey(random: SecureRandom = SecureRandom()): ByteArray {
        val k = ByteArray(32)
        random.nextBytes(k)
        clampScalar(k)
        return k
    }

    fun publicFromPrivate(privateKey: ByteArray): ByteArray =
        scalarMult(privateKey, BASE_POINT)

    fun sharedSecret(privateKey: ByteArray, peerPublicKey: ByteArray): ByteArray {
        require(privateKey.size == 32) { "X25519 private key must be 32 bytes" }
        require(peerPublicKey.size == 32) { "X25519 public key must be 32 bytes" }
        return scalarMult(privateKey, peerPublicKey)
    }

    fun scalarMult(scalarBytes: ByteArray, uBytes: ByteArray): ByteArray {
        val k = clampScalar(scalarBytes.copyOf())
        val uCopy = uBytes.copyOf()
        uCopy[31] = (uCopy[31].toInt() and 0x7F).toByte() // Mask bit 255 per RFC 7748

        val x1 = decodeLittleEndian(uCopy).mod(P)
        var x2 = BigInteger.ONE
        var z2 = BigInteger.ZERO
        var x3 = x1
        var z3 = BigInteger.ONE
        var swap = 0

        for (t in 254 downTo 0) {
            val kt = (k[t / 8].toInt() shr (t % 8)) and 1
            swap = swap xor kt
            if (swap != 0) {
                val tx = x2; x2 = x3; x3 = tx
                val tz = z2; z2 = z3; z3 = tz
            }
            swap = kt

            val a = x2.add(z2).mod(P)
            val aa = a.multiply(a).mod(P)
            val b = x2.subtract(z2).mod(P)
            val bb = b.multiply(b).mod(P)
            val e = aa.subtract(bb).mod(P)
            val c = x3.add(z3).mod(P)
            val d = x3.subtract(z3).mod(P)
            val da = d.multiply(a).mod(P)
            val cb = c.multiply(b).mod(P)

            val sumDaCb = da.add(cb).mod(P)
            val diffDaCb = da.subtract(cb).mod(P)
            x3 = sumDaCb.multiply(sumDaCb).mod(P)
            z3 = x1.multiply(diffDaCb.multiply(diffDaCb).mod(P)).mod(P)

            x2 = aa.multiply(bb).mod(P)
            z2 = e.multiply(aa.add(A24.multiply(e)).mod(P)).mod(P)
        }

        if (swap != 0) {
            x2 = x3
            z2 = z3
        }

        val invZ2 = z2.modPow(P.subtract(BigInteger.TWO), P)
        val result = x2.multiply(invZ2).mod(P)
        return encodeLittleEndian(result)
    }

    private fun clampScalar(k: ByteArray): ByteArray {
        k[0] = (k[0].toInt() and 248).toByte()
        k[31] = (k[31].toInt() and 127).toByte()
        k[31] = (k[31].toInt() or 64).toByte()
        return k
    }

    private fun decodeLittleEndian(bytes: ByteArray): BigInteger {
        val be = bytes.reversedArray()
        return BigInteger(1, be)
    }

    private fun encodeLittleEndian(value: BigInteger): ByteArray {
        val be = value.toByteArray()
        val out = ByteArray(32)
        val start = maxOf(0, be.size - 32)
        val count = minOf(32, be.size)
        for (i in 0 until count) {
            out[i] = be[be.size - 1 - i]
        }
        return out
    }
}

object HKDF {
    fun sha256(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        val effectiveSalt = if (salt.isEmpty()) ByteArray(32) else salt
        val prk = hmacSha256(effectiveSalt, ikm)

        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(prk, "HmacSHA256"))

        val result = ByteArray(length)
        var t = ByteArray(0)
        var offset = 0
        var counter = 1
        while (offset < length) {
            mac.reset()
            mac.update(t)
            mac.update(info)
            mac.update(counter.toByte())
            t = mac.doFinal()
            val copyLen = minOf(t.size, length - offset)
            System.arraycopy(t, 0, result, offset, copyLen)
            offset += copyLen
            counter++
        }
        return result
    }

    fun deriveSixDigitSAS(sharedSecret: ByteArray, nonce: ByteArray): String {
        val bytes = sha256(
            ikm = sharedSecret,
            salt = nonce,
            info = "conduit-pair-v1".encodeToByteArray(),
            length = 4
        )
        val value = ((bytes[0].toLong() and 0xFF) shl 24) or
            ((bytes[1].toLong() and 0xFF) shl 16) or
            ((bytes[2].toLong() and 0xFF) shl 8) or
            (bytes[3].toLong() and 0xFF)
        return "%06d".format(value % 1_000_000L)
    }

    private fun hmacSha256(key: ByteArray, data: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(data)
    }
}

fun ByteArray.sha256Hex(): String =
    MessageDigest.getInstance("SHA-256").digest(this).joinToString("") { "%02x".format(it) }
