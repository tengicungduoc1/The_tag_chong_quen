package vn.chongquen.chong_quen

import java.util.UUID

/** Only scan-local handles and public metadata cross the channel, never a BLE address. */
internal class OrdinaryTags<D : Any> {
    data class Advertisement(val bleId: String, val owned: Boolean, val vehicle: Boolean)

    private class Seen {
        val handle = UUID.randomUUID().toString()
        var service = false
        var cq3 = false
        var cq4: Advertisement? = null
        var confirmedAt = 0L
        val protocol get() = if (cq4 != null) 4 else if (cq3) 3 else 2
    }

    private val seen = linkedMapOf<D, Seen>()

    fun observe(device: D, cq3: Boolean = false, cq4: Advertisement? = null, serviceSeen: Boolean = true, now: Long = 0) {
        // ponytail: cap candidates per scan; paginate only if more than 128 tags in range are needed.
        val entry = seen.getOrPut(device) { if (seen.size >= 128) return; Seen() }
        val previous = entry.cq4.takeIf { entry.service }
        if (serviceSeen) entry.service = true
        if (cq3) entry.cq3 = true
        if (cq4 != null) entry.cq4 = cq4
        if (entry.service && entry.cq4 != previous) entry.confirmedAt = now
    }

    private fun rows(ids: Set<String>?, confirmedBefore: Long): List<Map<String, Any>> {
        val confirmed = seen.values.filter { it.service }
        val counts = confirmed.mapNotNull { it.cq4?.bleId }.groupingBy { it }.eachCount()
        return confirmed.mapNotNull { tag ->
            val identity = tag.cq4
            if (identity != null && counts[identity.bleId] != 1) return@mapNotNull null
            if (ids != null && (identity?.owned != true || identity.bleId !in ids || tag.confirmedAt > confirmedBefore)) {
                return@mapNotNull null
            }
            buildMap {
                put("handle", tag.handle)
                put("name", if (identity?.vehicle == true) "Hộp xe" else "Thẻ thường")
                put("protocol", tag.protocol)
                if (identity != null) {
                    put("ble_id", identity.bleId)
                    put("owned", identity.owned)
                    put("kind", if (identity.vehicle) "vehicle" else "ordinary")
                }
            }
        }
    }

    fun rows() = rows(null, Long.MAX_VALUE)
    fun targetRows(ids: Set<String>, now: Long = Long.MAX_VALUE) = rows(ids, now - CONFLICT_WINDOW_MS)
    fun settledRows(ids: Set<String>, now: Long) = targetRows(ids, now).takeIf { it.size == ids.size }

    fun device(handle: String) = seen.entries.firstOrNull { it.value.service && it.value.handle == handle }?.key
    fun protocol(device: D) = seen[device]?.protocol
    fun vehicle(device: D) = seen[device]?.cq4?.vehicle == true
    fun ownedOrdinary(device: D) = seen[device]?.cq4?.let { it.owned && !it.vehicle } == true
    fun ownedVehicle(device: D) = seen[device]?.cq4?.let { it.owned && it.vehicle } == true
    fun clear() = seen.clear()

    companion object {
        val service: UUID = UUID.fromString("5b1c0001-14b7-4215-820c-88e8ad193bac")
        val info: UUID = UUID.fromString("5b1c0002-14b7-4215-820c-88e8ad193bac")
        val confirmation: UUID = UUID.fromString("5b1c0003-14b7-4215-820c-88e8ad193bac")
        val claim: UUID = UUID.fromString("5b1c0004-14b7-4215-820c-88e8ad193bac")
        val claim3: UUID = UUID.fromString("5b1c0005-14b7-4215-820c-88e8ad193bac")
        val operations: UUID = UUID.fromString("5b1c0006-14b7-4215-820c-88e8ad193bac")
        const val COMPANY_ID = 0xffff
        // ponytail: catch observed collisions over multiple advertisements; not cryptographic identity proof.
        const val CONFLICT_WINDOW_MS = 1_000L
        private val targetId = Regex("CQ-[0-9A-F]{16}")
        fun targetIds(raw: Any?): Set<String>? {
            val list = raw as? List<*> ?: return null
            if (list.size !in 1..16) return null
            val ids = mutableSetOf<String>()
            for (id in list) if (id !is String || !targetId.matches(id) || !ids.add(id)) return null
            return ids
        }

        fun advertisement(bytes: ByteArray?): Advertisement? {
            if (bytes?.size != 9) return null
            val marker = bytes[0].toInt()
            if (marker !in 0x40..0x43) return null
            val id = (1..8).joinToString("") { (bytes[it].toInt() and 0xff).toString(16).padStart(2, '0') }
            return Advertisement("CQ-${id.uppercase()}", marker and 1 != 0, marker >= 0x42)
        }
        const val WAITING = "CQ1:waiting"
        const val PRESSED = "CQ1:pressed"
        const val EXPIRED = "CQ1:expired"
        private const val PUBLIC_INFO = "CQ1:ordinary:unclaimed"
        private val bytes = PUBLIC_INFO.toByteArray(Charsets.US_ASCII)
        fun publicInfo(value: ByteArray?): String? = PUBLIC_INFO.takeIf { bytes.contentEquals(value) }
        fun confirmationState(value: ByteArray?): String? = when (val state = value?.toString(Charsets.US_ASCII)) {
            WAITING, PRESSED, EXPIRED -> state
            else -> null
        }
    }
}

/** Shared framing at the minimum ATT MTU of 23, leaving at most 20 bytes per frame. */
internal class OrdinaryClaim private constructor(val command: Int, private val envelope: ByteArray?, private val protocol: Int) {
    enum class Progress { MORE, WAITING, EXPIRED, REJECTED, COMPLETE, INVALID }

    val operational = command in 0x10..0x17
    val usesChallenge = protocol >= 3 && !operational
    val characteristic = when {
        operational -> OrdinaryTags.operations
        usesChallenge -> OrdinaryTags.claim3
        else -> OrdinaryTags.claim
    }
    val writes = if (envelope == null) listOf(byteArrayOf(0)) else (envelope.indices step 18).map { offset ->
        byteArrayOf(command.toByte(), offset.toByte()) + envelope.copyOfRange(offset, minOf(offset + 18, envelope.size))
    }
    // Establish encryption with a read: Android may retry the first protected write without its value.
    val initialWrite: ByteArray? get() = if (usesChallenge || operational) null else writes.first()
    private val response = ByteArray(when (command) {
        0x10, 0x15 -> 68
        0x11 -> 9
        0x12, 0x14 -> 1
        0x13 -> 93
        0x16 -> 28
        0x17 -> 16
        0 -> if (usesChallenge) 69 else 37
        else -> if (protocol == 4) 168 else if (protocol == 3) 152 else SIZE
    })
    private var offset = 0
    var result: ByteArray? = null
        private set

    fun selection() = byteArrayOf(8, offset.toByte())

    fun receive(frame: ByteArray?): Progress {
        if (offset == response.size || frame == null || frame.size < 3) return Progress.INVALID
        if (frame[0].toInt() != 0) {
            if (frame.size != 3 || frame[1].toInt() != 0 || frame[2].toInt() != 0) return Progress.INVALID
            return when (frame[0].toInt()) {
                1 -> if (offset == 0) Progress.WAITING else Progress.INVALID
                2 -> Progress.EXPIRED
                3 -> Progress.REJECTED
                else -> Progress.INVALID
            }
        }
        val count = minOf(response.size - offset, 17)
        if ((frame[1].toInt() and 0xff) != response.size || (frame[2].toInt() and 0xff) != offset ||
            frame.size != count + 3) return Progress.INVALID
        frame.copyInto(response, offset, 3)
        offset += count
        if (offset != response.size) return Progress.MORE
        val valid = when {
            command == 0x12 || command == 0x14 -> response[0].toInt() == 1
            command == 0x13 -> {
                val flags = response[0].toInt()
                flags in 0..3 && if (flags and 1 != 0) {
                    response[1] == 67.toByte() && response[2] == 81.toByte() &&
                        response[3] == 82.toByte() && response[4] == 49.toByte()
                } else (1 until response.size).all { response[it] == 0.toByte() }
            }
            operational -> true
            usesChallenge && envelope == null -> response[0].toInt() == 4 && validGeneration(response, 65)
            usesChallenge -> envelope!!.indices.all { response[it] == envelope[it] }
            envelope == null -> validGeneration(response, 32) && response[36] in 0..2
            else -> response[0].toInt() == command + 1 && (1 until PAYLOAD_SIZE).all { response[it] == envelope[it] }
        }
        if (!valid) return Progress.INVALID
        result = response
        return Progress.COMPLETE
    }

    companion object {
        private const val SIZE = 165
        private const val PAYLOAD_SIZE = 101
        private val cq3Prefix = byteArrayOf(67, 81, 51, 1)

        private fun validGeneration(bytes: ByteArray, start: Int) =
            bytes[start] >= 0 && (start until start + 4).any { bytes[it].toInt() != 0 }

        fun start(command: Int, envelope: ByteArray?, protocol: Int = 2): OrdinaryClaim? = when {
            protocol !in 2..4 -> null
            command == 0 && envelope == null -> OrdinaryClaim(command, null, protocol)
            protocol >= 3 && command == 1 && envelope?.size == 88 &&
                cq3Prefix.indices.all { envelope[it] == cq3Prefix[it] } &&
                validGeneration(envelope, 36) -> OrdinaryClaim(command, envelope.copyOf(), protocol)
            protocol == 2 && (command == 1 || command == 3 || command == 5) && envelope?.size == SIZE &&
                envelope[0].toInt() == command && validGeneration(envelope, 33) -> OrdinaryClaim(command, envelope.copyOf(), protocol)
            else -> null
        }

        fun startOperational(command: Int, payload: ByteArray): OrdinaryClaim? {
            val expected = when (command) { 0x10 -> 40; 0x11, 0x12, 0x13 -> 16; 0x14 -> 24; 0x15 -> 36; else -> return null }
            return if (payload.size == expected) OrdinaryClaim(command, payload, 4) else null
        }

        fun startVehicleWifi(command: Int, payload: ByteArray): OrdinaryClaim? {
            val expected = when (command) { 0x16 -> 12; 0x17 -> 113; else -> return null }
            return if (payload.size == expected) OrdinaryClaim(command, payload, 4) else null
        }
    }
}
