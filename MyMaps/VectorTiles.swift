import Foundation
import CoreLocation
import Compression

/// One road, street name or area, in metres of the current frame.
struct MapFeature {
    let kind: Int            // 0 street, 1 main road, 2 highway, 3 park / green, 4 water
    let pts: [XY]
    let name: String
    var labelOnly = false    // a street name line (not drawn, only used to place the name)
}

/// Street map from OpenFreeMap (free, no key): OpenStreetMap data as vector tiles,
/// zoom 14 (about 2.4 km per tile near the equator, 1.6 km in Berlin).
/// Each tile is one small download with every street in it, so no streets go missing.
enum VectorTiles {
    static let zoom = 14
    static let fallbackTemplate = "https://tiles.openfreemap.org/planet/20251217_001001_pt/{z}/{x}/{y}.pbf"
    private static var template: String?
    private static var templateAt = Date.distantPast

    struct TileID: Hashable { let x: Int, y: Int }

    static func tileFor(_ c: CLLocationCoordinate2D) -> TileID {
        let n = Double(1 << zoom)
        let x = Int(floor((c.longitude + 180) / 360 * n))
        let lr = c.latitude * .pi / 180
        let y = Int(floor((1 - log(tan(lr) + 1 / cos(lr)) / .pi) / 2 * n))
        return TileID(x: max(0, min(Int(n) - 1, x)), y: max(0, min(Int(n) - 1, y)))
    }

    static func coord(_ t: TileID, _ gx: Double, _ gy: Double, extent: Double) -> CLLocationCoordinate2D {
        let n = Double(1 << zoom)
        let px = (Double(t.x) + gx / extent) / n, py = (Double(t.y) + gy / extent) / n
        let lat = atan(sinh(.pi * (1 - 2 * py))) * 180 / .pi
        return CLLocationCoordinate2D(latitude: lat, longitude: px * 360 - 180)
    }

    /// The tile address changes every week (new map data): read it from the TileJSON once a day.
    private static func urlTemplate() async -> String {
        if let t = template, Date().timeIntervalSince(templateAt) < 86_400 { return t }
        var req = URLRequest(url: URL(string: "https://tiles.openfreemap.org/planet")!)
        req.timeoutInterval = 15
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let tiles = j["tiles"] as? [String], let t = tiles.first {
            template = t; templateAt = Date()
            return t
        }
        return template ?? fallbackTemplate
    }

    static func load(_ t: TileID, frame: LocalFrame) async throws -> [MapFeature] {
        // an offline map has it: no download needed (works with no signal)
        let data: Data
        if let d = OfflineStore.tileData(t) { data = d }
        else { guard let d = try await raw(t) else { return [] }; data = d }
        var bytes = [UInt8](data)
        if bytes.count > 2 && bytes[0] == 0x1F && bytes[1] == 0x8B { bytes = gunzip(bytes) ?? [] }
        return decode(bytes, tile: t, frame: frame)
    }

    /// The tile as downloaded (nil = no map data there, e.g. open sea).
    static func raw(_ t: TileID) async throws -> Data? {
        let tpl = await urlTemplate()
        let s = tpl.replacingOccurrences(of: "{z}", with: "\(zoom)")
            .replacingOccurrences(of: "{x}", with: "\(t.x)").replacingOccurrences(of: "{y}", with: "\(t.y)")
        guard let url = URL(string: s) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse {
            if h.statusCode == 404 || h.statusCode == 204 { return nil }       // empty sea / no data
            if h.statusCode != 200 { template = nil; throw ORSError.http(h.statusCode, "map server busy") }
        }
        return data
    }

    // MARK: Mapbox Vector Tile decoding (OpenMapTiles layers)

    private static func roadKind(_ cls: String) -> Int? {
        switch cls {
        case "motorway", "trunk": return 2
        case "primary", "secondary", "tertiary": return 1
        case "minor": return 0
        default: return nil                     // service lanes, tracks, paths, rail, ferries: not on the dash
        }
    }

    static func decode(_ b: [UInt8], tile: TileID, frame: LocalFrame) -> [MapFeature] {
        var out: [MapFeature] = []
        var r = PB(b)
        while let (field, wire) = r.key() {
            guard field == 3, wire == 2, let layer = r.bytes() else { r.skip(wire); continue }
            decodeLayer(layer, tile: tile, frame: frame, into: &out)
        }
        return out
    }

    private enum Val { case s(String), n(Double), b(Bool) }

    private static func decodeLayer(_ b: ArraySlice<UInt8>, tile: TileID, frame: LocalFrame, into out: inout [MapFeature]) {
        var r = PB(b)
        var name = "", keys: [String] = [], vals: [Val] = [], feats: [ArraySlice<UInt8>] = [], extent = 4096.0
        while let (f, w) = r.key() {
            switch (f, w) {
            case (1, 2): name = r.string()
            case (2, 2): if let x = r.bytes() { feats.append(x) }
            case (3, 2): keys.append(r.string())
            case (4, 2): if let x = r.bytes() { vals.append(value(x)) }
            case (5, 0): extent = Double(r.varint())
            default: r.skip(w)
            }
        }
        let wanted = ["transportation", "transportation_name", "water", "park"]   // no landcover: its big woods/grass hid the streets
        guard wanted.contains(name) else { return }
        let box = Geo.Box(x0: 0, y0: 0, x1: extent, y1: extent)   // only this tile's own part (tiles overlap a little)
        for fb in feats {
            var fr = PB(fb)
            var tags: [UInt32] = [], type = 0, geom: [UInt32] = []
            while let (f, w) = fr.key() {
                switch (f, w) {
                case (2, 2): tags = fr.packed()
                case (3, 0): type = Int(fr.varint())
                case (4, 2): geom = fr.packed()
                default: fr.skip(w)
                }
            }
            var props: [String: Val] = [:]
            var i = 0
            while i + 1 < tags.count {
                let k = Int(tags[i]), v = Int(tags[i + 1])
                if k < keys.count && v < vals.count { props[keys[k]] = vals[v] }
                i += 2
            }
            func str(_ k: String) -> String { if case .s(let s)? = props[k] { return s }; return "" }
            let cls = str("class")
            var kind: Int?
            var labelOnly = false
            switch name {
            case "transportation": if type == 2 { kind = roadKind(cls) }
            case "transportation_name": if type == 2, let k = roadKind(cls) { kind = k; labelOnly = true }
            case "water": if type == 3 { kind = 4 }
            case "park": if type == 3 { kind = 3 }
            case "landcover": if type == 3 && (cls == "grass" || cls == "wood") { kind = 3 }
            default: break
            }
            guard let kd = kind else { continue }
            let label = labelOnly ? str("name") : ""
            if labelOnly && label.isEmpty { continue }
            let toXY: ([XY]) -> [XY] = { pts in pts.map { frame.xy(coord(tile, $0.x, $0.y, extent: extent)) } }
            for part in geometry(geom) {
                if kd >= 3 {
                    guard part.count >= 3, ringArea(part) > 0 else { continue }   // outer rings only (holes are skipped)
                    let clipped = Geo.clipPolygon(part, box)
                    if clipped.count >= 3 { out.append(MapFeature(kind: kd, pts: Geo.simplify(toXY(clipped), eps: 3.0), name: "")) }
                } else {
                    for piece in Geo.clipLine(part, box) where piece.count >= 2 {
                        out.append(MapFeature(kind: kd, pts: Geo.simplify(toXY(piece), eps: 1.2), name: label, labelOnly: labelOnly))
                    }
                }
            }
        }
    }

    /// Lines or rings of the feature, in tile units.
    private static func geometry(_ g: [UInt32]) -> [[XY]] {
        var parts: [[XY]] = [], cur: [XY] = []
        var x = 0, y = 0, i = 0
        while i < g.count {
            let cmd = Int(g[i] & 7), cnt = Int(g[i] >> 3); i += 1
            if cmd == 7 { if let f = cur.first, cur.count > 2 { cur.append(f) }; continue }   // close the ring
            for _ in 0..<cnt {
                guard i + 1 < g.count else { break }
                x += zz(g[i]); y += zz(g[i + 1]); i += 2
                if cmd == 1 { if cur.count >= 2 { parts.append(cur) }; cur = [] }
                cur.append(XY(x: Double(x), y: Double(y)))
            }
        }
        if cur.count >= 2 { parts.append(cur) }
        return parts.map { p in
            if p.count > 3, p.first! == p.last! { return Array(p.dropLast()) }
            return p
        }
    }

    private static func zz(_ v: UInt32) -> Int { Int(Int32(bitPattern: (v >> 1) ^ (0 &- (v & 1)))) }

    /// > 0 for an outer ring (vector tile y axis points down)
    private static func ringArea(_ p: [XY]) -> Double {
        var a = 0.0
        for i in 0..<p.count { let j = (i + 1) % p.count; a += p[i].x * p[j].y - p[j].x * p[i].y }
        return a
    }

    private static func value(_ b: ArraySlice<UInt8>) -> Val {
        var r = PB(b)
        while let (f, w) = r.key() {
            switch (f, w) {
            case (1, 2): return .s(r.string())
            case (2, 5): return .n(Double(Float(bitPattern: r.fixed32())))
            case (3, 1): return .n(Double(bitPattern: r.fixed64()))
            case (4, 0), (5, 0): return .n(Double(Int64(bitPattern: r.varint())))
            case (6, 0): let v = r.varint(); return .n(Double(Int64(bitPattern: (v >> 1) ^ (0 &- (v & 1)))))
            case (7, 0): return .b(r.varint() != 0)
            default: r.skip(w)
            }
        }
        return .s("")
    }

    // MARK: gzip (raw tiles may arrive still compressed)

    static func gunzip(_ d: [UInt8]) -> [UInt8]? {
        guard d.count > 18, d[0] == 0x1F, d[1] == 0x8B, d[2] == 8 else { return nil }
        let flg = d[3]; var p = 10
        if flg & 4 != 0 { guard p + 2 <= d.count else { return nil }; p += 2 + (Int(d[p]) | (Int(d[p + 1]) << 8)) }
        if flg & 8 != 0 { while p < d.count && d[p] != 0 { p += 1 }; p += 1 }
        if flg & 16 != 0 { while p < d.count && d[p] != 0 { p += 1 }; p += 1 }
        if flg & 2 != 0 { p += 2 }
        guard p < d.count - 8 else { return nil }
        let src = Array(d[p..<(d.count - 8)])
        let isize = Int(d[d.count - 4]) | Int(d[d.count - 3]) << 8 | Int(d[d.count - 2]) << 16 | Int(d[d.count - 1]) << 24
        var cap = max(isize, src.count * 4) + 64
        for _ in 0..<4 {
            var dst = [UInt8](repeating: 0, count: cap)
            let n = src.withUnsafeBufferPointer { s in
                dst.withUnsafeMutableBufferPointer { o in
                    compression_decode_buffer(o.baseAddress!, cap, s.baseAddress!, s.count, nil, COMPRESSION_ZLIB)
                }
            }
            if n > 0 && n < cap { return Array(dst[0..<n]) }
            cap *= 4
        }
        return nil
    }
}

/// Minimal protobuf reader.
struct PB {
    private let b: ArraySlice<UInt8>
    private var p: Int
    init(_ bytes: [UInt8]) { b = bytes[...]; p = bytes.startIndex }
    init(_ s: ArraySlice<UInt8>) { b = s; p = s.startIndex }

    mutating func varint() -> UInt64 {
        var v: UInt64 = 0, s: UInt64 = 0
        while p < b.endIndex {
            let c = b[p]; p += 1
            v |= UInt64(c & 0x7F) << s
            if c & 0x80 == 0 { break }
            s += 7; if s > 63 { break }
        }
        return v
    }
    mutating func key() -> (Int, Int)? {
        guard p < b.endIndex else { return nil }
        let k = varint()
        return (Int(k >> 3), Int(k & 7))
    }
    mutating func bytes() -> ArraySlice<UInt8>? {
        let n = Int(varint())
        guard n >= 0, p + n <= b.endIndex else { p = b.endIndex; return nil }
        defer { p += n }
        return b[p..<(p + n)]
    }
    mutating func string() -> String { bytes().map { String(decoding: $0, as: UTF8.self) } ?? "" }
    mutating func packed() -> [UInt32] {
        guard let s = bytes() else { return [] }
        var r = PB(s), out: [UInt32] = []
        while r.p < r.b.endIndex { out.append(UInt32(truncatingIfNeeded: r.varint())) }
        return out
    }
    mutating func fixed32() -> UInt32 {
        guard p + 4 <= b.endIndex else { p = b.endIndex; return 0 }
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(b[p + i]) << (8 * UInt32(i)) }
        p += 4; return v
    }
    mutating func fixed64() -> UInt64 {
        guard p + 8 <= b.endIndex else { p = b.endIndex; return 0 }
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(b[p + i]) << (8 * UInt64(i)) }
        p += 8; return v
    }
    mutating func skip(_ wire: Int) {
        switch wire {
        case 0: _ = varint()
        case 1: p = min(b.endIndex, p + 8)
        case 2: _ = bytes()
        case 5: p = min(b.endIndex, p + 4)
        default: p = b.endIndex
        }
    }
}
