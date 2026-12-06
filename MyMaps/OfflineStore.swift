import Foundation
import CoreLocation

/// One downloaded offline map (an area or the roads along a route).
struct OfflineMap: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var kind: String          // "Area" or "Route"
    var created: Date
    var tiles: [Int]          // tile keys (x << 20 | y), zoom 14
    var bytes: Int
    var done: Bool

    var expires: Date { created.addingTimeInterval(OfflineStore.keepFor) }
}

/// Offline maps on this iPhone, like Google Maps offline areas.
/// Each map deletes itself 3 days after it was downloaded (using it does not extend that).
/// The dash map reads tiles from here first, so it works with no signal.
@MainActor
final class OfflineStore: ObservableObject {
    static let shared = OfflineStore()
    static let keepFor: TimeInterval = 3 * 24 * 3600
    static let maxTiles = 1500
    static let avgTileBytes = 45_000          // for the size estimate before downloading

    @Published private(set) var maps: [OfflineMap] = []
    @Published var progress: [UUID: Double] = [:]

    private let dir: URL
    private let tileDir: URL
    private var listURL: URL { dir.appendingPathComponent("maps.json") }
    private var cleanTimer: Timer?
    private var jobs: [UUID: Task<Void, Never>] = [:]

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("OfflineMaps", isDirectory: true)
        tileDir = dir.appendingPathComponent("tiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: tileDir, withIntermediateDirectories: true)
        var u = dir; var rv = URLResourceValues(); rv.isExcludedFromBackup = true; try? u.setResourceValues(rv)
        if let d = try? Data(contentsOf: listURL), let m = try? JSONDecoder().decode([OfflineMap].self, from: d) { maps = m }
        maps.removeAll { !$0.done }                    // a download cut off by closing the app
        cleanExpired()
        removeUnusedTiles()
        cleanTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.cleanExpired() }
        }
    }

    nonisolated static func key(_ t: VectorTiles.TileID) -> Int { t.x << 20 | t.y }

    var totalBytes: Int { maps.reduce(0) { $0 + $1.bytes } }

    // MARK: reading (used by the dash map)

    /// The stored tile, if an offline map has it. Safe to call from any thread.
    nonisolated static func tileData(_ t: VectorTiles.TileID) -> Data? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let u = base.appendingPathComponent("OfflineMaps/tiles/\(t.x)_\(t.y).pbf")
        return try? Data(contentsOf: u)
    }

    // MARK: which tiles

    /// Tiles covering a box (south-west, north-east).
    nonisolated static func tiles(sw: CLLocationCoordinate2D, ne: CLLocationCoordinate2D) -> [VectorTiles.TileID] {
        let a = VectorTiles.tileFor(CLLocationCoordinate2D(latitude: ne.latitude, longitude: sw.longitude))
        let b = VectorTiles.tileFor(CLLocationCoordinate2D(latitude: sw.latitude, longitude: ne.longitude))
        guard (b.x - a.x + 1) * (b.y - a.y + 1) <= maxTiles * 4 else { return [] }
        var out: [VectorTiles.TileID] = []
        for x in a.x...max(a.x, b.x) { for y in a.y...max(a.y, b.y) { out.append(.init(x: x, y: y)) } }
        return out
    }

    /// Tiles along a route: every tile the route passes, plus its neighbours (about 2 km each side).
    nonisolated static func tiles(route: [CLLocationCoordinate2D]) -> [VectorTiles.TileID] {
        var set = Set<VectorTiles.TileID>()
        var last: CLLocation?
        for c in route {
            let l = CLLocation(latitude: c.latitude, longitude: c.longitude)
            if let p = last, l.distance(from: p) < 300 { continue }
            last = l
            let t = VectorTiles.tileFor(c)
            for dx in -1...1 { for dy in -1...1 { set.insert(.init(x: t.x + dx, y: t.y + dy)) } }
        }
        return Array(set)
    }

    // MARK: downloading

    func download(name: String, kind: String, tiles: [VectorTiles.TileID]) {
        let clean = name.trimmingCharacters(in: .whitespaces)
        var m = OfflineMap(name: clean.isEmpty ? kind : clean, kind: kind, created: Date(),
                           tiles: tiles.map(Self.key), bytes: 0, done: false)
        m.tiles = Array(m.tiles.prefix(Self.maxTiles))
        maps.insert(m, at: 0)
        progress[m.id] = 0
        let id = m.id
        let list = m.tiles
        jobs[id] = Task { [weak self] in
            var bytes = 0, done = 0
            await withTaskGroup(of: Int.self) { group in
                var it = list.makeIterator()
                func next() -> Int? { it.next() }
                for _ in 0..<4 { if let k = next() { group.addTask { await Self.fetch(k) } } }
                while let b = await group.next() {
                    if Task.isCancelled { group.cancelAll(); return }
                    bytes += b; done += 1
                    let frac = Double(done) / Double(max(1, list.count))
                    await MainActor.run { self?.progress[id] = frac; self?.setBytes(id, bytes) }
                    if let k = next() { group.addTask { await Self.fetch(k) } }
                }
            }
            await MainActor.run { self?.finish(id, bytes) }
        }
    }

    /// Downloads one tile into the shared tile folder (skipped if already there). Returns its size.
    nonisolated private static func fetch(_ k: Int) async -> Int {
        let t = VectorTiles.TileID(x: k >> 20, y: k & 0xFFFFF)
        if let d = tileData(t) { return d.count }
        for _ in 0..<3 {
            do {
                guard let d = try await VectorTiles.raw(t) else { return 0 }   // no map data there (sea)
                let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                try? d.write(to: base.appendingPathComponent("OfflineMaps/tiles/\(t.x)_\(t.y).pbf"))
                return d.count
            } catch {
                if Task.isCancelled { return 0 }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        return 0
    }

    private func setBytes(_ id: UUID, _ b: Int) { if let i = maps.firstIndex(where: { $0.id == id }) { maps[i].bytes = b } }

    private func finish(_ id: UUID, _ b: Int) {
        jobs[id] = nil; progress[id] = nil
        guard let i = maps.firstIndex(where: { $0.id == id }) else { return }
        maps[i].bytes = b; maps[i].done = true
        save()
    }

    // MARK: deleting

    func delete(_ id: UUID) {
        jobs[id]?.cancel(); jobs[id] = nil; progress[id] = nil
        maps.removeAll { $0.id == id }
        removeUnusedTiles()
        save()
    }

    /// Deletes every map older than 3 days.
    func cleanExpired() {
        let now = Date()
        let before = maps.count
        maps.removeAll { $0.done && $0.expires <= now }
        if maps.count != before { removeUnusedTiles(); save() }
        else if maps.isEmpty { removeUnusedTiles() }
    }

    /// A tile file stays while any map still needs it.
    private func removeUnusedTiles() {
        let keep = Set(maps.flatMap { $0.tiles }.map { "\($0 >> 20)_\($0 & 0xFFFFF).pbf" })
        let files = (try? FileManager.default.contentsOfDirectory(atPath: tileDir.path)) ?? []
        for f in files where !keep.contains(f) { try? FileManager.default.removeItem(at: tileDir.appendingPathComponent(f)) }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(maps.filter { $0.done }) { try? d.write(to: listURL) }
    }
}
