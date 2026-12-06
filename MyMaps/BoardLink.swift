import CoreBluetooth
import Foundation

/// Finds the dash over Bluetooth and sends it turn text (NAV) and live-map packets (MAP).
final class BoardLink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let serviceUUID = CBUUID(string: "6E5A0001-B5A3-F393-E0A9-E50E24DCCA9E")
    static let navUUID     = CBUUID(string: "6E5A0002-B5A3-F393-E0A9-E50E24DCCA9E")
    static let mapUUID     = CBUUID(string: "6E5A0003-B5A3-F393-E0A9-E50E24DCCA9E")
    static let viewUUID    = CBUUID(string: "6E5A0004-B5A3-F393-E0A9-E50E24DCCA9E")   // dash -> phone: where the map is looking
    static let setUUID     = CBUUID(string: "6E5A0005-B5A3-F393-E0A9-E50E24DCCA9E")   // dash settings, both ways

    @Published var status = "Looking for the dash..."
    @Published var connected = false
    @Published var mapSupported = false
    @Published var queued = 0
    /// The dash's settings, kept in step both ways (nil = not read yet, or older dash firmware).
    @Published var dash: DashSettings?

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
    private var setChar: CBCharacteristic?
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
        board = nil; navChar = nil; mapChar = nil; viewChar = nil; setChar = nil; dash = nil
        connected = false; mapSupported = false
        status = "Dash disconnected"
        scheduleRetry()
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Self.serviceUUID }) else { status = "Dash firmware too old"; return }
        p.discoverCharacteristics([Self.navUUID, Self.mapUUID, Self.viewUUID, Self.setUUID], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        navChar = s.characteristics?.first(where: { $0.uuid == Self.navUUID })
        mapChar = s.characteristics?.first(where: { $0.uuid == Self.mapUUID })
        viewChar = s.characteristics?.first(where: { $0.uuid == Self.viewUUID })
        setChar = s.characteristics?.first(where: { $0.uuid == Self.setUUID })
        if let v = viewChar { p.setNotifyValue(true, for: v) }
        if let c = setChar { p.setNotifyValue(true, for: c); p.readValue(for: c) }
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
        guard let d = c.value, let t = String(data: d, encoding: .utf8) else { return }
        if c.uuid == Self.setUUID {
            if let st = DashSettings(line: t) { dash = st }
            return
        }
        guard c.uuid == Self.viewUUID else { return }
        if t.hasPrefix("V,") {
            let n = t.dropFirst(2).split(separator: ",").compactMap { Double($0) }
            if n.count == 3 { onView?((n[0], n[1], n[2])) }
        } else if t.hasPrefix("F") { onView?(nil) }
        else if t.hasPrefix("C?") { onCallCheck?() }
    }

    // MARK: dash settings

    var settingsSupported: Bool { setChar != nil }

    /// Change settings on the dash (the dash answers with the new line, which updates `dash`).
    func writeSettings(_ st: DashSettings) {
        dash = st
        guard let p = board, let c = setChar else { return }
        p.writeValue(Data(st.line.utf8), for: c, type: .withResponse)
    }

    /// The dash forgets this iPhone (pair again from the iPhone Bluetooth settings afterwards).
    func forgetOnDash() {
        guard let p = board, let c = setChar else { return }
        p.writeValue(Data("FORGET".utf8), for: c, type: .withResponse)
    }

    /// Clear map packets still waiting (a new map area or a restart).
    func dropQueuedMap() { bulk = []; queued = 0 }
}

/// The 8 dash settings, as the line "S,theme,bright,night,banner,vol,h24,preview" on 6E5A0005.
struct DashSettings: Equatable {
    static let themes = ["Slate", "Phantom", "Sun", "Amber"]
    var theme = 1          // 0 Slate, 1 Phantom, 2 Sun, 3 Amber
    var brightness = 80    // 20...100 %
    var night = 0          // 0 Auto, 1 On, 2 Off
    var banner = 70        // map banner 20...100 %
    var volume = 6         // ring volume 0...10
    var h24 = true         // clock 24 h
    var preview = true     // message text Show

    init() {}
    init?(line: String) {
        guard line.hasPrefix("S,") else { return nil }
        let v = line.dropFirst(2).split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard v.count >= 7 else { return nil }
        theme = v[0]; brightness = v[1]; night = v[2]; banner = v[3]; volume = v[4]; h24 = v[5] != 0; preview = v[6] != 0
    }
    var line: String { "S,\(theme),\(brightness),\(night),\(banner),\(volume),\(h24 ? 1 : 0),\(preview ? 1 : 0)" }
}
