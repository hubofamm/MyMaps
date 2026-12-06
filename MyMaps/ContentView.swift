import SwiftUI
import MapKit

/// Home: the map fills the screen, the search bar floats on top, cards slide up from the bottom.
struct ContentView: View {
    @EnvironmentObject var link: BoardLink
    @EnvironmentObject var nav: Navigator
    @State private var query = ""
    @FocusState private var searching: Bool
    @State private var showSettings = false
    @State private var showOffline = false
    @State private var saveRoute = false
    @State private var recenter = 0

    private var mapRoute: Route? { nav.navigating ? nav.route : nav.preview }
    private var mapDest: CLLocationCoordinate2D? { nav.navigating ? nav.destination?.coordinate : nav.selected?.coordinate }

    var body: some View {
        ZStack {
            MainMap(route: mapRoute, dest: mapDest, recenter: recenter, bottomInset: 320)
                .ignoresSafeArea()

            VStack(spacing: 10) {
                if nav.navigating {
                    turnCard
                } else {
                    searchBar
                    if nav.selected == nil && !searching { chips }
                }
                Spacer()
            }
            .padding(.horizontal, 14).padding(.top, 6)

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Button { recenter += 1 } label: {
                        Image(systemName: "location.fill").font(.system(size: 20)).foregroundStyle(MM.accent)
                            .frame(width: 52, height: 52).background(Circle().fill(MM.card))
                            .shadow(color: .black.opacity(0.5), radius: 8, y: 3)
                    }
                    .accessibilityLabel("Back to my location")
                    .padding(.trailing, 16).padding(.bottom, 12)
                }
                bottomPanel
            }
        }
        .background(MM.ground)
        .sheet(isPresented: $showSettings) { DashSettingsView().environmentObject(link) }
        .sheet(isPresented: $showOffline) { OfflineMapsView(route: nav.route ?? nav.preview, routeName: routeName) }
        .sheet(isPresented: $saveRoute) {
            NavigationStack {
                DownloadMapView(route: nav.preview ?? nav.route, routeName: routeName, startWithRoute: true) { saveRoute = false }
            }
            .preferredColorScheme(.dark)
        }
    }

    private var routeName: String {
        if let d = nav.selected ?? nav.destination { return "Route to \(d.name)" }
        return "My route"
    }

    // MARK: top

    private var searchBar: some View {
        HStack(spacing: 10) {
            if nav.selected != nil || !nav.results.isEmpty || searching {
                Button { query = ""; searching = false; nav.clearSearch() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundStyle(MM.accent)
                        .frame(width: 40, height: 40)
                }
                .accessibilityLabel("Back")
            } else {
                Image(systemName: "magnifyingglass").font(.system(size: 18)).foregroundStyle(MM.dim).padding(.leading, 8)
            }
            TextField("", text: $query, prompt: Text("Search here").foregroundColor(MM.dim))
                .font(.system(size: 16)).foregroundStyle(MM.text)
                .focused($searching)
                .submitLabel(.search)
                .onSubmit { nav.search(query) }
                .autocorrectionDisabled()
            Button { showSettings = true } label: {
                Image(systemName: "gearshape").font(.system(size: 18)).foregroundStyle(MM.accent)
                    .frame(width: 40, height: 40).background(Circle().fill(MM.card2))
            }
            .accessibilityLabel("Dash settings")
        }
        .padding(.leading, 8).padding(.trailing, 6)
        .frame(height: 52)
        .background(Capsule().fill(MM.card))
        .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
    }

    private var chips: some View {
        HStack(spacing: 8) {
            chip("arrow.down.to.line", "Offline maps") { showOffline = true }
            chip("rectangle.portrait", "Dash settings") { showSettings = true }
            Spacer()
        }
    }

    private func chip(_ icon: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                Text(title)
            }
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(MM.accent)
                .padding(.horizontal, 14).frame(height: 36)
                .background(Capsule().fill(MM.card))
                .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
        }
    }

    /// While riding: the next turn, big.
    private var turnCard: some View {
        HStack(spacing: 14) {
            Image(systemName: Navigator.arrowSymbols[min(max(nav.arrowCode, 0), 9)])
                .font(.system(size: 36, weight: .bold)).foregroundStyle(MM.route).frame(width: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(nav.distanceText).font(.system(size: 30, weight: .bold)).foregroundStyle(MM.text)
                Text(nav.instruction).font(.system(size: 16, weight: .medium)).foregroundStyle(MM.text).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(16).card(20)
        .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
    }

    // MARK: bottom

    @ViewBuilder private var bottomPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Capsule().fill(Color(white: 0.29)).frame(width: 40, height: 5).frame(maxWidth: .infinity)
            if nav.navigating { ridingPanel }
            else if let p = nav.selected { placePanel(p) }
            else if searching || !nav.results.isEmpty || !nav.message.isEmpty { resultsPanel }
            else { homePanel }
        }
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(UnevenRoundedTop(radius: 24).fill(MM.card).ignoresSafeArea(edges: .bottom))
        .shadow(color: .black.opacity(0.5), radius: 14, y: -4)
        .animation(.easeOut(duration: 0.2), value: nav.selected?.id)
    }

    private var homePanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            dashCard
            if !nav.recents.isEmpty {
                Text("RECENT").font(.system(size: 13, weight: .semibold)).foregroundStyle(MM.dim).tracking(0.4)
                VStack(spacing: 4) {
                    ForEach(nav.recents.prefix(3)) { p in
                        Button { nav.select(p) } label: { placeRow(p, icon: "clock") }
                    }
                }
            } else {
                Text("Search for a place to ride to.").font(.system(size: 14)).foregroundStyle(MM.dim)
            }
        }
    }

    private var dashCard: some View {
        HStack(spacing: 12) {
            PinLogo(inner: MM.ground).frame(width: 22).frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10).fill(MM.ground))
            VStack(alignment: .leading, spacing: 3) {
                Text("MyMaps Dash").font(MM.brand(14)).foregroundStyle(MM.text)
                HStack(spacing: 6) {
                    Circle().fill(link.connected ? MM.accent : Color(white: 0.35)).frame(width: 8, height: 8)
                    Text(dashStatus).font(.system(size: 13)).foregroundStyle(MM.dim).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if link.connected {
                Button("Test") { nav.sendTest() }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(MM.accent)
                    .padding(.horizontal, 14).frame(height: 36)
                    .overlay(Capsule().stroke(Color(white: 0.29), lineWidth: 1))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(MM.card2))
    }

    private var dashStatus: String {
        if !link.connected { return link.status }
        return nav.browsing ? "Connected · map on the dash" : "Connected"
    }

    private func placeRow(_ p: Place, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 15)).foregroundStyle(MM.dim)
                .frame(width: 36, height: 36).background(Circle().fill(Color(white: 0.165)))
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(MM.text).lineLimit(1)
                if !p.detail.isEmpty { Text(p.detail).font(.system(size: 13)).foregroundStyle(MM.dim).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 52).contentShape(Rectangle())
    }

    private var resultsPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !nav.message.isEmpty { Text(nav.message).font(.system(size: 14)).foregroundStyle(MM.dim) }
            if nav.results.isEmpty && nav.message.isEmpty {
                Text("Type a place and press Search.").font(.system(size: 14)).foregroundStyle(MM.dim)
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(nav.results) { p in
                        Button { searching = false; query = p.name; nav.select(p) } label: { placeRow(p, icon: "mappin.and.ellipse") }
                    }
                }
            }
            .frame(maxHeight: nav.results.isEmpty ? 0 : 300)
        }
    }

    private func placePanel(_ p: Place) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.system(size: 22, weight: .bold)).foregroundStyle(MM.text).lineLimit(2)
                if !p.detail.isEmpty { Text(p.detail).font(.system(size: 14)).foregroundStyle(MM.dim).lineLimit(2) }
            }
            if let r = nav.preview {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(Self.duration(r.duration)).font(.system(size: 26, weight: .bold)).foregroundStyle(MM.route)
                    Text(Navigator.distanceString(r.distance)).font(.system(size: 15)).foregroundStyle(MM.dim)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().tint(MM.dim)
                    Text(nav.message.isEmpty ? "Finding the route..." : nav.message)
                        .font(.system(size: 14)).foregroundStyle(MM.dim)
                }
            }
            HStack(spacing: 10) {
                Button { saveRoute = true } label: { Label("Save offline", systemImage: "arrow.down.to.line") }
                    .buttonStyle(PillButton(filled: false)).disabled(nav.preview == nil)
                Button { nav.start(to: p, demo: true) } label: { Text("Demo") }
                    .buttonStyle(PillButton(filled: false)).frame(width: 90)
            }
            Button { nav.start(to: p, demo: false) } label: { Label("Ride", systemImage: "location.north.fill") }
                .buttonStyle(PillButton())
        }
    }

    private var ridingPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(nav.destination?.name ?? "Destination").font(.system(size: 17, weight: .semibold)).foregroundStyle(MM.text).lineLimit(1)
                if nav.demo {
                    Text("DEMO").font(.system(size: 11, weight: .bold)).foregroundStyle(MM.route)
                        .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(MM.route.opacity(0.2)))
                }
                Spacer()
            }
            if !nav.etaText.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Arrive \(nav.etaText)").font(.system(size: 26, weight: .bold)).foregroundStyle(MM.route)
                    Text(nav.remainingText).font(.system(size: 15)).foregroundStyle(MM.dim)
                }
            }
            if !nav.mapStatus.isEmpty { Text(nav.mapStatus).font(.system(size: 12)).foregroundStyle(MM.dim) }
            Text(nav.demo ? "Demo ride: the dash follows the route at up to 60 km/h."
                          : "You can lock the phone. The dash keeps the map and directions.")
                .font(.system(size: 13)).foregroundStyle(MM.dim)
            Button { nav.stop() } label: { Text("Stop") }
                .buttonStyle(PillButton(filled: false, color: MM.danger))
        }
    }

    static func duration(_ s: Double) -> String {
        let m = Int((s / 60).rounded())
        return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
    }
}

/// Rounded top corners only (iOS 16 has no UnevenRoundedRectangle).
struct UnevenRoundedTop: Shape {
    var radius: CGFloat
    func path(in r: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: r, byRoundingCorners: [.topLeft, .topRight],
                          cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}

/// The full-screen map on the phone: dark, your position, the orange route and the destination.
struct MainMap: UIViewRepresentable {
    let route: Route?
    let dest: CLLocationCoordinate2D?
    let recenter: Int
    let bottomInset: CGFloat

    func makeUIView(context: Context) -> MKMapView {
        let m = MKMapView()
        m.delegate = context.coordinator
        m.overrideUserInterfaceStyle = .dark
        m.preferredConfiguration = MKStandardMapConfiguration(emphasisStyle: .muted)
        m.pointOfInterestFilter = .excludingAll
        m.showsUserLocation = true
        m.showsCompass = false
        m.tintColor = .white
        m.setUserTrackingMode(.follow, animated: false)
        context.coordinator.recenter = recenter
        return m
    }

    func updateUIView(_ m: MKMapView, context: Context) {
        let c = context.coordinator
        let pad = UIEdgeInsets(top: 140, left: 40, bottom: bottomInset + 40, right: 40)
        // destination pin
        if let d = dest {
            if c.pin == nil { let a = MKPointAnnotation(); m.addAnnotation(a); c.pin = a }
            if c.pin?.coordinate.latitude != d.latitude || c.pin?.coordinate.longitude != d.longitude {
                c.pin?.coordinate = d
                if route == nil {
                    m.setUserTrackingMode(.none, animated: false)
                    var rect = MKMapRect(origin: MKMapPoint(d), size: MKMapSize(width: 1, height: 1))
                    if let u = m.userLocation.location?.coordinate { rect = rect.union(MKMapRect(origin: MKMapPoint(u), size: MKMapSize(width: 1, height: 1))) }
                    m.setVisibleMapRect(rect, edgePadding: pad, animated: true)
                }
            }
        } else if let p = c.pin { m.removeAnnotation(p); c.pin = nil }
        // route
        let key = route.map { "\($0.coords.count)|\($0.coords.first?.latitude ?? 0)|\($0.coords.last?.longitude ?? 0)" } ?? ""
        if key != c.routeKey {
            c.routeKey = key
            m.removeOverlays(m.overlays)
            if let r = route, r.coords.count > 1 {
                let line = MKPolyline(coordinates: r.coords, count: r.coords.count)
                m.addOverlay(line)
                m.setUserTrackingMode(.none, animated: false)
                m.setVisibleMapRect(line.boundingMapRect, edgePadding: pad, animated: true)
            }
        }
        if recenter != c.recenter {
            c.recenter = recenter
            m.setUserTrackingMode(.follow, animated: true)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var pin: MKPointAnnotation?
        var routeKey = ""
        var recenter = 0

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            let r = MKPolylineRenderer(overlay: overlay)
            r.strokeColor = UIColor(red: 1, green: 120 / 255, blue: 0, alpha: 1)
            r.lineWidth = 6
            r.lineCap = .round; r.lineJoin = .round
            return r
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: "dest") as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "dest")
            v.annotation = annotation
            v.markerTintColor = UIColor(red: 1, green: 120 / 255, blue: 0, alpha: 1)
            v.glyphImage = UIImage(systemName: "flag.checkered")
            return v
        }
    }
}
