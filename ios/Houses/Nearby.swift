// SPDX-License-Identifier: Apache-2.0
/*
 Setting up a hub from the app (docs/apps.md in the hub's repository, "Setting up a hub from the app"): the page asks
 the shell to look for a new hub, to carry its pieces over Bluetooth, and to join the hub's own Wi-Fi. The shell
 carries bytes and never knows what they say. Kept free of UIKit so the rules can be tested on their own;
 NearbyShell.swift does the radio work.
 */
import Foundation

enum NearbyIDs {
    static let service = "6e1f0001-4c2b-4f61-9a3e-6c7970686f6e"
    static let inbox = "6e1f0002-4c2b-4f61-9a3e-6c7970686f6e"
    static let outbox = "6e1f0003-4c2b-4f61-9a3e-6c7970686f6e"
    static let bonjour = "_home-hub._tcp"
}

/// What the page asks of the shell on the `houses` handler.
enum NearbyAsk: Equatable {
    case look
    case stop
    case connect(id: String)
    case write(id: String, data: Data)
    case close(id: String)
    case joinWifi(ssid: String, password: String)

    /// The most one piece can be: a single attribute write never carries more than 512 bytes.
    static let pieceLimit = 512

    static func parse(_ body: Any) -> NearbyAsk? {
        guard let body = body as? [String: Any], let type = body["type"] as? String else { return nil }
        switch type {
        case "nearby:look": return .look
        case "nearby:stop": return .stop
        case "nearby:connect": return handle(body).map { .connect(id: $0) }
        case "nearby:close": return handle(body).map { .close(id: $0) }
        case "nearby:write":
            guard let id = handle(body), let text = body["data"] as? String,
                  let data = Data(base64Encoded: text), !data.isEmpty, data.count <= pieceLimit else { return nil }
            return .write(id: id, data: data)
        case "nearby:join-wifi":
            guard let ssid = body["ssid"] as? String, let password = body["password"] as? String,
                  isSSID(ssid), isWPA(password) else { return nil }
            return .joinWifi(ssid: ssid, password: password)
        default: return nil
        }
    }

    private static func handle(_ body: [String: Any]) -> String? {
        guard let id = body["id"] as? String, !id.isEmpty, id.count <= 128 else { return nil }
        return id
    }

    static func isSSID(_ s: String) -> Bool { (1...32).contains(s.utf8.count) }

    /// A WPA passphrase as iOS takes one: 8 to 63 printable ASCII characters, or 64 hex digits.
    static func isWPA(_ s: String) -> Bool {
        if s.count == 64 { return s.allSatisfy(\.isHexDigit) }
        return (8...63).contains(s.count) && s.unicodeScalars.allSatisfy { (0x20...0x7e).contains($0.value) }
    }
}

/// A hub the shell found: over Bluetooth while it advertises the setup service, or as `_home-hub._tcp` on this Wi-Fi.
struct NearbyHub: Equatable {
    enum Via: Equatable {
        case bluetooth(rssi: Int)
        case wifi(host: String, port: Int, done: Bool?)
    }
    let id: String
    let name: String
    let via: Via

    var detail: [String: Any] {
        switch via {
        case .bluetooth(let rssi):
            return ["id": id, "name": name, "via": "bluetooth", "rssi": rssi]
        case .wifi(let host, let port, let done):
            return ["id": id, "name": name, "via": "wifi", "host": host, "port": port, "done": done.map { $0 as Any } ?? NSNull()]
        }
    }

    /// Bluetooth first, nearest first; then the ones on this Wi-Fi by name. The page decides what to show.
    static func sorted(_ hubs: [NearbyHub]) -> [NearbyHub] {
        hubs.sorted { a, b in
            switch (a.via, b.via) {
            case let (.bluetooth(x), .bluetooth(y)): return x != y ? x > y : a.id < b.id
            case (.bluetooth, .wifi): return true
            case (.wifi, .bluetooth): return false
            case (.wifi, .wifi): return a.name != b.name ? a.name < b.name : a.id < b.id
            }
        }
    }

    /// Whether the page needs telling: a hub came or went or changed its name or address, or one's signal moved enough
    /// to matter. Small wobbles in the signal are not news.
    static func differs(_ old: [NearbyHub], _ new: [NearbyHub], rssiStep: Int = 6) -> Bool {
        guard old.count == new.count else { return true }
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for hub in new {
            guard let was = before[hub.id], was.name == hub.name else { return true }
            switch (was.via, hub.via) {
            case let (.bluetooth(x), .bluetooth(y)): if abs(x - y) >= rssiStep { return true }
            case let (.wifi(h1, p1, d1), .wifi(h2, p2, d2)): if h1 != h2 || p1 != p2 || d1 != d2 { return true }
            default: return true
            }
        }
        return false
    }

    /// The name a hub advertises, which is `Hub` and the label's four; a nameless one is still a hub.
    static func advertisedName(_ local: String?, _ peripheral: String?) -> String {
        [local, peripheral].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? "Hub"
    }

    /// The radio reports 127 when it could not read the signal.
    static func usableRSSI(_ rssi: Int) -> Bool { rssi < 0 && rssi >= -127 }
}

/// The one path the shell ever asks a hub on this Wi-Fi.
enum SetupStatus {
    static let wait: TimeInterval = 2

    static func url(host: String, port: Int) -> URL? {
        guard !host.isEmpty, (1...65535).contains(port) else { return nil }
        var name = host.hasSuffix(".") ? String(host.dropLast()) : host
        if name.contains(":") {
            name = "[" + name.replacingOccurrences(of: "%", with: "%25") + "]"
        }
        return URL(string: "http://\(name):\(port)/setup/status")
    }

    /// Network names the interface an address was found on (`192.168.1.53%en0`); an IPv4 address in a URL can't carry
    /// it, and doesn't need it.
    static func host(_ text: String) -> String {
        guard !text.contains(":"), let cut = text.firstIndex(of: "%") else { return text }
        return String(text[..<cut])
    }

    /// `setup_done`, or nil when the answer isn't the hub's.
    static func done(_ data: Data?) -> Bool? {
        guard let data, let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return body["setup_done"] as? Bool
    }
}

/// What the page is told, as the window event it listens for. Built as JSON so nothing in it is read as script.
enum NearbyEvent {
    case found([NearbyHub])
    case denied
    case off
    case open(id: String, mtu: Int)
    case closed(id: String, why: String)
    case data(id: String, Data)
    case joined
    case joinDenied
    case joinFailed(String)

    enum Why {
        static let asked = "asked", lost = "lost", failed = "failed", write = "write", noService = "no-service"
        static let off = "off", unknown = "unknown"
    }

    var event: String {
        switch self {
        case .found, .denied, .off: "houses:nearby"
        case .open, .closed: "houses:nearby-link"
        case .data: "houses:nearby-data"
        case .joined, .joinDenied, .joinFailed: "houses:nearby-wifi"
        }
    }

    var detail: [String: Any] {
        switch self {
        case .found(let hubs): ["found": NearbyHub.sorted(hubs).map(\.detail)]
        case .denied: ["denied": "bluetooth"]
        case .off: ["off": true]
        case .open(let id, let mtu): ["id": id, "state": "open", "mtu": mtu]
        case .closed(let id, let why): ["id": id, "state": "closed", "why": why]
        case .data(let id, let data): ["id": id, "data": data.base64EncodedString()]
        case .joined: ["joined": true]
        case .joinDenied: ["denied": true]
        case .joinFailed(let reason): ["error": reason]
        }
    }

    var script: String {
        let json = (try? JSONSerialization.data(withJSONObject: detail, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "window.dispatchEvent(new CustomEvent('\(event)', {detail: \(json)}))"
    }

    /// The ATT MTU the page sizes its pieces by. iOS answers 512 for a write with response, because it would split a
    /// longer one into a long write; the hub reads every write as one whole piece, so the size that counts is a single
    /// write's, which is what a write without response is limited to.
    static func mtu(singleWrite: Int) -> Int { max(23, singleWrite + 3) }
}
