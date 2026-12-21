// SPDX-License-Identifier: Apache-2.0
/*
 The Android half of setting up a hub from the app (docs/apps.md, "Setting up a hub from the app"). It looks for hubs
 over Bluetooth and on this Wi-Fi while the page asks it to, keeps one link to a hub open for the page, carries its
 pieces both ways in order, and joins a hub's own Wi-Fi when the page has nothing else. What the pieces say is the
 page's and the hub's; the rules this follows are Nearby.kt's. Everything here runs on the main thread.
 */
package app.elyir.houses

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
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import android.os.SystemClock
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.ArrayDeque
import java.util.UUID
import java.util.concurrent.Executors

@SuppressLint("MissingPermission")
class NearbyShell(private val activity: Activity, private val say: (String) -> Unit) {
    companion object {
        const val ASK = 3
        private const val SWEEP_MILLIS = 2_000L
        private const val TELL_MILLIS = 250L
        private const val OPEN_WAIT = 20_000L
    }

    private val ui = Handler(Looper.getMainLooper())
    private val bluetooth: BluetoothAdapter? by lazy { activity.getSystemService(BluetoothManager::class.java)?.adapter }
    private val nsd: NsdManager? by lazy { activity.getSystemService(NsdManager::class.java) }
    private val net: ConnectivityManager by lazy { activity.getSystemService(ConnectivityManager::class.java) }
    private val asking = Executors.newSingleThreadExecutor()

    private val found = FoundList()
    private val devices = HashMap<String, BluetoothDevice>()
    private val links = HashMap<String, Link>()
    private var looking = false
    private var round = 0
    private var scanning = false
    private var watching = false
    private var telling = false
    private var finding: NsdManager.DiscoveryListener? = null
    private val resolving = ArrayDeque<NsdServiceInfo>()
    private var resolvingOne = false
    private var joining: ConnectivityManager.NetworkCallback? = null

    fun heard(ask: NearbyAsk) {
        when (ask) {
            NearbyAsk.Look -> look()
            NearbyAsk.Stop -> stop()
            is NearbyAsk.Connect -> connect(ask.id)
            is NearbyAsk.Write -> links[ask.id]?.write(ask.data)
            is NearbyAsk.Close -> links[ask.id]?.finish(NearbyEvent.Why.Asked)
            is NearbyAsk.JoinWifi -> join(ask)
        }
    }

    /** The page went away (a new page, or the app closing): nothing it started keeps running. */
    fun forget() {
        stop()
        links.values.toList().forEach { it.finish(NearbyEvent.Why.Asked, quietly = true) }
        found.clear()
        devices.clear()
    }

    fun close() {
        forget()
        asking.shutdownNow()
    }

    private fun tell(event: String, detail: JSONObject) = say(NearbyEvent.script(event, detail))

    // Looking

    private fun look() {
        if (looking) return tellFound(now = true)
        looking = true
        round++
        findOnWifi()
        watchBluetooth()
        ui.postDelayed(sweep, SWEEP_MILLIS)
        val missing = permissions().filter { activity.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) scan() else activity.requestPermissions(missing.toTypedArray(), ASK)
    }

    /** Android's answer to the permissions asked for on the first look. */
    fun permitted() {
        if (!looking) return
        if (canScan()) scan() else tell(NearbyEvent.FOUND, NearbyEvent.denied())
    }

    private fun stop() {
        looking = false
        round++
        ui.removeCallbacks(sweep)
        stopScan()
        stopFindingOnWifi()
        unwatchBluetooth()
        leaveWifi()
    }

    private fun permissions(): List<String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        else listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)

    private fun canScan() = permissions().all { activity.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    private fun canConnect() = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
        activity.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED

    private fun scan() {
        if (scanning || !looking) return
        val adapter = bluetooth
        val scanner = adapter?.takeIf { it.isEnabled }?.bluetoothLeScanner
        if (scanner == null) return tell(NearbyEvent.FOUND, NearbyEvent.off())
        val filter = ScanFilter.Builder().setServiceUuid(ParcelUuid.fromString(NearbyHub.SERVICE)).build()
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build()
        try {
            scanner.startScan(listOf(filter), settings, scanned)
            scanning = true
        } catch (_: SecurityException) {
            return tell(NearbyEvent.FOUND, NearbyEvent.denied())
        }
        tellFound(now = true)
    }

    private fun stopScan() {
        if (!scanning) return
        scanning = false
        try { bluetooth?.bluetoothLeScanner?.stopScan(scanned) } catch (_: Exception) {}
    }

    private val scanned = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val id = result.device.address
            val name = result.scanRecord?.deviceName
            val rssi = result.rssi
            ui.post {
                if (!scanning) return@post
                devices[id] = result.device
                if (found.put(FoundHub.bluetooth(id, name, rssi), SystemClock.elapsedRealtime())) tellFound()
            }
        }

        override fun onBatchScanResults(results: MutableList<ScanResult>) = results.forEach { onScanResult(0, it) }

        override fun onScanFailed(errorCode: Int) {
            ui.post { scanning = false }
        }
    }

    private val sweep = object : Runnable {
        override fun run() {
            if (!looking) return
            if (found.sweep(SystemClock.elapsedRealtime())) tellFound()
            ui.postDelayed(this, SWEEP_MILLIS)
        }
    }

    /** The signal moves several times a second; the page hears the list at most four times a second. */
    private fun tellFound(now: Boolean = false) {
        if (now) {
            ui.removeCallbacks(tellLater)
            telling = false
            return tell(NearbyEvent.FOUND, NearbyEvent.found(found.hubs()))
        }
        if (telling) return
        telling = true
        ui.postDelayed(tellLater, TELL_MILLIS)
    }

    private val tellLater = Runnable {
        telling = false
        if (looking) tell(NearbyEvent.FOUND, NearbyEvent.found(found.hubs()))
    }

    /** Bluetooth turned off or on while looking, from the quick settings. */
    private val radio = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)) {
                BluetoothAdapter.STATE_ON -> if (looking && canScan()) scan()
                BluetoothAdapter.STATE_OFF -> {
                    scanning = false
                    links.values.toList().forEach { it.finish(NearbyEvent.Why.Off) }
                    found.removeAll(FoundHub.Via.Bluetooth)
                    if (looking) tell(NearbyEvent.FOUND, NearbyEvent.off())
                }
            }
        }
    }

    private fun watchBluetooth() {
        if (watching) return
        watching = true
        ContextCompat.registerReceiver(activity, radio, IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED), ContextCompat.RECEIVER_NOT_EXPORTED)
    }

    private fun unwatchBluetooth() {
        if (!watching) return
        watching = false
        activity.unregisterReceiver(radio)
    }

    // A hub on this Wi-Fi: found by its service, then asked whether it has been set up

    private fun findOnWifi() {
        val manager = nsd ?: return
        if (finding != null) return
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) { ui.post { if (finding === this) finding = null } }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onServiceFound(info: NsdServiceInfo) { ui.post { resolve(info) } }
            override fun onServiceLost(info: NsdServiceInfo) {
                ui.post { if (looking && found.remove(NearbyHub.wifiID(info.serviceName))) tellFound() }
            }
        }
        finding = listener
        try { manager.discoverServices(NearbyHub.WIFI_SERVICE, NsdManager.PROTOCOL_DNS_SD, listener) } catch (_: Exception) { finding = null }
    }

    private fun stopFindingOnWifi() {
        resolving.clear()
        val listener = finding ?: return
        finding = null
        try { nsd?.stopServiceDiscovery(listener) } catch (_: Exception) {}
    }

    /** Android resolves one service at a time before 14, so they wait their turn. */
    private fun resolve(info: NsdServiceInfo) {
        if (!looking) return
        resolving.add(info)
        resolveNext()
    }

    @Suppress("DEPRECATION")
    private fun resolveNext() {
        if (resolvingOne) return
        val info = resolving.poll() ?: return
        val manager = nsd ?: return
        val at = round
        resolvingOne = true
        val listener = object : NsdManager.ResolveListener {
            override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {
                ui.post { resolvingOne = false; resolveNext() }
            }

            override fun onServiceResolved(info: NsdServiceInfo) {
                ui.post {
                    resolvingOne = false
                    resolveNext()
                    val host = address(info)?.hostAddress ?: return@post
                    if (at == round) ask(info.serviceName, host, info.port, at)
                }
            }
        }
        try { manager.resolveService(info, listener) } catch (_: Exception) { resolvingOne = false; resolveNext() }
    }

    /** The hub's door only answers a Host that is a bare IPv4 address or a .local name, so IPv4 comes first. */
    @Suppress("DEPRECATION")
    private fun address(info: NsdServiceInfo): InetAddress? {
        val all = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) info.hostAddresses else listOfNotNull(info.host)
        return all.firstOrNull { it is Inet4Address } ?: all.firstOrNull()
    }

    private fun ask(name: String, host: String, port: Int, at: Int) {
        asking.execute {
            val done = setupDone(host, port)
            ui.post {
                if (at == round && looking && found.put(FoundHub.wifi(name, host, port, done), SystemClock.elapsedRealtime())) tellFound()
            }
        }
    }

    private fun setupDone(host: String, port: Int): Boolean? {
        val request = SetupStatus.request(host, port) ?: return null
        val until = SystemClock.elapsedRealtime() + SetupStatus.WAIT_MILLIS
        return try {
            Socket().use { socket ->
                socket.connect(InetSocketAddress(host, port), SetupStatus.WAIT_MILLIS)
                socket.soTimeout = SetupStatus.WAIT_MILLIS
                socket.getOutputStream().apply { write(request); flush() }
                val input = socket.getInputStream()
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(4096)
                while (out.size() < SetupStatus.MOST && SystemClock.elapsedRealtime() < until) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    out.write(buffer, 0, n)
                }
                SetupStatus.done(out.toByteArray())
            }
        } catch (_: Exception) {
            null
        }
    }

    // A link to one hub over Bluetooth

    private fun connect(id: String) {
        links[id]?.let { if (it.isOpen) tell(NearbyEvent.LINK, NearbyEvent.open(id, it.mtu)); return }
        val adapter = bluetooth
        if (!canConnect()) return tell(NearbyEvent.LINK, NearbyEvent.closed(id, NearbyEvent.Why.Denied))
        if (adapter == null || !adapter.isEnabled) return tell(NearbyEvent.LINK, NearbyEvent.closed(id, NearbyEvent.Why.Off))
        val device = devices[id] ?: try { adapter.getRemoteDevice(id) } catch (_: IllegalArgumentException) { null }
            ?: return tell(NearbyEvent.LINK, NearbyEvent.closed(id, NearbyEvent.Why.Failed))
        Link(id, device).also { links[id] = it }.start()
    }

    private inner class Link(val id: String, private val device: BluetoothDevice) : BluetoothGattCallback() {
        var mtu = NearbyHub.SMALLEST_MTU
            private set
        var isOpen = false
            private set
        private var gatt: BluetoothGatt? = null
        private var inbox: BluetoothGattCharacteristic? = null
        private var outbox: BluetoothGattCharacteristic? = null
        private val queue = ArrayDeque<ByteArray>()
        private var writing = false
        private var finished = false
        private val tooLong = Runnable { if (!isOpen) finish(NearbyEvent.Why.Failed) }

        fun start() {
            ui.postDelayed(tooLong, OPEN_WAIT)
            gatt = try { device.connectGatt(activity, false, this, BluetoothDevice.TRANSPORT_LE) } catch (_: SecurityException) { null }
            if (gatt == null) finish(NearbyEvent.Why.Failed)
        }

        fun write(data: String) {
            if (finished) return
            val piece = Piece.decode(data, mtu) ?: return finish(NearbyEvent.Why.Write)
            queue.add(piece)
            drain()
        }

        private fun drain() {
            if (!isOpen || writing || finished) return
            val piece = queue.poll() ?: return
            val g = gatt ?: return
            val c = inbox ?: return
            writing = true
            val sent = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    g.writeCharacteristic(c, piece, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT) == BluetoothStatusCodes.SUCCESS
                } else {
                    @Suppress("DEPRECATION")
                    c.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                    @Suppress("DEPRECATION")
                    c.value = piece
                    @Suppress("DEPRECATION")
                    g.writeCharacteristic(c)
                }
            } catch (_: SecurityException) { false }
            if (!sent) finish(NearbyEvent.Why.Write)
        }

        fun finish(why: NearbyEvent.Why, quietly: Boolean = false) {
            if (finished) return
            finished = true
            isOpen = false
            queue.clear()
            ui.removeCallbacks(tooLong)
            if (links[id] === this) links.remove(id)
            gatt?.let { g -> try { g.disconnect(); g.close() } catch (_: SecurityException) {} }
            gatt = null
            if (!quietly) tell(NearbyEvent.LINK, NearbyEvent.closed(id, why))
        }

        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
            ui.post {
                if (finished) return@post
                when {
                    newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS ->
                        if (!g.requestMtu(NearbyHub.MTU)) discover(g)
                    newState == BluetoothProfile.STATE_DISCONNECTED || status != BluetoothGatt.GATT_SUCCESS ->
                        finish(if (isOpen) NearbyEvent.Why.Lost else NearbyEvent.Why.Failed)
                }
            }
        }

        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) {
            ui.post {
                if (finished) return@post
                if (status == BluetoothGatt.GATT_SUCCESS) this.mtu = mtu
                discover(g)
            }
        }

        private fun discover(g: BluetoothGatt) {
            if (!g.discoverServices()) finish(NearbyEvent.Why.Failed)
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            ui.post {
                if (finished) return@post
                val service = g.getService(UUID.fromString(NearbyHub.SERVICE))
                inbox = service?.getCharacteristic(UUID.fromString(NearbyHub.INBOX))
                outbox = service?.getCharacteristic(UUID.fromString(NearbyHub.OUTBOX))
                val out = outbox
                val cccd = out?.getDescriptor(UUID.fromString(NearbyHub.CCCD))
                if (status != BluetoothGatt.GATT_SUCCESS || inbox == null || out == null || cccd == null) return@post finish(NearbyEvent.Why.NotAHub)
                if (!g.setCharacteristicNotification(out, true)) return@post finish(NearbyEvent.Why.Failed)
                val on = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                val asked = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    g.writeDescriptor(cccd, on) == BluetoothStatusCodes.SUCCESS
                } else {
                    @Suppress("DEPRECATION")
                    cccd.value = on
                    @Suppress("DEPRECATION")
                    g.writeDescriptor(cccd)
                }
                if (!asked) finish(NearbyEvent.Why.Failed)
            }
        }

        override fun onDescriptorWrite(g: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
            ui.post {
                if (finished || isOpen) return@post
                if (status != BluetoothGatt.GATT_SUCCESS) return@post finish(NearbyEvent.Why.Failed)
                isOpen = true
                ui.removeCallbacks(tooLong)
                tell(NearbyEvent.LINK, NearbyEvent.open(id, mtu))
                drain()
            }
        }

        override fun onCharacteristicWrite(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
            ui.post {
                if (finished) return@post
                writing = false
                if (status != BluetoothGatt.GATT_SUCCESS) finish(NearbyEvent.Why.Write) else drain()
            }
        }

        override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
            heard(characteristic, value.copyOf())
        }

        @Deprecated("Deprecated in Java")
        override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) return
            @Suppress("DEPRECATION")
            heard(characteristic, characteristic.value?.copyOf() ?: return)
        }

        private fun heard(characteristic: BluetoothGattCharacteristic, value: ByteArray) {
            if (characteristic.uuid != UUID.fromString(NearbyHub.OUTBOX)) return
            ui.post { if (!finished) tell(NearbyEvent.DATA, NearbyEvent.data(id, value)) }
        }
    }

    // The hub's own Wi-Fi, when there is no Bluetooth

    private fun join(ask: NearbyAsk.JoinWifi) {
        if (!ask.valid) return tell(NearbyEvent.WIFI, NearbyEvent.wifiError("unreadable"))
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return tell(NearbyEvent.WIFI, NearbyEvent.wifiError("unsupported"))
        leaveWifi()
        joinQ(ask)
    }

    /**
     * The network Android joins for an app is the app's alone and has no internet, so the app is bound to it while
     * the step is open: otherwise nothing the page asks would reach the hub.
     */
    @RequiresApi(Build.VERSION_CODES.Q)
    private fun joinQ(ask: NearbyAsk.JoinWifi) {
        val spec = WifiNetworkSpecifier.Builder().setSsid(ask.ssid).setWpa2Passphrase(ask.password).build()
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(spec)
            .build()
        var answered = false
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                ui.post {
                    if (joining !== this || answered) return@post
                    answered = true
                    net.bindProcessToNetwork(network)
                    tell(NearbyEvent.WIFI, NearbyEvent.joined())
                }
            }

            override fun onUnavailable() {
                ui.post {
                    if (joining !== this) return@post
                    joining = null
                    if (!answered) tell(NearbyEvent.WIFI, NearbyEvent.notJoined())
                    answered = true
                }
            }

            override fun onLost(network: Network) {
                ui.post { if (joining === this && net.boundNetworkForProcess == network) net.bindProcessToNetwork(null) }
            }
        }
        joining = callback
        try {
            net.requestNetwork(request, callback)
        } catch (e: RuntimeException) {
            joining = null
            tell(NearbyEvent.WIFI, NearbyEvent.wifiError(if (e is SecurityException) "denied" else "failed"))
        }
    }

    private fun leaveWifi() {
        val callback = joining ?: return
        joining = null
        net.bindProcessToNetwork(null)
        try { net.unregisterNetworkCallback(callback) } catch (_: IllegalArgumentException) {}
    }
}
