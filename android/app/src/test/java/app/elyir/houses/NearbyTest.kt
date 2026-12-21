// SPDX-License-Identifier: Apache-2.0
package app.elyir.houses

import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The page's side of setting up a hub from the app (docs/apps.md, "Setting up a hub from the app"). */
class NearbyTest {
    private val hub = "C0:FF:EE:12:34:56"

    /** The JVM's org.json doesn't keep key order as Android's does, so objects are compared as objects. */
    private fun assertJson(expected: String, actual: JSONObject) =
        assertTrue("$expected != $actual", JSONObject(expected).similar(actual))

    private fun ask(vararg pairs: Pair<String, Any?>) =
        NearbyAsk.parse(JSONObject().apply { pairs.forEach { (k, v) -> put(k, v ?: JSONObject.NULL) } }.toString())

    // What the page may ask

    @Test fun thePagesAsksAreRead() {
        assertEquals(NearbyAsk.Look, ask("type" to "nearby:look"))
        assertEquals(NearbyAsk.Stop, ask("type" to "nearby:stop"))
        assertEquals(NearbyAsk.Connect(hub), ask("type" to "nearby:connect", "id" to hub))
        assertEquals(NearbyAsk.Write(hub, "AHsidCI6"), ask("type" to "nearby:write", "id" to hub, "data" to "AHsidCI6"))
        assertEquals(NearbyAsk.Close(hub), ask("type" to "nearby:close", "id" to hub))
        assertEquals(
            NearbyAsk.JoinWifi("Elyir Hub 4F2A", "K7Q2M9XF"),
            ask("type" to "nearby:join-wifi", "ssid" to "Elyir Hub 4F2A", "password" to "K7Q2M9XF"),
        )
    }

    @Test fun onlyABluetoothHubCanBeConnectedTo() {
        assertNull(ask("type" to "nearby:connect", "id" to "wifi:hub"))
        assertNull(ask("type" to "nearby:connect", "id" to "c0:ff:ee:12:34:56"))
        assertNull(ask("type" to "nearby:connect"))
        assertNull(ask("type" to "nearby:write", "id" to hub))
        assertNull(ask("type" to "nearby:write", "id" to hub, "data" to 7))
        assertNull(ask("type" to "nearby:close", "id" to null))
    }

    @Test fun theWidgetsMessagesAndNonsenseAreNotAsks() {
        assertNull(ask("type" to "houses:list"))
        assertNull(ask("type" to "nearby:dance"))
        assertNull(NearbyAsk.parse("nearby:look"))
        assertNull(NearbyAsk.parse("[]"))
    }

    @Test fun aWifiIsOnlyJoinedWithAWpa2Passphrase() {
        assertTrue(NearbyAsk.JoinWifi("Elyir Hub 4F2A", "K7Q2M9XF").valid)
        assertTrue(NearbyAsk.JoinWifi("Elyir Hub 4F2A", "a".repeat(63)).valid)
        assertTrue(NearbyAsk.JoinWifi("Elyir Hub 4F2A", "0123456789abcdef".repeat(4)).valid)
        assertFalse(NearbyAsk.JoinWifi("Elyir Hub 4F2A", "short").valid)
        assertFalse(NearbyAsk.JoinWifi("Elyir Hub 4F2A", "g".repeat(64)).valid)
        assertFalse(NearbyAsk.JoinWifi("", "K7Q2M9XF").valid)
        assertFalse(NearbyAsk.JoinWifi("x".repeat(33), "K7Q2M9XF").valid)
        assertNull(ask("type" to "nearby:join-wifi", "ssid" to "Elyir Hub 4F2A"))
    }

    @Test fun thePasswordIsNeverPrinted() {
        assertFalse(NearbyAsk.JoinWifi("Elyir Hub 4F2A", "K7Q2M9XF").toString().contains("K7Q2M9XF"))
    }

    // Pieces

    @Test fun aPieceIsBase64OfAtMostMtuLessThreeBytes() {
        val piece = byteArrayOf(0) + """{"t":"hello"}""".toByteArray()
        assertArrayEquals(piece, Piece.decode(Piece.encode(piece), 23))
        assertArrayEquals(ByteArray(20), Piece.decode(Piece.encode(ByteArray(20)), 23))
        assertNull(Piece.decode(Piece.encode(ByteArray(21)), 23))
        assertArrayEquals(ByteArray(244), Piece.decode(Piece.encode(ByteArray(244)), 247))
        assertNull(Piece.decode("", 247))
        assertNull(Piece.decode("not base64!", 247))
    }

    @Test fun aPieceComesBackAsStandardBase64() {
        assertEquals("AP/+", Piece.encode(byteArrayOf(0, -1, -2)))
    }

    // What a found hub looks like to the page

    @Test fun aHubOverBluetoothIsItsAddressNameAndSignal() {
        assertJson("""{"id":"$hub","name":"Hub 4F2A","via":"bluetooth","rssi":-61}""", FoundHub.bluetooth(hub, "Hub 4F2A", -61).json())
        assertEquals("Hub", FoundHub.bluetooth(hub, null, -70).name)
        assertEquals("Hub", FoundHub.bluetooth(hub, " ", -70).name)
    }

    @Test fun aHubOnThisWifiSaysWhetherItIsSetUp() {
        val found = FoundHub.wifi("hub", "192.168.1.20", 80, false).json()
        assertEquals("wifi:hub", found.getString("id"))
        assertEquals("hub", found.getString("name"))
        assertEquals("wifi", found.getString("via"))
        assertEquals("192.168.1.20", found.getString("host"))
        assertEquals(80, found.getInt("port"))
        assertEquals(false, found.get("done"))
        assertTrue(FoundHub.wifi("hub", "192.168.1.20", 80, null).json().isNull("done"))
        assertTrue(FoundHub.wifi("hub", "192.168.1.20", 80, null).json().has("done"))
    }

    @Test fun theListChangesForANewHubAndARealStepInItsSignal() {
        val list = FoundList()
        assertTrue(list.put(FoundHub.bluetooth(hub, "Hub 4F2A", -60), 0))
        assertFalse(list.put(FoundHub.bluetooth(hub, "Hub 4F2A", -63), 100))
        assertTrue(list.put(FoundHub.bluetooth(hub, "Hub 4F2A", -70), 200))
        assertTrue(list.put(FoundHub.bluetooth(hub, "Hub 4F2B", -70), 300))
        assertTrue(list.put(FoundHub.wifi("hub", "192.168.1.20", 80, null), 300))
        assertTrue(list.put(FoundHub.wifi("hub", "192.168.1.20", 80, true), 400))
        assertFalse(list.put(FoundHub.wifi("hub", "192.168.1.20", 80, true), 500))
        assertEquals(listOf(hub, "wifi:hub"), list.hubs().map { it.id })
    }

    @Test fun aHubNoLongerAdvertisingLeavesTheListButOneOnTheWifiWaitsToBeLost() {
        val list = FoundList(stale = 10_000)
        list.put(FoundHub.bluetooth(hub, "Hub 4F2A", -60), 0)
        list.put(FoundHub.wifi("hub", "192.168.1.20", 80, true), 0)
        assertFalse(list.sweep(10_000))
        assertTrue(list.sweep(10_001))
        assertEquals(listOf("wifi:hub"), list.hubs().map { it.id })
        assertTrue(list.remove("wifi:hub"))
        assertFalse(list.remove("wifi:hub"))
    }

    // What the page hears

    @Test fun theShellAnswersWithWindowEvents() {
        val script = NearbyEvent.script(NearbyEvent.FOUND, NearbyEvent.found(listOf(FoundHub.bluetooth(hub, "Hub 4F2A", -61))))
        val detail = Regex("""^window\.dispatchEvent\(new CustomEvent\("houses:nearby", \{detail: (.*)\}\)\)$""").find(script)!!.groupValues[1]
        assertJson("""{"found":[{"id":"$hub","name":"Hub 4F2A","via":"bluetooth","rssi":-61}]}""", JSONObject(detail))
        assertJson("""{"denied":"bluetooth"}""", NearbyEvent.denied())
        assertJson("""{"off":true}""", NearbyEvent.off())
        assertJson("""{"id":"$hub","state":"open","mtu":247}""", NearbyEvent.open(hub, 247))
        assertJson("""{"id":"$hub","state":"closed","why":"asked"}""", NearbyEvent.closed(hub, NearbyEvent.Why.Asked))
        assertJson("""{"id":"$hub","data":"AHsifQ=="}""", NearbyEvent.data(hub, byteArrayOf(0) + "{\"}".toByteArray()))
        assertJson("""{"joined":true}""", NearbyEvent.joined())
        assertJson("""{"denied":true}""", NearbyEvent.notJoined())
        assertJson("""{"error":"unsupported"}""", NearbyEvent.wifiError("unsupported"))
    }

    @Test fun aNameThatLooksLikeScriptStaysAString() {
        val script = NearbyEvent.script(NearbyEvent.FOUND, NearbyEvent.found(listOf(FoundHub.bluetooth(hub, "\"});alert(1)//</script>", -61))))
        assertTrue(script.contains("""\"});alert(1)//<\/script>"""))
    }

    // Asking a hub on this Wi-Fi whether it is set up

    @Test fun theOnlyRequestIsSetupStatusToTheAddressItself() {
        assertEquals(
            "GET /setup/status HTTP/1.0\r\nHost: 192.168.1.20\r\nAccept: application/json\r\nConnection: close\r\n\r\n",
            String(SetupStatus.request("192.168.1.20", 80)!!),
        )
        assertTrue(String(SetupStatus.request("192.168.1.20", 8080)!!).contains("Host: 192.168.1.20:8080\r\n"))
        assertTrue(String(SetupStatus.request("fe80::1%wlan0", 80)!!).contains("Host: [fe80::1]\r\n"))
        assertNull(SetupStatus.request("192.168.1.20\r\nX-Evil: 1", 80))
        assertNull(SetupStatus.request("192.168.1.20", 0))
    }

    private fun response(head: String, body: String) = (head + "\r\n\r\n" + body).toByteArray()

    @Test fun setupDoneIsReadFromTheHubsAnswer() {
        assertEquals(false, SetupStatus.done(response("HTTP/1.1 200 OK\r\nContent-Type: application/json", """{"setup_done": false, "home": null}""")))
        assertEquals(true, SetupStatus.done(response("HTTP/1.0 200 OK", """{"setup_done":true,"home":"Maple Court"}""")))
        assertEquals(true, SetupStatus.done(response("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked", "a\r\n{\"setup_do\r\n9\r\nne\":true}\r\n0\r\n\r\n")))
    }

    @Test fun anythingElseIsNoAnswer() {
        assertNull(SetupStatus.done(response("HTTP/1.1 503 Service Unavailable", """{"setup_done": true}""")))
        assertNull(SetupStatus.done(response("HTTP/1.1 302 Found\r\nLocation: http://10.42.0.1/", "")))
        assertNull(SetupStatus.done(response("HTTP/1.1 200 OK", "<html>")))
        assertNull(SetupStatus.done(response("HTTP/1.1 200 OK", """{"setup_done": "yes"}""")))
        assertNull(SetupStatus.done(response("HTTP/1.1 200 OK", """{"driver": "ready"}""")))
        assertNull(SetupStatus.done("HTTP/1.1 200 OK\r\n".toByteArray()))
        assertNull(SetupStatus.done(ByteArray(0)))
    }
}
