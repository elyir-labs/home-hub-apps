// SPDX-License-Identifier: Apache-2.0
/*
 Setting up a hub from the app (docs/apps.md in the hub's repository, "Setting up a hub from the app"; design/app-setup/,
 A with B's press). The Houses app draws every screen and speaks to the hub itself; a web view has no Bluetooth, so the
 shell finds hubs nearby and carries the page's bytes to one and the hub's bytes back, never reading them. Kept free of
 Android so the page's side of the contract can be tested on its own: what the page may ask, what a found hub looks
 like to it, the events it is answered with, and the one question the shell asks a hub on this Wi-Fi.
 */
package app.elyir.houses

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.util.Base64
import kotlin.math.abs

object NearbyHub {
    const val SERVICE = "6e1f0001-4c2b-4f61-9a3e-6c7970686f6e"
    const val INBOX = "6e1f0002-4c2b-4f61-9a3e-6c7970686f6e"
    const val OUTBOX = "6e1f0003-4c2b-4f61-9a3e-6c7970686f6e"
    const val CCCD = "00002902-0000-1000-8000-00805f9b34fb"
    const val WIFI_SERVICE = "_home-hub._tcp"
    const val MTU = 247
    const val SMALLEST_MTU = 23

    /** The shell's handle for a hub over Bluetooth is its address, which is all `nearby:connect` may name. */
    fun isBluetoothID(id: String): Boolean = Regex("^[0-9A-F]{2}(:[0-9A-F]{2}){5}$").matches(id)

    fun wifiID(serviceName: String): String = "wifi:$serviceName"
}

/** What the page asks of the shell. Anything else on the same channel is the widget's, or nothing. */
sealed class NearbyAsk {
    object Look : NearbyAsk()
    object Stop : NearbyAsk()
    data class Connect(val id: String) : NearbyAsk()
    data class Write(val id: String, val data: String) : NearbyAsk()
    data class Close(val id: String) : NearbyAsk()
    data class JoinWifi(val ssid: String, val password: String) : NearbyAsk() {
        /** WPA2: a name of 1 to 32 bytes, and a passphrase of 8 to 63 printable characters or 64 hex digits. */
        val valid: Boolean
            get() = ssid.toByteArray(Charsets.UTF_8).size in 1..32 &&
                (password.length in 8..63 && password.all { it.code in 32..126 } ||
                    password.length == 64 && password.all { it.isDigit() || it.lowercaseChar() in 'a'..'f' })

        override fun toString() = "JoinWifi(ssid=$ssid)"
    }

    companion object {
        fun parse(body: String): NearbyAsk? {
            val o = try { JSONObject(body) } catch (_: JSONException) { return null }
            val id = o.text("id")?.takeIf(NearbyHub::isBluetoothID)
            return when (o.text("type")) {
                "nearby:look" -> Look
                "nearby:stop" -> Stop
                "nearby:connect" -> id?.let(::Connect)
                "nearby:write" -> id?.let { at -> o.text("data")?.let { Write(at, it) } }
                "nearby:close" -> id?.let(::Close)
                "nearby:join-wifi" -> o.text("ssid")?.let { ssid -> o.text("password")?.let { JoinWifi(ssid, it) } }
                else -> null
            }
        }
    }
}

/** One piece of a message, as base64 both ways. A piece never fills more than one write: `mtu - 3` bytes. */
object Piece {
    fun decode(data: String, mtu: Int): ByteArray? {
        val bytes = try { Base64.getDecoder().decode(data) } catch (_: IllegalArgumentException) { return null }
        return bytes.takeIf { it.isNotEmpty() && it.size <= mtu - 3 }
    }

    fun encode(bytes: ByteArray): String = Base64.getEncoder().encodeToString(bytes)
}

/** A hub the shell found: one advertising the setup service, or one on this Wi-Fi. */
data class FoundHub(
    val id: String,
    val name: String,
    val via: Via,
    val rssi: Int? = null,
    val host: String? = null,
    val port: Int? = null,
    val done: Boolean? = null,
) {
    enum class Via(val word: String) { Bluetooth("bluetooth"), Wifi("wifi") }

    fun json(): JSONObject {
        val o = JSONObject().put("id", id).put("name", name).put("via", via.word)
        return when (via) {
            Via.Bluetooth -> o.put("rssi", rssi ?: JSONObject.NULL)
            Via.Wifi -> o.put("host", host).put("port", port).put("done", done ?: JSONObject.NULL)
        }
    }

    companion object {
        fun bluetooth(id: String, name: String?, rssi: Int) =
            FoundHub(id, name?.trim()?.takeIf { it.isNotEmpty() } ?: "Hub", Via.Bluetooth, rssi = rssi)

        fun wifi(serviceName: String, host: String, port: Int, done: Boolean?) =
            FoundHub(NearbyHub.wifiID(serviceName), serviceName, Via.Wifi, host = host, port = port, done = done)
    }
}

/**
 * The hubs found while looking. A hub over Bluetooth that has not been heard for a while has stopped offering
 * setup (it went home), so it leaves the list; a hub on the Wi-Fi leaves when the network says it is gone. The
 * signal moves all the time, so only a real step in it counts as the list changing.
 */
class FoundList(private val stale: Long = STALE_MILLIS) {
    private val hubs = LinkedHashMap<String, Pair<FoundHub, Long>>()

    fun put(hub: FoundHub, now: Long): Boolean {
        val was = hubs[hub.id]?.first
        hubs[hub.id] = hub to now
        if (was == null) return true
        return was.copy(rssi = hub.rssi) != hub || abs((was.rssi ?: 0) - (hub.rssi ?: 0)) >= RSSI_STEP
    }

    fun remove(id: String): Boolean = hubs.remove(id) != null

    fun removeAll(via: FoundHub.Via): Boolean = hubs.values.removeAll { it.first.via == via }

    fun sweep(now: Long): Boolean =
        hubs.values.removeAll { (hub, seen) -> hub.via == FoundHub.Via.Bluetooth && now - seen > stale }

    fun clear() = hubs.clear()

    fun hubs(): List<FoundHub> = hubs.values.map { it.first }

    companion object {
        const val STALE_MILLIS = 10_000L
        const val RSSI_STEP = 6
    }
}

/** What the shell says back to the page: a `window` event with a `detail`. */
object NearbyEvent {
    const val FOUND = "houses:nearby"
    const val LINK = "houses:nearby-link"
    const val DATA = "houses:nearby-data"
    const val WIFI = "houses:nearby-wifi"

    fun script(name: String, detail: JSONObject): String =
        "window.dispatchEvent(new CustomEvent(${JSONObject.quote(name)}, {detail: $detail}))"

    fun found(hubs: List<FoundHub>): JSONObject = JSONObject().put("found", JSONArray(hubs.map { it.json() }))
    fun denied(): JSONObject = JSONObject().put("denied", "bluetooth")
    fun off(): JSONObject = JSONObject().put("off", true)
    fun open(id: String, mtu: Int): JSONObject = JSONObject().put("id", id).put("state", "open").put("mtu", mtu)
    fun closed(id: String, why: Why): JSONObject = JSONObject().put("id", id).put("state", "closed").put("why", why.word)
    fun data(id: String, bytes: ByteArray): JSONObject = JSONObject().put("id", id).put("data", Piece.encode(bytes))
    fun joined(): JSONObject = JSONObject().put("joined", true)
    fun notJoined(): JSONObject = JSONObject().put("denied", true)
    fun wifiError(error: String): JSONObject = JSONObject().put("error", error)

    /** Why a link closed. `asked` is the contract's; the rest are the shell's own. */
    enum class Why(val word: String) {
        Asked("asked"),
        Lost("lost"),
        Failed("failed"),
        NotAHub("not-a-hub"),
        Write("write"),
        Denied("denied"),
        Off("off"),
    }
}

/**
 * The one thing the shell asks a hub on this Wi-Fi: whether it has been set up. A hub answers plain http on its
 * first door, and only to a Host that is a bare address or a one-word .local name (the Caddyfile), so the request is
 * written by hand to the address the network gave; nothing else in the app may use plain http.
 */
object SetupStatus {
    const val PATH = "/setup/status"
    const val WAIT_MILLIS = 2_000
    const val MOST = 64 * 1024

    fun request(host: String, port: Int): ByteArray? {
        if (!Regex("^[0-9A-Za-z.:%-]+$").matches(host) || port !in 1..65535) return null
        val name = if (':' in host) "[${host.substringBefore('%')}]" else host
        val at = if (port == 80) name else "$name:$port"
        return "GET $PATH HTTP/1.0\r\nHost: $at\r\nAccept: application/json\r\nConnection: close\r\n\r\n"
            .toByteArray(Charsets.US_ASCII)
    }

    /** `setup_done` from a whole response, or null for anything that isn't a 200 saying it. */
    fun done(response: ByteArray): Boolean? {
        val text = String(response, Charsets.ISO_8859_1)
        val split = text.indexOf("\r\n\r\n").takeIf { it >= 0 } ?: return null
        val head = text.substring(0, split).split("\r\n")
        if (!Regex("^HTTP/1\\.[01] 200( .*)?$").matches(head.first())) return null
        val chunked = head.drop(1).any { it.lowercase().replace(" ", "") == "transfer-encoding:chunked" }
        val raw = text.substring(split + 4)
        val body = (if (chunked) unchunk(raw) else raw) ?: return null
        val o = try { JSONObject(String(body.toByteArray(Charsets.ISO_8859_1), Charsets.UTF_8)) } catch (_: JSONException) { return null }
        return o.opt("setup_done") as? Boolean
    }

    private fun unchunk(raw: String): String? {
        val out = StringBuilder()
        var at = 0
        while (true) {
            val end = raw.indexOf("\r\n", at).takeIf { it >= 0 } ?: return null
            val size = raw.substring(at, end).substringBefore(';').trim().toIntOrNull(16) ?: return null
            if (size == 0) return out.toString()
            if (end + 2 + size > raw.length) return null
            out.append(raw, end + 2, end + 2 + size)
            at = end + 2 + size + 2
        }
    }
}

private fun JSONObject.text(key: String): String? = if (isNull(key)) null else opt(key) as? String
