import SwiftUI
import MapKit

struct ContentView: View {
    @EnvironmentObject var link: BoardLink
    @EnvironmentObject var nav: Navigator
    @State private var query = ""
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                statusRow
                if nav.navigating { ridingView } else { searchView }
                if nav.browsing {
                    Text("Map is on the dash. Drag or pinch it there to look around.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !nav.mapInfo.isEmpty { Text(nav.mapInfo).font(.caption2).foregroundStyle(.secondary) }
                }
                if !nav.message.isEmpty {
                    Text(nav.message).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("MyMaps")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
        }
    }

    private var statusRow: some View {
        HStack(spacing: 8) {
            Circle().fill(link.connected ? Color.green : Color.gray).frame(width: 12, height: 12)
            Text(link.status).font(.subheadline).lineLimit(2)
            Spacer()
            if link.connected && !nav.navigating {
                Button("Test") { nav.sendTest() }.buttonStyle(.bordered)
            }
        }
    }

    // MARK: riding

    private var ridingView: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(nav.destination?.name ?? "Destination").font(.headline).foregroundStyle(.secondary).lineLimit(1)
                    if nav.demo { Text("DEMO").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.orange.opacity(0.25)).clipShape(Capsule()) }
                }
                HStack(spacing: 14) {
                    Image(systemName: Navigator.arrowSymbols[min(max(nav.arrowCode, 0), 9)])
                        .font(.system(size: 40, weight: .bold)).foregroundStyle(.orange)
                    Text(nav.distanceText).font(.system(size: 44, weight: .bold))
                }
                Text(nav.instruction).font(.title3).lineLimit(2)
                if !nav.etaText.isEmpty {
                    Text("Arrive \(nav.etaText)  ·  \(nav.remainingText)").foregroundStyle(.secondary)
                }
                if !nav.mapStatus.isEmpty { Text(nav.mapStatus).font(.caption).foregroundStyle(.secondary) }
                if !nav.mapInfo.isEmpty { Text(nav.mapInfo).font(.caption2).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16))

            RouteMap(route: nav.route, here: nav.here, dest: nav.destination?.coordinate)
                .frame(maxWidth: .infinity)
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 16))

            Button(role: .destructive) { nav.stop() } label: {
                Text("Stop").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(.red)

            Text(nav.demo ? "Demo ride: the dash follows the route at up to 60 km/h, no GPS needed."
                          : "You can lock the phone. The dash keeps getting the map and directions.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: search

    private var searchView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Where to?", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.search)
                    .onSubmit { nav.search(query) }
                Button("Search") { nav.search(query) }.buttonStyle(.borderedProminent)
            }
            if let p = nav.selected {
                VStack(alignment: .leading, spacing: 8) {
                    Text(p.name).font(.headline)
                    Text(p.detail).font(.caption).foregroundStyle(.secondary)
                    if let r = nav.preview {
                        Text("\(Navigator.distanceString(r.distance))  ·  \(Int((r.duration / 60).rounded())) min")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    RouteMap(route: nav.preview, here: nav.here, dest: p.coordinate)
                        .frame(maxWidth: .infinity).frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    HStack {
                        Button { nav.start(to: p, demo: false) } label: { Text("Ride").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                        Button { nav.start(to: p, demo: true) } label: { Text("Demo ride").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered)
                    }
                }
                .padding()
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            List(nav.results) { item in
                Button { nav.select(item) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).foregroundStyle(.primary)
                        Text(item.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.plain)
        }
    }
}

/// Small Apple map on the phone showing the route and where you are.
struct RouteMap: UIViewRepresentable {
    let route: Route?
    let here: CLLocationCoordinate2D?
    var dest: CLLocationCoordinate2D? = nil

    func makeUIView(context: Context) -> MKMapView {
        let m = MKMapView()
        m.delegate = context.coordinator
        m.showsUserLocation = false
        m.pointOfInterestFilter = .excludingAll
        return m
    }

    func updateUIView(_ m: MKMapView, context: Context) {
        let c = context.coordinator
        if route == nil && c.shownRouteCount != 0 { m.removeOverlays(m.overlays); c.shownRouteCount = 0; c.shownFirst = nil }
        if let d = dest {                                  // destination pin (shown at once, before the route arrives)
            if c.pin == nil { let a = MKPointAnnotation(); m.addAnnotation(a); c.pin = a }
            if c.pin?.coordinate.latitude != d.latitude || c.pin?.coordinate.longitude != d.longitude {
                c.pin?.coordinate = d
                if route == nil {
                    var pts = [d]; if let h = here { pts.append(h) }
                    let rect = pts.map { MKMapRect(origin: MKMapPoint($0), size: MKMapSize(width: 1, height: 1)) }.reduce(MKMapRect.null) { $0.union($1) }
                    m.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 40, left: 40, bottom: 40, right: 40), animated: false)
                    if pts.count == 1 { m.setRegion(MKCoordinateRegion(center: d, latitudinalMeters: 1500, longitudinalMeters: 1500), animated: false) }
                }
            }
        }
        if let r = route, c.shownRouteCount != r.coords.count || c.shownFirst?.latitude != r.coords.first?.latitude {
            m.removeOverlays(m.overlays)
            let line = MKPolyline(coordinates: r.coords, count: r.coords.count)
            m.addOverlay(line)
            m.setVisibleMapRect(line.boundingMapRect, edgePadding: UIEdgeInsets(top: 30, left: 30, bottom: 30, right: 30), animated: false)
            c.shownRouteCount = r.coords.count; c.shownFirst = r.coords.first
        }
        if let h = here {
            if c.dot == nil { let a = MKPointAnnotation(); m.addAnnotation(a); c.dot = a }
            c.dot?.coordinate = h
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var shownRouteCount = 0
        var shownFirst: CLLocationCoordinate2D?
        var dot: MKPointAnnotation?
        var pin: MKPointAnnotation?
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            let r = MKPolylineRenderer(overlay: overlay)
            r.strokeColor = .systemOrange
            r.lineWidth = 5
            return r
        }
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("orsKey") private var key = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("OpenRouteService key", text: $key, axis: .vertical)
                        .font(.system(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: { Text("Routing key") } footer: {
                    Text(Config.builtInOrsKey.hasPrefix("__")
                         ? "Paste your free key from openrouteservice.org."
                         : "A key is already built into this app. Paste one here only to replace it.")
                }
                Section {
                    Text("Map data © OpenStreetMap contributors. Routing and search by openrouteservice.org.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
