import Foundation
import CoreLocation

/// Keeps the dash supplied with map data around you:
/// downloads OpenStreetMap chunks, cuts them into 400 m tiles and sends them as binary packets.
/// Packet layout matches "Live map" in BikeDash.ino.
final class MapStreamer {
    static let tileM = 400.0
    static let chunkTiles = 4                       // one download = 4 x 4 tiles = 1.6 km square
    static let sendRadius = 1000.0                  // tiles within this distance are kept on the dash
    static let maxCoord = 30_000.0                  // beyond this from the origin, start a new origin

    private let link: BoardLink
    private(set) var frame: LocalFrame?
    private var chunks: [String: [MapFeature]] = [:]
    private var loading: Set<String> = []
    private var failedAt: [String: Date] = [:]
    private var sentTiles: Set<String> = []
    var onStatus: ((String) -> Void)?

    // route as sent to the dash (simplified), with a map from full-route segment to dash segment
    private var routeXY: [XY] = []
    private var dashRoute: [XY] = []
    private var dashIndexOf: [Int] = []              // full segment index -> dash segment index

    init(link: BoardLink) { self.link = link }

    // MARK: lifecycle

    func begin(origin: CLLocationCoordinate2D) {
        frame = LocalFrame(origin: origin)
        chunks = [:]; loading = []; failedAt = [:]; sentTiles = []
        link.sendMap(Data([0x01]), bulk: false)        // CLEAR
    }

    func end() {
        link.sendMap(Data([0x06]), bulk: false)        // END: dash goes back to its normal screen
        frame = nil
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

    func setRoute(_ coords: [CLLocationCoordinate2D]) {
        guard let f = frame else { return }
        routeXY = coords.map { f.xy($0) }
        var eps = 2.0
        var keep = Geo.simplifyIndices(routeXY, eps: eps)
        while keep.count > 5900 { eps *= 1.6; keep = Geo.simplifyIndices(routeXY, eps: eps) }
        dashRoute = keep.map { routeXY[$0] }
        dashIndexOf = [Int](repeating: 0, count: max(1, routeXY.count))
        var k = 0
        for i in 0..<routeXY.count {
            while k + 1 < keep.count && keep[k + 1] <= i { k += 1 }
            dashIndexOf[i] = min(k, max(0, keep.count - 2))
        }
        sendRoutePackets()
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
    func sendPosition(_ p: XY, heading: Double, speed: Double, fullSegment: Int) {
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

    /// Call with every position: sends the tiles near you that the dash does not have yet,
    /// downloading OpenStreetMap chunks when needed.
    func update(at p: XY) {
        guard let f = frame else { return }
        let r = Self.sendRadius, T = Self.tileM
        // forget tiles far behind, so they are sent again if you come back (the dash may have dropped them)
        sentTiles = sentTiles.filter { key in
            let c = key.split(separator: ",").compactMap { Int($0) }
            guard c.count == 2 else { return false }
            return hypot((Double(c[0]) + 0.5) * T - p.x, (Double(c[1]) + 0.5) * T - p.y) < r + 900
        }
        var want: [(Double, Int, Int)] = []
        let tx0 = Int(floor((p.x - r) / T)), tx1 = Int(floor((p.x + r) / T))
        let ty0 = Int(floor((p.y - r) / T)), ty1 = Int(floor((p.y + r) / T))
        for tx in tx0...tx1 {
            for ty in ty0...ty1 {
                if sentTiles.contains("\(tx),\(ty)") { continue }
                let d = hypot((Double(tx) + 0.5) * T - p.x, (Double(ty) + 0.5) * T - p.y)
                if d < r + T * 0.71 { want.append((d, tx, ty)) }
            }
        }
        want.sort { $0.0 < $1.0 }
        for (_, tx, ty) in want {
            let cx = Int(floor(Double(tx) / Double(Self.chunkTiles))), cy = Int(floor(Double(ty) / Double(Self.chunkTiles)))
            let ck = "\(cx),\(cy)"
            if let feats = chunks[ck] {
                sendTile(tx, ty, feats)
                sentTiles.insert("\(tx),\(ty)")
            } else {
                fetchChunk(cx, cy, key: ck, frame: f)
            }
        }
        // keep memory small: drop downloads far away
        if chunks.count > 30 {
            let C = T * Double(Self.chunkTiles)
            chunks = chunks.filter { k, _ in
                let c = k.split(separator: ",").compactMap { Int($0) }
                guard c.count == 2 else { return false }
                return hypot((Double(c[0]) + 0.5) * C - p.x, (Double(c[1]) + 0.5) * C - p.y) < 5000
            }
        }
    }

    private func fetchChunk(_ cx: Int, _ cy: Int, key: String, frame f: LocalFrame) {
        if loading.contains(key) { return }
        if let t = failedAt[key], Date().timeIntervalSince(t) < 20 { return }    // retry a failed square after 20 s
        loading.insert(key)
        let C = Self.tileM * Double(Self.chunkTiles), m = 30.0
        let sw = f.coord(XY(x: Double(cx) * C - m, y: Double(cy) * C - m))
        let ne = f.coord(XY(x: Double(cx + 1) * C + m, y: Double(cy + 1) * C + m))
        onStatus?("Loading map...")
        Task {
            do {
                let feats = try await OSMLoader.load(south: sw.latitude, west: sw.longitude, north: ne.latitude, east: ne.longitude, frame: f)
                await MainActor.run {
                    self.loading.remove(key)
                    guard let cur = self.frame, cur.origin.latitude == f.origin.latitude, cur.origin.longitude == f.origin.longitude else { return }
                    self.chunks[key] = feats
                    self.onStatus?("")
                }
            } catch {
                await MainActor.run {
                    self.loading.remove(key)
                    self.failedAt[key] = Date()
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
            for f in feats where f.kind == k {
                for piece in Geo.clipLine(f.pts, box) {
                    lines.append((k, piece))
                    if !f.name.isEmpty && !named.contains(f.name) {
                        var len = 0.0
                        for i in 0..<(piece.count - 1) { len += piece[i].dist(piece[i + 1]) }
                        if len > 90 {
                            named.insert(f.name)
                            labels.append((f.name, midpoint(piece, len), k))
                        }
                    }
                }
            }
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
