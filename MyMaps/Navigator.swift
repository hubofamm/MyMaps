import Foundation
import CoreLocation
import Combine
import CallKit

/// Plans the route (OpenRouteService), follows your GPS, and feeds the dash:
/// turn text for the banner, your position, the route and the map around you.
final class Navigator: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var results: [Place] = []
    @Published var selected: Place?
    @Published var destination: Place?
    @Published var navigating = false
    @Published var demo = false
    @Published var instruction = ""
    @Published var distanceText = ""
    @Published var etaText = ""
    @Published var remainingText = ""
    @Published var message = ""
    @Published var mapStatus = ""
    @Published var arrowCode = 0
    @Published var route: Route?
    @Published var here: CLLocationCoordinate2D?
    @Published var browsing = false          // map on the dash before a ride (app open, not navigating)
    @Published var mapInfo = ""
    @Published var preview: Route?           // route to the selected place, before pressing Ride
    @Published var recents: [Place] = Navigator.loadRecents()
    private var previewFor: UUID?

    let link: BoardLink
    private let streamer: MapStreamer
    private let lm = CLLocationManager()
    private var lastLocation: CLLocation?

    // following the route
    private var routeXY: [XY] = []
    private var cum: [Double] = []           // distance along the route to each point
    private var seg = 0                      // route segment you are on
    private var offCount = 0
    private var lastReroute = Date.distantPast
    private var lastSend = Date.distantPast
    private var lastSentCode = -1
    private var arrivedAt: Date?
    private var routing = false

    private var appActive = true
    private var browseHeading = 0.0
    private let calls = CXCallObserver()
    private var keepAliveTimer: Timer?

    // demo ride
    private var demoTimer: Timer?
    private var demoDist = 0.0
    private var demoSpeed = 0.0
    private var lastTiles = Date.distantPast

    init(link: BoardLink) {
        self.link = link
        self.streamer = MapStreamer(link: link)
        super.init()
        lm.delegate = self
        lm.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        lm.activityType = .automotiveNavigation
        lm.distanceFilter = kCLDistanceFilterNone
        lm.pausesLocationUpdatesAutomatically = false
        lm.requestWhenInUseAuthorization()
        lm.startUpdatingLocation()
        streamer.onStatus = { [weak self] s in self?.mapStatus = s }
        link.onReady = { [weak self] in
            guard let self = self else { return }
            if self.navigating { self.streamer.resendAll(); self.lastSentCode = -1 }
            else if self.browsing { self.streamer.resendAll(); if let l = self.lastLocation { self.browseStep(l, force: true) } }
            else { self.updateBrowse() }
        }
        link.onView = { [weak self] v in
            guard let self = self else { return }
            if let v = v { self.streamer.setView(XY(x: v.0, y: v.1), radius: v.2) } else { self.streamer.setView(nil, radius: 0) }
        }
        calls.setDelegate(self, queue: .main)
        link.onCallCheck = { [weak self] in
            guard let self = self else { return }
            if !self.calls.calls.contains(where: { !$0.hasEnded }) { self.link.sendMap(Data([0x07]), bulk: false) }
        }
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self, self.navigating || self.browsing else { return }
            self.streamer.keepAlive()
        }
    }

    // MARK: map before a ride

    /// The app came to the front or went away.
    func setActive(_ active: Bool) {
        appActive = active
        updateBrowse()
    }

    private func updateBrowse() {
        let want = appActive && !navigating && link.connected && link.mapSupported
        if want && !browsing {
            browsing = true
            streamer.end()                               // fresh start on the dash
            if let l = lastLocation { browseStep(l, force: true) }
        } else if !want && browsing {
            browsing = false
            if !navigating { streamer.end() }
        }
    }

    private func browseStep(_ l: CLLocation, force: Bool = false) {
        guard browsing, !navigating else { return }
        if !force && Date().timeIntervalSince(lastSend) < 0.8 { return }
        lastSend = Date()
        if streamer.frame == nil || streamer.needsNewOrigin(streamer.frame!.xy(l.coordinate)) {
            streamer.begin(origin: l.coordinate)
            streamer.clearRoute()
        }
        guard let f = streamer.frame else { return }
        if l.speed > 2 && l.course >= 0 { browseHeading = l.course }
        let me = f.xy(l.coordinate)
        streamer.sendPosition(me, heading: browseHeading, speed: max(0, l.speed), fullSegment: 0)
        streamer.update(at: me)
        refreshInfo()
    }

    private func refreshInfo() {
        mapInfo = "Map: \(streamer.downloads) downloads, \(streamer.tilesSent) tiles on dash, \(link.queued) waiting" +
                  (streamer.failures > 0 ? ", \(streamer.failures) failed" : "")
    }

    // MARK: search

    func search(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        message = "Searching..."
        select(nil)
        let near = lastLocation?.coordinate
        Task { @MainActor in
            do {
                let r = try await ORSClient.search(q, near: near)
                self.results = r
                self.message = r.isEmpty ? "No places found" : ""
            } catch {
                self.results = []
                self.message = error.localizedDescription
            }
        }
    }

    // MARK: choosing a place: route preview on the phone and on the dash

    func select(_ p: Place?) {
        selected = p
        if let p = p { remember(p) }
        preview = nil; previewFor = p?.id
        if browsing { streamer.clearRoute() }
        guard let p = p, let from = lastLocation?.coordinate else { return }
        Task { @MainActor in
            do {
                let r = try await ORSClient.route(from: from, to: p.coordinate)
                guard self.previewFor == p.id, !self.navigating else { return }
                self.preview = r
                if self.browsing, self.streamer.frame != nil { self.streamer.setRoute(r.coords) }
            } catch {
                if self.previewFor == p.id { self.message = error.localizedDescription }
            }
        }
    }

    func clearSearch() { results = []; message = ""; select(nil) }

    // MARK: recent places (last 6, kept on the phone)

    private static func loadRecents() -> [Place] {
        let a = UserDefaults.standard.array(forKey: "recents") as? [[String: Any]] ?? []
        return a.compactMap { d in
            guard let n = d["n"] as? String, let lat = d["a"] as? Double, let lon = d["o"] as? Double else { return nil }
            return Place(name: n, detail: d["d"] as? String ?? "", lat: lat, lon: lon)
        }
    }

    private func remember(_ p: Place) {
        recents.removeAll { $0.name == p.name && abs($0.lat - p.lat) < 1e-4 && abs($0.lon - p.lon) < 1e-4 }
        recents.insert(p, at: 0)
        if recents.count > 6 { recents.removeLast(recents.count - 6) }
        UserDefaults.standard.set(recents.map { ["n": $0.name, "d": $0.detail, "a": $0.lat, "o": $0.lon] }, forKey: "recents")
    }

    // MARK: start / stop

    func start(to place: Place, demo: Bool) {
        if demo == false && lastLocation == nil { message = "Waiting for GPS..."; }
        destination = place
        self.demo = demo
        browsing = false
        navigating = true
        results = []; selected = nil
        arrivedAt = nil; lastSentCode = -1; seg = 0; offCount = 0
        instruction = "Calculating route..."; distanceText = ""; etaText = ""; remainingText = ""
        if !demo {
            lm.allowsBackgroundLocationUpdates = true
            lm.showsBackgroundLocationIndicator = true
            lm.pausesLocationUpdatesAutomatically = false
            lm.requestAlwaysAuthorization()
        }
        lm.startUpdatingLocation()
        let from = lastLocation?.coordinate
        if let r = preview, previewFor == place.id, let s = r.coords.first, let l = lastLocation,
           l.distance(from: CLLocation(latitude: s.latitude, longitude: s.longitude)) < 150 {
            preview = nil                                   // already planned: no second request
            Task { @MainActor in self.startWith(r, from: s) }
        } else {
            preview = nil
            Task { @MainActor in await self.planRoute(from: from, first: true) }
        }
    }

    func stop() {
        demoTimer?.invalidate(); demoTimer = nil
        navigating = false; demo = false
        route = nil; destination = nil
        instruction = ""; distanceText = ""; etaText = ""; remainingText = ""; message = ""; mapStatus = ""
        lm.allowsBackgroundLocationUpdates = false
        link.sendNavText("X")
        if appActive && link.connected {                 // app open: keep the map on the dash, without the route
            streamer.clearRoute()
            browsing = true
            if let l = lastLocation { browseStep(l, force: true) }
        } else { streamer.end() }
    }

    @MainActor private func startWith(_ r: Route, from start: CLLocationCoordinate2D) {
        guard navigating else { return }
        if streamer.frame == nil || streamer.needsNewOrigin(streamer.frame!.xy(start)) { streamer.begin(origin: start) }
        useRoute(r)
        message = ""
        if demo { startDemo() }
        if let l = lastLocation, !demo { follow(l) }
    }

    @MainActor private func planRoute(from: CLLocationCoordinate2D?, first: Bool) async {
        guard let dest = destination else { return }
        guard let start = from ?? lastLocation?.coordinate else {
            message = "Waiting for GPS..."
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if navigating && route == nil { await planRoute(from: nil, first: first) }
            return
        }
        if routing { return }
        routing = true
        lastReroute = Date()
        message = first ? "Calculating route..." : "Rerouting..."
        do {
            let r = try await ORSClient.route(from: start, to: dest.coordinate)
            routing = false
            guard navigating else { return }
            if streamer.frame == nil || streamer.needsNewOrigin(streamer.frame!.xy(start)) { streamer.begin(origin: start) }
            useRoute(r)
            message = ""
            if demo && first { startDemo() }
            if let l = lastLocation, !demo { follow(l) }
        } catch {
            routing = false
            message = error.localizedDescription
            instruction = "No route"
        }
    }

    /// `from` = route segment you are on (kept when only the map origin moves)
    private func useRoute(_ r: Route, from: Int = 0) {
        route = r
        guard let f = streamer.frame else { return }
        routeXY = r.coords.map { f.xy($0) }
        cum = [0]
        for i in 1..<routeXY.count { cum.append(cum[i - 1] + routeXY[i - 1].dist(routeXY[i])) }
        seg = min(from, max(0, routeXY.count - 2)); offCount = 0; lastSentCode = -1
        streamer.setRoute(r.coords, from: seg)
    }

    // MARK: demo ride (to test the dash at home)

    private func startDemo() {
        demoDist = 0; demoSpeed = 0
        demoTimer?.invalidate()
        demoTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.demoStep()
        }
    }

    private func demoStep() {
        guard navigating, demo, let r = route, let f = streamer.frame, routeXY.count >= 2 else { return }
        // ~60 km/h on the straights, slowing to ~20 km/h for turns; speeds up and brakes smoothly
        var target = 16.7
        if let next = nextManeuverStart() { let d = cum[next] - demoDist; if d >= 0 && d < 150 { target = min(target, 5.5 + d * 0.075) } }
        let dt = 0.1
        demoSpeed += max(-3.0 * dt, min(2.5 * dt, target - demoSpeed))
        let speed = demoSpeed
        demoDist = min(demoDist + speed * dt, cum.last ?? 0)
        var i = 0
        while i + 1 < cum.count && cum[i + 1] < demoDist { i += 1 }
        let a = routeXY[i], b = routeXY[min(i + 1, routeXY.count - 1)]
        let l = max(0.001, cum[min(i + 1, cum.count - 1)] - cum[i])
        let t = min(1, max(0, (demoDist - cum[i]) / l))
        let p = XY(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        let loc = CLLocation(coordinate: f.coord(p), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                             course: Geo.bearing(a, b), speed: speed, timestamp: Date())
        _ = r
        follow(loc)
    }

    // MARK: location

    // (delegate calls arrive on the main thread: the manager was created there)
    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        switch m.authorizationStatus {
        case .denied, .restricted: message = "Allow location for MyMaps in iPhone Settings"
        default: break
        }
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let l = locs.last, l.horizontalAccuracy >= 0 else { return }
        lastLocation = l
        if !demo { here = l.coordinate }
        if navigating && !demo { follow(l) } else if browsing { browseStep(l) }
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) { }

    // MARK: following the route

    /// Index of the route step you are on.
    private func currentStep() -> Int? {
        guard let r = route, !r.steps.isEmpty else { return nil }
        var s = 0
        for (i, st) in r.steps.enumerated() where st.start <= seg { s = i }
        return s
    }
    private func nextManeuverStart() -> Int? {
        guard let r = route, let s = currentStep(), s + 1 < r.steps.count else { return nil }
        return min(r.steps[s + 1].start, cum.count - 1)
    }

    private func follow(_ l: CLLocation) {
        guard let r = route, let f = streamer.frame, routeXY.count >= 2 else { return }
        if demo { here = l.coordinate }
        var me = f.xy(l.coordinate)

        // far from the origin: start a new one (the dash uses 16-bit metres)
        if streamer.needsNewOrigin(me) {
            streamer.begin(origin: l.coordinate)
            useRoute(r, from: seg)                         // the next 30 km of the route, from where you are
            return
        }

        // where on the route are you? search a window ahead of the last position
        var best = Double.greatestFiniteMagnitude, bestSeg = seg, bestT = 0.0
        let lo = max(0, seg - 3), hi = min(routeXY.count - 2, seg + 80)
        if lo <= hi {
            for i in lo...hi {
                let pr = Geo.project(me, routeXY[i], routeXY[i + 1])
                if pr.dist < best - 0.5 { best = pr.dist; bestSeg = i; bestT = pr.t }
            }
        }
        seg = bestSeg
        let along = cum[seg] + (cum[seg + 1] - cum[seg]) * bestT

        // off the route for a few fixes -> new route from here (at most every 15 s)
        if best > 45 {
            offCount += 1
            if offCount >= 3 && Date().timeIntervalSince(lastReroute) > 15 && !demo {
                let c = l.coordinate
                Task { @MainActor in await self.planRoute(from: c, first: false) }
            }
        } else {
            offCount = 0
            if best < 20 {   // close to the line: draw you on it
                let a = routeXY[seg], b = routeXY[seg + 1]
                me = XY(x: a.x + (b.x - a.x) * bestT, y: a.y + (b.y - a.y) * bestT)
            }
        }

        // next maneuver
        let steps = r.steps
        let cs = currentStep() ?? 0
        let isLast = cs + 1 >= steps.count
        let nextStep: RouteStep? = isLast ? nil : steps[cs + 1]
        let turnAt = nextStep.map { cum[min($0.start, cum.count - 1)] } ?? (cum.last ?? 0)
        let toTurn = max(0, turnAt - along)
        let code = nextStep.map { ORSClient.dashCode($0.type) } ?? 9
        let ins = nextStep?.instruction ?? "Arrive at \(destination?.name ?? "destination")"
        let street = nextStep.map { $0.type == 10 ? (destination?.name ?? "Destination") : $0.name } ?? (destination?.name ?? "Destination")
        let remaining = max(0, (cum.last ?? 0) - along)
        let secondsLeft = r.distance > 0 ? r.duration * remaining / r.distance : 0
        let eta = Date().addingTimeInterval(secondsLeft)
        let etaStr = Navigator.timeFormatter.string(from: eta)
        let minutes = max(0, Int((secondsLeft / 60).rounded()))

        arrowCode = code
        instruction = ins
        distanceText = Navigator.distanceString(toTurn)
        etaText = etaStr
        remainingText = "\(Navigator.distanceString(remaining)) left, \(minutes) min"

        // heading: the GPS course while moving, else the direction of the road
        let roadBearing = Geo.bearing(routeXY[seg], routeXY[seg + 1])
        let heading = (l.speed > 2 && l.course >= 0) ? l.course : roadBearing

        // position: every update (GPS 1x a second, demo 10x), so the dash never has to guess for long
        streamer.sendPosition(me, heading: heading, speed: max(0, l.speed), fullSegment: seg)
        if Date().timeIntervalSince(lastSend) >= 0.9 || code != lastSentCode {
            lastSend = Date(); lastSentCode = code
            link.sendNav(code: code, meters: Int(toTurn), instruction: ins, street: street,
                         eta: etaStr, remainingM: Int(remaining), remainingMin: minutes)
        }
        if Date().timeIntervalSince(lastTiles) >= 1.0 {
            lastTiles = Date()
            streamer.update(at: me)
            refreshInfo()
        }

        // arrived: stop 20 s later
        if isLast && remaining < 30 { if arrivedAt == nil { arrivedAt = Date() } }
        if let a = arrivedAt, Date().timeIntervalSince(a) > 20 { stop() }
    }

    // MARK: text helpers

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()

    static func distanceString(_ m: Double) -> String {
        if m >= 1000 { return String(format: m >= 10_000 ? "%.0f km" : "%.1f km", m / 1000) }
        let r = m < 100 ? Int(m / 5) * 5 : Int(m / 10) * 10
        return "\(r) m"
    }

    static let arrowSymbols = ["arrow.up", "arrow.turn.up.left", "arrow.turn.up.right", "arrow.up.left", "arrow.up.right",
                               "arrow.down.left", "arrow.down.right", "arrow.uturn.down", "arrow.triangle.2.circlepath", "flag.checkered"]
    static let arrowNames = ["Straight", "Left", "Right", "Slight left", "Slight right",
                             "Sharp left", "Sharp right", "U-turn", "Roundabout", "Arrive"]

    private var testCode = 1
    /// Each tap sends the next arrow, to check every arrow on the dash.
    func sendTest() {
        let c = testCode
        testCode = (testCode + 1) % 10
        arrowCode = c
        link.sendNav(code: c, meters: 250, instruction: "Test: \(Navigator.arrowNames[c])", street: "Test Road",
                     eta: "10:58", remainingM: 12400, remainingMin: 16)
        message = (browsing || navigating)
            ? "Test sent: \(Navigator.arrowNames[c]). Tap again for the next arrow."
            : "Test sent, but the map is not on the dash yet (needs location and the dash connected)."
    }
}

// A call ended on the iPhone: close the call on the dash too.
extension Navigator: CXCallObserverDelegate {
    func callObserver(_ o: CXCallObserver, callChanged call: CXCall) {
        if call.hasEnded { link.sendMap(Data([0x07]), bulk: false) }
    }
}
