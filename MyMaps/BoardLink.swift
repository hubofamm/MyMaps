import CoreBluetooth
import Foundation

/// Finds the dash over Bluetooth and sends it turn text (NAV) and live-map packets (MAP).
final class BoardLink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let serviceUUID = CBUUID(string: "6E5A0001-B5A3-F393-E0A9-E50E24DCCA9E")
    static let navUUID     = CBUUID(string: "6E5A0002-B5A3-F393-E0A9-E50E24DCCA9E")
    static let mapUUID     = CBUUID(string: "6E5A0003-B5A3-F393-E0A9-E50E24DCCA9E")
    static let viewUUID    = CBUUID(string: "6E5A0004-B5A3-F393-E0A9-E50E24DCCA9E")   // dash -> phone: where the map is looking

    @Published var status = "Looking for the dash..."
    @Published var connected = false
    @Published var mapSupported = false
    @Published var queued = 0

    /// Called after every (re)connection, so map data can be sent again.
    var onReady: (() -> Void)?
    /// The dash map was dragged / zoomed: (x, y, radius) in metres of the map frame; nil = following you again.
    var onView: (((Double, Double, Double)?) -> Void)?
    var packetsSent = 0
    /// The dash asks during a call whether the call is still going (MyMaps is woken up for this).
    var onCallCheck: (() -> Void)?

    private var central: CBCentralManager!
    private var board: CBPeripheral?
    private var navChar: CBCharacteristic?
    private var mapChar: CBCharacteristic?
    private var viewChar: CBCharacteristic?
    private var bulkTimer: Timer?
    private var bulkBudget = 0
    private var lastNav: String?
    private var navPending = false
    private var urgent: [Data] = []        // position, route, clear: small and sent first
    private var bulk: [Data] = []          // map tiles
    private var retryTimer: Timer?

    var maxPacket: Int { board.map { $0.maximumWriteValueLength(for: .withoutResponse) } ?? 180 }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "MyMapsCentral"])
    }

    // MARK: finding the dash

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state == .poweredOn { findBoard() } else { status = "Bluetooth is off"; connected = false }
    }

    func centralManager(_ c: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let ps = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral], let p = ps.first {
            board = p; p.delegate = self
        }
    }

    private func findBoard() {
        guard central.state == .poweredOn else { return }
        if let b = board, b.state == .connected {
            if navChar == nil { b.discoverServices([Self.serviceUUID]) }
            return
        }
        if let b = board, b.state == .connecting { return }
        // usually the dash is already connected to the iPhone (calls and music)
        if let p = central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID]).first { attach(p); return }
        status = "Looking for the dash..."
        central.scanForPeripherals(withServices: [Self.serviceUUID], options: nil)
        scheduleRetry()
    }

    private func scheduleRetry() {
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in self?.findBoard() }
    }

    private func attach(_ p: CBPeripheral) {
        central.stopScan()
        board = p
        p.delegate = self
        status = "Connecting..."
        central.connect(p, options: nil)
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) { attach(p) }
    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { status = "Setting up..."; p.discoverServices([Self.serviceUUID]) }
    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { lost() }
    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) { lost() }

    private func lost() {
        board = nil; navChar = nil; mapChar = nil; viewChar = nil
        connected = false; mapSupported = false
        status = "Dash disconnected"
        scheduleRetry()
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Self.serviceUUID }) else { status = "Dash firmware too old"; return }
        p.discoverCharacteristics([Self.navUUID, Self.mapUUID, Self.viewUUID], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        navChar = s.characteristics?.first(where: { $0.uuid == Self.navUUID })
        mapChar = s.characteristics?.first(where: { $0.uuid == Self.mapUUID })
        viewChar = s.characteristics?.first(where: { $0.uuid == Self.viewUUID })
        if let v = viewChar { p.setNotifyValue(true, for: v) }
        guard navChar != nil else { return }
        connected = true
        mapSupported = mapChar != nil
        status = mapSupported ? "Connected to the dash" : "Connected (update the dash firmware for the live map)"
        urgent = []; bulk = []; queued = 0
        onReady?()
        if let last = lastNav { sendNavText(last) }
    }

    // MARK: sending

    /// Turn text for the banner: maneuver|metersToTurn|instruction|street|ETA|remainingMeters|remainingMinutes, or "X".
    func sendNav(code: Int, meters: Int, instruction: String, street: String, eta: String, remainingM: Int, remainingMin: Int) {
        func clean(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "/") }
        func pack(_ ins: String, _ st: String) -> String {
            [String(code), String(meters), clean(ins), clean(st), eta, String(remainingM), String(remainingMin)].joined(separator: "|")
        }
        var ins = instruction, st = street
        while pack(ins, st).utf8.count > maxPacket && (!ins.isEmpty || !st.isEmpty) {
            if ins.count >= st.count { ins = String(ins.dropLast()) } else { st = String(st.dropLast()) }
        }
        sendNavText(pack(ins, st))
    }

    func sendNavText(_ text: String) {
        lastNav = text
        navPending = true
        pump()
    }

    /// Live-map packet. `bulk` = map tiles (may wait), otherwise sent before any waiting tiles.
    func sendMap(_ d: Data, bulk isBulk: Bool) {
        guard mapChar != nil else { return }
        if isBulk { bulk.append(d) } else { urgent.append(d) }
        if urgent.count > 200 { urgent.removeFirst(urgent.count - 200) }
        queued = bulk.count
        pump()
    }

    private func pump() {
        if bulkTimer == nil {
            bulkTimer = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.bulkBudget = 2
                if !self.bulk.isEmpty { self.pump() }
            }
        }
        guard let p = board, p.state == .connected else { return }
        while p.canSendWriteWithoutResponse {
            if navPending, let ch = navChar, let t = lastNav {
                navPending = false
                var d = Data(t.utf8); if d.count > maxPacket { d = d.prefix(maxPacket) }
                p.writeValue(d, for: ch, type: .withoutResponse)
            } else if let ch = mapChar, !urgent.isEmpty {
                p.writeValue(urgent.removeFirst(), for: ch, type: .withoutResponse)
            } else if let ch = mapChar, !bulk.isEmpty, bulkBudget > 0 {
                bulkBudget -= 1
                p.writeValue(bulk.removeFirst(), for: ch, type: .withoutResponse)
                packetsSent += 1
            } else { break }
        }
        queued = bulk.count
    }

    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) { pump() }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard c.uuid == Self.viewUUID, let d = c.value, let t = String(data: d, encoding: .utf8) else { return }
        if t.hasPrefix("V,") {
            let n = t.dropFirst(2).split(separator: ",").compactMap { Double($0) }
            if n.count == 3 { onView?((n[0], n[1], n[2])) }
        } else if t.hasPrefix("F") { onView?(nil) }
        else if t.hasPrefix("C?") { onCallCheck?() }
    }

    /// Clear map packets still waiting (a new map area or a restart).
    func dropQueuedMap() { bulk = []; queued = 0 }
}
