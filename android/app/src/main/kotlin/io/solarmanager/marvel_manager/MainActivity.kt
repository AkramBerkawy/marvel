package io.solarmanager.marvel_manager

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import java.net.Inet4Address
import android.os.Build
import android.os.Handler
import android.os.Looper
import com.hoho.android.usbserial.driver.UsbSerialPort
import com.hoho.android.usbserial.driver.UsbSerialProber
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * USB bridge for Flutter (channel "marvel_manager/usb").
 *
 *  - serial: any USB↔RS232/RS485 adapter supported by usb-serial-for-android
 *  - hid:    the Axpert/Voltronic inverter's own USB port (HID class,
 *            VID 0x0665 PID 0x5161). Commands are written in 8-byte
 *            output reports; replies arrive as 8-byte input reports.
 */
class MainActivity : FlutterActivity() {
    private val channelName = "marvel_manager/usb"
    private val actionPermission = "io.solarmanager.marvel_manager.USB_PERMISSION"

    private val io = Executors.newCachedThreadPool()
    private val main = Handler(Looper.getMainLooper())
    private val nextHandle = AtomicInteger(1)
    private val links = ConcurrentHashMap<Int, Link>()

    private val usbManager: UsbManager by lazy {
        getSystemService(Context.USB_SERVICE) as UsbManager
    }

    private interface Link {
        fun write(data: ByteArray)
        fun read(timeoutMs: Int): ByteArray
        fun close()
    }

    private class SerialLink(private val port: UsbSerialPort) : Link {
        private val buf = ByteArray(4096)
        override fun write(data: ByteArray) = port.write(data, 2000)
        override fun read(timeoutMs: Int): ByteArray {
            val n = port.read(buf, timeoutMs)
            return if (n > 0) buf.copyOf(n) else ByteArray(0)
        }
        override fun close() {
            try { port.close() } catch (_: Exception) {}
        }
    }

    private class HidLink(
        private val conn: UsbDeviceConnection,
        private val intf: UsbInterface,
        private val inEp: UsbEndpoint,
        private val outEp: UsbEndpoint?,
    ) : Link {
        private val buf = ByteArray(maxOf(inEp.maxPacketSize, 8))

        override fun write(data: ByteArray) {
            var i = 0
            while (i < data.size) {
                val chunk = ByteArray(8)
                val n = minOf(8, data.size - i)
                System.arraycopy(data, i, chunk, 0, n)
                val sent = if (outEp != null) {
                    conn.bulkTransfer(outEp, chunk, chunk.size, 1000)
                } else {
                    // HID SET_REPORT (output report, id 0)
                    conn.controlTransfer(0x21, 0x09, 0x0200, intf.id, chunk, chunk.size, 1000)
                }
                if (sent < 0) throw IllegalStateException("HID write failed")
                i += 8
                Thread.sleep(5)
            }
        }

        override fun read(timeoutMs: Int): ByteArray {
            val n = conn.bulkTransfer(inEp, buf, buf.size, timeoutMs)
            if (n <= 0) return ByteArray(0)
            // Drop the zero padding of the 8-byte reports.
            return buf.copyOf(n).filter { it != 0.toByte() }.toByteArray()
        }

        override fun close() {
            try { conn.releaseInterface(intf) } catch (_: Exception) {}
            conn.close()
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result -> handle(call, result) }
        val ble = BleBridge(this)
        bleBridge = ble
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "marvel_manager/ble")
            .setMethodCallHandler { call, result -> ble.handle(call, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "marvel_manager/net")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "bindWifi" -> result.success(bindWifi())
                    "openWifiSettings" -> {
                        startActivity(Intent(android.provider.Settings.ACTION_WIFI_SETTINGS))
                        result.success(null)
                    }
                    "unbind" -> {
                        connectivity.bindProcessToNetwork(null)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private var bleBridge: BleBridge? = null

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == BleBridge.PERMISSION_REQUEST) bleBridge?.onPermissionResult(grantResults)
    }

    private val connectivity: ConnectivityManager by lazy {
        getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    }

    /**
     * Routes this app's sockets over WiFi even when that WiFi has no internet
     * (e.g. the battery's own hotspot) – otherwise Android silently uses
     * mobile data. Returns the WiFi gateway / DHCP server address.
     */
    @Suppress("DEPRECATION")
    private fun bindWifi(): Map<String, Any?> {
        val wifi = connectivity.allNetworks.firstOrNull { n ->
            connectivity.getNetworkCapabilities(n)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
        } ?: return mapOf("bound" to false)
        val bound = connectivity.bindProcessToNetwork(wifi)
        val lp = connectivity.getLinkProperties(wifi)
        val gateway = lp?.routes
            ?.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }
            ?.gateway?.hostAddress
        val dhcp = if (Build.VERSION.SDK_INT >= 30) lp?.dhcpServerAddress?.hostAddress else null
        val ip = lp?.linkAddresses?.firstOrNull { it.address is Inet4Address }?.address?.hostAddress
        val caps = connectivity.getNetworkCapabilities(wifi)
        return mapOf(
            "bound" to bound,
            "gateway" to (gateway ?: dhcp),
            "ip" to ip,
            "internet" to (caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true),
        )
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "list" -> result.success(listDevices())
            "open" -> {
                val name = call.argument<String>("deviceName")
                val mode = call.argument<String>("mode") ?: "serial"
                val baud = call.argument<Int>("baudRate") ?: 2400
                val device = usbManager.deviceList.values.firstOrNull { it.deviceName == name }
                if (device == null) {
                    result.error("not_found", "USB device not found", null)
                    return
                }
                withPermission(device) { granted ->
                    if (!granted) {
                        result.error("permission", "USB permission denied", null)
                        return@withPermission
                    }
                    io.execute {
                        try {
                            val link = if (mode == "hid") openHid(device) else openSerial(device, baud)
                            val h = nextHandle.getAndIncrement()
                            links[h] = link
                            main.post { result.success(h) }
                        } catch (e: Exception) {
                            main.post { result.error("open_failed", e.message ?: e.toString(), null) }
                        }
                    }
                }
            }
            "write" -> {
                val link = links[call.argument<Int>("handle") ?: -1]
                val data = call.argument<ByteArray>("data")
                if (link == null || data == null) {
                    result.error("closed", "Not open", null); return
                }
                io.execute {
                    try {
                        link.write(data)
                        main.post { result.success(null) }
                    } catch (e: Exception) {
                        main.post { result.error("io", e.message ?: e.toString(), null) }
                    }
                }
            }
            "read" -> {
                val link = links[call.argument<Int>("handle") ?: -1]
                val timeout = call.argument<Int>("timeoutMs") ?: 200
                if (link == null) {
                    result.error("closed", "Not open", null); return
                }
                io.execute {
                    try {
                        val d = link.read(timeout)
                        main.post { result.success(d) }
                    } catch (e: Exception) {
                        main.post { result.error("io", e.message ?: e.toString(), null) }
                    }
                }
            }
            "close" -> {
                links.remove(call.argument<Int>("handle") ?: -1)?.close()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun isVoltronicHid(d: UsbDevice): Boolean {
        if (d.vendorId == 0x0665 && d.productId == 0x5161) return true
        for (i in 0 until d.interfaceCount) {
            if (d.getInterface(i).interfaceClass == UsbConstants.USB_CLASS_HID) return true
        }
        return false
    }

    private fun listDevices(): List<Map<String, Any>> {
        val serial = UsbSerialProber.getDefaultProber().findAllDrivers(usbManager)
            .map { it.device.deviceName }.toSet()
        return usbManager.deviceList.values.map { d ->
            val label = listOfNotNull(d.manufacturerNameSafe(), d.productNameSafe())
                .joinToString(" ").ifBlank { "USB %04X:%04X".format(d.vendorId, d.productId) }
            mapOf(
                "deviceName" to d.deviceName,
                "vendorId" to d.vendorId,
                "productId" to d.productId,
                "label" to label,
                "serial" to serial.contains(d.deviceName),
                "hid" to isVoltronicHid(d),
            )
        }
    }

    private fun UsbDevice.manufacturerNameSafe(): String? =
        try { manufacturerName } catch (_: SecurityException) { null }

    private fun UsbDevice.productNameSafe(): String? =
        try { productName } catch (_: SecurityException) { null }

    private fun withPermission(device: UsbDevice, cb: (Boolean) -> Unit) {
        if (usbManager.hasPermission(device)) {
            cb(true); return
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (intent.action != actionPermission) return
                try { unregisterReceiver(this) } catch (_: Exception) {}
                cb(usbManager.hasPermission(device))
            }
        }
        val filter = IntentFilter(actionPermission)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(receiver, filter)
        }
        val flags = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
        val intent = Intent(actionPermission).setPackage(packageName)
        val pi = PendingIntent.getBroadcast(this, 0, intent, flags)
        usbManager.requestPermission(device, pi)
    }

    private fun openSerial(device: UsbDevice, baud: Int): Link {
        val driver = UsbSerialProber.getDefaultProber().probeDevice(device)
            ?: throw IllegalStateException("Unsupported USB serial chip (%04X:%04X)".format(device.vendorId, device.productId))
        val conn = usbManager.openDevice(device) ?: throw IllegalStateException("Cannot open USB device")
        val port = driver.ports[0]
        port.open(conn)
        port.setParameters(baud, 8, UsbSerialPort.STOPBITS_1, UsbSerialPort.PARITY_NONE)
        try {
            port.dtr = true
            port.rts = true
        } catch (_: Exception) {
            // Not all chips support modem lines.
        }
        return SerialLink(port)
    }

    private fun openHid(device: UsbDevice): Link {
        val conn = usbManager.openDevice(device) ?: throw IllegalStateException("Cannot open USB device")
        for (i in 0 until device.interfaceCount) {
            val intf = device.getInterface(i)
            var inEp: UsbEndpoint? = null
            var outEp: UsbEndpoint? = null
            for (e in 0 until intf.endpointCount) {
                val ep = intf.getEndpoint(e)
                if (ep.type != UsbConstants.USB_ENDPOINT_XFER_INT) continue
                if (ep.direction == UsbConstants.USB_DIR_IN) inEp = ep else outEp = ep
            }
            if (inEp != null) {
                if (!conn.claimInterface(intf, true)) {
                    conn.close()
                    throw IllegalStateException("Cannot claim HID interface")
                }
                return HidLink(conn, intf, inEp, outEp)
            }
        }
        conn.close()
        throw IllegalStateException("No HID input endpoint found")
    }

    override fun onDestroy() {
        links.values.forEach { it.close() }
        links.clear()
        io.shutdownNow()
        bleBridge?.dispose()
        super.onDestroy()
    }
}
