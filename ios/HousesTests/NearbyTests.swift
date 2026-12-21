// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import Houses

final class NearbyTests: XCTestCase {
    private let hub = "9F1C2B44-7A1D-4C1E-8E55-0B6C2E9A1F00"

    func testThePageAsksToLookStopConnectAndClose() {
        XCTAssertEqual(NearbyAsk.parse(["type": "nearby:look"]), .look)
        XCTAssertEqual(NearbyAsk.parse(["type": "nearby:stop"]), .stop)
        XCTAssertEqual(NearbyAsk.parse(["type": "nearby:connect", "id": hub]), .connect(id: hub))
        XCTAssertEqual(NearbyAsk.parse(["type": "nearby:close", "id": hub]), .close(id: hub))
    }

    func testAConnectOrCloseWithoutAnIdIsNotAnAsk() {
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:connect"]))
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:connect", "id": ""]))
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:close", "id": 4]))
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:connect", "id": String(repeating: "a", count: 129)]))
    }

    func testOtherMessagesAreLeftForTheHousesHandler() {
        XCTAssertNil(NearbyAsk.parse(["type": "houses:push-identity"]))
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:scan"]))
        XCTAssertNil(NearbyAsk.parse("nearby:look"))
        XCTAssertNil(NearbyAsk.parse(["kind": "nearby:look"]))
        XCTAssertEqual(HousesMessage.parse(["type": "houses:push-off"]), .pushOff)
    }

    func testAPieceIsCarriedAsTheBytesTheBase64Says() {
        let piece = Data([0x00]) + Data(#"{"t": "hello", "v": 1}"#.utf8)
        XCTAssertEqual(NearbyAsk.parse(["type": "nearby:write", "id": hub, "data": piece.base64EncodedString()]),
                       .write(id: hub, data: piece))
    }

    func testAPieceThatIsNotBase64OrIsEmptyOrTooLongForOneWriteIsRefused() {
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:write", "id": hub, "data": "not base64!"]))
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:write", "id": hub, "data": ""]))
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:write", "id": hub]))
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:write", "data": "AA=="]))
        let big = Data(repeating: 1, count: 513).base64EncodedString()
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:write", "id": hub, "data": big]))
        let most = Data(repeating: 1, count: 512)
        XCTAssertEqual(NearbyAsk.parse(["type": "nearby:write", "id": hub, "data": most.base64EncodedString()]), .write(id: hub, data: most))
    }

    func testJoiningTheHubsOwnWifiTakesANameAndAWPAPassword() {
        XCTAssertEqual(NearbyAsk.parse(["type": "nearby:join-wifi", "ssid": "Elyir Hub 4F2A", "password": "K7Q2M9XF"]),
                       .joinWifi(ssid: "Elyir Hub 4F2A", password: "K7Q2M9XF"))
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:join-wifi", "ssid": "Elyir Hub 4F2A", "password": "short"]))
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:join-wifi", "ssid": "", "password": "K7Q2M9XF"]))
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:join-wifi", "ssid": String(repeating: "x", count: 33), "password": "K7Q2M9XF"]))
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:join-wifi", "ssid": "Elyir Hub 4F2A"]))
        XCTAssertNil(NearbyAsk.parse(["type": "nearby:join-wifi", "ssid": "Elyir Hub 4F2A", "password": String(repeating: "g", count: 64)]))
        XCTAssertNotNil(NearbyAsk.parse(["type": "nearby:join-wifi", "ssid": "Elyir Hub 4F2A", "password": String(repeating: "a1", count: 32)]))
    }

    func testOnlyTheHousesAppsOwnMainFrameIsBelieved() {
        XCTAssertTrue(Shell.trusts(mainFrame: true, host: "houses.elyir.app"))
        XCTAssertFalse(Shell.trusts(mainFrame: false, host: "houses.elyir.app"))
        XCTAssertFalse(Shell.trusts(mainFrame: true, host: "maple-court.elyir.app"))
        XCTAssertFalse(Shell.trusts(mainFrame: true, host: nil))
    }

    func testAHubFoundOverBluetoothSaysItsHandleNameAndSignal() {
        let found = NearbyHub(id: hub, name: "Hub 4F2A", via: .bluetooth(rssi: -61))
        XCTAssertEqual(json(found.detail), #"{"id":"\#(hub)","name":"Hub 4F2A","rssi":-61,"via":"bluetooth"}"#)
    }

    func testAHubOnThisWifiSaysWhereAndWhetherItIsSetUp() {
        let ready = NearbyHub(id: "wifi:Elyir Hub 4F2A", name: "Elyir Hub 4F2A", via: .wifi(host: "192.168.1.53", port: 80, done: false))
        XCTAssertEqual(json(ready.detail), #"{"done":false,"host":"192.168.1.53","id":"wifi:Elyir Hub 4F2A","name":"Elyir Hub 4F2A","port":80,"via":"wifi"}"#)
        let silent = NearbyHub(id: "wifi:hub", name: "hub", via: .wifi(host: "10.0.0.2", port: 8080, done: nil))
        XCTAssertEqual(json(silent.detail), #"{"done":null,"host":"10.0.0.2","id":"wifi:hub","name":"hub","port":8080,"via":"wifi"}"#)
    }

    func testAHubThatAdvertisesNoNameIsStillAHub() {
        XCTAssertEqual(NearbyHub.advertisedName("Hub 4F2A", "raspberrypi"), "Hub 4F2A")
        XCTAssertEqual(NearbyHub.advertisedName(nil, "Hub 4F2A"), "Hub 4F2A")
        XCTAssertEqual(NearbyHub.advertisedName(" ", nil), "Hub")
        XCTAssertFalse(NearbyHub.usableRSSI(127))
        XCTAssertTrue(NearbyHub.usableRSSI(-70))
    }

    func testTheNearestHubOverBluetoothComesFirstThenTheOnesOnThisWifi() {
        let far = NearbyHub(id: "a", name: "Hub 0001", via: .bluetooth(rssi: -88))
        let near = NearbyHub(id: "b", name: "Hub 0002", via: .bluetooth(rssi: -45))
        let wifi = NearbyHub(id: "wifi:x", name: "Elyir Hub 9C1D", via: .wifi(host: "192.168.1.9", port: 80, done: true))
        XCTAssertEqual(NearbyHub.sorted([wifi, far, near]).map(\.id), ["b", "a", "wifi:x"])
    }

    func testThePageIsToldWhenAHubComesOrGoesButNotForEveryWobbleInItsSignal() {
        let one = NearbyHub(id: "a", name: "Hub 0001", via: .bluetooth(rssi: -60))
        let wobble = NearbyHub(id: "a", name: "Hub 0001", via: .bluetooth(rssi: -63))
        let moved = NearbyHub(id: "a", name: "Hub 0001", via: .bluetooth(rssi: -75))
        let wifi = NearbyHub(id: "w", name: "hub", via: .wifi(host: "10.0.0.2", port: 80, done: nil))
        let answered = NearbyHub(id: "w", name: "hub", via: .wifi(host: "10.0.0.2", port: 80, done: false))
        XCTAssertFalse(NearbyHub.differs([one], [wobble]))
        XCTAssertTrue(NearbyHub.differs([one], [moved]))
        XCTAssertTrue(NearbyHub.differs([one], [one, wifi]))
        XCTAssertTrue(NearbyHub.differs([one, wifi], [one]))
        XCTAssertTrue(NearbyHub.differs([wifi], [answered]))
        XCTAssertFalse(NearbyHub.differs([], []))
    }

    func testTheOnePathAskedOfAHubOnThisWifi() {
        XCTAssertEqual(SetupStatus.url(host: "192.168.1.53", port: 80)?.absoluteString, "http://192.168.1.53:80/setup/status")
        XCTAssertEqual(SetupStatus.url(host: "hub-4f2a.local.", port: 8080)?.absoluteString, "http://hub-4f2a.local:8080/setup/status")
        XCTAssertEqual(SetupStatus.url(host: "fe80::1%en0", port: 80)?.absoluteString, "http://[fe80::1%25en0]:80/setup/status")
        XCTAssertEqual(SetupStatus.host("192.168.1.226%en0"), "192.168.1.226")
        XCTAssertEqual(SetupStatus.host("fe80::1%en0"), "fe80::1%en0")
        XCTAssertNil(SetupStatus.url(host: "", port: 80))
        XCTAssertNil(SetupStatus.url(host: "192.168.1.53", port: 0))
    }

    func testSetupDoneIsReadFromTheHubsAnswerAndAnythingElseIsUnknown() {
        XCTAssertEqual(SetupStatus.done(Data(#"{"driver": "ha", "setup_done": true, "language": "en"}"#.utf8)), true)
        XCTAssertEqual(SetupStatus.done(Data(#"{"setup_done": false}"#.utf8)), false)
        XCTAssertNil(SetupStatus.done(Data(#"{"setup_done": "yes"}"#.utf8)))
        XCTAssertNil(SetupStatus.done(Data("<html>".utf8)))
        XCTAssertNil(SetupStatus.done(Data("[]".utf8)))
        XCTAssertNil(SetupStatus.done(nil))
    }

    func testEachAnswerIsTheWindowEventTheContractNames() {
        XCTAssertEqual(NearbyEvent.denied.script, #"window.dispatchEvent(new CustomEvent('houses:nearby', {detail: {"denied":"bluetooth"}}))"#)
        XCTAssertEqual(NearbyEvent.off.script, #"window.dispatchEvent(new CustomEvent('houses:nearby', {detail: {"off":true}}))"#)
        XCTAssertEqual(NearbyEvent.found([]).script, #"window.dispatchEvent(new CustomEvent('houses:nearby', {detail: {"found":[]}}))"#)
        XCTAssertEqual(NearbyEvent.open(id: hub, mtu: 185).script,
                       #"window.dispatchEvent(new CustomEvent('houses:nearby-link', {detail: {"id":"\#(hub)","mtu":185,"state":"open"}}))"#)
        XCTAssertEqual(NearbyEvent.closed(id: hub, why: "asked").script,
                       #"window.dispatchEvent(new CustomEvent('houses:nearby-link', {detail: {"id":"\#(hub)","state":"closed","why":"asked"}}))"#)
        XCTAssertEqual(NearbyEvent.joined.script, #"window.dispatchEvent(new CustomEvent('houses:nearby-wifi', {detail: {"joined":true}}))"#)
        XCTAssertEqual(NearbyEvent.joinDenied.script, #"window.dispatchEvent(new CustomEvent('houses:nearby-wifi', {detail: {"denied":true}}))"#)
        XCTAssertEqual(NearbyEvent.joinFailed("No hub here").script, #"window.dispatchEvent(new CustomEvent('houses:nearby-wifi', {detail: {"error":"No hub here"}}))"#)
    }

    func testANotificationFromTheHubIsHandedOnAsItsBytes() {
        let piece = Data([0x01, 0xff, 0x00, 0x7b])
        XCTAssertEqual(NearbyEvent.data(id: hub, piece).script,
                       #"window.dispatchEvent(new CustomEvent('houses:nearby-data', {detail: {"data":"Af8Aew==","id":"\#(hub)"}}))"#)
    }

    func testWordsFromAHubOrAnErrorCannotBreakOutOfTheEvent() {
        let script = NearbyEvent.joinFailed("'))</script>alert(1)//").script
        XCTAssertTrue(script.hasPrefix("window.dispatchEvent(new CustomEvent('houses:nearby-wifi', {detail: {\"error\":\"'))<\\/script>alert(1)\\/\\/\"}}))"), script)
    }

    func testTheMTUIsOneWritesWorthAndNeverLessThanTheSmallest() {
        XCTAssertEqual(NearbyEvent.mtu(singleWrite: 182), 185)
        XCTAssertEqual(NearbyEvent.mtu(singleWrite: 509), 512)
        XCTAssertEqual(NearbyEvent.mtu(singleWrite: 0), 23)
    }

    private func json(_ detail: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: detail, options: [.sortedKeys]), encoding: .utf8)!
    }
}
