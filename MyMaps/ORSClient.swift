import Foundation
import CoreLocation

/// A place found by search.
struct Place: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let detail: String
    let lat: Double
    let lon: Double
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

/// One instruction of the route (from OpenRouteService).
struct RouteStep {
    let type: Int            // ORS: 0 left, 1 right, 2 sharp L, 3 sharp R, 4 slight L, 5 slight R, 6 straight,
                             // 7 enter roundabout, 8 exit roundabout, 9 U-turn, 10 arrive, 11 depart, 12 keep L, 13 keep R
    let instruction: String
    let name: String
    let start: Int           // index into the route geometry where this step begins (the maneuver point)
    let end: Int
    let distance: Double
}

struct Route {
    let coords: [CLLocationCoordinate2D]
    let steps: [RouteStep]
    let distance: Double     // metres
    let duration: Double     // seconds
}

enum ORSError: LocalizedError {
    case noKey, http(Int, String), parse(String)
    var errorDescription: String? {
        switch self {
        case .noKey: return "Add your OpenRouteService key (gear button)"
        case .http(let c, let m): return "Routing service error \(c): \(m)"
        case .parse(let m): return "Could not read the answer: \(m)"
        }
    }
}

/// Search and routing through openrouteservice.org (free key, OpenStreetMap data).
enum ORSClient {
    // api.openrouteservice.org was switched off in Nov 2026; same keys work on api.heigit.org
    static let routeBase = "https://api.heigit.org/openrouteservice"
    static let searchBase = "https://api.heigit.org/pelias/v1"

    static func search(_ text: String, near: CLLocationCoordinate2D?) async throws -> [Place] {
        let key = Config.orsKey
        guard !key.isEmpty else { throw ORSError.noKey }
        var comps = URLComponents(string: searchBase + "/search")!
        var q = [URLQueryItem(name: "api_key", value: key), URLQueryItem(name: "text", value: text),
                 URLQueryItem(name: "size", value: "10")]
        if let n = near {
            q.append(URLQueryItem(name: "focus.point.lat", value: String(n.latitude)))
            q.append(URLQueryItem(name: "focus.point.lon", value: String(n.longitude)))
        }
        comps.queryItems = q
        var req = URLRequest(url: comps.url!)
        req.setValue(key, forHTTPHeaderField: "Authorization")
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        try check(resp, data)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let feats = root["features"] as? [[String: Any]] else { throw ORSError.parse("search") }
        var out: [Place] = []
        for f in feats {
            guard let g = f["geometry"] as? [String: Any], let c = g["coordinates"] as? [Double], c.count >= 2,
                  let p = f["properties"] as? [String: Any] else { continue }
            let name = (p["name"] as? String) ?? (p["label"] as? String) ?? "Place"
            let label = (p["label"] as? String) ?? ""
            out.append(Place(name: name, detail: label, lat: c[1], lon: c[0]))
        }
        return out
    }

    static func route(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async throws -> Route {
        let key = Config.orsKey
        guard !key.isEmpty else { throw ORSError.noKey }
        var req = URLRequest(url: URL(string: routeBase + "/v2/directions/driving-car/geojson")!)
        req.httpMethod = "POST"
        req.setValue(key, forHTTPHeaderField: "Authorization")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/geo+json, application/json", forHTTPHeaderField: "Accept")
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        let body: [String: Any] = [
            "coordinates": [[from.longitude, from.latitude], [to.longitude, to.latitude]],
            "instructions": true,
            "language": "en",
            "units": "m",
            "preference": "recommended"
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        try check(resp, data)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let feats = root["features"] as? [[String: Any]], let f = feats.first,
              let g = f["geometry"] as? [String: Any], let raw = g["coordinates"] as? [[Double]],
              let props = f["properties"] as? [String: Any] else { throw ORSError.parse("route") }
        let coords = raw.compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil }
        var steps: [RouteStep] = []
        if let segs = props["segments"] as? [[String: Any]] {
            for s in segs {
                for st in (s["steps"] as? [[String: Any]]) ?? [] {
                    let wp = (st["way_points"] as? [Int]) ?? [0, 0]
                    var name = (st["name"] as? String) ?? ""
                    if name == "-" { name = "" }
                    steps.append(RouteStep(type: (st["type"] as? Int) ?? 6,
                                           instruction: (st["instruction"] as? String) ?? "",
                                           name: name,
                                           start: wp.first ?? 0, end: wp.last ?? 0,
                                           distance: (st["distance"] as? Double) ?? 0))
                }
            }
        }
        let summary = props["summary"] as? [String: Any]
        let dist = (summary?["distance"] as? Double) ?? 0
        let dur = (summary?["duration"] as? Double) ?? 0
        guard coords.count >= 2 else { throw ORSError.parse("empty route") }
        return Route(coords: coords, steps: steps, distance: dist, duration: dur)
    }

    private static func check(_ resp: URLResponse, _ data: Data) throws {
        guard let h = resp as? HTTPURLResponse else { return }
        if h.statusCode == 200 { return }
        var msg = String(data: data.prefix(300), encoding: .utf8) ?? ""
        if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let e = j["error"] as? [String: Any], let m = e["message"] as? String { msg = m }
            else if let m = j["error"] as? String { msg = m }
        }
        throw ORSError.http(h.statusCode, msg)
    }

    /// Dash arrow code: 0 straight, 1 left, 2 right, 3 slight L, 4 slight R, 5 sharp L, 6 sharp R,
    /// 7 U-turn, 8 roundabout, 9 arrive.
    static func dashCode(_ orsType: Int) -> Int {
        switch orsType {
        case 0: return 1
        case 1: return 2
        case 2: return 5
        case 3: return 6
        case 4: return 3
        case 5: return 4
        case 7, 8: return 8
        case 9: return 7
        case 10: return 9
        case 12: return 3
        case 13: return 4
        default: return 0
        }
    }
}
