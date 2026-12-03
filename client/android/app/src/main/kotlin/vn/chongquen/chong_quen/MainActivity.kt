package vn.chongquen.chong_quen

import android.Manifest.permission.*
import android.annotation.SuppressLint
import android.bluetooth.*
import android.bluetooth.le.*
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import android.os.SystemClock
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

@SuppressLint("MissingPermission") // Checked before each operation; revocation is also handled.
class MainActivity : FlutterActivity() {
    private val main = Handler(Looper.getMainLooper())
    private val tags = OrdinaryTags<BluetoothDevice>()
    private var channel: MethodChannel? = null
    private var pending: MethodChannel.Result? = null
    private var scanning = false
    private var scanTargets: Set<String>? = null
    private var timer: Runnable? = null
    private var poll: Runnable? = null
    private var stopScan: (() -> Unit)? = null
    private var gatt: BluetoothGatt? = null
    private var awaitingPairing = false
    private var continueAfterPairing: (() -> Unit)? = null
    private var continueClaim3: ((BluetoothDevice, OrdinaryClaim) -> Unit)? = null
    private var vehicleWifi: VehicleWifiExchange? = null
    private var resumed = false
    private var nextPermissionCode = 4200
    private var permissionCode: Int? = null
    private var grantedAwaitingResume = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        HistoryQueue.install(flutterEngine, this)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vn.chongquen/nearby").also {
            it.setMethodCallHandler(::handle)
        }
    }

    private fun permissions() = if (Build.VERSION.SDK_INT >= 31) arrayOf(BLUETOOTH_SCAN, BLUETOOTH_CONNECT)
        else arrayOf(ACCESS_FINE_LOCATION)

    private fun hasPermissions() = permissions().all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
    private fun adapter() = getSystemService(BluetoothManager::class.java)?.adapter

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        var claim: OrdinaryClaim? = null
        var wifi: VehicleWifiExchange? = null
        var targets: Set<String>? = null
        val device = when (call.method) {
            "cancel" -> {
                if (call.arguments != null) return result.error("invalid", null, null)
                finishOperation("cancelled")
                return result.success(null)
            }
            "discover" -> {
                if (call.arguments != null) {
                    targets = OrdinaryTags.targetIds(call.arguments) ?: return result.error("invalid", null, null)
                }
                null
            }
            "inspect", "confirm", "claimExchange", "claim3Exchange", "tagExchange", "vehicleWifi" -> {
                val args = call.arguments as? Map<*, *> ?: return result.error("invalid", null, null)
                val handle = args["handle"] as? String ?: return result.error("invalid", null, null)
                if (pending != null) return result.error("busy", null, null)
                val selected = tags.device(handle) ?: return result.error("invalid", null, null)
                val protocol = tags.protocol(selected) ?: return result.error("invalid", null, null)
                when (call.method) {
                    "vehicleWifi" -> {
                        if (args.size != 4 || !tags.ownedVehicle(selected) || !resumed || continueClaim3 != null) {
                            return result.error("invalid", null, null)
                        }
                        val cap = args["capability"] as? ByteArray ?: return result.error("invalid", null, null)
                        wifi = try {
                            val ssid = args["ssid"] as? String ?: return result.error("invalid", null, null)
                            val password = args["password"] as? String ?: return result.error("invalid", null, null)
                            VehicleWifiExchange.start(cap, ssid, password)
                        } finally {
                            cap.fill(0)
                        }
                        claim = wifi?.begin ?: return result.error("invalid", null, null)
                    }
                    "tagExchange" -> {
                        val command = args["command"] as? Int ?: return result.error("invalid", null, null)
                        val payload = args["payload"] as? ByteArray ?: return result.error("invalid", null, null)
                        if (!tags.ownedOrdinary(selected) || args.size != 3) return result.error("invalid", null, null)
                        claim = OrdinaryClaim.startOperational(command, payload) ?: return result.error("invalid", null, null)
                    }
                    "claimExchange", "claim3Exchange" -> {
                        val command = args["command"] as? Int ?: return result.error("invalid", null, null)
                        val envelope = args["envelope"]
                        val vehicle = args["kind"] == "vehicle"
                        if (args.keys.any { it !in setOf("handle", "command", "envelope", "kind") } ||
                            (args.containsKey("kind") && !vehicle) || vehicle != tags.vehicle(selected) ||
                            (envelope != null && envelope !is ByteArray) ||
                            ((call.method == "claim3Exchange") != (protocol >= 3))) return result.error("invalid", null, null)
                        claim = OrdinaryClaim.start(command, envelope, protocol) ?: return result.error("invalid", null, null)
                    }
                    else -> if (args.size != 1 || tags.vehicle(selected)) return result.error("invalid", null, null)
                }
                selected
            }
            else -> return result.notImplemented()
        }
        if (pending != null) return result.error("busy", null, null)
        if (!resumed) return result.error("disconnected", null, null)
        val nextClaim = claim
        if (device != null && nextClaim?.usesChallenge == true && nextClaim.command == 1) {
            val resume = continueClaim3 ?: return result.error("disconnected", null, null)
            pending = result
            guarded { if (radioReady()) resume(device, nextClaim) }
            return
        }
        if (continueClaim3 != null) return result.error("busy", null, null)
        vehicleWifi = wifi
        pending = result
        scanning = device == null
        scanTargets = targets
        if (scanning) tags.clear()
        guarded {
            if (!packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE) || adapter() == null) {
                finishOperation("unavailable")
            } else if (!hasPermissions()) {
                if (device != null) return@guarded finishOperation("permission") // Rediscover after revocation.
                val code = nextPermissionCode
                nextPermissionCode = if (code == 31999) 4200 else code + 1
                permissionCode = code
                deadline(60_000) { finishOperation("timeout") }
                requestPermissions(permissions(), code)
            } else if (device == null) startScan() else if (radioReady()) {
                val exchange = claim
                if (exchange == null) readTag(device, confirm = call.method == "confirm")
                else claimTag(device, exchange)
            }
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (requestCode != permissionCode) {
            super.onRequestPermissionsResult(requestCode, permissions, grantResults)
            return
        }
        permissionCode = null
        if (grantResults.isEmpty() || !hasPermissions()) return finishOperation("permission")
        if (resumed) guarded { startScan() } else grantedAwaitingResume = true
    }

    private fun radioReady(): Boolean {
        val radio = adapter()
        val error = when {
            !hasPermissions() -> "permission"
            radio == null -> "unavailable"
            !radio.isEnabled -> "disabled"
            else -> return true
        }
        finishOperation(error)
        return false
    }

    private fun startScan() {
        if (!radioReady()) return
        val scanner = adapter()?.bluetoothLeScanner ?: return finishOperation("unavailable")
        val owner = pending ?: return
        val targets = scanTargets
        fun finishIfSettled(): Boolean {
            val found = targets?.let { tags.settledRows(it, SystemClock.elapsedRealtime()) } ?: return false
            finishOperation(value = found)
            return true
        }
        val service = ParcelUuid(OrdinaryTags.service)
        val claim3Service = ParcelUuid(OrdinaryTags.claim3)
        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                val record = result.scanRecord ?: return
                val services = record.serviceUuids.orEmpty()
                val ordinary = service in services
                val cq3 = claim3Service in services
                val cq4 = OrdinaryTags.advertisement(record.getManufacturerSpecificData(OrdinaryTags.COMPANY_ID))
                if (!ordinary && !cq3 && cq4 == null) return
                if (targets != null && cq4 != null && cq4.bleId !in targets) return
                main.post {
                    if (pending !== owner) return@post
                    tags.observe(result.device, cq3, cq4, ordinary, SystemClock.elapsedRealtime())
                    if (targets != null && !finishIfSettled() && poll == null && tags.targetRows(targets).size == targets.size) {
                        poll = Runnable {
                            poll = null
                            if (pending === owner) finishIfSettled()
                        }.also { main.postDelayed(it, OrdinaryTags.CONFLICT_WINDOW_MS) }
                    }
                }
            }
            override fun onScanFailed(errorCode: Int) {
                main.post { if (pending === owner) guarded {
                    if (radioReady()) finishOperation(if (errorCode == SCAN_FAILED_FEATURE_UNSUPPORTED) "unavailable" else "busy")
                } }
            }
        }
        // Legacy advertisements can put the service only in the scan response.
        val filters = listOf(ScanFilter.Builder().setServiceUuid(service).build()) + (0x40..0x43).map { state ->
            ScanFilter.Builder().setManufacturerData(OrdinaryTags.COMPANY_ID, byteArrayOf(state.toByte())).build()
        }
        stopScan = { scanner.stopScan(callback) }
        scanner.startScan(filters, ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), callback)
        deadline(5_000) { guarded {
            if (radioReady()) finishOperation(value = targets?.let { tags.targetRows(it, SystemClock.elapsedRealtime()) } ?: tags.rows())
        } }
    }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION") // Android 12 and older use the three-argument read callback.
    private fun readTag(device: BluetoothDevice, confirm: Boolean) {
        val uuid = if (confirm) OrdinaryTags.confirmation else OrdinaryTags.info
        val timeout = { guarded { if (radioReady()) finishOperation("timeout") } }
        val callback = object : BluetoothGattCallback() {
            var discovering = false
            var target: BluetoothGattCharacteristic? = null
            var reading = false
            var confirmationStarted = false
            fun dispatch(link: BluetoothGatt, block: () -> Unit) {
                main.post { if (link === gatt) guarded { if (radioReady()) block() } }
            }
            fun read(link: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
                reading = true
                if (!link.readCharacteristic(characteristic)) finishOperation("disconnected")
            }
            override fun onConnectionStateChange(link: BluetoothGatt, status: Int, newState: Int) = dispatch(link) {
                if (status != BluetoothGatt.GATT_SUCCESS || newState == BluetoothProfile.STATE_DISCONNECTED) {
                    finishOperation("disconnected")
                } else if (newState == BluetoothProfile.STATE_CONNECTED && !discovering) {
                    discovering = true
                    if (!link.discoverServices()) finishOperation("disconnected")
                }
            }
            override fun onServicesDiscovered(link: BluetoothGatt, status: Int) = dispatch(link) {
                if (!discovering || target != null) return@dispatch
                if (status != BluetoothGatt.GATT_SUCCESS) return@dispatch finishOperation("disconnected")
                val characteristic = link.getService(OrdinaryTags.service)?.getCharacteristic(uuid)
                if (characteristic == null || characteristic.properties != BluetoothGattCharacteristic.PROPERTY_READ) {
                    return@dispatch finishOperation("invalid")
                }
                target = characteristic
                read(link, characteristic)
            }
            fun received(link: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray?, status: Int) {
                // Parse on the callback thread; the pre-33 characteristic value can be overwritten.
                val state = if (confirm) OrdinaryTags.confirmationState(value) else OrdinaryTags.publicInfo(value)
                dispatch(link) {
                    if (!reading || characteristic !== target) return@dispatch
                    reading = false
                    when {
                        status != BluetoothGatt.GATT_SUCCESS -> finishOperation("disconnected")
                        state == null -> finishOperation("invalid")
                        confirm && state == OrdinaryTags.EXPIRED -> finishOperation("timeout")
                        confirm && state == OrdinaryTags.WAITING -> {
                            if (!confirmationStarted) {
                                confirmationStarted = true
                                // Firmware owns the 25 s window; allow a final poll and ATT response.
                                deadline(27_000, timeout)
                            }
                            // Queue only after the previous ATT read completed, against this exact link.
                            poll = Runnable {
                                poll = null
                                if (link === gatt) guarded { if (radioReady()) read(link, characteristic) }
                            }.also { main.postDelayed(it, 600) }
                        }
                        else -> finishOperation(value = state)
                    }
                }
            }
            override fun onCharacteristicRead(link: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
                if (Build.VERSION.SDK_INT < 33) received(link, characteristic, characteristic.value, status)
            }
            override fun onCharacteristicRead(link: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray, status: Int) {
                received(link, characteristic, value, status)
            }
        }
        gatt = device.connectGatt(this, false, callback, BluetoothDevice.TRANSPORT_LE) ?: return finishOperation("unavailable")
        deadline(12_000, timeout)
    }

    private enum class ClaimPhase { CONNECT, DISCOVER, ENCRYPT, UPLOAD, SELECT, READ, WAIT, CHALLENGE }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    private fun claimTag(device: BluetoothDevice, initial: OrdinaryClaim, attempt: Int = 1) {
        var owner = pending ?: return
        var exchange = initial
        val wifi = vehicleWifi
        fun retry(error: String) {
            if (attempt == 3) return finishOperation(error)
            timer?.let(main::removeCallbacks)
            timer = null
            closeGatt()
            // ponytail: retry the same peripheral after its 1 s advertising backoff; rediscover if the handle expires.
            poll = Runnable {
                poll = null
                if (pending === owner) guarded { if (radioReady()) claimTag(device, exchange, attempt + 1) }
            }.also { main.postDelayed(it, 1_200) }
        }
        val timeout = { guarded { if (radioReady()) finishOperation("timeout") } }
        val callback = object : BluetoothGattCallback() {
            var phase = ClaimPhase.CONNECT
            var target: BluetoothGattCharacteristic? = null
            var upload = 0

            fun dispatch(link: BluetoothGatt, action: () -> Unit) {
                main.post {
                    if (link === gatt && (pending === owner || phase == ClaimPhase.CHALLENGE)) {
                        guarded { if (radioReady()) action() }
                    }
                }
            }

            fun reportComplete(link: BluetoothGatt) {
                if (wifi != null) {
                    val proof = exchange.result ?: return finishOperation("rejected")
                    if (exchange.command == 0x16) {
                        exchange = wifi.afterChallenge(proof) ?: return finishOperation("rejected")
                        upload = 0
                        deadline(10_000, timeout)
                        write(link, ClaimPhase.UPLOAD, exchange.writes[upload])
                        return
                    }
                    return if (exchange.command == 0x17 && wifi.confirm(proof)) finishOperation(value = true)
                        else finishOperation("rejected")
                }
                if (!exchange.usesChallenge || exchange.command != 0) {
                    return finishOperation(value = exchange.result)
                }
                // Hold this encrypted GATT while HTTPS obtains the challenge. Never reconnect
                // for command 1: Android can otherwise try a bond this tag did not retain.
                phase = ClaimPhase.CHALLENGE
                pending = null
                deadline(25_000) { finishOperation("timeout") }
                continueClaim3 = resume@{ selected, next ->
                    val request = pending ?: return@resume
                    if (device != selected || link !== gatt || phase != ClaimPhase.CHALLENGE) {
                        return@resume finishOperation("disconnected")
                    }
                    continueClaim3 = null
                    owner = request
                    exchange = next
                    upload = 0
                    deadline(12_000, timeout)
                    write(link, ClaimPhase.UPLOAD, exchange.writes[upload])
                }
                owner.success(exchange.result)
            }

            fun write(link: BluetoothGatt, next: ClaimPhase, frame: ByteArray) {
                val characteristic = target ?: return finishOperation("invalid")
                phase = next
                val started = if (Build.VERSION.SDK_INT >= 33) {
                    link.writeCharacteristic(characteristic, frame, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT) ==
                        BluetoothStatusCodes.SUCCESS
                } else {
                    characteristic.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                    characteristic.setValue(frame) && link.writeCharacteristic(characteristic)
                }
                if (!started) finishOperation("disconnected")
            }

            fun select(link: BluetoothGatt) = write(link, ClaimPhase.SELECT, exchange.selection())

            fun afterPairing(link: BluetoothGatt, advance: () -> Unit) {
                awaitingPairing = false
                if (!resumed) {
                    // The system pairing dialog can pause this visible activity. Do not
                    // send another frame until resume; onStop and the original deadline still apply.
                    continueAfterPairing = { dispatch(link) {
                        if (resumed) {
                            deadline(12_000, timeout)
                            advance()
                        } else finishOperation("disconnected")
                    } }
                } else {
                    deadline(12_000, timeout)
                    advance()
                }
            }

            override fun onConnectionStateChange(link: BluetoothGatt, status: Int, newState: Int) = dispatch(link) {
                if (status != BluetoothGatt.GATT_SUCCESS || newState == BluetoothProfile.STATE_DISCONNECTED) {
                    // A new link after the first write cannot continue a physical proof session.
                    if (phase == ClaimPhase.CONNECT || phase == ClaimPhase.DISCOVER) retry("disconnected")
                    else finishOperation("disconnected")
                } else if (newState == BluetoothProfile.STATE_CONNECTED && phase == ClaimPhase.CONNECT) {
                    phase = ClaimPhase.DISCOVER
                    if (!link.discoverServices()) retry("disconnected")
                }
            }

            override fun onServicesDiscovered(link: BluetoothGatt, status: Int) = dispatch(link) {
                if (phase != ClaimPhase.DISCOVER) return@dispatch
                if (status != BluetoothGatt.GATT_SUCCESS) return@dispatch retry("disconnected")
                val characteristic = link.getService(OrdinaryTags.service)?.getCharacteristic(exchange.characteristic)
                val required = BluetoothGattCharacteristic.PROPERTY_READ or BluetoothGattCharacteristic.PROPERTY_WRITE
                if (characteristic == null || (characteristic.properties and required) != required) {
                    return@dispatch finishOperation("invalid")
                }
                target = characteristic
                val frame = exchange.initialWrite
                awaitingPairing = frame == null
                deadline(if (awaitingPairing) 32_000 else 12_000, timeout)
                if (frame == null) {
                    phase = ClaimPhase.ENCRYPT
                    if (!link.readCharacteristic(characteristic)) finishOperation("disconnected")
                } else write(link, ClaimPhase.UPLOAD, frame)
            }

            override fun onCharacteristicWrite(link: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) = dispatch(link) {
                if (characteristic !== target || (phase != ClaimPhase.UPLOAD && phase != ClaimPhase.SELECT)) return@dispatch
                if (status != BluetoothGatt.GATT_SUCCESS) return@dispatch finishOperation("disconnected")
                fun advance() {
                    if (phase == ClaimPhase.SELECT) {
                        phase = ClaimPhase.READ
                        if (!link.readCharacteristic(characteristic)) finishOperation("disconnected")
                    } else if (++upload < exchange.writes.size) {
                        write(link, ClaimPhase.UPLOAD, exchange.writes[upload])
                    } else {
                        // Firmware owns the 25 s press/release window. Polling never renews it.
                        deadline(if (exchange.command == 1) 27_000 else 12_000, timeout)
                        select(link)
                    }
                }
                advance()
            }

            fun received(link: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray?, status: Int) {
                val frame = value?.copyOf()
                dispatch(link) {
                    if (characteristic !== target || (phase != ClaimPhase.READ && phase != ClaimPhase.ENCRYPT)) return@dispatch
                    if (status != BluetoothGatt.GATT_SUCCESS) return@dispatch finishOperation("disconnected")
                    if (phase == ClaimPhase.ENCRYPT) {
                        afterPairing(link) { write(link, ClaimPhase.UPLOAD, exchange.writes[upload]) }
                        return@dispatch
                    }
                    when (exchange.receive(frame)) {
                        OrdinaryClaim.Progress.MORE -> select(link)
                        OrdinaryClaim.Progress.WAITING -> {
                            phase = ClaimPhase.WAIT
                            poll = Runnable {
                                poll = null
                                if (pending === owner && link === gatt) guarded { if (radioReady()) select(link) }
                            }.also { main.postDelayed(it, 500) }
                        }
                        OrdinaryClaim.Progress.EXPIRED -> finishOperation(if (exchange.usesChallenge) "expired" else "timeout")
                        OrdinaryClaim.Progress.REJECTED -> finishOperation("rejected")
                        OrdinaryClaim.Progress.COMPLETE -> reportComplete(link)
                        OrdinaryClaim.Progress.INVALID -> finishOperation("invalid")
                    }
                }
            }

            override fun onCharacteristicRead(link: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
                if (Build.VERSION.SDK_INT < 33) received(link, characteristic, characteristic.value, status)
            }
            override fun onCharacteristicRead(link: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray, status: Int) {
                received(link, characteristic, value, status)
            }
        }
        gatt = device.connectGatt(this, false, callback, BluetoothDevice.TRANSPORT_LE) ?: return finishOperation("unavailable")
        deadline(5_000) { guarded { if (radioReady()) retry("timeout") } }
    }

    private fun guarded(action: () -> Unit) {
        try { action() } catch (_: SecurityException) { finishOperation("permission") }
        catch (_: IllegalStateException) { finishOperation("unavailable") }
    }

    private fun deadline(ms: Long, action: () -> Unit) {
        timer?.let(main::removeCallbacks)
        timer = Runnable(action).also { main.postDelayed(it, ms) }
    }

    private fun finishOperation(error: String? = null, value: Any? = null) {
        val result = pending
        pending = null
        vehicleWifi?.destroy()
        vehicleWifi = null
        awaitingPairing = false
        continueAfterPairing = null
        continueClaim3 = null
        timer?.let(main::removeCallbacks)
        timer = null
        poll?.let(main::removeCallbacks)
        poll = null
        if (error != null && (scanning || error in listOf("permission", "unavailable", "disabled"))) tags.clear()
        scanning = false
        scanTargets = null
        permissionCode = null
        grantedAwaitingResume = false
        val stop = stopScan
        stopScan = null
        try { stop?.invoke() } catch (_: SecurityException) {} catch (_: IllegalStateException) {}
        closeGatt()
        if (error != null) result?.error(error, null, null) else result?.success(value)
    }

    private fun closeGatt() {
        val link = gatt
        gatt = null
        try { link?.disconnect() } catch (_: SecurityException) {} catch (_: IllegalStateException) {}
        try { link?.close() } catch (_: SecurityException) {} catch (_: IllegalStateException) {}
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        val continuation = continueAfterPairing
        continueAfterPairing = null
        continuation?.invoke()
        if (grantedAwaitingResume) {
            grantedAwaitingResume = false
            guarded { startScan() }
        }
    }
    override fun onPause() {
        resumed = false
        // Permission and Bluetooth pairing dialogs can pause a still-visible activity.
        if (permissionCode == null && !awaitingPairing) finishOperation("disconnected")
        super.onPause()
    }
    override fun onStop() {
        finishOperation("disconnected")
        super.onStop()
    }
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        finishOperation("disconnected")
        channel?.setMethodCallHandler(null)
        channel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
    override fun onDestroy() {
        finishOperation("disconnected")
        super.onDestroy()
    }
}
