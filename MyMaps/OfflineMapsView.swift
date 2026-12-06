import SwiftUI
import MapKit

/// Downloaded maps: size, when saved, and how long until each deletes itself (3 days).
struct OfflineMapsView: View {
    var route: Route?
    var routeName: String
    @ObservedObject private var store = OfflineStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summary
                    if store.maps.isEmpty {
                        Text("No offline maps. Download one before a ride with no signal.")
                            .font(.system(size: 14)).foregroundStyle(MM.dim)
                            .frame(maxWidth: .infinity).padding(.vertical, 30).multilineTextAlignment(.center)
                    }
                    ForEach(store.maps) { m in row(m) }
                    Text("The map on the dash and your position work without signal. Search and new routes still need internet. Each map deletes itself 3 days after download; download it again when you need it.")
                        .font(.system(size: 12)).foregroundStyle(MM.dim).padding(.top, 6)
                    NavigationLink {
                        DownloadMapView(route: route, routeName: routeName, startWithRoute: false) { }
                    } label: { Text("Download a map") }
                    .buttonStyle(PillButton())
                }
                .padding(16)
            }
            .background(MM.ground.ignoresSafeArea())
            .navigationTitle("Offline maps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.foregroundStyle(MM.accent) } }
        }
        .preferredColorScheme(.dark)
        .onAppear { store.cleanExpired() }
    }

    private var summary: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(store.maps.count) \(store.maps.count == 1 ? "map" : "maps") · \(Self.size(store.totalBytes))")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(MM.text)
                Text("Stored on this iPhone").font(.system(size: 12)).foregroundStyle(MM.dim)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text("Auto-delete").font(.system(size: 12)).foregroundStyle(MM.dim)
                Text("3 days").font(.system(size: 12, weight: .semibold)).foregroundStyle(MM.accent)
            }
        }
        .padding(14).card()
    }

    private func row(_ m: OfflineMap) -> some View {
        let left = m.expires.timeIntervalSinceNow
        let frac = max(0, min(1, left / OfflineStore.keepFor))
        let soon = left < 12 * 3600
        let downloading = store.progress[m.id]
        return HStack(spacing: 12) {
            Image(systemName: m.kind == "Route" ? "point.topleft.down.curvedto.point.bottomright.up" : "map")
                .font(.system(size: 20)).foregroundStyle(MM.dim)
                .frame(width: 56, height: 56).background(RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.09)))
            VStack(alignment: .leading, spacing: 4) {
                Text(m.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(MM.text).lineLimit(1)
                Text("\(m.kind) · \(Self.size(m.bytes)) · saved \(m.created.formatted(.dateTime.day().month(.abbreviated).hour().minute()))")
                    .font(.system(size: 12)).foregroundStyle(MM.dim).lineLimit(1)
                if let p = downloading {
                    ProgressView(value: p).tint(MM.accent)
                    Text("Downloading \(Int(p * 100))%").font(.system(size: 12, weight: .semibold)).foregroundStyle(MM.accent)
                } else {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color(white: 0.18))
                            Capsule().fill(soon ? MM.route : MM.accent).frame(width: g.size.width * frac)
                        }
                    }
                    .frame(height: 4)
                    Text("Deletes in \(Self.timeLeft(left))").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(soon ? MM.route : MM.accent)
                }
            }
            Button { store.delete(m.id) } label: {
                Image(systemName: "trash").font(.system(size: 17)).foregroundStyle(MM.dim).frame(width: 44, height: 44)
            }
            .accessibilityLabel(downloading != nil ? "Cancel download" : "Delete map")
        }
        .padding(12).card()
    }

    static func size(_ b: Int) -> String {
        b >= 1_000_000 ? String(format: "%.0f MB", Double(b) / 1_000_000) : "\(max(0, b / 1000)) KB"
    }

    static func timeLeft(_ s: TimeInterval) -> String {
        let m = max(0, Int(s / 60))
        let d = m / 1440, h = (m % 1440) / 60
        if d > 0 { return "\(d) day\(d == 1 ? "" : "s") \(h) h" }
        if h > 0 { return "\(h) h" }
        return "\(max(1, m)) min"
    }
}

/// Pick what to download: an area (the box on the map) or the roads along a route.
struct DownloadMapView: View {
    var route: Route?
    var routeName: String
    var startWithRoute: Bool
    var onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var routeMode = false
    @State private var areaTiles: [VectorTiles.TileID] = []
    @State private var name = ""
    @State private var started = false

    private var tiles: [VectorTiles.TileID] {
        if routeMode, let r = route { return OfflineStore.tiles(route: r.coords) }
        return areaTiles
    }
    private var tooBig: Bool { tiles.count > OfflineStore.maxTiles || (!routeMode && areaTiles.isEmpty) }

    var body: some View {
        ZStack(alignment: .bottom) {
            AreaMap(route: routeMode ? route : nil, boxInsets: Self.box) { areaTiles = $0 }
                .ignoresSafeArea()
            if !routeMode { boxOverlay.ignoresSafeArea() }
            panel
        }
        .background(MM.ground)
        .navigationTitle("Download a map")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(MM.card, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onAppear {
            if !started { routeMode = startWithRoute && route != nil; name = routeMode ? routeName : "My area"; started = true }
        }
        .onChange(of: routeMode) { r in
            if name.isEmpty || name == "My area" || name == routeName { name = r ? routeName : "My area" }
        }
    }

    /// The download box: inside these margins of the map (top below the bar, bottom above the panel).
    static let box = UIEdgeInsets(top: 130, left: 28, bottom: 400, right: 28)

    private var boxOverlay: some View {
        GeometryReader { g in
            let r = CGRect(x: Self.box.left, y: Self.box.top,
                           width: g.size.width - Self.box.left - Self.box.right,
                           height: max(40, g.size.height - Self.box.top - Self.box.bottom))
            ZStack {
                Path { p in p.addRect(CGRect(origin: .zero, size: g.size)); p.addRect(r) }
                    .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
                RoundedRectangle(cornerRadius: 4).stroke(MM.accent, lineWidth: 2.5)
                    .frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY)
            }
            .allowsHitTesting(false)
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 4) {
                seg("Area", !routeMode) { routeMode = false }
                seg("Route", routeMode) { routeMode = true }.disabled(route == nil).opacity(route == nil ? 0.4 : 1)
            }
            .padding(4).background(RoundedRectangle(cornerRadius: 13).fill(Color(white: 0.165)))
            HStack(alignment: .firstTextBaseline) {
                Text(routeMode ? "Roads along the route" : "Selected area").font(.system(size: 20, weight: .bold)).foregroundStyle(MM.text)
                Spacer()
                Text(tooBig ? "Too big" : "About \(OfflineMapsView.size(tiles.count * OfflineStore.avgTileBytes))")
                    .font(.system(size: 15)).foregroundStyle(tooBig ? MM.route : MM.dim)
            }
            Text(routeMode ? "Saves about 2 km each side of the route."
                           : (tooBig ? "Zoom in to make the area smaller." : "Move and zoom the map to fit the box."))
                .font(.system(size: 13)).foregroundStyle(MM.dim)
            VStack(alignment: .leading, spacing: 6) {
                Text("Name").font(.system(size: 12)).foregroundStyle(MM.dim)
                TextField("", text: $name).font(.system(size: 15, weight: .medium)).foregroundStyle(MM.text)
                    .padding(.horizontal, 14).frame(height: 44)
                    .background(RoundedRectangle(cornerRadius: 12).fill(MM.card2))
            }
            Text("Deletes itself 3 days after download.").font(.system(size: 12)).foregroundStyle(MM.dim)
            Button {
                OfflineStore.shared.download(name: name, kind: routeMode ? "Route" : "Area", tiles: tiles)
                onDone(); dismiss()
            } label: { Text("Download") }
            .buttonStyle(PillButton()).disabled(tooBig || tiles.isEmpty)
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 24)
        .background(UnevenRoundedTop(radius: 24).fill(MM.card).ignoresSafeArea(edges: .bottom))
    }

    private func seg(_ t: String, _ on: Bool, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Text(t).font(.system(size: 14, weight: .semibold)).foregroundStyle(on ? MM.ground : MM.accent)
                .frame(maxWidth: .infinity).frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 10).fill(on ? MM.accent : Color.clear))
        }
    }
}

/// Map for choosing the download: reports the tiles inside the box after every move.
struct AreaMap: UIViewRepresentable {
    let route: Route?
    let boxInsets: UIEdgeInsets
    let onTiles: ([VectorTiles.TileID]) -> Void

    func makeUIView(context: Context) -> MKMapView {
        let m = MKMapView()
        m.delegate = context.coordinator
        m.overrideUserInterfaceStyle = .dark
        m.preferredConfiguration = MKStandardMapConfiguration(emphasisStyle: .muted)
        m.pointOfInterestFilter = .excludingAll
        m.showsUserLocation = true
        m.tintColor = .white
        if let u = CLLocationManager().location?.coordinate {
            m.setRegion(MKCoordinateRegion(center: u, latitudinalMeters: 12_000, longitudinalMeters: 12_000), animated: false)
        }
        return m
    }

    func updateUIView(_ m: MKMapView, context: Context) {
        let c = context.coordinator
        c.parent = self
        let has = route != nil
        if has != c.showingRoute {
            c.showingRoute = has
            m.removeOverlays(m.overlays)
            if let r = route, r.coords.count > 1 {
                let line = MKPolyline(coordinates: r.coords, count: r.coords.count)
                m.addOverlay(line)
                m.setVisibleMapRect(line.boundingMapRect, edgePadding: UIEdgeInsets(top: 60, left: 40, bottom: 420, right: 40), animated: true)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: AreaMap
        var showingRoute = false
        init(_ p: AreaMap) { parent = p }

        func mapView(_ m: MKMapView, regionDidChangeAnimated animated: Bool) {
            let b = m.bounds.inset(by: parent.boxInsets)
            guard b.width > 10, b.height > 10 else { return }
            let nw = m.convert(CGPoint(x: b.minX, y: b.minY), toCoordinateFrom: m)
            let se = m.convert(CGPoint(x: b.maxX, y: b.maxY), toCoordinateFrom: m)
            let sw = CLLocationCoordinate2D(latitude: se.latitude, longitude: nw.longitude)
            let ne = CLLocationCoordinate2D(latitude: nw.latitude, longitude: se.longitude)
            let t = OfflineStore.tiles(sw: sw, ne: ne)
            let tooMany = t.isEmpty ? [VectorTiles.TileID](repeating: .init(x: 0, y: 0), count: OfflineStore.maxTiles + 1) : t
            DispatchQueue.main.async { self.parent.onTiles(tooMany) }
        }

        func mapView(_ m: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            let r = MKPolylineRenderer(overlay: overlay)
            r.strokeColor = UIColor(red: 1, green: 120 / 255, blue: 0, alpha: 1)
            r.lineWidth = 6; r.lineCap = .round
            return r
        }
    }
}
