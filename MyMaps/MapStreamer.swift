import Foundation
import CoreLocation

/// Keeps the dash supplied with map data around you:
/// downloads OpenFreeMap vector tiles (OpenStreetMap data), cuts them into 400 m tiles and sends them as binary packets.
/// Packet layout matches "Live map" in BikeDash.ino.
final class MapStreamer {
    static let tileM = 400.0
    static let sendRadius = 1000.0                  // tiles within this distance are kept on the dash
    static let maxCoord = 30_000.0                  // beyond this from the origin, start a new origin

    private let link: BoardLink
    private(set) var frame: LocalFrame?
    struct TileKey: Hashable { let x: Int, y: Int }
    private var sentTiles: Set<TileKey> = []
    private var lastMe: XY?
    var tilesSent: Int { sentTiles.count }
    var onStatus: ((String) -> Void)?

    // route as sent to the dash (simplified), with a map from full-route segment to dash segment
    private var routeXY: [XY] = []
    private var dashRoute: [XY] = []
    private var dashIndexOf: [Int] = []              // full segment index -> dash segment index

    init(link: BoardLink) { self.link = link }

    // MARK: lifecycle

    func begin(origin: CLLocationCoordinate2D) {
        frame = LocalFrame(origin: origin)
        lastPos = nil
        vt = [:]; fetching = []; vtFailed = [:]; sentTiles = []; interest = nil; lastMe = nil
        link.sendMap(Data([0x01]), bulk: false)        // CLEAR
    }

    func end() {
        link.sendMap(Data([0x06]), bulk: false)        // END: dash goes back to its normal screen
        frame = nil; interest = nil; lastMe = nil
        routeXY = []; dashRoute = []; dashIndexOf = []
        sentTiles = []
    }

    /// The dash lost its data (reconnected or restarted): send everything again.
    func resendAll() {
        guard frame != nil else { return }
        sentTiles = []
        link.sendMap(Data([0x01]), bulk: false)
        sendRoutePackets()
    }

    // MARK: route

    /// Send the route. The dash stores metres in 16 bits (+-32 km), so only the part of the route
    /// around `from` (full-route index) that fits is sent; the rest follows when the origin moves.
    func setRoute(_ coords: [CLLocationCoordinate2D], from: Int = 0) {
        guard let f = frame, coords.count >= 2 else { return }
        routeXY = coords.map { f.xy($0) }
        let lim = 32_000.0
        func fits(_ p: XY) -> Bool { abs(p.x) < lim && abs(p.y) < lim }
        var a = max(0, min(from, routeXY.count - 1))
        while a > 0 && fits(routeXY[a - 1]) { a -= 1 }
        var b = a
        while b + 1 < routeXY.count && fits(routeXY[b + 1]) { b += 1 }
        if b == a { b = min(a + 1, routeXY.count - 1); a = max(0, b - 1) }
        let part = Array(routeXY[a...b])
        var eps = 2.0
        var keepRel = Geo.simplifyIndices(part, eps: eps)
        while keepRel.count > 5900 { eps *= 1.6; keepRel = Geo.simplifyIndices(part, eps: eps) }
        let keep = keepRel.map { $0 + a }
        dashRoute = keep.map { routeXY[$0] }
        dashIndexOf = [Int](repeating: 0, count: max(1, routeXY.count))
        var k = 0
        for i in 0..<routeXY.count {
            while k + 1 < keep.count && keep[k + 1] <= i { k += 1 }
            dashIndexOf[i] = min(k, max(0, keep.count - 2))
        }
        sendRoutePackets()
    }

    /// No route (browsing the map before a ride).
    func clearRoute() {
        routeXY = []; dashRoute = []; dashIndexOf = []
        var d = Data([0x03]); d.u16(0); d.u16(0)
        link.sendMap(d, bulk: false)
    }

    private func sendRoutePackets() {
        guard dashRoute.count >= 2 else { return }
        let per = max(4, (link.maxPacket - 5) / 4)
        var s = 0
        while s < dashRoute.count {
            var d = Data([0x03])
            d.u16(s); d.u16(dashRoute.count)
            for p in dashRoute[s..<min(dashRoute.count, s + per)] { d.i16(Int(p.x.rounded())); d.i16(Int(p.y.rounded())) }
            link.sendMap(d, bulk: false)
            s += per
        }
    }

    // MARK: position

    /// Send where you are. `fullSegment` = index of the route segment you are on (full route).
    private var lastPos: (p: XY, heading: Double, speed: Double, seg: Int, at: Date)?
    private var lastPosSent = Date.distantPast

    /// No new GPS position for a while (standing still, tunnel): send where you should be now,
    /// so the dash keeps the map (it falls back to the lean screen after 6 s of silence).
    func keepAlive() {
        guard frame != nil, let l = lastPos, Date().timeIntervalSince(lastPosSent) > 1.8 else { return }
        let age = Date().timeIntervalSince(l.at)
        let moving = age < 5 && l.speed > 0.5
        let d = moving ? l.speed * age : 0
        let h = l.heading * .pi / 180
        let p = XY(x: l.p.x + sin(h) * d, y: l.p.y + cos(h) * d)
        writePosition(p, heading: l.heading, speed: moving ? l.speed : 0, fullSegment: l.seg)
    }

    func sendPosition(_ p: XY, heading: Double, speed: Double, fullSegment: Int) {
        lastPos = (p, heading, speed, fullSegment, Date())
        writePosition(p, heading: heading, speed: speed, fullSegment: fullSegment)
    }

    private func writePosition(_ p: XY, heading: Double, speed: Double, fullSegment: Int) {
        lastMe = p; lastPosSent = Date()
        var d = Data([0x04])
        d.i32(Int((p.x * 100).rounded())); d.i32(Int((p.y * 100).rounded()))
        var h = heading.truncatingRemainder(dividingBy: 360); if h < 0 { h += 360 }
        d.u16(Int((h * 100).rounded()) % 36000)
        d.u16(Int((max(0, speed) * 100).rounded()))
        let di = dashIndexOf.isEmpty ? 0 : dashIndexOf[max(0, min(dashIndexOf.count - 1, fullSegment))]
        d.u16(di)
        link.sendMap(d, bulk: false)
    }

    /// True when you are so far from the origin that the dash's 16-bit coordinates would overflow.
    func needsNewOrigin(_ p: XY) -> Bool { abs(p.x) > Self.maxCoord || abs(p.y) > Self.maxCoord }

    // MARK: tiles

    /// Where the dash is looking: you (following), or the place you dragged the map to.
    private var interest: XY?
    private var interestRadius = MapStreamer.sendRadius

    /// The dash is looking around (dragged / pinched): stream that area. nil = follow you again.
    func setView(_ p: XY?, radius: Double) {
        interest = p
        interestRadius = min(1300, max(Self.sendRadius, radius))
        if let p = p { update(at: p, isView: true) }
    }

    // a copy of what the dash holds: it keeps 48 tiles and replaces the one farthest from where it looks
    private static let dashSlots = 44                // a little below 48, so we never think it has more than it does
    private func remember(_ key: TileKey, around p: XY) {
        sentTiles.insert(key)
        while sentTiles.count > Self.dashSlots {
            let far = sentTiles.max { a, b in tileDist(a, p) < tileDist(b, p) }!
            sentTiles.remove(far)
        }
    }
    private func tileDist(_ k: TileKey, _ p: XY) -> Double {
        hypot((Double(k.x) + 0.5) * Self.tileM - p.x, (Double(k.y) + 0.5) * Self.tileM - p.y)
    }

    /// Call with every position (and when the dash looks somewhere else): sends the 400 m tiles
    /// near that place that the dash does not have yet, downloading map tiles when needed.
    func update(at me: XY, isView: Bool = false) {
        guard let f = frame else { return }
        if !isView && interest != nil { if let v = interest { update(at: v, isView: true) }; return }
        let p = me
        let r = isView ? interestRadius : Self.sendRadius, T = Self.tileM
        var want: [(Double, TileKey)] = []
        let tx0 = Int(floor((p.x - r) / T)), tx1 = Int(floor((p.x + r) / T))
        let ty0 = Int(floor((p.y - r) / T)), ty1 = Int(floor((p.y + r) / T))
        for tx in tx0...tx1 {
            for ty in ty0...ty1 {
                let k = TileKey(x: tx, y: ty)
                if sentTiles.contains(k) { continue }
                let d = tileDist(k, p)
                if d < r + T * 0.71 { want.append((d, k)) }
            }
        }
        want.sort { $0.0 < $1.0 }
        var budget = Self.dashSlots
        for (_, k) in want {
            if link.queued > 60 { break }              // the Bluetooth queue is full enough: next time
            if budget == 0 { break }
            // the 400 m tile can touch up to four downloaded map tiles: all of them are needed
            let ids = sourceTiles(k, f)
            let missing = ids.filter { vt[$0] == nil }
            if missing.isEmpty {
                sendTile(k.x, k.y, ids.flatMap { vt[$0]! })
                remember(k, around: p)
                budget -= 1
            } else {
                for id in missing { fetch(id, frame: f) }
            }
        }
        // keep memory small: forget downloads far away
        if vt.count > 12 {
            let here = f.coord(p)
            let c = VectorTiles.tileFor(here)
            vt = vt.filter { id, _ in abs(id.x - c.x) <= 2 && abs(id.y - c.y) <= 2 }
        }
    }

    private func sourceTiles(_ k: TileKey, _ f: LocalFrame) -> [VectorTiles.TileID] {
        let T = Self.tileM
        var s = Set<VectorTiles.TileID>()
        for (dx, dy) in [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)] {
            s.insert(VectorTiles.tileFor(f.coord(XY(x: (Double(k.x) + dx) * T, y: (Double(k.y) + dy) * T))))
        }
        return Array(s)
    }

    private var vt: [VectorTiles.TileID: [MapFeature]] = [:]
    private var fetching: Set<VectorTiles.TileID> = []
    private var vtFailed: [VectorTiles.TileID: Date] = [:]
    private(set) var downloads = 0, failures = 0

    private func fetch(_ id: VectorTiles.TileID, frame f: LocalFrame) {
        if fetching.contains(id) || fetching.count >= 2 { return }      // at most two downloads at once
        if let t = vtFailed[id], Date().timeIntervalSince(t) < 8 { return }
        fetching.insert(id)
        onStatus?("Loading map...")
        Task {
            do {
                let feats = try await VectorTiles.load(id, frame: f)
                await MainActor.run {
                    self.fetching.remove(id)
                    guard let cur = self.frame, cur.origin.latitude == f.origin.latitude, cur.origin.longitude == f.origin.longitude else { return }
                    self.vt[id] = feats
                    self.downloads += 1
                    self.onStatus?("")
                    if let p = self.interest ?? self.lastMe { self.update(at: p, isView: self.interest != nil) }   // send what this unlocked
                }
            } catch {
                await MainActor.run {
                    self.fetching.remove(id)
                    self.vtFailed[id] = Date()
                    self.failures += 1
                    self.onStatus?("Map data: \(error.localizedDescription)")
                }
            }
        }
    }

    private func sendTile(_ tx: Int, _ ty: Int, _ feats: [MapFeature]) {
        let T = Self.tileM
        let box = Geo.Box(x0: Double(tx) * T, y0: Double(ty) * T, x1: Double(tx + 1) * T, y1: Double(ty + 1) * T)
        var lines: [(Int, [XY])] = []
        var labels: [(String, XY, Int)] = []
        var named: Set<String> = []
        // areas first (drawn under the roads), then streets, main roads, highways
        for f in feats where f.kind >= 3 {
            var poly = Geo.clipPolygon(f.pts, box)
            var eps = 3.0
            while poly.count > 40 && eps < 200 { poly = Geo.simplify(poly, eps: eps); eps *= 1.7 }   // an area must fit one packet
            if poly.count >= 3 && poly.count <= 40 { lines.append((f.kind, poly)) }
        }
        for k in 0...2 {
            for f in feats where f.kind == k && !f.labelOnly {
                for piece in Geo.clipLine(f.pts, box) { lines.append((k, piece)) }
            }
        }
        // street names come from their own lines: one per street, where it has room
        for f in feats where f.labelOnly && !f.name.isEmpty && !named.contains(f.name) {
            for piece in Geo.clipLine(f.pts, box) {
                var len = 0.0
                for i in 0..<(piece.count - 1) { len += piece[i].dist(piece[i + 1]) }
                if len > 90 { named.insert(f.name); labels.append((f.name, midpoint(piece, len), f.kind)); break }
            }
        }
        // the dash holds up to 3000 points / 600 lines per tile: simplify a busy tile until it fits
        var eps = 1.5
        func pointCount() -> Int { var n = 0; for l in lines { n += l.1.count }; return n }
        while (pointCount() > 2700 || lines.count > 560) && eps < 40 {
            lines = lines.compactMap { (l: (Int, [XY])) -> (Int, [XY])? in
                let s = l.0 >= 3 ? l.1 : Geo.simplify(l.1, eps: eps)
                return s.count >= 2 ? (l.0, s) : nil
            }
            if lines.count > 560 { lines.removeAll { $0.0 == 0 && $0.1.count == 2 && $0.1[0].dist($0.1[1]) < eps * 8 } }
            eps *= 1.6
        }
        // pack: header 6 bytes, then lines of (kind, n, n points); a line longer than 40 points is split
        let limit = min(180, link.maxPacket)
        func header(_ part: Int) -> Data { var d = Data([0x02]); d.i16(tx); d.i16(ty); d.u8(part); return d }
        var part = 0
        var cur = Data()
        var packets: [Data] = []
        for (kind, pts) in lines {
            let ip = pts.map { (Int($0.x.rounded()), Int($0.y.rounded())) }
            var s = 0
            while s < ip.count - 1 {
                let chunk = ip[s..<min(ip.count, s + 40)]
                var body = Data(); body.u8(kind); body.u8(chunk.count)
                for (x, y) in chunk { body.i16(x); body.i16(y) }
                if 6 + cur.count + body.count > limit {
                    packets.append(header(part) + cur); part += 1; cur = Data()
                }
                cur.append(body)
                s += 39
            }
        }
        packets.append(header(part) + cur)
        // street names: at most 6 per tile, main roads first
        labels.sort { $0.2 > $1.2 }
        for (name, p, _) in labels.prefix(6) {
            var d = Data([0x05]); d.i16(tx); d.i16(ty); d.i16(Int(p.x.rounded())); d.i16(Int(p.y.rounded())); d.u8(0)
            d.append(Data(Self.shortName(name, maxBytes: 26).utf8))
            packets.append(d)
        }
        for d in packets { link.sendMap(d, bulk: true) }
    }

    private func midpoint(_ pts: [XY], _ len: Double) -> XY {
        var acc = 0.0
        for i in 0..<(pts.count - 1) {
            let l = pts[i].dist(pts[i + 1])
            if acc + l >= len / 2 {
                let t = l > 0 ? (len / 2 - acc) / l : 0
                return XY(x: pts[i].x + (pts[i + 1].x - pts[i].x) * t, y: pts[i].y + (pts[i + 1].y - pts[i].y) * t)
            }
            acc += l
        }
        return pts[pts.count / 2]
    }

    /// Cut a name to fit the dash's label size without breaking a character.
    static func shortName(_ s: String, maxBytes: Int) -> String {
        var out = ""
        for ch in s {
            if out.utf8.count + String(ch).utf8.count > maxBytes { break }
            out.append(ch)
        }
        return out
    }
}
