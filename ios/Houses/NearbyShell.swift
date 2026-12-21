// SPDX-License-Identifier: Apache-2.0
import CoreBluetooth
import Foundation
import Network
import NetworkExtension
import WebKit

/// Finds new hubs over Bluetooth and on this Wi-Fi, carries the page's pieces to one and the hub's back, and joins a
/// hub's own Wi-Fi. Everything happens on the main queue, so events reach the page in the order they happened.
final class NearbyShell: NSObject {
    weak var page: WKWebView?

    private var central: CBCentralManager?
    private var looking = false
    private var told: [NearbyHub]?
    private var radioSaid: CBManagerState?

    private var seen: [UUID: (peripheral: CBPeripheral, name: String, rssi: Int, at: Date)] = [:]
    private var links: [UUID: Link] = [:]
    private var tick: Timer?
    private static let forgetAfter: TimeInterval = 8

    private var browser: NWBrowser?
    private var onWifi: [String: NearbyHub] = [:]
    private var resolving: [String: NWConnection] = [:]
    private lazy var asking: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = SetupStatus.wait
        config.timeoutIntervalForResource = SetupStatus.wait
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: StaysPut(), delegateQueue: nil)
    }()

    /// The one path asked is the only one: a redirect is an answer that isn't the hub's.
    private final class StaysPut: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private var joinedSSID: String?

    private final class Link {
        let peripheral: CBPeripheral
        var inbox: CBCharacteristic?
        var outbox: CBCharacteristic?
        var open = false
        var queue: [Data] = []
        var writing = false
        var why: String?
        init(_ peripheral: CBPeripheral) { self.peripheral = peripheral }
    }

    func handle(_ ask: NearbyAsk, from page: WKWebView?) {
        if let page { self.page = page }
        switch ask {
        case .look: look()
        case .stop: stop()
        case .connect(let id): connect(id)
        case .write(let id, let data): write(id, data)
        case .close(let id): close(id, why: NearbyEvent.Why.asked)
        case .joinWifi(let ssid, let password): join(ssid, password)
        }
    }

    /// A new page knows nothing of what the last one started.
    func reset() {
        stop()
        for id in Array(links.keys) { close(id.uuidString, why: NearbyEvent.Why.asked, tell: false) }
    }

    private func tell(_ event: NearbyEvent) {
        page?.evaluateJavaScript(event.script, completionHandler: nil)
    }

    // MARK: Looking

    private func look() {
        looking = true
        told = nil
        if central == nil {
            // Making the manager is what asks the person for Bluetooth, so it waits for the first look.
            central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        } else {
            radioSaid = nil
            centralManagerDidUpdateState(central!)
        }
        startBrowsing()
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        refresh(force: true)
    }

    private func stop() {
        looking = false
        if central?.state == .poweredOn { central?.stopScan() }
        tick?.invalidate()
        tick = nil
        browser?.cancel()
        browser = nil
        resolving.values.forEach { $0.cancel() }
        resolving = [:]
        onWifi = [:]
        told = nil
        leaveHubWifi()
    }

    private func scan() {
        guard looking, let central, central.state == .poweredOn, !central.isScanning else { return }
        central.scanForPeripherals(withServices: [CBUUID(string: NearbyIDs.service)],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    private func found() -> [NearbyHub] {
        let now = Date()
        for (id, hub) in seen where now.timeIntervalSince(hub.at) > Self.forgetAfter && links[id] == nil {
            seen[id] = nil
        }
        let near = seen.map { id, hub in NearbyHub(id: id.uuidString, name: hub.name, via: .bluetooth(rssi: hub.rssi)) }
        return near + Array(onWifi.values)
    }

    private func refresh(force: Bool = false) {
        guard looking else { return }
        let now = found()
        if force || told.map({ NearbyHub.differs($0, now) }) ?? true {
            told = now
            tell(.found(now))
        }
    }

    // MARK: On this Wi-Fi

    private func startBrowsing() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: NearbyIDs.bonjour, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] _, changes in
            for change in changes {
                switch change {
                case .added(let result): self?.resolve(result.endpoint)
                case .removed(let result): self?.forget(result.endpoint)
                case .changed(_, let new, _): self?.resolve(new.endpoint)
                default: break
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func forget(_ endpoint: Network.NWEndpoint) {
        guard case .service(let name, _, _, _) = endpoint else { return }
        resolving.removeValue(forKey: name)?.cancel()
        if onWifi.removeValue(forKey: name) != nil { refresh() }
    }

    /// A Bonjour result names a service, not an address: connecting is how Network resolves it, and IPv4 keeps the
    /// address one the page can put in a URL as it is.
    private func resolve(_ endpoint: Network.NWEndpoint) {
        guard case .service(let name, _, _, _) = endpoint else { return }
        resolving.removeValue(forKey: name)?.cancel()
        let parameters = NWParameters.tcp
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let connection = NWConnection(to: endpoint, using: parameters)
        resolving[name] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                let remote = connection.currentPath?.remoteEndpoint
                connection.cancel()
                self.resolving[name] = nil
                guard case .hostPort(let host, let port) = remote else { return }
                self.ask(name: name, host: SetupStatus.host(Self.text(host)), port: Int(port.rawValue))
            case .failed, .waiting:
                connection.cancel()
                if self.resolving[name] === connection { self.resolving[name] = nil }
            default: break
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak connection] in
            guard let self, let connection, self.resolving[name] === connection else { return }
            connection.cancel()
            self.resolving[name] = nil
        }
    }

    private func ask(name: String, host: String, port: Int) {
        guard let url = SetupStatus.url(host: host, port: port) else { return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: SetupStatus.wait)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        asking.dataTask(with: request) { [weak self] data, response, _ in
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            let done = ok ? SetupStatus.done(data) : nil
            DispatchQueue.main.async {
                guard let self, self.looking, self.browser != nil else { return }
                self.onWifi[name] = NearbyHub(id: "wifi:" + name, name: name, via: .wifi(host: host, port: port, done: done))
                self.refresh()
            }
        }.resume()
    }

    private static func text(_ host: Network.NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let address): "\(address)"
        case .ipv6(let address): "\(address)"
        case .name(let name, _): name
        @unknown default: "\(host)"
        }
    }

    // MARK: A link to one hub

    private func connect(_ id: String) {
        guard let uuid = UUID(uuidString: id), let central, central.state == .poweredOn else {
            return tell(.closed(id: id, why: central?.state == .poweredOn ? NearbyEvent.Why.unknown : NearbyEvent.Why.off))
        }
        if let link = links[uuid] {
            if link.open { tell(.open(id: id, mtu: mtu(link.peripheral))) }
            return
        }
        guard let peripheral = seen[uuid]?.peripheral ?? central.retrievePeripherals(withIdentifiers: [uuid]).first else {
            return tell(.closed(id: id, why: NearbyEvent.Why.unknown))
        }
        peripheral.delegate = self
        links[uuid] = Link(peripheral)
        central.connect(peripheral)
    }

    private func write(_ id: String, _ data: Data) {
        guard let uuid = UUID(uuidString: id), let link = links[uuid], link.open else { return }
        guard data.count <= link.peripheral.maximumWriteValueLength(for: .withoutResponse) else {
            return close(id, why: NearbyEvent.Why.write)
        }
        link.queue.append(data)
        next(link)
    }

    private func next(_ link: Link) {
        guard !link.writing, !link.queue.isEmpty, let inbox = link.inbox else { return }
        link.writing = true
        link.peripheral.writeValue(link.queue.removeFirst(), for: inbox, type: .withResponse)
    }

    private func close(_ id: String, why: String, tell: Bool = true) {
        guard let uuid = UUID(uuidString: id), let link = links[uuid] else {
            if tell { self.tell(.closed(id: id, why: why)) }
            return
        }
        link.why = link.why ?? why
        link.queue = []
        if let central, link.peripheral.state != .disconnected {
            central.cancelPeripheralConnection(link.peripheral)
        } else {
            ended(uuid, tell: tell)
        }
    }

    private func ended(_ uuid: UUID, tell: Bool = true) {
        guard let link = links.removeValue(forKey: uuid) else { return }
        if tell { self.tell(.closed(id: uuid.uuidString, why: link.why ?? NearbyEvent.Why.lost)) }
    }

    private func mtu(_ peripheral: CBPeripheral) -> Int {
        NearbyEvent.mtu(singleWrite: peripheral.maximumWriteValueLength(for: .withoutResponse))
    }

    // MARK: The hub's own Wi-Fi

    private func join(_ ssid: String, _ password: String) {
        if let joinedSSID, joinedSSID != ssid { NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: joinedSSID) }
        let configuration = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        configuration.joinOnce = true
        NEHotspotConfigurationManager.shared.apply(configuration) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                let code = (error as NSError?).flatMap { $0.domain == NEHotspotConfigurationErrorDomain ? $0.code : nil }
                switch (error, code.flatMap(NEHotspotConfigurationError.init(rawValue:))) {
                case (nil, _), (_, .alreadyAssociated?):
                    self.joinedSSID = ssid
                    self.tell(.joined)
                case (_, .userDenied?):
                    self.tell(.joinDenied)
                case (let error?, _):
                    self.tell(.joinFailed(error.localizedDescription))
                }
            }
        }
    }

    private func leaveHubWifi() {
        guard let joinedSSID else { return }
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: joinedSSID)
        self.joinedSSID = nil
    }
}

extension NearbyShell: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let said: NearbyEvent?
        switch central.state {
        case .poweredOn: said = nil
        case .unauthorized: said = .denied
        case .poweredOff, .unsupported: said = .off
        default: return
        }
        if central.state != .poweredOn {
            seen = [:]
            for (uuid, link) in links { link.why = link.why ?? NearbyEvent.Why.off; ended(uuid) }
        }
        guard looking else { return }
        if let said {
            if radioSaid != central.state { tell(said) }
            radioSaid = central.state
            refresh(force: true)
        } else {
            radioSaid = nil
            scan()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        guard looking else { return }
        let local = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let was = seen[peripheral.identifier]
        let rssi = NearbyHub.usableRSSI(rssi.intValue) ? rssi.intValue : (was?.rssi ?? -100)
        let name = NearbyHub.advertisedName(local ?? was?.name, peripheral.name)
        seen[peripheral.identifier] = (peripheral, name, rssi, Date())
        if was?.name != name { refresh() }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([CBUUID(string: NearbyIDs.service)])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        links[peripheral.identifier]?.why = NearbyEvent.Why.failed
        ended(peripheral.identifier)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        ended(peripheral.identifier)
    }
}

extension NearbyShell: CBPeripheralDelegate {
    private func broken(_ peripheral: CBPeripheral, _ why: String) {
        close(peripheral.identifier.uuidString, why: why)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: NearbyIDs.service) }) else {
            return broken(peripheral, NearbyEvent.Why.noService)
        }
        peripheral.discoverCharacteristics([CBUUID(string: NearbyIDs.inbox), CBUUID(string: NearbyIDs.outbox)], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let link = links[peripheral.identifier] else { return }
        link.inbox = service.characteristics?.first { $0.uuid == CBUUID(string: NearbyIDs.inbox) }
        link.outbox = service.characteristics?.first { $0.uuid == CBUUID(string: NearbyIDs.outbox) }
        guard link.inbox != nil, let outbox = link.outbox else { return broken(peripheral, NearbyEvent.Why.noService) }
        peripheral.setNotifyValue(true, for: outbox)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard let link = links[peripheral.identifier], characteristic.uuid == CBUUID(string: NearbyIDs.outbox), !link.open else { return }
        guard error == nil, characteristic.isNotifying else { return broken(peripheral, NearbyEvent.Why.noService) }
        link.open = true
        tell(.open(id: peripheral.identifier.uuidString, mtu: mtu(peripheral)))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let link = links[peripheral.identifier], link.open, error == nil,
              characteristic.uuid == CBUUID(string: NearbyIDs.outbox), let value = characteristic.value else { return }
        tell(.data(id: peripheral.identifier.uuidString, value))
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let link = links[peripheral.identifier] else { return }
        link.writing = false
        if error != nil { return broken(peripheral, NearbyEvent.Why.write) }
        next(link)
    }
}
