package vn.chongquen.chong_quen

import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

internal class VehicleWifiExchange private constructor(
    private val cap: ByteArray, private val plain: ByteArray, private val nonce: ByteArray
) {
    val begin = checkNotNull(OrdinaryClaim.startVehicleWifi(0x16, nonce))
    private var begun = false
    private var ack: ByteArray? = null

    private fun mac(domain: String, vararg tail: ByteArray): ByteArray {
        val engine = Mac.getInstance("HmacSHA256")
        engine.init(SecretKeySpec(cap, "HmacSHA256"))
        engine.update(domain.toByteArray(Charsets.US_ASCII))
        for (part in tail) engine.update(part)
        val digest = engine.doFinal()
        return try { digest.copyOf(16) } finally { digest.fill(0) }
    }

    fun afterChallenge(proof: ByteArray): OrdinaryClaim? {
        if (begun) return null
        begun = true
        try {
            if (proof.size != 28) return null
            val device = proof.copyOfRange(0, 12)
            if (device.all { it == 0.toByte() } || !MessageDigest.isEqual(
                    proof.copyOfRange(12, 28), mac("cqv-wifi-begin-v1", nonce, device)
                )) return null
            val key = mac("cqv-wifi-key-v1")
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            try {
                cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, device))
            } finally {
                key.fill(0)
            }
            cipher.updateAAD("cqv-wifi-set-v1".toByteArray(Charsets.US_ASCII))
            val sealed = cipher.doFinal(plain)
            val result = OrdinaryClaim.startVehicleWifi(0x17, sealed) ?: return null
            ack = mac("cqv-wifi-ack-v1", device, sealed.copyOfRange(97, 113))
            return result
        } catch (_: GeneralSecurityException) {
            return null
        } finally {
            cap.fill(0)
            plain.fill(0)
        }
    }

    fun confirm(value: ByteArray): Boolean = ack?.let { MessageDigest.isEqual(it, value) } == true

    fun destroy() {
        begun = true
        cap.fill(0)
        plain.fill(0)
        ack?.fill(0)
        ack = null
    }

    companion object {
        fun start(cap: ByteArray, ssid: String, password: String,
                  nonce: ByteArray = ByteArray(12).also(SecureRandom()::nextBytes)): VehicleWifiExchange? {
            if (cap.size != 16 || cap.all { it == 0.toByte() } || nonce.size != 12 || nonce.all { it == 0.toByte() }) return null
            if (ssid.length > 32 || '\u0000' in ssid || password.length > 63 ||
                (if (ssid.isEmpty()) password.isNotEmpty() else password.length < 8 || password.any { it.code !in 32..126 })) return null
            val name = ssid.toByteArray(Charsets.UTF_8)
            if (name.size > 32 || name.toString(Charsets.UTF_8) != ssid) return null
            val plain = ByteArray(97)
            plain[0] = name.size.toByte()
            plain[1] = password.length.toByte()
            name.copyInto(plain, 2)
            for (index in password.indices) plain[34 + index] = password[index].code.toByte()
            return VehicleWifiExchange(cap.copyOf(), plain, nonce.copyOf())
        }
    }
}
