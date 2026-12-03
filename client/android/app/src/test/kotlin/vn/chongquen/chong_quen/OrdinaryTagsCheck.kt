package vn.chongquen.chong_quen

// Standalone JVM check; no radio, Android framework, or test dependency required.
fun main() {
    val tags = OrdinaryTags<String>()
    tags.observe("private-device-A")
    tags.observe("private-device-A")
    tags.observe("private-device-B", true)
    val rows = tags.rows()
    check(rows.size == 2)
    val handles = rows.map { it.getValue("handle") as String }
    check(handles.distinct().size == 2 && handles.none { it.contains("private-device") })
    check(rows.all { it.keys == setOf("handle", "name", "protocol") && it["name"] == "Thẻ thường" })
    check(rows.map { it["protocol"] } == listOf(2, 3))
    check(tags.device(handles[1]) == "private-device-B" && tags.device("private-device-B") == null)
    tags.clear()
    tags.observe("private-device-A")
    check(handles.all { tags.device(it) == null } && tags.rows().single()["handle"] !in handles)

    val expected = "CQ1:ordinary:unclaimed".toByteArray(Charsets.US_ASCII)
    check(OrdinaryTags.publicInfo(expected) == "CQ1:ordinary:unclaimed")
    for (wrong in listOf(null, expected.copyOf(expected.size - 1), expected + 0, byteArrayOf(-1))) {
        check(OrdinaryTags.publicInfo(wrong) == null)
    }

    check(OrdinaryTags.confirmation.toString() == "5b1c0003-14b7-4215-820c-88e8ad193bac")
    for (state in listOf("CQ1:waiting", "CQ1:pressed", "CQ1:expired")) {
        val wire = state.toByteArray(Charsets.US_ASCII)
        check(OrdinaryTags.confirmationState(wire) == state)
        check(OrdinaryTags.confirmationState(wire + 0) == null)
        check(OrdinaryTags.confirmationState(wire.copyOf(wire.size - 1)) == null)
        check(OrdinaryTags.publicInfo(wire) == null)
    }
    for (wrong in listOf(null, expected, byteArrayOf(-1), "CQ1:Pressed".toByteArray(Charsets.US_ASCII))) {
        check(OrdinaryTags.confirmationState(wrong) == null)
    }

    checkClaimExchange()
    checkCq4()
    checkTargetedScan()
    val challenge = ByteArray(88).apply {
        byteArrayOf(67, 81, 51, 1).copyInto(this)
        this[39] = 1
    }
    val proof = challenge + ByteArray(64)
    val cq3 = checkNotNull(OrdinaryClaim.start(1, challenge, protocol = 3))
    check(cq3.writes.size == 5 && cq3.writes.all { it.size <= 20 })
    check(checkNotNull(OrdinaryClaim.start(0, null, protocol = 3)).initialWrite == null)
    check(checkNotNull(OrdinaryClaim.start(0, null)).initialWrite?.contentEquals(byteArrayOf(0)) == true)
    check(OrdinaryClaim.start(1, challenge) == null)
    for (offset in proof.indices step 17) {
        check(cq3.receive(ready(proof, offset)) ==
            if (offset + 17 >= proof.size) OrdinaryClaim.Progress.COMPLETE else OrdinaryClaim.Progress.MORE)
    }
    check(proof.contentEquals(cq3.result))
}

private fun checkTargetedScan() {
    val a = "CQ-0011223344556677"
    val b = "CQ-8899AABBCCDDEEFF"
    val tags = OrdinaryTags<String>()
    val requested = checkNotNull(OrdinaryTags.targetIds(listOf(a, b)))
    check(OrdinaryTags.targetIds(listOf(a.lowercase())) == null)
    check(OrdinaryTags.targetIds(listOf(a, a)) == null)
    check(OrdinaryTags.targetIds(emptyList<String>()) == null)
    check(OrdinaryTags.targetIds(List(17) { "CQ-%016X".format(it) }) == null)
    tags.observe("stranger", cq4 = OrdinaryTags.Advertisement("CQ-7777777777777777", true, vehicle = false))
    tags.observe("unclaimed", cq4 = OrdinaryTags.Advertisement(a, false, vehicle = false))
    check(tags.targetRows(requested).isEmpty()) { "An unrelated or unowned tag cannot finish a requested scan" }
    tags.observe("unclaimed", cq4 = OrdinaryTags.Advertisement(a, true, vehicle = false))
    tags.observe("second", cq4 = OrdinaryTags.Advertisement(b, true, vehicle = false), serviceSeen = false)
    check(tags.targetRows(requested).map { it["ble_id"] } == listOf(a))
    tags.observe("second")
    check(tags.targetRows(requested).map { it["ble_id"] }.toSet() == requested)
    check(tags.settledRows(requested, 500) == null) { "First matches must not finish the scan immediately" }
    check(tags.settledRows(requested, 1_000)?.size == 2)
    tags.observe("duplicate", cq4 = OrdinaryTags.Advertisement(a, true, vehicle = false))
    check(tags.targetRows(requested).map { it["ble_id"] } == listOf(b))
    for ((first, second) in listOf("A" to "B", "B" to "A")) {
        val observed = OrdinaryTags<String>()
        val sameId = OrdinaryTags.Advertisement(a, true, vehicle = false)
        val target = setOf(a)
        observed.observe(first, cq4 = sameId)
        check(observed.settledRows(target, 500) == null)
        observed.observe(second, cq4 = sameId)
        check(observed.settledRows(target, 1_000) == null && observed.targetRows(target).isEmpty())
    }
}

private fun checkCq4() {
    val advertised = byteArrayOf(0x40, 0, 1, 2, 0x7f, 0x80.toByte(), 0xab.toByte(), 0xcd.toByte(), 0xff.toByte())
    val free = checkNotNull(OrdinaryTags.advertisement(advertised))
    val owned = checkNotNull(OrdinaryTags.advertisement(advertised.copyOf().apply { this[0] = 0x41 }))
    check(free.bleId == "CQ-0001027F80ABCDFF" && !free.owned)
    check(owned.bleId == free.bleId && owned.owned)
    for (wrong in listOf(null, advertised + 0, advertised.copyOf(8), advertised.copyOf().apply { this[0] = 0x44 })) {
        check(OrdinaryTags.advertisement(wrong) == null)
    }
    val tags = OrdinaryTags<String>()
    tags.observe("device-A", cq4 = free, serviceSeen = false)
    check(tags.rows().isEmpty())
    tags.observe("device-A") // The service and manufacturer payload may be seen separately.
    val row = tags.rows().single()
    check(row["ble_id"] == "CQ-0001027F80ABCDFF" && row["owned"] == false && row["protocol"] == 4)
    tags.observe("device-A", cq4 = owned)
    check(tags.rows().single() == row + ("owned" to true))
    check(tags.device(row["handle"] as String) == "device-A")
    tags.observe("device-B", cq4 = owned)
    check(tags.rows().isEmpty()) // Never pick arbitrarily between duplicated public IDs.

    for (marker in 0x42..0x43) {
        tags.clear()
        val box = OrdinaryTags.advertisement(advertised.copyOf().apply { this[0] = marker.toByte() })
        check(box != null) { "Expected CQ4 box advertisement marker $marker" }
        tags.observe("box", cq4 = box)
        check(tags.rows().single()["kind"] == "vehicle" && tags.rows().single()["owned"] == (marker == 0x43))
    }

    val monitor = checkNotNull(OrdinaryClaim.startOperational(0x15, ByteArray(36)))
    check(monitor.operational && monitor.writes.map { it.size } == listOf(20, 20))
    check(OrdinaryClaim.startOperational(0x15, ByteArray(35)) == null)
    check(OrdinaryClaim.startOperational(0x15, ByteArray(37)) == null)
    val monitorAck = ByteArray(68) { (it + 1).toByte() }
    check(monitor.receive(ready(monitorAck.copyOf(67), 0)) == OrdinaryClaim.Progress.INVALID)
    for (offset in monitorAck.indices step 17) {
        check(monitor.selection().contentEquals(byteArrayOf(8, offset.toByte())))
        check(monitor.receive(ready(monitorAck, offset)) ==
            if (offset + 17 >= monitorAck.size) OrdinaryClaim.Progress.COMPLETE else OrdinaryClaim.Progress.MORE)
    }
    check(monitorAck.contentEquals(monitor.result))

    val body = ByteArray(88).apply { byteArrayOf(67, 81, 51, 1).copyInto(this); this[39] = 1 }
    val proof = body + ByteArray(64) + ByteArray(16) { 0x44 }
    val hint = checkNotNull(OrdinaryClaim.start(0, null, protocol = 4))
    check(hint.initialWrite == null) { "CQ4 must complete a protected read before writing command 0x00" }
    check(hint.writes.single().contentEquals(byteArrayOf(0)))
    val claim = checkNotNull(OrdinaryClaim.start(1, body, protocol = 4))
    check(claim.receive(ready(proof.copyOf(152), 0)) == OrdinaryClaim.Progress.INVALID)
    for (offset in proof.indices step 17) {
        check(claim.receive(ready(proof, offset)) ==
            if (offset + 17 >= proof.size) OrdinaryClaim.Progress.COMPLETE else OrdinaryClaim.Progress.MORE)
    }
    check(proof.contentEquals(claim.result))

    for ((command, inSize, outSize) in listOf(Triple(0x10, 40, 68), Triple(0x11, 16, 9), Triple(0x12, 16, 1))) {
        val input = ByteArray(inSize) { (it + 1).toByte() }
        check(OrdinaryClaim.startOperational(command, input.copyOf(inSize - 1)) == null)
        check(OrdinaryClaim.startOperational(command, input + 0) == null)
        val op = checkNotNull(OrdinaryClaim.startOperational(command, input))
        check(op.initialWrite == null)
        check(op.characteristic.toString() == "5b1c0006-14b7-4215-820c-88e8ad193bac")
        check(op.writes.map { it.size } == if (command == 0x10) listOf(20, 20, 6) else listOf(18))
        val pos = if (command == 0x10) listOf(0, 18, 36) else listOf(0)
        check(op.writes.map { it[0].toInt() } == pos.map { command })
        check(op.writes.map { it[1].toInt() } == pos)
        check(op.writes.flatMap { it.drop(2) } == input.toList())
        check(op.receive(byteArrayOf(1, 0, 0)) == OrdinaryClaim.Progress.WAITING)
        check(op.receive(byteArrayOf(2, 0, 0)) == OrdinaryClaim.Progress.EXPIRED)
        check(op.receive(byteArrayOf(3, 0, 0)) == OrdinaryClaim.Progress.REJECTED)
        val response = ByteArray(outSize) { (it + 1).toByte() }
        check(op.receive(ready(response + 0, 0)) == OrdinaryClaim.Progress.INVALID)
        for (offset in response.indices step 17) {
            check(op.selection().contentEquals(byteArrayOf(8, offset.toByte())))
            check(op.receive(ready(response, offset)) ==
                if (offset + 17 >= response.size) OrdinaryClaim.Progress.COMPLETE else OrdinaryClaim.Progress.MORE)
        }
        check(response.contentEquals(op.result))
    }
    check(OrdinaryClaim.startOperational(8, ByteArray(16)) == null)
    val notRung = checkNotNull(OrdinaryClaim.startOperational(0x12, ByteArray(16)))
    check(notRung.receive(byteArrayOf(0, 1, 0, 0)) == OrdinaryClaim.Progress.INVALID && notRung.result == null)

    val report = ByteArray(93).apply {
        this[0] = 3 // Record and overflow flags.
        "CQR1".toByteArray(Charsets.US_ASCII).copyInto(this, 1)
        this[8] = 1
        this[9] = 1
        this[13] = 1
    }
    val history = checkNotNull(OrdinaryClaim.startOperational(0x13, ByteArray(16)))
    check(history.writes.single().size == 18 && history.operational)
    check(history.receive(ready(report.copyOf(92), 0)) == OrdinaryClaim.Progress.INVALID)
    for (offset in report.indices step 17) {
        check(history.selection().contentEquals(byteArrayOf(8, offset.toByte())))
        val expected = if (offset + 17 >= report.size) OrdinaryClaim.Progress.COMPLETE else OrdinaryClaim.Progress.MORE
        check(history.receive(ready(report, offset)) == expected)
    }
    check(history.result.contentEquals(report))
    check(OrdinaryClaim.startOperational(0x14, ByteArray(23)) == null)
    val ack = checkNotNull(OrdinaryClaim.startOperational(0x14, ByteArray(24)))
    check(ack.writes.map { it.size } == listOf(20, 8))
    check(ack.receive(ready(byteArrayOf(0), 0)) == OrdinaryClaim.Progress.INVALID)
    val retry = checkNotNull(OrdinaryClaim.startOperational(0x14, ByteArray(24)))
    check(retry.receive(ready(byteArrayOf(1), 0)) == OrdinaryClaim.Progress.COMPLETE)
}

private fun checkClaimExchange() {
    check(OrdinaryTags.claim.toString() == "5b1c0004-14b7-4215-820c-88e8ad193bac")
    for (command in listOf(0, 1, 3, 5)) {
        val total = if (command == 0) 37 else 165
        val envelope = if (command == 0) null else ByteArray(total) { it.toByte() }.apply {
            this[0] = command.toByte()
            fill(0, 33, 36)
            this[36] = 1
        }
        val exchange = checkNotNull(OrdinaryClaim.start(command, envelope))
        check(exchange.result == null)
        if (envelope == null) {
            check(exchange.writes.single().contentEquals(byteArrayOf(0)))
        } else {
            check(exchange.writes.size == 10)
            for ((index, frame) in exchange.writes.withIndex()) {
                val offset = index * 18
                check(frame.size <= 20 && frame[0] == command.toByte() && frame[1] == offset.toByte())
                check(frame.copyOfRange(2, frame.size).contentEquals(envelope.copyOfRange(offset, minOf(offset + 18, total))))
            }
        }
        check(exchange.selection().contentEquals(byteArrayOf(8, 0)))
        repeat(2) { check(exchange.receive(byteArrayOf(1, 0, 0)) == OrdinaryClaim.Progress.WAITING) }
        check(exchange.selection().contentEquals(byteArrayOf(8, 0)))
        val reply = envelope?.copyOf()?.apply {
            this[0] = (command + 1).toByte()
            fill(42, 101) // The response signature is not the server signature.
        } ?: ByteArray(total).apply { this[35] = 1; this[36] = 2 }
        for (offset in 0 until total step 17) {
            check(exchange.selection().contentEquals(byteArrayOf(8, offset.toByte())))
            val next = minOf(offset + 17, total)
            check(exchange.receive(ready(reply, offset)) == if (next == total) OrdinaryClaim.Progress.COMPLETE else OrdinaryClaim.Progress.MORE)
        }
        check(reply.contentEquals(exchange.result))
        check(exchange.receive(byteArrayOf(1, 0, 0)) == OrdinaryClaim.Progress.INVALID)

        val badReply = reply.copyOf().apply { this[if (command == 0) 36 else 100] = 3 }
        val badExchange = checkNotNull(OrdinaryClaim.start(command, envelope))
        for (offset in 0 until total step 17) {
            check(badExchange.receive(ready(badReply, offset)) ==
                if (offset + 17 >= total) OrdinaryClaim.Progress.INVALID else OrdinaryClaim.Progress.MORE)
        }
        check(badExchange.result == null)
        if (envelope != null) {
            check(OrdinaryClaim.start(command, envelope.copyOf(164)) == null)
            check(OrdinaryClaim.start(command, envelope.copyOf().apply { this[33] = 0x80.toByte() }) == null)
            check(OrdinaryClaim.start(command, envelope.copyOf().apply { this[36] = 0 }) == null)
            check(OrdinaryClaim.start(command, envelope.copyOf().apply { this[0] = 2 }) == null)
        }
    }
    check(OrdinaryClaim.start(0, byteArrayOf()) == null)
    check(OrdinaryClaim.start(1, null) == null)
    check(OrdinaryClaim.start(8, null) == null)
    val hint = checkNotNull(OrdinaryClaim.start(0, null))
    for (malformed in listOf(
        null, byteArrayOf(), byteArrayOf(0, 37), byteArrayOf(1, 0, 0, 0),
        byteArrayOf(2, 37, 0), byteArrayOf(3, 0, 1), byteArrayOf(4, 0, 0),
        byteArrayOf(0, 165.toByte(), 0) + ByteArray(17), byteArrayOf(0, 37, 1) + ByteArray(17),
        byteArrayOf(0, 37, 0) + ByteArray(16), byteArrayOf(0, 37, 0) + ByteArray(18),
    )) {
        check(hint.receive(malformed) == OrdinaryClaim.Progress.INVALID)
        check(hint.selection().contentEquals(byteArrayOf(8, 0)))
    }
    check(hint.receive(byteArrayOf(2, 0, 0)) == OrdinaryClaim.Progress.EXPIRED)
    check(hint.receive(byteArrayOf(3, 0, 0)) == OrdinaryClaim.Progress.REJECTED)
}

private fun ready(data: ByteArray, offset: Int): ByteArray =
    byteArrayOf(0, data.size.toByte(), offset.toByte()) + data.copyOfRange(offset, minOf(offset + 17, data.size))
