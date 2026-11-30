package io.solarmanager.marvel_manager

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * Bluetooth LE bridge (channel "marvel_manager/ble") for BMS Meta / "XD"
 * batteries: service FFF0, notify FFF1, write FFF2, auth FFFA ("HiLink").
 */
@SuppressLint("MissingPermission")
class BleBridge(private val activity: Activity) {
    companion object {
        const val PERMISSION_REQUEST = 4711
        private fun uuid16(x: Int) = UUID.fromString(String.format("0000%04x-0000-1000-8000-00805f9b34fb", x))
        val SERVICE: UUID = uuid16(0xFFF0)
        val NOTIFY: UUID = uuid16(0xFFF1)
        val WRITE: UUID = uuid16(0xFFF2)
        val CHECK: UUID = uuid16(0xFFFA)
        val CCCD: UUID = uuid16(0x2902)
    }

    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newCachedThreadPool()
    private var pendingPermission: ((Boolean) -> Unit)? = null

    private val adapter: BluetoothAdapter?
        get() = (activity.getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager).adapter

    private class Link(val gatt: BluetoothGatt) {
        val rx = LinkedBlockingQueue<ByteArray>()
        @Volatile var opLatch: CountDownLatch? = null
        @Volatile var opStatus = 0
        @Volatile var connected = CountDownLatch(1)
        @Volatile var discovered = CountDownLatch(1)
        @Volatile var mtu = 23
        @Volatile var alive = true
        var write: BluetoothGattCharacteristic? = null
    }

    private val links = ConcurrentHashMap<Int, Link>()
    private var nextHandle = 1

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "scan" -> withPermissions { ok ->
                if (!ok) { result.error("permission", "Bluetooth permission denied", null); return@withPermissions }
                scan(call.argument<Int>("timeoutMs") ?: 6000, result)
            }
            "connect" -> withPermissions { ok ->
                if (!ok) { result.error("permission", "Bluetooth permission denied", null); return@withPermissions }
                val address = call.argument<String>("address") ?: ""
                io.execute {
                    try {
                        val h = connect(address)
                        main.post { result.success(h) }
                    } catch (e: Exception) {
                        main.post { result.error("connect", e.message ?: e.toString(), null) }
                    }
                }
            }
            "write" -> {
                val link = links[call.argument<Int>("handle") ?: -1]
                val data = call.argument<ByteArray>("data")
                if (link == null || data == null) { result.error("closed", "Not connected", null); return }
                io.execute {
                    try {
                        write(link, data)
                        main.post { result.success(null) }
                    } catch (e: Exception) {
                        main.post { result.error("io", e.message ?: e.toString(), null) }
                    }
                }
            }
            "read" -> {
                val link = links[call.argument<Int>("handle") ?: -1]
                val timeout = (call.argument<Int>("timeoutMs") ?: 200).toLong()
                if (link == null || !link.alive) { result.error("closed", "Disconnected", null); return }
                io.execute {
                    val first = link.rx.poll(timeout, TimeUnit.MILLISECONDS)
                    val out = java.io.ByteArrayOutputStream()
                    if (first != null) {
                        out.write(first)
                        while (true) out.write(link.rx.poll() ?: break)
                    }
                    main.post {
                        if (!link.alive && first == null) result.error("closed", "Disconnected", null)
                        else result.success(out.toByteArray())
                    }
                }
            }
            "disconnect" -> {
                links.remove(call.argument<Int>("handle") ?: -1)?.let {
                    it.alive = false
                    try { it.gatt.disconnect(); it.gatt.close() } catch (_: Exception) {}
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    // ------------------------------------------------------------ permissions
    private fun neededPermissions(): Array<String> =
        if (Build.VERSION.SDK_INT >= 31) arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        else arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)

    private fun withPermissions(cb: (Boolean) -> Unit) {
        val missing = neededPermissions().filter {
            activity.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) { cb(true); return }
        pendingPermission = cb
        activity.requestPermissions(missing.toTypedArray(), PERMISSION_REQUEST)
    }

    fun onPermissionResult(grants: IntArray) {
        val cb = pendingPermission ?: return
        pendingPermission = null
        cb(grants.isNotEmpty() && grants.all { it == PackageManager.PERMISSION_GRANTED })
    }

    // ------------------------------------------------------------------ scan
    private fun scan(timeoutMs: Int, result: MethodChannel.Result) {
        val scanner = adapter?.bluetoothLeScanner
        if (adapter?.isEnabled != true || scanner == null) {
            result.error("off", "Bluetooth is off", null); return
        }
        val found = LinkedHashMap<String, Map<String, Any?>>()
        val cb = object : ScanCallback() {
            override fun onScanResult(type: Int, r: ScanResult) {
                val name = r.scanRecord?.deviceName ?: r.device.name ?: ""
                val hasService = r.scanRecord?.serviceUuids?.any { it.uuid == SERVICE } == true
                found[r.device.address] = mapOf(
                    "address" to r.device.address,
                    "name" to name,
                    "rssi" to r.rssi,
                    "likelyBms" to (name.contains("XDZN", true) || hasService),
                )
            }
        }
        scanner.startScan(cb)
        main.postDelayed({
            try { scanner.stopScan(cb) } catch (_: Exception) {}
            result.success(found.values.sortedByDescending { (it["likelyBms"] as Boolean) }.toList())
        }, timeoutMs.toLong())
    }

    // --------------------------------------------------------------- connect
    private fun connect(address: String): Int {
        val ad = adapter ?: throw IllegalStateException("No Bluetooth adapter")
        if (!ad.isEnabled) throw IllegalStateException("Bluetooth is off")
        val device: BluetoothDevice = ad.getRemoteDevice(address)
        var link: Link? = null
        val cb = object : BluetoothGattCallback() {
            override fun onConnectionStateChange(g: BluetoothGatt, status: Int, state: Int) {
                val l = link ?: return
                if (state == BluetoothProfile.STATE_CONNECTED) l.connected.countDown()
                else if (state == BluetoothProfile.STATE_DISCONNECTED) {
                    l.alive = false
                    l.connected.countDown(); l.discovered.countDown(); l.opLatch?.countDown()
                }
            }
            override fun onServicesDiscovered(g: BluetoothGatt, status: Int) { link?.discovered?.countDown() }
            override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) {
                link?.let { if (status == BluetoothGatt.GATT_SUCCESS) it.mtu = mtu; it.opLatch?.countDown() }
            }
            override fun onCharacteristicWrite(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) {
                link?.let { it.opStatus = status; it.opLatch?.countDown() }
            }
            override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, status: Int) {
                link?.let { it.opStatus = status; it.opLatch?.countDown() }
            }
            @Deprecated("API < 33")
            override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic) {
                @Suppress("DEPRECATION")
                if (Build.VERSION.SDK_INT < 33) link?.rx?.offer(c.value)
            }
            override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray) {
                link?.rx?.offer(value)
            }
        }
        val gatt = device.connectGatt(activity, false, cb, BluetoothDevice.TRANSPORT_LE)
            ?: throw IllegalStateException("connectGatt failed")
        val l = Link(gatt)
        link = l
        try {
            if (!l.connected.await(12, TimeUnit.SECONDS) || !l.alive) throw IllegalStateException("Could not connect to $address")
            op(l) { gatt.requestMtu(247) }
            gatt.discoverServices()
            if (!l.discovered.await(10, TimeUnit.SECONDS) || !l.alive) throw IllegalStateException("Service discovery failed")
            val svc = gatt.getService(SERVICE) ?: throw IllegalStateException("Not a BMS Meta battery (no FFF0 service)")
            val notify = svc.getCharacteristic(NOTIFY) ?: throw IllegalStateException("FFF1 missing")
            l.write = svc.getCharacteristic(WRITE) ?: throw IllegalStateException("FFF2 missing")
            svc.getCharacteristic(CHECK)?.let { chk -> writeChar(l, chk, "HiLink".toByteArray()) }
            gatt.setCharacteristicNotification(notify, true)
            notify.getDescriptor(CCCD)?.let { d ->
                val v = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                op(l) {
                    if (Build.VERSION.SDK_INT >= 33) gatt.writeDescriptor(d, v) == BluetoothGatt.GATT_SUCCESS
                    else { @Suppress("DEPRECATION") run { d.value = v; gatt.writeDescriptor(d) } }
                }
            }
        } catch (e: Exception) {
            l.alive = false
            try { gatt.disconnect(); gatt.close() } catch (_: Exception) {}
            throw e
        }
        val h = synchronized(this) { nextHandle++ }
        links[h] = l
        return h
    }

    /** Runs one GATT operation and waits for its callback. */
    private fun op(l: Link, start: () -> Boolean) {
        val latch = CountDownLatch(1)
        l.opLatch = latch
        if (!start()) { l.opLatch = null; return }
        latch.await(3, TimeUnit.SECONDS)
        l.opLatch = null
    }

    private fun writeChar(l: Link, c: BluetoothGattCharacteristic, data: ByteArray) {
        val noRsp = c.properties and BluetoothGattCharacteristic.PROPERTY_WRITE == 0 &&
            c.properties and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE != 0
        val type = if (noRsp) BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE else BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        op(l) {
            if (Build.VERSION.SDK_INT >= 33) l.gatt.writeCharacteristic(c, data, type) == BluetoothGatt.GATT_SUCCESS
            else {
                @Suppress("DEPRECATION")
                run { c.writeType = type; c.value = data; l.gatt.writeCharacteristic(c) }
            }
        }
    }

    private fun write(l: Link, data: ByteArray) {
        val c = l.write ?: throw IllegalStateException("Not connected")
        if (!l.alive) throw IllegalStateException("Disconnected")
        val chunk = maxOf(20, l.mtu - 3)
        var i = 0
        while (i < data.size) {
            writeChar(l, c, data.copyOfRange(i, minOf(data.size, i + chunk)))
            i += chunk
        }
    }

    fun dispose() {
        links.values.forEach { it.alive = false; try { it.gatt.disconnect(); it.gatt.close() } catch (_: Exception) {} }
        links.clear()
        io.shutdownNow()
    }
}
