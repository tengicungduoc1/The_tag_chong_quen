package vn.chongquen.chong_quen

private fun String.hex() = chunked(2).map { it.toInt(16).toByte() }.toByteArray()

fun main() {
    val cap = "0102030405060708090a0b0c0d0e0f10".hex()
    val client = "0102030405060708090a0b0c".hex()
    val proof = "112233445566778899aabbcc89c07ed7b219625900e9bb6a54fe8c6b".hex()
    val sealed = ("c6d6d27d51fd2af936e00f424132c731ffaf361c2dd6d5d89b00c28ceb4b3b0c721" +
        "b0a8ba8e6f991167b2d9ae4a8fef2dbe44100e65b82d58347a2143eecaaeeea70" +
        "c095e26c3690a78dbed5f5513ac5a65920116507b7b3187109f39a9a3fc9bf4ad" +
        "67bc208651510df0c15285dd6d80a").hex()
    val receipt = "ac1e8c7d54a6bd05ec73173c5a795153".hex()
    val session = checkNotNull(VehicleWifiExchange.start(cap, "Lab-24", "pass1234", client))
    check(session.begin.initialWrite == null && session.begin.characteristic == OrdinaryTags.operations)
    check(session.begin.writes.single().contentEquals(byteArrayOf(0x16, 0) + client))
    check(OrdinaryClaim.startOperational(0x16, client) == null)
    check(OrdinaryClaim.startOperational(0x17, sealed) == null)
    check(!session.confirm(receipt))
    val set = checkNotNull(session.afterChallenge(proof))
    check(set.command == 0x17 && set.writes.flatMap { it.drop(2) }.toByteArray().contentEquals(sealed))
    check(session.afterChallenge(proof) == null)
    check(!session.confirm(receipt.copyOf().apply { this[15] = 0 }))
    check(session.confirm(receipt))
    session.destroy()
    check(!session.confirm(receipt))
    val forged = checkNotNull(VehicleWifiExchange.start(cap, "Lab-24", "pass1234", client))
    check(forged.afterChallenge(proof.copyOf().apply { this[27] = 0 }) == null)
    check(forged.afterChallenge(proof) == null)
    forged.destroy()
    val stale = checkNotNull(VehicleWifiExchange.start(cap, "Lab-24", "pass1234", client.copyOf().apply { this[0] = 0 }))
    check(stale.afterChallenge(proof) == null)
    stale.destroy()
    check(VehicleWifiExchange.start(cap, "é".repeat(17), "pass1234", client) == null)
    check(VehicleWifiExchange.start(cap, "Lab-24", "short", client) == null)
    check(VehicleWifiExchange.start(cap, "", "pass1234", client) == null)
    check(VehicleWifiExchange.start(ByteArray(16), "Lab-24", "pass1234", client) == null)
    val clear = checkNotNull(VehicleWifiExchange.start(cap, "", "", client))
    checkNotNull(clear.afterChallenge(proof))
    clear.destroy()
    println("Vehicle Wi-Fi crypto and BLE framing PASS")
}
