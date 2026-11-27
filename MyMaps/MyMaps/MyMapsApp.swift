import SwiftUI

@main
struct MyMapsApp: App {
    @StateObject private var link: BoardLink
    @StateObject private var nav: Navigator
    @Environment(\.scenePhase) private var phase

    init() {
        let l = BoardLink()
        _link = StateObject(wrappedValue: l)
        _nav = StateObject(wrappedValue: Navigator(link: l))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(link)
                .environmentObject(nav)
                .preferredColorScheme(.dark)
                .onChange(of: phase) { p in nav.setActive(p == .active) }   // map on the dash while MyMaps is open
        }
    }
}
