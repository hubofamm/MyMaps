import Foundation
import CoreLocation

/// One road or area from OpenStreetMap, in metres of the current frame.
struct MapFeature {
    let kind: Int            // 0 street, 1 main road, 2 highway, 3 park / green, 4 water
    let pts: [XY]
    let name: String
}

/// Downloads roads, parks and water around you from OpenStreetMap (Overpass API),
/// one 1.6 km square ("chunk") at a time.
enum OSMLoader {
    static let servers = ["https://overpass-api.de/api/interpreter",
                          "https://overpass.private.coffee/api/interpreter"]

    static func load(south: Double, west: Double, north: Double, east: Double, frame: LocalFrame) async throws -> [MapFeature] {
        let bb = String(format: "%.6f,%.6f,%.6f,%.6f", south, west, north, east)
        let q = """
        [out:json][timeout:25];
        (
          way["highway"~"^(motorway|trunk|primary|secondary|tertiary|unclassified|residential|living_street|road|motorway_link|trunk_link|primary_link|secondary_link|tertiary_link)$"](\(bb));
          way["leisure"~"^(park|garden|pitch|golf_course)$"](\(bb));
          way["landuse"~"^(grass|forest|recreation_ground|meadow|village_green)$"](\(bb));
          way["natural"~"^(water|wood)$"](\(bb));
          way["waterway"="riverbank"](\(bb));
        );
        out geom;
        """
        var lastError: Error = URLError(.cannotLoadFromNetwork)
        for server in servers {
            do {
                var req = URLRequest(url: URL(string: server)!)
                req.httpMethod = "POST"
                req.timeoutInterval = 40
                req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                var allowed = CharacterSet.alphanumerics
                allowed.insert(charactersIn: "-._~")
                let enc = q.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
                req.httpBody = ("data=" + enc).data(using: .utf8)
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
                    lastError = ORSError.http(h.statusCode, "map data server busy")
                    continue
                }
                return parse(data, frame: frame)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    static func parse(_ data: Data, frame: LocalFrame) -> [MapFeature] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elems = root["elements"] as? [[String: Any]] else { return [] }
        var out: [MapFeature] = []
        for e in elems {
            guard let tags = e["tags"] as? [String: String], let geom = e["geometry"] as? [[String: Any]] else { continue }
            var pts: [XY] = []
            pts.reserveCapacity(geom.count)
            for g in geom {
                if let la = g["lat"] as? Double, let lo = g["lon"] as? Double {
                    pts.append(frame.xy(CLLocationCoordinate2D(latitude: la, longitude: lo)))
                }
            }
            if pts.count < 2 { continue }
            let kind: Int
            if let h = tags["highway"] {
                if h.hasPrefix("motorway") || h.hasPrefix("trunk") { kind = 2 }
                else if h.hasPrefix("primary") || h.hasPrefix("secondary") || h.hasPrefix("tertiary") { kind = 1 }
                else { kind = 0 }
            } else if tags["natural"] == "water" || tags["waterway"] == "riverbank" {
                kind = 4
            } else {
                kind = 3
            }
            if kind >= 3 {
                guard pts.count >= 4, pts.first!.dist(pts.last!) < 1 else { continue }   // areas must be closed
                pts.removeLast()
            }
            let simple = Geo.simplify(pts, eps: kind >= 3 ? 3.0 : 1.5)
            out.append(MapFeature(kind: kind, pts: simple, name: tags["name"] ?? ""))
        }
        return out
    }
}
