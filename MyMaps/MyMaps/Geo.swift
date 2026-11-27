import Foundation
import CoreLocation

/// A point in metres: x east, y north of the current origin.
struct XY: Equatable {
    var x: Double
    var y: Double
    func dist(_ o: XY) -> Double { hypot(o.x - x, o.y - y) }
}

/// Flat metre grid around an origin (good to a few cm over the ~30 km the dash uses).
struct LocalFrame {
    let origin: CLLocationCoordinate2D
    private let kx: Double
    private let ky: Double = 110_574.0

    init(origin: CLLocationCoordinate2D) {
        self.origin = origin
        kx = 111_320.0 * cos(origin.latitude * .pi / 180)
    }
    func xy(_ c: CLLocationCoordinate2D) -> XY {
        XY(x: (c.longitude - origin.longitude) * kx, y: (c.latitude - origin.latitude) * ky)
    }
    func coord(_ p: XY) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: origin.latitude + p.y / ky, longitude: origin.longitude + p.x / kx)
    }
}

enum Geo {
    /// Douglas-Peucker: drop points that are within `eps` metres of the simplified line.
    /// Returns the indices that are kept (always the first and last).
    static func simplifyIndices(_ pts: [XY], eps: Double) -> [Int] {
        if pts.count < 3 { return Array(0..<pts.count) }
        var keep = [Bool](repeating: false, count: pts.count)
        keep[0] = true; keep[pts.count - 1] = true
        var stack: [(Int, Int)] = [(0, pts.count - 1)]
        while let seg = stack.popLast() {
            let a = seg.0, b = seg.1
            if b <= a + 1 { continue }
            var maxD = -1.0, idx = a
            for i in (a + 1)..<b {
                let d = segDist(pts[i], pts[a], pts[b])
                if d > maxD { maxD = d; idx = i }
            }
            if maxD > eps { keep[idx] = true; stack.append((a, idx)); stack.append((idx, b)) }
        }
        return keep.indices.filter { keep[$0] }
    }

    static func simplify(_ pts: [XY], eps: Double) -> [XY] {
        simplifyIndices(pts, eps: eps).map { pts[$0] }
    }

    /// Distance from p to the segment a-b, and where along it (0...1).
    static func project(_ p: XY, _ a: XY, _ b: XY) -> (dist: Double, t: Double) {
        let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
        var t = l2 > 0 ? ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2 : 0
        t = max(0, min(1, t))
        return (hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy)), t)
    }
    static func segDist(_ p: XY, _ a: XY, _ b: XY) -> Double { project(p, a, b).dist }

    /// Compass bearing (degrees clockwise from north) from a to b.
    static func bearing(_ a: XY, _ b: XY) -> Double {
        var d = atan2(b.x - a.x, b.y - a.y) * 180 / .pi
        if d < 0 { d += 360 }
        return d
    }

    // MARK: clipping lines and areas to a square (one 400 m tile)

    struct Box { let x0, y0, x1, y1: Double }

    static func clipSegment(_ a: XY, _ b: XY, _ box: Box) -> (XY, XY)? {
        var t0 = 0.0, t1 = 1.0
        let dx = b.x - a.x, dy = b.y - a.y
        let checks: [(Double, Double)] = [(-dx, a.x - box.x0), (dx, box.x1 - a.x), (-dy, a.y - box.y0), (dy, box.y1 - a.y)]
        for (p, q) in checks {
            if abs(p) < 1e-12 {
                if q < 0 { return nil }
            } else {
                let r = q / p
                if p < 0 { t0 = max(t0, r) } else { t1 = min(t1, r) }
            }
        }
        if t0 > t1 { return nil }
        return (XY(x: a.x + t0 * dx, y: a.y + t0 * dy), XY(x: a.x + t1 * dx, y: a.y + t1 * dy))
    }

    /// The pieces of a polyline that fall inside the box.
    static func clipLine(_ pts: [XY], _ box: Box) -> [[XY]] {
        var out: [[XY]] = []
        var cur: [XY] = []
        for i in 0..<max(0, pts.count - 1) {
            guard let seg = clipSegment(pts[i], pts[i + 1], box) else {
                if cur.count >= 2 { out.append(cur) }
                cur = []
                continue
            }
            let a = seg.0, b = seg.1
            if let last = cur.last, last.dist(a) < 0.01 {
                cur.append(b)
            } else {
                if cur.count >= 2 { out.append(cur) }
                cur = [a, b]
            }
        }
        if cur.count >= 2 { out.append(cur) }
        return out
    }

    /// An area cut to the box (Sutherland-Hodgman).
    static func clipPolygon(_ poly: [XY], _ box: Box) -> [XY] {
        func clip(_ p: [XY], inside: (XY) -> Bool, cross: (XY, XY) -> XY) -> [XY] {
            var r: [XY] = []
            if p.isEmpty { return r }
            for i in 0..<p.count {
                let a = p[(i + p.count - 1) % p.count], b = p[i]
                if inside(b) {
                    if !inside(a) { r.append(cross(a, b)) }
                    r.append(b)
                } else if inside(a) {
                    r.append(cross(a, b))
                }
            }
            return r
        }
        func atX(_ X: Double) -> (XY, XY) -> XY { { a, b in XY(x: X, y: a.y + (b.y - a.y) * (X - a.x) / (b.x - a.x)) } }
        func atY(_ Y: Double) -> (XY, XY) -> XY { { a, b in XY(x: a.x + (b.x - a.x) * (Y - a.y) / (b.y - a.y), y: Y) } }
        var p = poly
        p = clip(p, inside: { $0.x >= box.x0 }, cross: atX(box.x0))
        p = clip(p, inside: { $0.x <= box.x1 }, cross: atX(box.x1))
        p = clip(p, inside: { $0.y >= box.y0 }, cross: atY(box.y0))
        p = clip(p, inside: { $0.y <= box.y1 }, cross: atY(box.y1))
        return p
    }
}

/// Little-endian byte packing for the dash packets.
extension Data {
    mutating func u8(_ v: Int) { append(UInt8(truncatingIfNeeded: v)) }
    mutating func i16(_ v: Int) {
        let c = Int16(clamping: v)
        append(UInt8(truncatingIfNeeded: UInt16(bitPattern: c)))
        append(UInt8(truncatingIfNeeded: UInt16(bitPattern: c) >> 8))
    }
    mutating func u16(_ v: Int) {
        let c = UInt16(clamping: Swift.max(0, v))
        append(UInt8(truncatingIfNeeded: c)); append(UInt8(truncatingIfNeeded: c >> 8))
    }
    mutating func i32(_ v: Int) {
        let c = UInt32(bitPattern: Int32(clamping: v))
        for s in stride(from: 0, to: 32, by: 8) { append(UInt8(truncatingIfNeeded: c >> UInt32(s))) }
    }
}
